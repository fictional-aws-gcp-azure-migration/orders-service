# orders-service

Order capture. Owned by the orders team. Runs on **ECS Fargate behind an ALB**,
backed by **RDS Postgres**. Places orders after a synchronous stock check
against the inventory team's API, then emits an `OrderPlaced` event to SQS.

Part of a three-repo sample; see [`platform`](https://github.com/fictional-aws-gcp-azure-migration/platform)
for the thesis and the full end-to-end demo.

## Commands

| Task | Command |
|---|---|
| Run locally | `docker compose up -d` |
| Test (no dependencies) | `uv run pytest` |
| Test incl. the Postgres trigger | `DATABASE_URL=postgresql://orders:orders@localhost:5433/orders uv run pytest` |
| Seed a running instance | `uv run python scripts/seed.py` |
| Lint | `uv run ruff check .` |
| Plan infra (once AWS is set up) | `cd infra/live/dev && terragrunt run --all -- plan` |

## The isolation test

This repo develops and tests with **no access to inventory's source**:

```bash
uv run pytest      # 2 pass, 1 skips — nothing else running
```

The cross-team dependency is faked from `contracts/inventory.json`, which is
vendored from inventory's published OpenAPI document. If these two tests pass
standalone, the two teams are genuinely independent — not just organized into
separate directories. The third test needs a real Postgres because it proves a
database trigger fires, which a fake cannot; it skips when `DATABASE_URL` is
unset.

## Cross-team coupling — contracts, not shared state

Two boundaries are crossed in `app/main.py::create_order`, both through
Protocols in `app/clients.py`:

- **Sync read** — `GET /stock/{sku}` on inventory's API. The URL is read from
  **SSM Parameter Store** in AWS (`resolve_inventory_url`), a value the inventory
  team *publishes*. Orders never reads inventory's Terraform state. A cross-team
  `dependency` block would couple deploy ordering and leak state ownership; a
  parameter is a contract that works across accounts and lets either side deploy
  first.
- **Async write** — an `OrderPlaced` message to SQS, consumed by inventory's
  worker.

The stock check is deliberately *advisory*: between this read and the worker's
write, another order can win the race. That is why the worker does a conditional
update rather than trusting the check — the authoritative decrement happens once,
in one place.

## Built for migration

The schema (`app/schema.sql`) is written to survive logical-replication
migration to Cloud SQL / Azure Flexible Server, which is how both clouds do
low-downtime Postgres migration:

- **Every table has a primary key.** Logical replication snapshots a PK-less
  table and then *silently drops every UPDATE and DELETE*. This is the single
  most common silent-corruption trap in these migrations.
- **`updated_at` is trigger-maintained**, so an out-of-band write cannot leave a
  stale timestamp. The eventual delta-sync and the post-cutover parity check are
  both built on that column.
- **No large objects** (neither cloud's managed migration replicates
  `pg_largeobject`); **money is `numeric`**, never float.

See `docs/adr/0001`.
