# Multi-stage: build deps once, ship a slim non-root runtime image.
FROM python:3.12-slim AS builder

COPY --from=ghcr.io/astral-sh/uv:0.5.11 /uv /bin/uv

RUN uv pip install --system --no-cache \
      "fastapi>=0.115" "uvicorn[standard]>=0.32" "pydantic>=2.9" \
      "psycopg[binary]>=3.2" "httpx>=0.27" "boto3>=1.35"

FROM python:3.12-slim

RUN useradd --create-home --uid 10001 app
COPY --from=builder /usr/local/lib/python3.12/site-packages /usr/local/lib/python3.12/site-packages
COPY --from=builder /usr/local/bin /usr/local/bin

WORKDIR /srv
COPY app ./app
COPY scripts ./scripts

USER app
EXPOSE 8000

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
