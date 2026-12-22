BEGIN;

CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE EXTENSION IF NOT EXISTS unaccent;

CREATE TABLE IF NOT EXISTS stores (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    store_code VARCHAR(20) NOT NULL UNIQUE,
    store_name TEXT NOT NULL,
    address TEXT,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS users (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id UUID REFERENCES stores(id) ON DELETE RESTRICT,
    username VARCHAR(60) NOT NULL UNIQUE,
    email VARCHAR(255) NOT NULL UNIQUE,
    password_hash TEXT NOT NULL,
    full_name TEXT NOT NULL,
    role VARCHAR(20) NOT NULL CHECK (role IN ('ADMIN', 'MS', 'POS')),
    pos_terminal VARCHAR(60),
    default_float_amount NUMERIC(14, 2) NOT NULL DEFAULT 0,
    device_mode VARCHAR(20) NOT NULL DEFAULT 'MOBILE_SIM'
        CHECK (device_mode IN ('PHYSICAL_POS', 'MOBILE_SIM')),
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT users_role_store_scope_check CHECK (
        (role = 'ADMIN' AND store_id IS NULL)
        OR (role = 'MS' AND store_id IS NOT NULL)
    )
);

CREATE TABLE IF NOT EXISTS user_sessions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    refresh_token_hash TEXT NOT NULL,
    device_info TEXT,
    expires_at TIMESTAMPTZ NOT NULL,
    revoked_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS otp_codes (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    email VARCHAR(255) NOT NULL,
    otp_code VARCHAR(6) NOT NULL,
    purpose VARCHAR(30) NOT NULL,
    expired_at TIMESTAMPTZ NOT NULL,
    is_used BOOLEAN NOT NULL DEFAULT FALSE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS dispo_groups (
    dispo_code VARCHAR(10) PRIMARY KEY,
    name TEXT NOT NULL,
    storage_temp VARCHAR(30),
    lead_time_days INT NOT NULL DEFAULT 2
);

CREATE TABLE IF NOT EXISTS products (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    plu VARCHAR(20) NOT NULL,
    dispo_code VARCHAR(10) NOT NULL REFERENCES dispo_groups(dispo_code) ON DELETE RESTRICT,
    name TEXT NOT NULL,
    uom VARCHAR(30) NOT NULL,
    qty_per_uom NUMERIC(10, 2) NOT NULL DEFAULT 1,
    barcode VARCHAR(64),
    retail_unit VARCHAR(20) NOT NULL DEFAULT 'sp',
    is_weighted BOOLEAN NOT NULL DEFAULT FALSE,
    cost_price NUMERIC(12, 2) NOT NULL DEFAULT 0,
    selling_price NUMERIC(12, 2) NOT NULL DEFAULT 0,
    cv_label VARCHAR(80),
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT products_plu_key UNIQUE (plu)
);

CREATE TABLE IF NOT EXISTS product_barcodes (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE CASCADE,
    barcode VARCHAR(64) NOT NULL,
    is_primary BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT product_barcodes_barcode_key UNIQUE (barcode)
);

CREATE TABLE IF NOT EXISTS store_shelf_inventory (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE CASCADE,
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    current_qty NUMERIC(12, 2) NOT NULL DEFAULT 0,
    min_qty NUMERIC(12, 2) NOT NULL DEFAULT 2,
    max_qty NUMERIC(12, 2) NOT NULL DEFAULT 6 CHECK (max_qty > 0),
    shelf_location VARCHAR(50),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (store_id, product_id)
);

CREATE TABLE IF NOT EXISTS inventory_history (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    change_type VARCHAR(30) NOT NULL CHECK (
        change_type IN ('SALE_POS', 'WH_RECEIVE', 'SHELF_AUDIT', 'ADJUSTMENT', 'WASTE')
    ),
    qty_change NUMERIC(12, 2) NOT NULL,
    qty_after NUMERIC(12, 2) NOT NULL,
    reference_id UUID,
    note TEXT,
    created_by UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS sales_orders (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    order_code VARCHAR(40) NOT NULL UNIQUE,
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    created_by UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    total_amount NUMERIC(12, 2) NOT NULL DEFAULT 0,
    payment_method VARCHAR(20) NOT NULL CHECK (payment_method IN ('CASH', 'VIETQR')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS sales_order_items (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    order_id UUID NOT NULL REFERENCES sales_orders(id) ON DELETE CASCADE,
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    qty_sold NUMERIC(12, 2) NOT NULL CHECK (qty_sold > 0),
    unit_price NUMERIC(12, 2) NOT NULL,
    line_total NUMERIC(12, 2) NOT NULL,
    scan_mode VARCHAR(20) NOT NULL CHECK (
        scan_mode IN ('BARCODE', 'HID_SCANNER', 'PLU', 'WEIGHT_TAG', 'CV_CAMERA')
    )
);

CREATE TABLE IF NOT EXISTS warehouse_orders (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    po_code VARCHAR(40) NOT NULL UNIQUE,
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    created_by UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    status VARCHAR(20) NOT NULL CHECK (
        status IN ('PENDING', 'APPROVED', 'SENT_TO_WH', 'IN_TRANSIT', 'RECEIVED_OK', 'RECEIVED_ISSUE', 'REJECTED', 'CANCELLED')
    ),
    order_date DATE NOT NULL DEFAULT CURRENT_DATE,
    expected_delivery_date DATE NOT NULL,
    received_at TIMESTAMPTZ,
    note TEXT,
    status_reason TEXT
);

CREATE TABLE IF NOT EXISTS warehouse_order_items (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    wh_order_id UUID NOT NULL REFERENCES warehouse_orders(id) ON DELETE CASCADE,
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    ordered_uom_qty INT NOT NULL CHECK (ordered_uom_qty > 0),
    qty_per_uom_snapshot NUMERIC(10, 2) NOT NULL,
    expected_retail_qty NUMERIC(12, 2) NOT NULL,
    actual_received_retail_qty NUMERIC(12, 2) NOT NULL DEFAULT 0,
    item_status VARCHAR(20) NOT NULL DEFAULT 'PENDING'
        CHECK (item_status IN ('PENDING', 'MATCHED', 'SHORTAGE')),
    UNIQUE (wh_order_id, product_id)
);

CREATE TABLE IF NOT EXISTS shortage_reports (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    report_code VARCHAR(40) NOT NULL UNIQUE,
    wh_order_id UUID NOT NULL REFERENCES warehouse_orders(id) ON DELETE RESTRICT,
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    reported_by UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    status VARCHAR(20) NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN', 'RESOLVED')),
    note TEXT,
    evidence_image_url TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    resolved_at TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS shortage_report_items (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    report_id UUID NOT NULL REFERENCES shortage_reports(id) ON DELETE CASCADE,
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    expected_qty NUMERIC(12, 2) NOT NULL,
    actual_qty NUMERIC(12, 2) NOT NULL,
    missing_qty NUMERIC(12, 2) NOT NULL,
    reason VARCHAR(30) NOT NULL CHECK (reason IN ('MISSING_ON_TRUCK', 'DAMAGED', 'EXPIRED'))
);

CREATE TABLE IF NOT EXISTS replenishment_forecasts (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    forecast_date DATE NOT NULL DEFAULT CURRENT_DATE,
    avg_daily_sales NUMERIC(10, 2) NOT NULL,
    current_qty NUMERIC(12, 2) NOT NULL,
    in_transit_qty NUMERIC(12, 2) NOT NULL,
    projected_qty_at_delivery NUMERIC(12, 2) NOT NULL,
    suggested_uom_qty INT NOT NULL,
    status VARCHAR(20) NOT NULL DEFAULT 'PENDING'
        CHECK (status IN ('PENDING', 'ORDERED', 'DISMISSED')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS cv_models (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    model_name VARCHAR(80) NOT NULL,
    version VARCHAR(30) NOT NULL,
    architecture VARCHAR(40) NOT NULL DEFAULT 'YOLOv8n-INT8',
    tflite_url TEXT,
    labels_json JSONB,
    map50 REAL,
    is_active BOOLEAN NOT NULL DEFAULT FALSE,
    trained_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS cv_training_samples (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    image_url TEXT NOT NULL,
    annotations_json JSONB NOT NULL,
    split VARCHAR(10) NOT NULL CHECK (split IN ('TRAIN', 'VAL', 'TEST')),
    verified_by UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS shelf_audit_logs (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    model_id UUID REFERENCES cv_models(id) ON DELETE SET NULL,
    counted_qty NUMERIC(12, 2) NOT NULL,
    confidence REAL,
    detected_boxes_json JSONB,
    method VARCHAR(20) NOT NULL CHECK (method IN ('CV_CAMERA', 'BARCODE', 'MANUAL')),
    image_url TEXT,
    created_by UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

DO $preflight$
BEGIN
    IF EXISTS (SELECT 1 FROM users WHERE CHAR_LENGTH(username) > 60) THEN
        RAISE EXCEPTION 'Cannot narrow users.username to VARCHAR(60): existing data would be truncated';
    END IF;
    IF EXISTS (SELECT 1 FROM dispo_groups WHERE CHAR_LENGTH(storage_temp) > 30) THEN
        RAISE EXCEPTION 'Cannot narrow dispo_groups.storage_temp to VARCHAR(30): existing data would be truncated';
    END IF;
    IF EXISTS (SELECT 1 FROM store_shelf_inventory WHERE CHAR_LENGTH(shelf_location) > 50) THEN
        RAISE EXCEPTION 'Cannot narrow store_shelf_inventory.shelf_location to VARCHAR(50): existing data would be truncated';
    END IF;
END;
$preflight$;

DROP VIEW IF EXISTS v_store_shelf_status;

ALTER TABLE stores
    ALTER COLUMN store_name TYPE TEXT USING store_name::TEXT;

ALTER TABLE users
    ALTER COLUMN username TYPE VARCHAR(60) USING username::VARCHAR(60),
    ALTER COLUMN full_name TYPE TEXT USING full_name::TEXT,
    ALTER COLUMN role TYPE VARCHAR(20) USING role::VARCHAR(20);

ALTER TABLE dispo_groups
    ALTER COLUMN name TYPE TEXT USING name::TEXT,
    ALTER COLUMN storage_temp TYPE VARCHAR(30) USING storage_temp::VARCHAR(30);

ALTER TABLE products
    ALTER COLUMN name TYPE TEXT USING name::TEXT;

ALTER TABLE store_shelf_inventory
    ALTER COLUMN shelf_location TYPE VARCHAR(50) USING shelf_location::VARCHAR(50);

ALTER TABLE sales_orders
    ALTER COLUMN payment_method TYPE VARCHAR(20) USING payment_method::VARCHAR(20);

ALTER TABLE warehouse_order_items
    ALTER COLUMN item_status TYPE VARCHAR(20) USING item_status::VARCHAR(20);

ALTER TABLE shortage_reports
    ALTER COLUMN status TYPE VARCHAR(20) USING status::VARCHAR(20);

ALTER TABLE shortage_report_items
    ALTER COLUMN reason TYPE VARCHAR(30) USING reason::VARCHAR(30);

ALTER TABLE shelf_audit_logs
    ALTER COLUMN method TYPE VARCHAR(20) USING method::VARCHAR(20);

ALTER TABLE users
    ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW();

ALTER TABLE products
    ADD COLUMN IF NOT EXISTS created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    ALTER COLUMN qty_per_uom SET DEFAULT 1,
    ALTER COLUMN retail_unit SET DEFAULT 'sp',
    ALTER COLUMN cost_price SET DEFAULT 0,
    ALTER COLUMN selling_price SET DEFAULT 0;

ALTER TABLE store_shelf_inventory
    ALTER COLUMN min_qty SET DEFAULT 2,
    ALTER COLUMN max_qty SET DEFAULT 6;

ALTER TABLE sales_orders
    ALTER COLUMN total_amount SET DEFAULT 0;

ALTER TABLE warehouse_order_items
    ALTER COLUMN item_status SET DEFAULT 'PENDING';

ALTER TABLE shortage_reports
    ALTER COLUMN status SET DEFAULT 'OPEN';

ALTER TABLE shelf_audit_logs
    ADD COLUMN IF NOT EXISTS model_id UUID REFERENCES cv_models(id) ON DELETE SET NULL,
    ADD COLUMN IF NOT EXISTS detected_boxes_json JSONB;

DO $migration$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = current_schema()
            AND table_name = 'products'
            AND column_name = 'barcode'
    ) THEN
        EXECUTE $sql$
            INSERT INTO product_barcodes (product_id, barcode, is_primary)
            SELECT id, barcode, TRUE
            FROM products
            WHERE barcode IS NOT NULL
            ON CONFLICT (barcode) DO NOTHING
        $sql$;
    END IF;
END;
$migration$;

CREATE UNIQUE INDEX IF NOT EXISTS products_plu_key
    ON products (plu);

CREATE UNIQUE INDEX IF NOT EXISTS product_barcodes_barcode_key
    ON product_barcodes (barcode);

CREATE INDEX IF NOT EXISTS idx_products_dispo_code
    ON products (dispo_code);

CREATE INDEX IF NOT EXISTS idx_sales_orders_store_created_at
    ON sales_orders (store_id, created_at);

CREATE INDEX IF NOT EXISTS idx_sales_order_items_order_product
    ON sales_order_items (order_id, product_id);

CREATE INDEX IF NOT EXISTS idx_warehouse_orders_store_status
    ON warehouse_orders (store_id, status);

CREATE INDEX IF NOT EXISTS idx_inventory_history_store_product_created_at
    ON inventory_history (store_id, product_id, created_at);

CREATE OR REPLACE VIEW v_store_shelf_status AS
WITH in_transit AS (
    SELECT
        warehouse_order.store_id,
        warehouse_item.product_id,
        SUM(GREATEST(
            warehouse_item.expected_retail_qty - warehouse_item.actual_received_retail_qty,
            0
        )) AS in_transit_qty
    FROM warehouse_orders AS warehouse_order
    JOIN warehouse_order_items AS warehouse_item
        ON warehouse_item.wh_order_id = warehouse_order.id
    WHERE warehouse_order.status IN ('SENT_TO_WH', 'IN_TRANSIT')
    GROUP BY warehouse_order.store_id, warehouse_item.product_id
)
SELECT
    inventory.store_id,
    inventory.product_id,
    product.plu,
    product.name AS product_name,
    inventory.current_qty,
    inventory.min_qty,
    inventory.max_qty,
    ROUND((inventory.current_qty / inventory.max_qty) * 100, 1) AS fill_percent,
    CASE
        WHEN inventory.current_qty <= inventory.min_qty
            OR (inventory.current_qty / inventory.max_qty) * 100 < 35 THEN 'RED'
        WHEN (inventory.current_qty / inventory.max_qty) * 100 < 70 THEN 'YELLOW'
        ELSE 'GREEN'
    END AS status_color,
    COALESCE(in_transit.in_transit_qty, 0)::NUMERIC(12, 2) AS in_transit_qty,
    inventory.shelf_location,
    inventory.updated_at,
    CEIL(
        GREATEST(
            0,
            LEAST(
                inventory.max_qty,
                GREATEST(
                    inventory.min_qty,
                    COALESCE(
                        forecast.avg_daily_sales * dispo.lead_time_days,
                        inventory.max_qty
                    )
                )
            ) - inventory.current_qty - COALESCE(in_transit.in_transit_qty, 0)
        ) / GREATEST(product.qty_per_uom, 0.01)
    )::INT AS suggested_uom_qty
FROM store_shelf_inventory AS inventory
JOIN products AS product ON product.id = inventory.product_id
JOIN dispo_groups AS dispo ON dispo.dispo_code = product.dispo_code
LEFT JOIN in_transit
    ON in_transit.store_id = inventory.store_id
    AND in_transit.product_id = inventory.product_id
LEFT JOIN LATERAL (
    SELECT replenishment.avg_daily_sales
    FROM replenishment_forecasts AS replenishment
    WHERE replenishment.store_id = inventory.store_id
        AND replenishment.product_id = inventory.product_id
        AND replenishment.status <> 'DISMISSED'
    ORDER BY replenishment.forecast_date DESC, replenishment.created_at DESC
    LIMIT 1
) AS forecast ON TRUE;

COMMIT;
