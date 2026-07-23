"""orders-service API. Runs on ECS Fargate behind an ALB.

The interesting part is `create_order`, which crosses the team boundary twice:
a synchronous read from inventory's API (is there stock?) and an asynchronous
publish to SQS (decrement it). Both go through Protocols in clients.py, so the
tests run with neither dependency present.
"""

from __future__ import annotations

import logging
import os
import uuid
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from functools import lru_cache

from fastapi import Depends, FastAPI, HTTPException

from .clients import (
    HttpInventoryClient,
    InventoryClient,
    OrderEventPublisher,
    SqsOrderEventPublisher,
    resolve_inventory_url,
)
from .db import InMemoryOrderStore, OrderStore, PostgresOrderStore
from .models import CreateOrder, Order

log = logging.getLogger(__name__)

@asynccontextmanager
async def lifespan(_: FastAPI) -> AsyncIterator[None]:
    # Applying schema at startup is a sample-project convenience. A real service
    # would run migrations as a separate deploy step, not in the request path's
    # process -- concurrent tasks would race on it.
    if os.environ.get("APPLY_SCHEMA") == "1":
        PostgresOrderStore().apply_schema()
        log.info("schema applied")
    yield


app = FastAPI(
    title="orders-service",
    version="0.1.0",
    description="Order capture. Owned by the orders team.",
    lifespan=lifespan,
)


@lru_cache(maxsize=1)
def _store() -> OrderStore:
    if os.environ.get("DATABASE_URL"):
        return PostgresOrderStore()
    return InMemoryOrderStore()


@lru_cache(maxsize=1)
def _inventory() -> InventoryClient:
    return HttpInventoryClient(resolve_inventory_url())


@lru_cache(maxsize=1)
def _publisher() -> OrderEventPublisher:
    return SqsOrderEventPublisher(os.environ.get("QUEUE_NAME", "order-placed"))


def get_store() -> OrderStore:
    return _store()


def get_inventory() -> InventoryClient:
    return _inventory()


def get_publisher() -> OrderEventPublisher:
    return _publisher()


@app.get("/health", tags=["ops"])
def health() -> dict[str, str]:
    return {"status": "ok"}


@app.post("/orders", response_model=Order, status_code=201, tags=["orders"])
def create_order(
    payload: CreateOrder,
    store: OrderStore = Depends(get_store),
    inventory: InventoryClient = Depends(get_inventory),
    publisher: OrderEventPublisher = Depends(get_publisher),
) -> Order:
    """Place an order, if inventory says there is stock.

    Sync check, then async decrement. The check is advisory: between this read
    and the worker's write another order can win the race, which is exactly why
    the worker does a conditional update rather than trusting this answer.
    """
    stock = inventory.get_stock(payload.sku)
    if stock is None:
        raise HTTPException(status_code=404, detail=f"unknown sku: {payload.sku}")
    if stock.qty_available < payload.qty:
        raise HTTPException(
            status_code=409,
            detail=(
                f"insufficient stock for {payload.sku}: "
                f"requested {payload.qty}, available {stock.qty_available}"
            ),
        )

    order_id = f"ord-{uuid.uuid4().hex[:12]}"
    order = store.insert_order(order_id, payload.sku, payload.qty, payload.unit_price)

    publisher.publish_order_placed(order.id, order.sku, order.qty)
    log.info("placed order=%s sku=%s qty=%d", order.id, order.sku, order.qty)
    return order


@app.get("/orders/{order_id}", response_model=Order, tags=["orders"])
def get_order(order_id: str, store: OrderStore = Depends(get_store)) -> Order:
    order = store.get_order(order_id)
    if order is None:
        raise HTTPException(status_code=404, detail=f"unknown order: {order_id}")
    return order


@app.post("/orders/{order_id}/status/{status}", response_model=Order, tags=["orders"])
def update_status(
    order_id: str, status: str, store: OrderStore = Depends(get_store)
) -> Order:
    """Status transition. Exercises the updated_at trigger in the Postgres path."""
    order = store.set_status(order_id, status)
    if order is None:
        raise HTTPException(status_code=404, detail=f"unknown order: {order_id}")
    return order
