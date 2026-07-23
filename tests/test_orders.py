"""Three tests, and that is the cap.

Two run in-process with no dependencies at all -- no Postgres, no inventory
service, no AWS. That is the isolation claim made checkable: clone this repo
alone, `uv run pytest`, and it passes without the other team's source existing.

The third needs a real Postgres, and honestly so: it proves a database trigger
fires, and a fake store cannot prove anything about a trigger. It skips when
DATABASE_URL is unset and runs in compose and in CI.
"""

from __future__ import annotations

import os
import time
from decimal import Decimal

import pytest
from fastapi.testclient import TestClient

from app.clients import FakeInventoryClient, FakeOrderEventPublisher
from app.db import InMemoryOrderStore, PostgresOrderStore
from app.main import app, get_inventory, get_publisher, get_store


@pytest.fixture
def client_and_queue():
    store = InMemoryOrderStore()
    inventory = FakeInventoryClient({"SKU-BLUE": 10})
    publisher = FakeOrderEventPublisher()

    app.dependency_overrides[get_store] = lambda: store
    app.dependency_overrides[get_inventory] = lambda: inventory
    app.dependency_overrides[get_publisher] = lambda: publisher
    try:
        yield TestClient(app), publisher
    finally:
        app.dependency_overrides.clear()


def test_create_order_persists_and_publishes(client_and_queue):
    """The happy path, with inventory and SQS both faked.

    Proves the write path is complete: an order is stored *and* an OrderPlaced
    event is emitted for the other team to consume.
    """
    client, publisher = client_and_queue

    resp = client.post(
        "/orders", json={"sku": "SKU-BLUE", "qty": 3, "unit_price": "9.99"}
    )

    assert resp.status_code == 201
    order = resp.json()
    assert order["sku"] == "SKU-BLUE"
    assert order["status"] == "PLACED"

    assert publisher.published == [
        {"order_id": order["id"], "sku": "SKU-BLUE", "qty": 3}
    ]
    assert client.get(f"/orders/{order['id']}").json()["id"] == order["id"]


def test_order_rejected_when_inventory_says_no(client_and_queue):
    """The cross-team contract path, exercised without inventory running.

    The fake answers from the shape defined in contracts/inventory.json, which
    is vendored from inventory's published OpenAPI document. No event is emitted
    when the order is refused.
    """
    client, publisher = client_and_queue

    too_many = client.post(
        "/orders", json={"sku": "SKU-BLUE", "qty": 999, "unit_price": "9.99"}
    )
    assert too_many.status_code == 409
    assert "insufficient stock" in too_many.json()["detail"]

    unknown = client.post(
        "/orders", json={"sku": "SKU-GHOST", "qty": 1, "unit_price": "1.00"}
    )
    assert unknown.status_code == 404

    assert publisher.published == []


@pytest.mark.skipif(
    not os.environ.get("DATABASE_URL"),
    reason="needs a real Postgres: a trigger cannot be proven against a fake",
)
def test_updated_at_trigger_advances_on_update():
    """`updated_at` is maintained by the database, not by application code.

    This matters beyond hygiene. Neither GCP nor Azure ships first-party
    near-zero-downtime tooling for the eventual migration, so the delta sync and
    the post-cutover parity check are both built on this column. If an
    out-of-band write could leave it stale, both would silently miss rows.

    Note `set_status` issues no `SET updated_at` -- if the trigger were missing,
    this test would fail.
    """
    store = PostgresOrderStore()
    store.apply_schema()

    created = store.insert_order(
        f"ord-trigger-{time.time_ns()}", "SKU-BLUE", 1, Decimal("1.00")
    )
    time.sleep(0.01)

    updated = store.set_status(created.id, "SHIPPED")

    assert updated is not None
    assert updated.status == "SHIPPED"
    assert updated.updated_at > created.updated_at
    assert updated.created_at == created.created_at
