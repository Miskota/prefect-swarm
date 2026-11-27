"""Dummy ETL: "query" a table that doesn't exist, aggregate it, export CSV + a UI artifact.

The sleeps make runs last long enough to watch them spread over worker replicas
(and to kill a worker mid-run). `fail_rate` exercises Prefect task retries.
"""

import csv
import random
import socket
import time
from datetime import date, timedelta
from pathlib import Path

from prefect import flow, task
from prefect.artifacts import create_table_artifact

EXPORT_DIR = Path("/tmp/exports")
SEGMENTS = ["EU", "US", "APAC", "LATAM"]


@task(retries=2, retry_delay_seconds=3)
def extract(table: str, rows: int, sleep_seconds: float, fail_rate: float) -> list[dict]:
    print(f"SELECT * FROM {table}  -- fake: the table doesn't exist, rows are generated")
    time.sleep(sleep_seconds)
    if random.random() < fail_rate:
        raise ConnectionError(f"connection reset while reading {table}")
    today = date.today()
    return [
        {
            "id": i,
            "day": str(today - timedelta(days=random.randint(0, 6))),
            "segment": random.choice(SEGMENTS),
            "value": round(random.uniform(1, 500), 2),
        }
        for i in range(rows)
    ]


@task
def transform(records: list[dict], sleep_seconds: float) -> list[dict]:
    time.sleep(sleep_seconds)
    totals: dict[tuple, dict] = {}
    for r in records:
        t = totals.setdefault(
            (r["day"], r["segment"]), {"day": r["day"], "segment": r["segment"], "count": 0, "total": 0.0}
        )
        t["count"] += 1
        t["total"] = round(t["total"] + r["value"], 2)
    return sorted(totals.values(), key=lambda t: (t["day"], t["segment"]))


@task
def load(table: str, summary: list[dict], sleep_seconds: float) -> str:
    time.sleep(sleep_seconds)
    EXPORT_DIR.mkdir(parents=True, exist_ok=True)
    path = EXPORT_DIR / f"{table.replace('.', '_')}_{int(time.time())}.csv"
    with path.open("w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=["day", "segment", "count", "total"])
        writer.writeheader()
        writer.writerows(summary)
    # The artifact is what you read back in the UI (Artifacts tab / flow run page).
    create_table_artifact(
        key=table.replace(".", "-").replace("_", "-").lower(),
        table=summary,
        description=f"`{table}` daily totals, exported by `{socket.gethostname()}` to `{path}`",
    )
    return str(path)


@flow(flow_run_name="etl-{table}", log_prints=True)
def etl(table: str = "sales.orders", rows: int = 500, sleep_seconds: float = 5.0, fail_rate: float = 0.1) -> str:
    records = extract(table, rows, sleep_seconds, fail_rate)
    summary = transform(records, sleep_seconds)
    path = load(table, summary, sleep_seconds)
    print(f"{len(records)} rows -> {len(summary)} groups -> {path} (on {socket.gethostname()})")
    return path


if __name__ == "__main__":
    # Smoke test of the extract/transform logic, no server needed: python etl.py
    rows = transform.fn(extract.fn("t.x", 200, 0, 0), 0)
    assert sum(r["count"] for r in rows) == 200
    assert {r["segment"] for r in rows} <= set(SEGMENTS)
    print("ok", len(rows), "groups")
