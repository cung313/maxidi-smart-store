BEGIN;

-- A sale may reveal a discrepancy between book stock and physical stock.
ALTER TABLE store_shelf_inventory
    DROP CONSTRAINT IF EXISTS store_shelf_inventory_current_qty_check;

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
