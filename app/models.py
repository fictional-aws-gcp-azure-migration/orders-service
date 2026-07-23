"""Orders domain types."""

from __future__ import annotations

from decimal import Decimal

from pydantic import BaseModel, Field


class CreateOrder(BaseModel):
    sku: str
    qty: int = Field(gt=0)
    unit_price: Decimal = Field(ge=0)


class Order(BaseModel):
    id: str
    sku: str
    qty: int
    unit_price: Decimal
    status: str
    created_at: str
    updated_at: str


class Stock(BaseModel):
    """Inventory's response shape.

    Deliberately a hand-written subset of what inventory returns rather than a
    generated client: orders only needs qty_on_hand and qty_reserved, and
    depending on fewer fields makes the coupling smaller. The full contract
    lives in contracts/inventory.json.
    """

    sku: str
    qty_on_hand: int
    qty_reserved: int

    @property
    def qty_available(self) -> int:
        return self.qty_on_hand - self.qty_reserved
