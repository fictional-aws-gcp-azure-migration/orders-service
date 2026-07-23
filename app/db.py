"""Order persistence.

Plain psycopg, no ORM -- two tables do not need one. Behind a Protocol for the
same reason inventory's storage is: the in-memory implementation lets the unit
tests run with nothing installed and nothing running.

The one thing the fake cannot model is the `updated_at` trigger, because the
whole point of that trigger is that it lives in the database rather than in
application code. So the test that proves the trigger fires is an integration
test that skips unless DATABASE_URL is set -- see tests/test_orders.py.
"""

from __future__ import annotations

import os
from datetime import UTC, datetime
from decimal import Decimal
from pathlib import Path
from typing import Protocol

from .models import Order

SCHEMA = Path(__file__).parent / "schema.sql"


class OrderStore(Protocol):
    def insert_order(
        self, order_id: str, sku: str, qty: int, unit_price: Decimal
    ) -> Order: ...

    def get_order(self, order_id: str) -> Order | None: ...

    def set_status(self, order_id: str, status: str) -> Order | None: ...


class PostgresOrderStore:
    def __init__(self, dsn: str | None = None) -> None:
        self.dsn = dsn or os.environ["DATABASE_URL"]

    def _connect(self):
        import psycopg
        from psycopg.rows import dict_row

        return psycopg.connect(self.dsn, row_factory=dict_row)

    def apply_schema(self) -> None:
        with self._connect() as conn:
            with conn.cursor() as cur:
                cur.execute(SCHEMA.read_text())
            conn.commit()

    @staticmethod
    def _to_order(row: dict) -> Order:
        return Order(
            id=row["id"],
            sku=row["sku"],
            qty=row["qty"],
            unit_price=row["unit_price"],
            status=row["status"],
            created_at=row["created_at"].isoformat(),
            updated_at=row["updated_at"].isoformat(),
        )

    def insert_order(
        self, order_id: str, sku: str, qty: int, unit_price: Decimal
    ) -> Order:
        with self._connect() as conn:
            with conn.cursor() as cur:
                cur.execute(
                    """
                    INSERT INTO orders (id, sku, qty, unit_price)
                    VALUES (%s, %s, %s, %s)
                    RETURNING *
                    """,
                    (order_id, sku, qty, unit_price),
                )
                row = cur.fetchone()
            conn.commit()
        return self._to_order(row)

    def get_order(self, order_id: str) -> Order | None:
        with self._connect() as conn:
            with conn.cursor() as cur:
                cur.execute("SELECT * FROM orders WHERE id = %s", (order_id,))
                row = cur.fetchone()
        return self._to_order(row) if row else None

    def set_status(self, order_id: str, status: str) -> Order | None:
        """Note there is no `SET updated_at` here -- the trigger owns that column."""
        with self._connect() as conn:
            with conn.cursor() as cur:
                cur.execute(
                    "UPDATE orders SET status = %s WHERE id = %s RETURNING *",
                    (status, order_id),
                )
                row = cur.fetchone()
            conn.commit()
        return self._to_order(row) if row else None


class InMemoryOrderStore:
    def __init__(self) -> None:
        self._orders: dict[str, Order] = {}

    def insert_order(
        self, order_id: str, sku: str, qty: int, unit_price: Decimal
    ) -> Order:
        now = datetime.now(UTC).isoformat()
        order = Order(
            id=order_id,
            sku=sku,
            qty=qty,
            unit_price=unit_price,
            status="PLACED",
            created_at=now,
            updated_at=now,
        )
        self._orders[order_id] = order
        return order

    def get_order(self, order_id: str) -> Order | None:
        return self._orders.get(order_id)

    def set_status(self, order_id: str, status: str) -> Order | None:
        order = self._orders.get(order_id)
        if order is None:
            return None
        updated = order.model_copy(
            update={"status": status, "updated_at": datetime.now(UTC).isoformat()}
        )
        self._orders[order_id] = updated
        return updated
