# Deploying cachencarry.loopout.tech

State 2026-12-08. The site is live. It runs in its own small container `cachencarry-web`
(folder [`deploy/container/`](deploy/container/)) on the shared web server of loopout.tech.
The central Caddy of that server terminates TLS and only forwards with
`reverse_proxy cachencarry-web:80`. The static files live under `/opt/cachencarry-web`
on the server and are swapped atomically by `deploy/deploy.sh`.

The site never proxies anything. No Cache & Carry server, no admin port and no home
network is reachable through it.

## Needs the owner

Each step changes something public or on the shared server:

1. Approving the content (both languages) and publishing at all.
2. DNS record `cachencarry.loopout.tech`.
3. Server setup and container start (`deploy/container.sh prepare` and `up`).
4. Every deploy and every push of `website/` to GitHub.

## 0. Before you start (desktop)

```sh
cd website
nice -n 19 npm ci
nice -n 19 npm run check
nice -n 19 npm run build
nice -n 19 npm run check:security     # must say 0 failure(s)
nice -n 19 npm audit --omit=dev
cp deploy/deploy.env.example deploy/deploy.env   # then set your SSH alias, the file stays local
```

## 1. DNS

| Type | Host          | Value                              |
| ---- | ------------- | ---------------------------------- |
| A    | `cachencarry` | the same address as `loopout.tech` |

Check: `dig +short cachencarry.loopout.tech A` shows the same address as `dig +short loopout.tech A`.

## 2. Server: user, web root and container

```sh
deploy/container.sh prepare --yes   # system user cachencarry-web, /opt/cachencarry-web, /opt/cachencarry-container
deploy/container.sh up --yes        # compose file, Caddyfile and .env, start in the Caddy network, wait for healthy
```

Both run over SSH with `sudo -n` (your login user needs passwordless sudo there, Docker
runs as `sudo -n docker`). `deploy/container.sh status` only reads.

## 3. Central Caddy

The block in the Caddyfile of the shared server:

```caddyfile
cachencarry.loopout.tech {
	header -Server
	header -Via
	reverse_proxy cachencarry-web:80
}
```

All security headers (CSP, HSTS and the others) come from the container, so the central
block must not set them again. Caddy fetches the certificate on the first request once
DNS points to the server.

## 4. First deploy

```sh
cd website
deploy/deploy.sh --yes --verify container
```

It builds, runs the security check, uploads into `.incoming-<id>/`, switches the
`current` symlink in one step and checks that `build.json` shows the new build. With
`--verify container` it reads it inside the container (useful before DNS points to the
server), without it from `https://cachencarry.loopout.tech/build.json`. If it does not
show the new build within a minute it switches back by itself.

Defaults: host from `deploy/deploy.env` (your SSH alias, which also sets port and user),
directory `/opt/cachencarry-web`, owner `cachencarry-web`, 5 builds kept. Override with flags
(`--host`, `--port`, `--user`, `--dir`, `--keep`) or `CACHENCARRY_WEB_DEPLOY_*` variables.

## 5. Check

```sh
curl -sI https://cachencarry.loopout.tech/de/ | head -1                      # HTTP/2 200
curl -sI https://cachencarry.loopout.tech/de/ | grep -i content-security    # the CSP from the container
curl -s https://cachencarry.loopout.tech/build.json                          # commit and time of this build
curl -s -o /dev/null -w '%{http_code}\n' https://cachencarry.loopout.tech/nope/   # 404
```

In a browser: language choice at `/`, both languages, the DE/EN switch, copy buttons,
the screenshot lightbox, the PayPal button. Then submit
`https://cachencarry.loopout.tech/sitemap-index.xml` in Google Search Console and Bing.

Optional afterwards: link the new site from `README.md` of the repository and from the
project page on loopout.tech.

## Updates and rollback

- **Update:** commit, then `deploy/deploy.sh --yes`. No Caddy restart.
- **Rollback:** `deploy/rollback.sh --yes` switches back to the previous build,
  `deploy/rollback.sh --yes --to <id>` to a specific one (`--status` lists them).
- **Backup:** not needed. The site is built completely from the repository.

## Own container and moving to another server

The site runs in its own small container `cachencarry-web` (folder [`deploy/container/`](deploy/container/)):
Caddy on port 80 inside the Docker network of the central Caddy (`--network`, default `seiten`), read-only,
32 MB, no published port. The central Caddy
only forwards with `reverse_proxy cachencarry-web:80`. All security headers come from the container.

[`deploy/container.sh`](deploy/container.sh) handles the container on a server, with `sudo -n docker`
(no docker group needed):

```sh
deploy/container.sh status  --host <alias>         # read-only
deploy/container.sh prepare --host <alias> --yes   # once: owner cachencarry-web, web root, container dir
deploy/container.sh up      --host <alias> --yes   # copy compose file, Caddyfile and .env, start, wait for healthy
deploy/container.sh stop    --host <alias> --yes   # the way back
```

Add `--network <name>` (or set `CACHENCARRY_WEB_DEPLOY_NETWORK`) when the central Caddy uses another
network for the websites. `up` writes it with the web root into `.env` next to the compose file.

On a new server, before DNS points to it:

```sh
deploy/deploy.sh --yes --host <alias> --verify container
```

`--verify container` reads `build.json` inside the container instead of the public URL. If the server
has no rsync, the upload uses tar over SSH by itself (`--upload auto`, or `--upload tar`).
