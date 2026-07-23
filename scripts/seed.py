"""Place a few orders against a running orders-service.

Used by the end-to-end demo. Deliberately dumb: it talks HTTP like any client
would, so it exercises the real cross-team path rather than reaching into the
database.
"""

from __future__ import annotations

import os
import sys
import time

import httpx

BASE = os.environ.get("ORDERS_URL", "http://localhost:8000")

ORDERS = [
    {"sku": "SKU-BLUE", "qty": 3, "unit_price": "19.99"},
    {"sku": "SKU-GREEN", "qty": 1, "unit_price": "5.50"},
    {"sku": "SKU-RED", "qty": 99, "unit_price": "2.00"},  # expected: 409
    {"sku": "SKU-GHOST", "qty": 1, "unit_price": "1.00"},  # expected: 404
]


def wait_for_health(timeout: int = 60) -> None:
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            if httpx.get(f"{BASE}/health", timeout=2).status_code == 200:
                return
        except Exception:
            pass
        time.sleep(2)
    raise SystemExit(f"orders-service not healthy at {BASE} after {timeout}s")


def main() -> int:
    wait_for_health()
    placed = []
    for payload in ORDERS:
        resp = httpx.post(f"{BASE}/orders", json=payload, timeout=10)
        label = f"{payload['sku']} x{payload['qty']}"
        if resp.status_code == 201:
            order_id = resp.json()["id"]
            placed.append(order_id)
            print(f"  201  {label:<22} -> {order_id}")
        else:
            detail = resp.json().get("detail", resp.text)
            print(f"  {resp.status_code}  {label:<22} -> {detail}")

    print(f"\nplaced {len(placed)} orders")
    for order_id in placed:
        print(f"  {order_id}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
