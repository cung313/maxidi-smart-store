CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE IF NOT EXISTS stores (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    store_code VARCHAR(20) NOT NULL UNIQUE,
    store_name VARCHAR(150) NOT NULL,
    address TEXT,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS users (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id UUID REFERENCES stores(id) ON DELETE RESTRICT,
    username VARCHAR(80) NOT NULL UNIQUE,
    email VARCHAR(255) NOT NULL UNIQUE,
    password_hash TEXT NOT NULL,
    full_name VARCHAR(150) NOT NULL,
    role VARCHAR(10) NOT NULL CHECK (role IN ('ADMIN', 'MS')),
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT users_role_store_scope_check CHECK (
        (role = 'ADMIN' AND store_id IS NULL)
        OR (role = 'MS' AND store_id IS NOT NULL)
    )
);

CREATE TABLE IF NOT EXISTS dispo_groups (
    dispo_code VARCHAR(10) PRIMARY KEY,
    name VARCHAR(150) NOT NULL,
    storage_temp VARCHAR(40),
    lead_time_days INT NOT NULL DEFAULT 2
);

CREATE TABLE IF NOT EXISTS products (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    plu VARCHAR(20) NOT NULL UNIQUE,
    barcode VARCHAR(50) UNIQUE,
    dispo_code VARCHAR(10) NOT NULL REFERENCES dispo_groups(dispo_code) ON DELETE RESTRICT,
    name VARCHAR(200) NOT NULL,
    uom VARCHAR(30) NOT NULL,
    qty_per_uom NUMERIC(10, 2) NOT NULL,
    retail_unit VARCHAR(20) NOT NULL,
    is_weighted BOOLEAN NOT NULL DEFAULT FALSE,
    cost_price NUMERIC(12, 2) NOT NULL,
    selling_price NUMERIC(12, 2) NOT NULL,
    cv_label VARCHAR(80),
    is_active BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE TABLE IF NOT EXISTS store_shelf_inventory (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE CASCADE,
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    current_qty NUMERIC(12, 2) NOT NULL DEFAULT 0 CHECK (current_qty >= 0),
    min_qty NUMERIC(12, 2) NOT NULL DEFAULT 0,
    max_qty NUMERIC(12, 2) NOT NULL CHECK (max_qty > 0),
    shelf_location VARCHAR(80),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (store_id, product_id)
);

CREATE TABLE IF NOT EXISTS sales_orders (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    order_code VARCHAR(40) NOT NULL UNIQUE,
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    created_by UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    total_amount NUMERIC(12, 2) NOT NULL,
    payment_method VARCHAR(10) NOT NULL CHECK (payment_method IN ('CASH', 'VIETQR')),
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
        status IN ('SENT_TO_WH', 'IN_TRANSIT', 'RECEIVED_OK', 'RECEIVED_ISSUE')
    ),
    order_date DATE NOT NULL DEFAULT CURRENT_DATE,
    expected_delivery_date DATE NOT NULL,
    received_at TIMESTAMPTZ,
    note TEXT
);

CREATE TABLE IF NOT EXISTS warehouse_order_items (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    wh_order_id UUID NOT NULL REFERENCES warehouse_orders(id) ON DELETE CASCADE,
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    ordered_uom_qty INT NOT NULL CHECK (ordered_uom_qty > 0),
    qty_per_uom_snapshot NUMERIC(10, 2) NOT NULL,
    expected_retail_qty NUMERIC(12, 2) NOT NULL,
    actual_received_retail_qty NUMERIC(12, 2) NOT NULL DEFAULT 0,
    item_status VARCHAR(10) NOT NULL CHECK (item_status IN ('PENDING', 'MATCHED', 'SHORTAGE')),
    UNIQUE (wh_order_id, product_id)
);

CREATE TABLE IF NOT EXISTS shortage_reports (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    report_code VARCHAR(40) NOT NULL UNIQUE,
    wh_order_id UUID NOT NULL REFERENCES warehouse_orders(id) ON DELETE RESTRICT,
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    reported_by UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    status VARCHAR(10) NOT NULL CHECK (status IN ('OPEN', 'RESOLVED')),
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
    reason VARCHAR(20) NOT NULL CHECK (reason IN ('MISSING_ON_TRUCK', 'DAMAGED', 'EXPIRED'))
);

CREATE TABLE IF NOT EXISTS shelf_audit_logs (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    counted_qty NUMERIC(12, 2) NOT NULL,
    confidence REAL,
    method VARCHAR(10) NOT NULL CHECK (method IN ('CV_CAMERA', 'BARCODE', 'MANUAL')),
    image_url TEXT,
    created_by UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE OR REPLACE VIEW v_store_shelf_status AS
WITH in_transit AS (
    SELECT
        wo.store_id,
        woi.product_id,
        SUM(GREATEST(woi.expected_retail_qty - woi.actual_received_retail_qty, 0)) AS in_transit_qty
    FROM warehouse_orders AS wo
    JOIN warehouse_order_items AS woi ON woi.wh_order_id = wo.id
    WHERE wo.status IN ('SENT_TO_WH', 'IN_TRANSIT')
    GROUP BY wo.store_id, woi.product_id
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
    inventory.updated_at
FROM store_shelf_inventory AS inventory
JOIN products AS product ON product.id = inventory.product_id
LEFT JOIN in_transit
    ON in_transit.store_id = inventory.store_id
    AND in_transit.product_id = inventory.product_id;
