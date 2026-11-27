#!/bin/sh
# Prefect has no *_FILE settings, so turn Swarm secrets into the env vars it expects.
set -e
S=/run/secrets
export PREFECT_API_AUTH_STRING="$(cat $S/prefect_auth)"

case "$1" in
server)
  export PREFECT_SERVER_API_AUTH_STRING="$PREFECT_API_AUTH_STRING"
  # No pg_password secret -> Prefect falls back to SQLite (handy for a local `docker run`).
  if [ -f $S/pg_password ]; then
    export PREFECT_API_DATABASE_CONNECTION_URL="postgresql+asyncpg://prefect:$(cat $S/pg_password)@db:5432/prefect"
  fi
  exec prefect server start --host 0.0.0.0
  ;;
worker)
  # Every replica upserts the pool + deployments (idempotent).
  # If the server isn't up yet, deploy fails, the container exits and Swarm restarts it.
  prefect work-pool create etl --type process >/dev/null 2>&1 || true
  prefect deploy --all
  exec prefect worker start --pool etl --name "worker-$(hostname)" \
    --limit "${WORKER_LIMIT:-2}" --with-healthcheck
  ;;
*)
  exec "$@"
  ;;
esac
