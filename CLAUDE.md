# prefect-swarm

University "Cloud Computing" Docker Swarm project (the brief and grading rubric are in Hungarian): Prefect 3 server plus scalable workers running dummy ETL flows, published via a Cloudflare Tunnel at `*.miskota.net`.
The README is the graded deliverable (it must cover the architecture, build/deploy, the tests, the public URL, and limitations), so keep it in sync with the code.

## Hard requirements from the brief (don't break)
- At least 3 distinct app services (`prefect-server`, `prefect-worker`, `db`). The tunnel and monitoring services don't count toward the 3.
- Own Dockerfile and image, pinned image tags everywhere, overlay network, persistent DB volume, healthchecks and restart policies.
- Only the web entry point published (`4200`). No secrets in the repo: use Swarm secrets (`external: true`).
- Deployed with `docker stack deploy`, not compose. Images come from a registry (GHCR), because stack deploy doesn't build.

## Gotchas (all hit in testing)
- **Stack name must be `prefect`.** `monitoring/prometheus.yml` uses `tasks.prefect_<service>` DNS names.
- **`docker exec` skips the entrypoint**, so the CLI has no auth and gets 401. Use `docker exec <ctr> sh /opt/entrypoint.sh prefect ...`.
- **Don't set `PREFECT_CLIENT_METRICS_ENABLED` on workers.** Flow-run subprocesses inherit it, fight over port 4201, and every run crashes.
- **Non-root image needs `PREFECT_UI_STATIC_DIRECTORY`** set to a writable dir. Otherwise the server silently disables the UI while the API keeps working.
- **`PREFECT_UI_API_URL=/api`** (relative) is required. The default is `http://0.0.0.0:4200/api`, which breaks behind the tunnel.
- **`pg_password` must be URL-safe (hex)**, because entrypoint.sh embeds it in the DB URL.
- **Swarm configs are immutable.** After editing a file in `monitoring/`, rename its config in `stack.yml` (e.g. `_v2`).
- **The Prefect version is pinned in two places:** `app/Dockerfile` and `app/flows/prefect.yaml`. Bump them together.
- **Keep `PREFECT_SERVER_UI_V2_ENABLED=false`.** The 3.9 V2 UI hits a 401 before its login form and only shows "Something went wrong". V1 is removed in 3.10.
- **`/api/health` is unauthenticated** by design, which is what the healthchecks rely on.

## Testing
- Quick check without Swarm: `docker run` the image with `server` and no `pg_password` secret. It falls back to SQLite. Mount an auth file at `/run/secrets/prefect_auth`.
- Full test: `docker swarm init`, create the 4 secrets, then `IMAGE=<local tag> docker stack deploy -c stack.yml prefect`. A local image tag works on a single node. Then run the test table in the README.
- Flow logic self-check: `python app/flows/etl.py`, inside the image or anywhere Prefect is installed.
