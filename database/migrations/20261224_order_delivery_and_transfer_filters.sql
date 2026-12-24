BEGIN;

DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'warehouse_orders'::regclass AND contype = 'c'
          AND conname <> 'warehouse_orders_status_check'
          AND pg_get_constraintdef(oid) ~* '\mstatus\M'
    ) THEN
        RAISE EXCEPTION 'Unexpected warehouse_orders status constraint; inspect legacy schema before migration';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'warehouse_orders'::regclass
          AND conname = 'warehouse_orders_status_check'
          AND obj_description(oid, 'pg_constraint') = 'maxidi:warehouse_delivery_v1'
    ) AND EXISTS (
        SELECT 1 FROM warehouse_orders WHERE status = 'DELIVERED' AND received_at IS NULL
    ) THEN
        RAISE EXCEPTION 'Legacy DELIVERED orders without received_at require receipt review before migration';
    END IF;
END $$;

ALTER TABLE warehouse_orders ADD COLUMN IF NOT EXISTS delivered_at TIMESTAMPTZ;
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_attribute
        WHERE attrelid = 'warehouse_orders'::regclass
          AND attname = 'delivered_at' AND NOT attisdropped
          AND atttypid = 'timestamptz'::regtype
    ) THEN
        RAISE EXCEPTION 'warehouse_orders.delivered_at must be timestamptz; inspect legacy schema before migration';
    END IF;
END $$;
ALTER TABLE warehouse_orders DROP CONSTRAINT IF EXISTS warehouse_orders_status_check;
ALTER TABLE warehouse_orders ADD CONSTRAINT warehouse_orders_status_check CHECK (status IN (
    'PENDING', 'APPROVED', 'SENT_TO_WH', 'IN_TRANSIT', 'SHIPPING', 'DELIVERED',
    'RECEIVED_OK', 'RECEIVED_ISSUE', 'REJECTED', 'CANCELLED', 'CLOSED', 'COMPLETED'
));

CREATE INDEX IF NOT EXISTS idx_warehouse_orders_delivery_due
    ON warehouse_orders (expected_delivery_date) WHERE received_at IS NULL
    AND status IN ('PENDING', 'SENT_TO_WH', 'IN_TRANSIT', 'SHIPPING');
CREATE INDEX IF NOT EXISTS idx_store_transfers_posting_date
    ON store_transfers (posting_date, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_store_transfers_sender_created
    ON store_transfers (from_store_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_store_transfers_recipient_created
    ON store_transfers (to_store_id, created_at DESC);

CREATE OR REPLACE VIEW v_store_shelf_status AS
WITH in_transit AS (
    SELECT warehouse_order.store_id, warehouse_item.product_id,
        SUM(GREATEST(warehouse_item.expected_retail_qty - warehouse_item.actual_received_retail_qty, 0)) AS in_transit_qty
    FROM warehouse_orders AS warehouse_order
    JOIN warehouse_order_items AS warehouse_item ON warehouse_item.wh_order_id = warehouse_order.id
    WHERE warehouse_order.received_at IS NULL
      AND warehouse_order.status IN ('SENT_TO_WH', 'IN_TRANSIT', 'SHIPPING', 'DELIVERED')
    GROUP BY warehouse_order.store_id, warehouse_item.product_id
)
SELECT inventory.store_id, inventory.product_id, product.plu, product.name AS product_name,
    inventory.current_qty, inventory.min_qty, inventory.max_qty,
    ROUND((inventory.current_qty / inventory.max_qty) * 100, 1) AS fill_percent,
    CASE WHEN inventory.current_qty <= inventory.min_qty OR (inventory.current_qty / inventory.max_qty) * 100 < 35 THEN 'RED'
         WHEN (inventory.current_qty / inventory.max_qty) * 100 < 70 THEN 'YELLOW' ELSE 'GREEN' END AS status_color,
    COALESCE(in_transit.in_transit_qty, 0)::NUMERIC(12, 2) AS in_transit_qty,
    inventory.shelf_location, inventory.updated_at,
    CEIL(GREATEST(0, LEAST(inventory.max_qty, GREATEST(inventory.min_qty,
        COALESCE(forecast.avg_daily_sales * dispo.lead_time_days, inventory.max_qty)))
        - inventory.current_qty - COALESCE(in_transit.in_transit_qty, 0))
        / GREATEST(product.qty_per_uom, 0.01))::INT AS suggested_uom_qty
FROM store_shelf_inventory AS inventory
JOIN products AS product ON product.id = inventory.product_id
JOIN dispo_groups AS dispo ON dispo.dispo_code = product.dispo_code
LEFT JOIN in_transit ON in_transit.store_id = inventory.store_id AND in_transit.product_id = inventory.product_id
LEFT JOIN LATERAL (
    SELECT replenishment.avg_daily_sales FROM replenishment_forecasts AS replenishment
    WHERE replenishment.store_id = inventory.store_id AND replenishment.product_id = inventory.product_id
      AND replenishment.status <> 'DISMISSED'
    ORDER BY replenishment.forecast_date DESC, replenishment.created_at DESC LIMIT 1
) AS forecast ON TRUE;

COMMENT ON CONSTRAINT warehouse_orders_status_check ON warehouse_orders
    IS 'maxidi:warehouse_delivery_v1';

COMMIT;
