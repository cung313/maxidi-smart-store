BEGIN;

ALTER TABLE warehouse_orders
    DROP CONSTRAINT IF EXISTS warehouse_orders_status_check;

ALTER TABLE warehouse_orders
    ADD CONSTRAINT warehouse_orders_status_check
    CHECK (status IN (
        'PENDING',
        'APPROVED',
        'SENT_TO_WH',
        'IN_TRANSIT',
        'RECEIVED_OK',
        'RECEIVED_ISSUE'
    ));

CREATE INDEX IF NOT EXISTS idx_sales_order_items_order_product
    ON sales_order_items (order_id, product_id);

CREATE INDEX IF NOT EXISTS idx_warehouse_orders_store_status
    ON warehouse_orders (store_id, status);

COMMIT;
