# Prefect on Docker Swarm

A Prefect 3 orchestration server with horizontally scalable workers on Docker Swarm, running dummy ETL pipelines.
It's published at `https://prefect.miskota.net` through a Cloudflare Tunnel, with Prefect basic auth in front.

## Architecture

```mermaid
flowchart LR
  user((Browser)) -->|HTTPS| cf[Cloudflare edge]
  cf -->|tunnel| cloudflared
  subgraph swarm[Swarm stack 'prefect' · overlay network 'backend']
    cloudflared --> server[prefect-server<br/>UI + API ×1]
    cloudflared --> grafana
    server --> db[(postgres<br/>volume pgdata)]
    worker[prefect-worker ×N<br/>own image, ETL flows] -->|poll work pool 'etl'| server
    prometheus --> cadvisor[cadvisor · global]
    prometheus --> node[node-exporter · global]
    grafana --> prometheus
  end
```

| Service | Image | Role |
|---|---|---|
| `prefect-server` | own (`app/`) | Web UI + REST API, scheduler. 1 replica. |
| `prefect-worker` | own (`app/`) | Stateless. Polls the `etl` process work pool and runs flows. Scalable. |
| `db` | `postgres:17.12-alpine` | Prefect metadata (flow runs, artifacts, logs) on a persistent volume. |
| `cloudflared` | `cloudflare/cloudflared` | Outbound tunnel to `*.miskota.net`. |
| `prometheus`, `grafana`, `cadvisor`, `node-exporter` | official | Monitoring: per-container (cAdvisor) and per-host (node-exporter) usage. Grafana comes provisioned with the data source and the *Prefect Swarm* dashboard (`monitoring/`). |

Services reach each other by service name (`db`, `prefect-server`, `prometheus`, …). The only published port is `4200`.

### The ETL (`app/flows/etl.py`)
Each run pretends to run `SELECT * FROM <table>` against a table that doesn't exist and generates the rows instead. It then aggregates them per day and segment, writes a CSV, and publishes the result as a **table artifact** you can read in the UI.
`sleep_seconds` makes runs slow enough to watch them spread across workers. `fail_rate` triggers task retries.
There are three deployments: `etl/orders`, `etl/customers`, and `etl/inventory` (runs every 10 min).

## Prerequisites
- Docker Engine 24 or newer in Swarm mode. The full stack was tested on Docker Desktop 28.4 (WSL2, single node), including cAdvisor, and on Docker Engine 29.1 (Ubuntu 26.04, single node).
- A GitHub account for GHCR, and a Cloudflare account with the `miskota.net` zone.

## Quick path: `make`
`make up` brings the stack up from any state: it initialises Swarm and creates the secrets from `.env` only if they're missing, then deploys. Use it after a reboot or on a fresh machine.

`make build push swarm secrets deploy` (the image defaults to `ghcr.io/miskota/prefect-swarm:0.1.0`; pass `IMAGE=...` to use your own), then `make ps`. Scale workers with `make scale N=3`. `make down` removes the stack and keeps the volumes and secrets.
The sections below are the same steps by hand.

## Build and push
```sh
docker build -t ghcr.io/<you>/prefect-swarm:0.1.0 app
echo <PAT> | docker login ghcr.io -u <you> --password-stdin
docker push ghcr.io/<you>/prefect-swarm:0.1.0
```
Make the GHCR package public, or run `docker login` on every node.

## Secrets (never committed)
`make secrets` keeps a readable copy of the values in `.env`, which is gitignored and has mode `600`. On first run it creates `.env` with random passwords (see `.env.example`), then turns each line into a Swarm secret. The services only ever see Swarm secrets, never environment variables. Look in `.env` for the Prefect login string, or put `CF_TUNNEL_TOKEN` there before running it.

By hand:
```sh
docker swarm init --advertise-addr 127.0.0.1 --data-path-port 7789
openssl rand -hex 16 | docker secret create pg_password -     # hex only: it is embedded in a DB URL
printf 'admin:%s' "$(read -rsp 'Prefect UI password: ' p; echo "$p")" | docker secret create prefect_auth -
openssl rand -hex 16 | docker secret create grafana_admin_password -
printf '%s' '<tunnel token>' | docker secret create cf_tunnel_token -
```
Advertising on `127.0.0.1` keeps the swarm working when the laptop changes networks (home, uni, offline), and it avoids the init error on hosts with several IPv6 addresses. It limits the swarm to one node: for more nodes, use the LAN IP instead (`make swarm ADDR=<LAN IP>`). The public URL doesn't depend on any of this, because the tunnel only connects outbound. `--data-path-port 7789` avoids a clash with any other VXLAN user on port 4789, such as Calico from a local Kubernetes. Without it, tasks on the overlay are rejected with `error creating vxlan interface: file exists`.

To view a secret, read it inside a container: `docker exec <ctr> cat /run/secrets/<name>`. `docker secret inspect` never shows the value. Secrets are immutable. With `make`, edit `.env`, run `make down`, wait until `docker stack ps prefect` is empty, then run `docker secret rm pg_password prefect_auth grafana_admin_password cf_tunnel_token` and `make secrets deploy`. Without downtime, create a new version and swap it in:
```sh
printf 'admin:%s' '<new password>' | docker secret create prefect_auth_v2 -
docker service update --secret-rm prefect_auth --secret-add source=prefect_auth_v2,target=prefect_auth prefect_prefect-server
docker service update --secret-rm prefect_auth --secret-add source=prefect_auth_v2,target=prefect_auth prefect_prefect-worker
```
`pg_password` is different: Postgres only reads it when it first initialises `pgdata`. To change it, also run `ALTER USER prefect PASSWORD '<new>'` in the DB.

