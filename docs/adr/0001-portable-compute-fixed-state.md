# ADR 0001 — Ephemeral compute is portable; persistent state is not

**Status:** accepted

## Context

The goal of this sample is to build AWS workloads that can later move to GCP or
Azure with minimal disruption. The naive framing — "make everything
cloud-agnostic" — is both impossible (managed services differ) and wasteful (you
pay abstraction cost for services you may never migrate).

## Decision

Draw the architectural seam between **ephemeral compute** and **persistent
state**, and treat them completely differently.

- **Compute is made portable** by keeping business logic free of any
  cloud/framework import and putting the cloud-specific invoker in a named,
  deletable file. In `inventory-service` the entire Lambda adaptation is
  `lambda_api.py` (`Mangum(app)`, 3 lines) and `lambda_worker.py` (SQS envelope
  unwrap). Migrating compute is deleting those and running the same app under
  uvicorn/KEDA.
- **State is made *migratable*, not portable.** We do not abstract over the
  databases. Instead we (a) put every store behind a repository/Protocol so the
  implementation is swappable, and (b) design each store so the target cloud's
  migration mechanism works — see ADR 0001-inv for DynamoDB and this service's
  README for the Postgres constraints.

## The honest asymmetry

This seam is clean for Postgres (RDS → Cloud SQL is close to a connection-string
change) and dirty for DynamoDB (no equivalent service exists on either target).
We surface that asymmetry rather than hide it, because it is the real finding: a
migration's cost is dominated by its stateful, non-portable stores, and the
architecture should make that cost visible up front.

## Consequences

- The `platform` README's AWS-coupling table can name, for every dependency, the
  single file where its coupling lives. That table is the migration checklist.
- We accept a small, deliberate cost now (a repository interface, a trigger, an
  invoker file) to avoid a large, uncertain cost later (a rewrite).
