BEGIN;

-- A sale may reveal a discrepancy between book stock and physical stock.
ALTER TABLE store_shelf_inventory
    DROP CONSTRAINT IF EXISTS store_shelf_inventory_current_qty_check;

ALTER TABLE warehouse_orders
    ADD COLUMN IF NOT EXISTS status_reason TEXT;
ALTER TABLE pos_transactions
    ADD COLUMN IF NOT EXISTS refund_rounding_version SMALLINT NOT NULL DEFAULT 0;
ALTER TABLE pos_transactions
    ALTER COLUMN refund_rounding_version SET DEFAULT 1;
ALTER TABLE warehouse_orders
    DROP CONSTRAINT IF EXISTS warehouse_orders_status_check;
ALTER TABLE warehouse_orders
    ADD CONSTRAINT warehouse_orders_status_check CHECK (status IN (
        'PENDING', 'APPROVED', 'SENT_TO_WH', 'IN_TRANSIT',
        'RECEIVED_OK', 'RECEIVED_ISSUE', 'REJECTED', 'CANCELLED'
    ));

CREATE TABLE IF NOT EXISTS store_day_closures (
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    register_date DATE NOT NULL,
    ending_drawer_counted NUMERIC(14, 2) NOT NULL CHECK (ending_drawer_counted >= 0),
    remarks TEXT,
    closed_by UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    closed_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (store_id, register_date)
);

CREATE TABLE IF NOT EXISTS pos_refund_events (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    transaction_id UUID NOT NULL REFERENCES pos_transactions(id) ON DELETE RESTRICT,
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    payment_method VARCHAR(10) NOT NULL CHECK (payment_method IN ('CASH', 'VIETQR')),
    amount NUMERIC(14, 2) NOT NULL CHECK (amount >= 0),
    discount_amount NUMERIC(14, 2) NOT NULL CHECK (discount_amount >= 0),
    qty NUMERIC(14, 3) NOT NULL CHECK (qty > 0),
    created_by UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS pos_refund_events_store_created_idx
    ON pos_refund_events (store_id, created_at);
CREATE INDEX IF NOT EXISTS pos_refund_events_transaction_idx
    ON pos_refund_events (transaction_id);

CREATE TABLE IF NOT EXISTS pos_refund_event_items (
    refund_id UUID NOT NULL REFERENCES pos_refund_events(id) ON DELETE RESTRICT,
    item_id UUID NOT NULL REFERENCES pos_transaction_items(id) ON DELETE RESTRICT,
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    qty NUMERIC(14, 3) NOT NULL CHECK (qty > 0),
    base_amount NUMERIC(14, 2) NOT NULL CHECK (base_amount >= 0),
    discount_amount NUMERIC(14, 2) NOT NULL CHECK (discount_amount >= 0),
    PRIMARY KEY (refund_id, item_id)
);

-- Copy assortment and shelf settings, never another store's physical stock.
WITH sample_store AS (
    SELECT inventory.store_id
    FROM store_shelf_inventory AS inventory
    JOIN stores AS store ON store.id = inventory.store_id
    WHERE COALESCE(store.is_warehouse, FALSE) = FALSE
    GROUP BY inventory.store_id
    ORDER BY COUNT(*) DESC, inventory.store_id
    LIMIT 1
)
INSERT INTO store_shelf_inventory (store_id, product_id, current_qty, min_qty, max_qty)
SELECT store.id, product.id, 0,
       COALESCE(sample.min_qty, 2), COALESCE(sample.max_qty, 6)
FROM stores AS store
CROSS JOIN products AS product
LEFT JOIN sample_store ON TRUE
LEFT JOIN store_shelf_inventory AS sample
    ON sample.store_id = sample_store.store_id AND sample.product_id = product.id
WHERE COALESCE(store.is_warehouse, FALSE) = FALSE
  AND product.is_active = TRUE
ON CONFLICT (store_id, product_id) DO NOTHING;

COMMIT;
