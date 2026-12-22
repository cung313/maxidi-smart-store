BEGIN;

ALTER TABLE store_cash_registers
    ADD COLUMN IF NOT EXISTS staff_hours NUMERIC(10, 2) NOT NULL DEFAULT 0
    CHECK (staff_hours >= 0 AND staff_hours <= 1000000);

CREATE TABLE IF NOT EXISTS sto_receipt_checks (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    sto_number VARCHAR(80) NOT NULL,
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    note TEXT,
    photo_base64 TEXT,
    status VARCHAR(20) NOT NULL DEFAULT 'SUBMITTED',
    created_by UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS sto_receipt_check_items (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    check_id UUID NOT NULL REFERENCES sto_receipt_checks(id) ON DELETE CASCADE,
    plu VARCHAR(20) NOT NULL,
    product_name TEXT NOT NULL,
    uom VARCHAR(30) NOT NULL,
    expected_qty NUMERIC(14, 2) NOT NULL CHECK (expected_qty >= 0 AND expected_qty <= 1000000),
    actual_qty NUMERIC(14, 2) NOT NULL CHECK (actual_qty >= 0 AND actual_qty <= 1000000),
    diff_qty NUMERIC(14, 2) GENERATED ALWAYS AS (actual_qty - expected_qty) STORED,
    reason TEXT,
    UNIQUE (check_id, plu)
);

CREATE INDEX IF NOT EXISTS sto_receipt_checks_store_created_idx
    ON sto_receipt_checks (store_id, created_at DESC);

CREATE TABLE IF NOT EXISTS monthly_inventory_checks (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    note TEXT,
    created_by UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS monthly_inventory_check_items (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    check_id UUID NOT NULL REFERENCES monthly_inventory_checks(id) ON DELETE CASCADE,
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    plu VARCHAR(20) NOT NULL,
    product_name TEXT NOT NULL,
    uom VARCHAR(30) NOT NULL,
    book_qty NUMERIC(14, 2) NOT NULL,
    actual_qty NUMERIC(14, 2) NOT NULL CHECK (actual_qty >= 0 AND actual_qty <= 1000000),
    diff_qty NUMERIC(14, 2) GENERATED ALWAYS AS (actual_qty - book_qty) STORED,
    UNIQUE (check_id, plu)
);

CREATE INDEX IF NOT EXISTS monthly_inventory_checks_store_created_idx
    ON monthly_inventory_checks (store_id, created_at DESC);

COMMIT;
