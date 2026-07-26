"""Everything that leaves this process: the inventory API and the SQS queue.

Both are Protocols with a real implementation and a fake. The fakes are what let
this repo's tests run with no inventory source, no LocalStack, and no AWS --
which is the actual proof that the two teams are independent.

Note the asymmetry, which is the cross-team design in miniature:

  * The inventory URL is read from SSM Parameter Store in AWS -- a contract
    published by the inventory team. Orders never reads inventory's Terraform
    state. A `dependency` block across a team boundary would couple deploy
    ordering and leak state ownership; a parameter works across accounts and
    lets either side deploy first.
  * The response shape comes from contracts/inventory.json, vendored from
    inventory's published OpenAPI document.
"""

from __future__ import annotations

import json
import os
from typing import Protocol

import boto3
import httpx

from .models import Stock


class InventoryClient(Protocol):
    def get_stock(self, sku: str) -> Stock | None:
        """Returns None when the SKU is unknown to inventory."""
        ...


class OrderEventPublisher(Protocol):
    def publish_order_placed(self, order_id: str, sku: str, qty: int) -> None: ...


class HttpInventoryClient:
    """Calls inventory's read API.

    Inventory's API Gateway route is IAM-authorized (see its Terraform), so real
    calls must be signed with SigV4 using the task role. Local calls -- to a
    compose hostname or localhost, where there is no gateway -- are sent
    unsigned. Signing is auto-enabled for real `execute-api` endpoints and can be
    forced with SIGN_INVENTORY_REQUESTS=1.
    """

    def __init__(self, base_url: str, timeout: float = 3.0, sign: bool | None = None):
        self.base_url = base_url.rstrip("/")
        self.timeout = timeout
        if sign is None:
            sign = (
                "execute-api" in self.base_url
                or os.environ.get("SIGN_INVENTORY_REQUESTS") == "1"
            )
        self._sign = sign

    def _signed_headers(self, method: str, url: str) -> dict[str, str]:
        # Lazy imports: signing deps are only touched on the real AWS path.
        from botocore.auth import SigV4Auth
        from botocore.awsrequest import AWSRequest

        session = boto3.Session()
        request = AWSRequest(method=method, url=url)
        region = session.region_name or os.environ.get(
            "AWS_DEFAULT_REGION", "us-west-2"
        )
        SigV4Auth(session.get_credentials(), "execute-api", region).add_auth(request)
        return dict(request.headers)

    def get_stock(self, sku: str) -> Stock | None:
        url = f"{self.base_url}/stock/{sku}"
        headers = self._signed_headers("GET", url) if self._sign else {}
        resp = httpx.get(url, headers=headers, timeout=self.timeout)
        if resp.status_code == 404:
            return None
        resp.raise_for_status()
        return Stock(**resp.json())


class SqsOrderEventPublisher:
    def __init__(self, queue_name: str, endpoint_url: str | None = None) -> None:
        endpoint = endpoint_url or os.environ.get("AWS_ENDPOINT_URL") or None
        self._sqs = boto3.client("sqs", endpoint_url=endpoint)
        self._queue_url = self._sqs.get_queue_url(QueueName=queue_name)["QueueUrl"]

    def publish_order_placed(self, order_id: str, sku: str, qty: int) -> None:
        self._sqs.send_message(
            QueueUrl=self._queue_url,
            MessageBody=json.dumps(
                {"order_id": order_id, "sku": sku, "qty": qty}
            ),
        )


class FakeInventoryClient:
    """Test double. Backed by a dict of sku -> qty_available."""

    def __init__(self, stock: dict[str, int] | None = None) -> None:
        self._stock = dict(stock or {})

    def get_stock(self, sku: str) -> Stock | None:
        if sku not in self._stock:
            return None
        return Stock(sku=sku, qty_on_hand=self._stock[sku], qty_reserved=0)


class FakeOrderEventPublisher:
    def __init__(self) -> None:
        self.published: list[dict] = []

    def publish_order_placed(self, order_id: str, sku: str, qty: int) -> None:
        self.published.append({"order_id": order_id, "sku": sku, "qty": qty})


def resolve_inventory_url() -> str:
    """Where inventory lives.

    In AWS: read the SSM parameter the inventory team publishes. Locally:
    INVENTORY_URL from the environment. Same contract, different lookup.
    """
    if url := os.environ.get("INVENTORY_URL"):
        return url

    param = os.environ.get("INVENTORY_URL_PARAM", "/platform/inventory/api-url")
    ssm = boto3.client("ssm", endpoint_url=os.environ.get("AWS_ENDPOINT_URL") or None)
    return ssm.get_parameter(Name=param)["Parameter"]["Value"]
