#!/usr/bin/env bash
# Manual deploy of the website to the VPS: build, check, upload, switch atomically, verify.
#
#   website/deploy/deploy.sh --yes [--no-build] [--host H] [--port P] [--user U] [--dir D] [--keep N]
#                                  [--upload auto|rsync|tar] [--verify url|container]
#
# Only the owner runs this, after approving the publication. It refuses to run without --yes.
# Defaults (override with flags or CACHENCARRY_WEB_DEPLOY_* variables):
#   host from deploy/deploy.env or --host (an alias in ~/.ssh/config, which also sets the port) · port from ssh config · user from ssh config · dir /opt/cachencarry-web · owner cachencarry-web
#   url https://cachencarry.loopout.tech · keep 5 builds · upload auto · verify url
#
# Upload: into <dir>/.incoming-<id>/ as the web-root owner (sudo -n -u, no password prompt).
# rsync hard-links unchanged files from the current build. tar is used when the server has no
# rsync (auto picks it by itself). Switch: deploy/remote-switch.sh renames a new symlink over
# <dir>/current. Verify: build.json must show this build, read from the public URL (url) or from
# inside the container cachencarry-web on the server (container, for a new server before DNS
# points to it). If it does not within a minute, the previous build is switched back.
set -Eeuo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
site=$(cd "$here/.." && pwd)

# Local settings that stay out of the repository (host alias and the like), see deploy.env.example.
[[ -f "$here/deploy.env" ]] && . "$here/deploy.env"
HOST=${CACHENCARRY_WEB_DEPLOY_HOST:-}  # SSH alias of the server, from deploy.env or --host
PORT=${CACHENCARRY_WEB_DEPLOY_PORT:-}  # empty: the port from ~/.ssh/config
USER_=${CACHENCARRY_WEB_DEPLOY_USER:-}  # empty: the user from ~/.ssh/config
DIR=${CACHENCARRY_WEB_DEPLOY_DIR:-/opt/cachencarry-web}
OWNER=${CACHENCARRY_WEB_DEPLOY_OWNER:-cachencarry-web}
URL=${CACHENCARRY_WEB_DEPLOY_URL:-https://cachencarry.loopout.tech}
KEEP=${CACHENCARRY_WEB_DEPLOY_KEEP:-5}
UPLOAD=${CACHENCARRY_WEB_DEPLOY_UPLOAD:-auto}
VERIFY=${CACHENCARRY_WEB_DEPLOY_VERIFY:-url}
YES=0
BUILD=1

usage() { awk 'NR>1 && !/^#/{exit} NR>1' "$0" | sed 's/^# \{0,1\}//'; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --yes) YES=1 ;;
    --no-build) BUILD=0 ;;
    --host) HOST=${2:?}; shift ;;
    --port) PORT=${2:?}; shift ;;
    --user) USER_=${2:?}; shift ;;
    --dir) DIR=${2:?}; shift ;;
    --keep) KEEP=${2:?}; shift ;;
    --upload) UPLOAD=${2:?}; shift ;;
    --verify) VERIFY=${2:?}; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage; exit 2 ;;
  esac
  shift
done

if [[ $YES -ne 1 ]]; then
  echo "deploy.sh publishes the website to ${USER_:+$USER_@}$HOST:$DIR ($URL)."
  echo "Refusing to run without --yes."
  exit 2
fi
[[ ( -z "$PORT" || "$PORT" =~ ^[0-9]+$ ) && "$KEEP" =~ ^[0-9]+$ && "$DIR" == /* && "$DIR" != *..* ]] || { echo "bad port, keep or dir" >&2; exit 2; }
[[ "$UPLOAD" =~ ^(auto|rsync|tar)$ && "$VERIFY" =~ ^(url|container)$ ]] || { echo "bad --upload or --verify" >&2; exit 2; }
for tool in ssh curl node tar; do command -v "$tool" >/dev/null || { echo "missing: $tool" >&2; exit 2; }; done

[[ -n "$HOST" ]] || { echo "no server: set CACHENCARRY_WEB_DEPLOY_HOST in deploy/deploy.env or pass --host" >&2; exit 2; }
PORTOPT=(); [[ -n "$PORT" ]] && PORTOPT=(-p "$PORT")
SSH=(ssh "${PORTOPT[@]}" -o BatchMode=yes -o ConnectTimeout=15 "${USER_:+$USER_@}$HOST")
remote() { "${SSH[@]}" "sudo -n -u $(printf %q "$OWNER") bash -s -- $(printf '%q ' "$@")" < "$here/remote-switch.sh"; }

cd "$site"
if [[ $BUILD -eq 1 ]]; then
  echo "== build"
  nice -n 19 npm run build
fi
[[ -f dist/index.html && -f dist/build.json ]] || { echo "dist/ is not a complete build (run without --no-build)" >&2; exit 1; }
echo "== security check"
nice -n 19 node scripts/check-security.mjs

built=$(node -e 'const b=require("./dist/build.json");process.stdout.write(b.builtAt)')
commit=$(node -e 'const b=require("./dist/build.json");process.stdout.write(String(b.commit).slice(0,7))')
id="$(date -u +%Y%m%dT%H%M%SZ)-$commit-manual"

if [[ "$UPLOAD" == auto ]]; then
  if "${SSH[@]}" 'command -v rsync' >/dev/null 2>&1 && command -v rsync >/dev/null; then UPLOAD=rsync; else UPLOAD=tar; fi
fi
echo "== upload $id ($UPLOAD)"
"${SSH[@]}" "sudo -n -u $(printf %q "$OWNER") mkdir -p $(printf %q "$DIR/.incoming-$id")"
if [[ "$UPLOAD" == rsync ]]; then
  rsync -rlt --perms --chmod=D755,F644 --delete --omit-dir-times \
    --link-dest="$DIR/current/" \
    --rsync-path="sudo -n -u $(printf %q "$OWNER") rsync" \
    -e "ssh ${PORT:+-p $PORT} -o BatchMode=yes -o ConnectTimeout=15" \
    dist/ "${USER_:+$USER_@}$HOST:$DIR/.incoming-$id/"
else
  # file modes are set by remote-switch.sh activate (dirs 755, files 644)
  tar -C dist --owner=0 --group=0 -cf - . | "${SSH[@]}" \
    "sudo -n -u $(printf %q "$OWNER") tar -C $(printf %q "$DIR/.incoming-$id") --no-same-owner --no-same-permissions -xf -"
fi

echo "== switch"
remote activate "$DIR" "$id" "$KEEP"

live_built() {
  if [[ "$VERIFY" == container ]]; then
    "${SSH[@]}" 'sudo -n docker exec cachencarry-web wget -q -O - http://127.0.0.1/build.json' 2>/dev/null
  else
    curl -fsS --max-time 10 "$URL/build.json" 2>/dev/null
  fi | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{process.stdout.write(JSON.parse(s).builtAt)}catch{}})' || true
}
if [[ "$VERIFY" == container ]]; then echo "== verify build.json inside cachencarry-web on $HOST"; else echo "== verify $URL/build.json"; fi
for _ in 1 2 3 4 5 6; do
  live=$(live_built)
  if [[ "$live" == "$built" ]]; then
    echo "live: $id"
    exit 0
  fi
  sleep 10
done
echo "The site does not show this build. Switching back to the previous one." >&2
remote rollback "$DIR"
exit 1
