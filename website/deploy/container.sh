#!/usr/bin/env bash
# Set up and run the website container cachencarry-web on a server (see deploy/container/).
#
#   website/deploy/container.sh status                 show container, health and live build (read-only)
#   website/deploy/container.sh prepare --yes          create the web-root owner and the directories (once)
#   website/deploy/container.sh up --yes               copy compose file and Caddyfile, start or update
#   website/deploy/container.sh stop --yes             stop the container (the way back on a move)
#
# Flags as in deploy.sh: --host H, --port P, --user U, --dir D (web root), --owner O, plus
# --cdir D (where compose file and Caddyfile go, default /opt/cachencarry-container) and
# --network N (the external Docker network shared with the central Caddy, default seiten).
# Docker runs as `sudo -n docker` (no docker group needed, no password prompt).
# The container joins that existing network and publishes no port.
# Only the owner runs this, after approving the change on that server.
set -Eeuo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# Local settings that stay out of the repository (host alias and the like), see deploy.env.example.
[[ -f "$here/deploy.env" ]] && . "$here/deploy.env"
HOST=${CACHENCARRY_WEB_DEPLOY_HOST:-}  # SSH alias of the server, from deploy.env or --host
PORT=${CACHENCARRY_WEB_DEPLOY_PORT:-}  # empty: the port from ~/.ssh/config
USER_=${CACHENCARRY_WEB_DEPLOY_USER:-}  # empty: the user from ~/.ssh/config
DIR=${CACHENCARRY_WEB_DEPLOY_DIR:-/opt/cachencarry-web}
OWNER=${CACHENCARRY_WEB_DEPLOY_OWNER:-cachencarry-web}
CDIR=${CACHENCARRY_WEB_CONTAINER_DIR:-/opt/cachencarry-container}
NET=${CACHENCARRY_WEB_DEPLOY_NETWORK:-seiten}
YES=0
CMD=${1:-}; [[ $# -gt 0 ]] && shift

while [[ $# -gt 0 ]]; do
  case "$1" in
    --yes) YES=1 ;;
    --host) HOST=${2:?}; shift ;;
    --port) PORT=${2:?}; shift ;;
    --user) USER_=${2:?}; shift ;;
    --dir) DIR=${2:?}; shift ;;
    --owner) OWNER=${2:?}; shift ;;
    --cdir) CDIR=${2:?}; shift ;;
    --network) NET=${2:?}; shift ;;
    -h|--help) awk 'NR>1 && !/^#/{exit} NR>1' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
for d in "$DIR" "$CDIR"; do [[ "$d" == /* && "$d" != *..* ]] || { echo "bad dir: $d" >&2; exit 2; }; done
[[ -z "$PORT" || "$PORT" =~ ^[0-9]+$ ]] || { echo "bad port" >&2; exit 2; }
[[ "$OWNER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || { echo "bad owner" >&2; exit 2; }
[[ "$NET" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$ ]] || { echo "bad network" >&2; exit 2; }

[[ -n "$HOST" ]] || { echo "no server: set CACHENCARRY_WEB_DEPLOY_HOST in deploy/deploy.env or pass --host" >&2; exit 2; }
PORTOPT=(); [[ -n "$PORT" ]] && PORTOPT=(-p "$PORT")
SSH=(ssh "${PORTOPT[@]}" -o BatchMode=yes -o ConnectTimeout=15 "${USER_:+$USER_@}$HOST")
q() { printf %q "$1"; }
# compose reads CACHENCARRY_WEB_ROOT and CACHENCARRY_WEB_NET from the .env file that `up` writes
COMPOSE="sudo -n docker compose --project-directory $(q "$CDIR") -f $(q "$CDIR/docker-compose.yml")"

need_yes() {
  [[ $YES -eq 1 ]] && return
  echo "container.sh $CMD changes $HOST. Refusing to run without --yes."
  exit 2
}

case "$CMD" in
  status)
    "${SSH[@]}" "sudo -n docker ps -a --filter name=^cachencarry-web\$ --format '{{.Names}}  {{.Image}}  {{.Status}}  {{.Networks}}';
      sudo -n docker stats --no-stream --format 'memory {{.MemUsage}}' cachencarry-web 2>/dev/null;
      echo -n 'current: '; readlink $(q "$DIR/current") || echo none;
      echo -n 'build.json: '; sudo -n docker exec cachencarry-web wget -q -O - http://127.0.0.1/build.json 2>/dev/null || echo 'not reachable'"
    ;;
  prepare)
    need_yes
    "${SSH[@]}" "set -e
      getent passwd $(q "$OWNER") >/dev/null || sudo -n useradd --system --home-dir $(q "$DIR") --no-create-home --shell /usr/sbin/nologin $(q "$OWNER")
      sudo -n install -d -o $(q "$OWNER") -g $(q "$OWNER") -m 755 $(q "$DIR") $(q "$DIR/releases")
      sudo -n install -d -o root -g root -m 755 $(q "$CDIR")
      sudo -n docker network inspect $(q "$NET") >/dev/null
      echo 'prepared: owner $OWNER, web root $DIR, container dir $CDIR, network $NET exists'"
    ;;
  up)
    need_yes
    for f in docker-compose.yml Caddyfile; do
      "${SSH[@]}" "sudo -n tee $(q "$CDIR/$f") >/dev/null && sudo -n chmod 644 $(q "$CDIR/$f")" < "$here/container/$f"
    done
    printf 'CACHENCARRY_WEB_ROOT=%s\nCACHENCARRY_WEB_NET=%s\n' "$DIR" "$NET" | "${SSH[@]}" "sudo -n tee $(q "$CDIR/.env") >/dev/null"
    "${SSH[@]}" "sudo -n docker network inspect $(q "$NET") >/dev/null || { echo 'network $NET is missing' >&2; exit 1; }
      [ -f $(q "$DIR/current/index.html") ] || echo 'note: no build in $DIR yet, run deploy.sh first or the site answers 404'
      $COMPOSE up -d --remove-orphans"
    echo "== waiting for healthy"
    for _ in $(seq 1 20); do
      h=$("${SSH[@]}" "sudo -n docker inspect -f '{{.State.Health.Status}}' cachencarry-web" 2>/dev/null || true)
      if [[ "$h" == healthy ]]; then echo "cachencarry-web is healthy"; exit 0; fi
      sleep 3
    done
    echo "cachencarry-web is not healthy (last state: ${h:-unknown})" >&2
    exit 1
    ;;
  stop)
    need_yes
    "${SSH[@]}" "$COMPOSE stop"
    ;;
  *) awk 'NR>1 && !/^#/{exit} NR>1' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