Prefect has no `*_FILE` settings, so `app/entrypoint.sh` reads `/run/secrets/*` and exports the env vars Prefect expects.

## Cloudflare
1. **Zero Trust → Networks → Tunnels → Create (cloudflared).** Copy the token into `CF_TUNNEL_TOKEN` in `.env` (`make secrets` turns it into the `cf_tunnel_token` secret).
2. **Add public hostnames:**
   - `prefect.miskota.net` → `HTTP prefect-server:4200`
   - `grafana.miskota.net` → `HTTP grafana:3000`
   Use these service names, not `localhost`: inside the `cloudflared` container, `localhost` is `cloudflared` itself, so the routes return 502.

Fallback without the domain: `cloudflared tunnel --url http://localhost:4200` (a temporary trycloudflare.com URL).

## Deploy
```sh
IMAGE=ghcr.io/<you>/prefect-swarm:0.1.0 docker stack deploy -c stack.yml prefect   # name must be 'prefect'
docker stack services prefect
docker stack ps prefect
```
Workers register the work pool and deployments themselves on startup. Until the server is healthy they exit, and Swarm restarts them.

## Tests (demo script)
To run Prefect CLI commands inside a container, go through the entrypoint so the auth secret gets loaded:
```sh
W=$(docker ps -q -f name=prefect_prefect-worker | head -1)
alias pf="docker exec $W sh /opt/entrypoint.sh prefect"
```

| Test | Command | Expected | Result (2026-11-27) |
|---|---|---|---|
| Functional | UI → Deployments → `etl/orders` → *Run* (custom params) | Run goes Completed. A table appears under Artifacts → `sales-orders`. | Pass. Run Completed, `sales-orders` artifact created. |
| Auth | `curl -i http://127.0.0.1:4200/api/admin/version` | `401` (UI asks for login) | Pass. `401` without creds, `200` with them, `/api/health` `200`. |
| Scaling | `docker service scale prefect_prefect-worker=3`, then `for i in $(seq 6); do pf deployment run etl/orders; done` | 3 workers under Work Pools → `etl`. Runs spread across `worker-<id>` (shown in the run logs). | Pass. 7 runs spread 3 / 3 / 1 over the 3 workers. |
| Self-healing | `docker kill $(docker ps -q -f name=prefect_prefect-worker \| head -1)` then `docker service ps prefect_prefect-worker` | A new task replaces the killed one | Pass. A replacement task was healthy within seconds. |
| Persistence | `docker service update --force prefect_db` | Old flow runs and artifacts are still in the UI | Pass. 7 completed runs and 7 artifacts still there. |
| External | Open `https://prefect.miskota.net` on mobile data | Prefect login → UI | Pass. UI loads over HTTPS; API `401` without login, `200` with it. Grafana redirects to its own login. |
| Network change | Move the host to another network (e.g. a phone hotspot), wait a minute, then `make ps` and open the public URL from another network | Swarm stays up, the tunnel reconnects by itself, the site works | Pass. Host IP changed, tunnel re-registered within ~15 s, flow run completed, URL reachable from a home desktop. |
| Monitoring | Grafana → Dashboards → *Prefect Swarm* | CPU and memory per worker container, per service and for the host | Pass. Dashboard provisioned, all 6 panels return data, one series per worker container. |

## Known limitations
- No Cloudflare Access in front of the public URLs, so the Prefect and Grafana logins are the only protection. Adding an Access application (Zero Trust → Access controls → Applications) would put an email one-time-PIN login in front of both.
- The Prefect login form has a single field: enter `admin:<password>` as one string, exactly as stored in the `prefect_auth` secret.
- The server serves the classic (V1) UI. In Prefect 3.9 the V2 UI calls an authenticated endpoint before showing its login form, so it only shows "Something went wrong". Prefect 3.10 removes V1, so recheck V2 login before bumping the version.
- Use `127.0.0.1`, not `localhost`, for the published port. `localhost` resolves to `::1`, and the Swarm ingress is IPv4 only, so the request hangs.
- `pg_password` is fixed when `pgdata` is first created. If you re-create the secret with a new value but keep the volume, the server fails with `InvalidPasswordError`.
- On the first deploy, `prefect-server` and the workers fail once or twice while Postgres starts up. Swarm restarts them, and they come up healthy within about a minute.
- Single node, advertised on loopback by default: Swarm restarts failed containers, but there's no node-level failover. `db` and `prometheus` are pinned to the manager because their volumes are local.
- `prefect-server` runs as a single replica. Running it HA needs Redis messaging and separate background services.
- Killing a worker in the middle of a run leaves that run `Crashed`. Re-run it from the UI.
- Swarm configs are immutable. After you edit a file in `monitoring/`, rename its config in `stack.yml` (e.g. `_v2`) and redeploy.
- Exports go to `/tmp/exports` inside the worker container and are lost when it restarts. The artifact in the UI is the durable copy.
