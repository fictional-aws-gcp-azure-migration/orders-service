-- Orders schema. Applied at startup; no migration tool.
--
-- There is no schema evolution to manage in a sample, so Alembic would be
-- ceremony. A real service with a deploy history would use one.
--
-- Two constraints here exist for migration reasons and are cheap now but
-- expensive to retrofit -- see docs/adr/0001 and the README:
--
--   1. Every table has a primary key. Logical-replication migration (which both
--      GCP Database Migration Service and Azure's Flexible Server migration
--      service use) will snapshot a PK-less table and then silently drop every
--      UPDATE and DELETE. Silent data corruption, discovered after cutover.
--   2. updated_at is maintained by a trigger, not by application code, so a
--      write that bypasses the app cannot leave a stale timestamp. That column
--      is what a delta-sync and a post-migration parity check are built on.
--
-- Also deliberate: no large objects (neither cloud's managed migration
-- replicates pg_largeobject), and money as numeric, never float.

CREATE TABLE IF NOT EXISTS orders (
    id          TEXT PRIMARY KEY,
    sku         TEXT        NOT NULL,
    qty         INTEGER     NOT NULL CHECK (qty > 0),
    unit_price  NUMERIC(12,2) NOT NULL CHECK (unit_price >= 0),
    status      TEXT        NOT NULL DEFAULT 'PLACED',
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS order_lines (
    id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id    TEXT        NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
    description TEXT        NOT NULL,
    amount      NUMERIC(12,2) NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS order_lines_order_id_idx ON order_lines(order_id);

CREATE OR REPLACE FUNCTION set_updated_at() RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS orders_set_updated_at ON orders;
CREATE TRIGGER orders_set_updated_at
    BEFORE UPDATE ON orders
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

DROP TRIGGER IF EXISTS order_lines_set_updated_at ON order_lines;
CREATE TRIGGER order_lines_set_updated_at
    BEFORE UPDATE ON order_lines
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
