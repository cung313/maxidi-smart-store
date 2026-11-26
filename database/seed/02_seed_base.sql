BEGIN;

INSERT INTO stores (store_code, store_name)
VALUES
    ('MS001', 'Maxidi Tân Đông Hiệp'),
    ('MS002', 'Maxidi Dĩ An')
ON CONFLICT DO NOTHING;

WITH password_hash AS (
    SELECT '$2b$' || SUBSTRING(CRYPT('123456', GEN_SALT('bf', 10)) FROM 5) AS value
),
account_seed (username, email, full_name, role, store_code) AS (
    VALUES
        ('admin', 'admin@maxidi.example', 'MAXIDI Admin', 'ADMIN', NULL),
        ('ms001', 'ms001@maxidi.example', 'Maxidi Tân Đông Hiệp Staff', 'MS', 'MS001'),
        ('ms002', 'ms002@maxidi.example', 'Maxidi Dĩ An Staff', 'MS', 'MS002')
)
INSERT INTO users (username, email, password_hash, full_name, role, store_id)
SELECT
    account.username,
    account.email,
    password_hash.value,
    account.full_name,
    account.role,
    store.id
FROM account_seed AS account
CROSS JOIN password_hash
LEFT JOIN stores AS store ON store.store_code = account.store_code
ON CONFLICT DO NOTHING;

INSERT INTO dispo_groups (dispo_code, name, storage_temp, lead_time_days)
VALUES
    ('01', 'Original', 'Ambient', 2),
    ('02', 'Fresh Bakery', 'Ambient', 2),
    ('03', 'Coffee, Milk, Cereals, Canned', 'Ambient', 2),
    ('04', 'Pasta and Noodle', 'Ambient', 2),
    ('05', 'Regular WH-4 degree', '4 C', 2),
    ('06', 'Regular WH-20 degree', '20 C', 2),
    ('07', 'Confectionary', 'Ambient', 2),
    ('08', 'Condiment', 'Ambient', 2),
    ('09', 'Staple', 'Ambient', 2),
    ('10', 'Frozen', '-18 C', 2),
    ('11', 'Household', 'Ambient', 2),
    ('12', 'Bodycare and Personalcare', 'Ambient', 2),
    ('13', 'Beverage', 'Ambient', 2),
    ('14', 'Chip and Biscuit', 'Ambient', 2),
    ('15', 'Fresh WH-4 degree', '4 C', 2),
    ('16', 'Fresh WH-20 degree', '20 C', 2),
    ('17', 'Leafie, bun, tofu and dedicated fruits', '4 C', 2),
    ('19', '4 days lead time', 'Ambient', 4)
ON CONFLICT DO NOTHING;

INSERT INTO products (
    plu,
    dispo_code,
    name,
    uom,
    qty_per_uom,
    retail_unit,
    is_weighted,
    cost_price,
    selling_price,
    cv_label
)
VALUES
    ('110001', '01', 'Jasmine rice', 'Bag', 5.00, 'kg', TRUE, 1.50, 2.00, 'rice'),
    ('110002', '09', 'Brown rice', 'Bag', 5.00, 'kg', TRUE, 1.80, 2.40, 'rice'),
    ('160009', '02', 'Sliced sandwich bread', 'Loaf', 1.00, 'loaf', FALSE, 0.70, 1.25, 'bread'),
    ('160010', '02', 'Steamed buns', 'Pack', 4.00, 'piece', FALSE, 0.15, 0.80, 'bun'),
    ('200011', '03', 'Fresh milk', 'Carton', 1.00, 'carton', FALSE, 1.40, 2.50, 'milk'),
    ('200012', '03', 'Instant coffee', 'Jar', 1.00, 'jar', FALSE, 2.00, 3.80, 'coffee'),
    ('220001', '04', 'Spaghetti', 'Pack', 1.00, 'pack', FALSE, 0.80, 1.50, 'pasta'),
    ('220002', '04', 'Rice noodles', 'Pack', 1.00, 'pack', FALSE, 0.35, 0.75, 'noodles'),
    ('230001', '05', 'Fresh tofu', 'Pack', 1.00, 'pack', FALSE, 0.50, 1.00, 'tofu'),
    ('230002', '10', 'Frozen dumplings', 'Bag', 1.00, 'bag', FALSE, 2.30, 4.00, 'frozen food'),
    ('240007', '07', 'Fruit candy', 'Pack', 1.00, 'pack', FALSE, 0.40, 1.00, 'candy'),
    ('240008', '08', 'Chili sauce', 'Bottle', 1.00, 'bottle', FALSE, 0.80, 1.80, 'sauce'),
    ('320004', '09', 'Cooking rice', 'Pack', 1.00, 'pack', FALSE, 1.20, 2.00, 'rice'),
    ('320030', '13', 'Lemon tea', 'Bottle', 1.00, 'bottle', FALSE, 0.60, 1.25, 'beverage'),
    ('320005', '19', 'Fresh citrus fruit', 'Crate', 6.00, 'piece', TRUE, 0.50, 0.90, 'citrus')
ON CONFLICT DO NOTHING;

WITH barcode_seed (plu, barcode, is_primary) AS (
    VALUES
        ('110001', 'DEMO-110001-01', TRUE),
        ('110001', 'DEMO-110001-02', FALSE),
        ('200011', 'DEMO-200011-01', TRUE),
        ('320030', 'DEMO-320030-01', TRUE)
)
INSERT INTO product_barcodes (product_id, barcode, is_primary)
SELECT product.id, seed.barcode, seed.is_primary
FROM barcode_seed AS seed
JOIN products AS product ON product.plu = seed.plu
ON CONFLICT DO NOTHING;

INSERT INTO cv_models (
    model_name,
    version,
    architecture,
    labels_json,
    is_active
)
SELECT
    'maxidi_shelf_yolo11n_v1',
    '1.0',
    'YOLO11n-INT8',
    '{"labels":["rice","bread","milk","tofu","citrus"]}'::JSONB,
    FALSE
WHERE NOT EXISTS (
    SELECT 1
    FROM cv_models
    WHERE model_name = 'maxidi_shelf_yolo11n_v1'
        AND version = '1.0'
)
ON CONFLICT DO NOTHING;

WITH training_sample_seed (plu, image_url, annotations_json, split) AS (
    VALUES
        (
            '110001',
            'https://example.invalid/maxidi-samples/rice-front.jpg',
            '{"annotations":[{"label":"rice","bbox":[0.1,0.1,0.8,0.9]}]}'::JSONB,
            'TRAIN'
        ),
        (
            '160009',
            'https://example.invalid/maxidi-samples/bread-front.jpg',
            '{"annotations":[{"label":"bread","bbox":[0.2,0.1,0.7,0.9]}]}'::JSONB,
            'VAL'
        ),
        (
            '200011',
            'https://example.invalid/maxidi-samples/milk-front.jpg',
            '{"annotations":[{"label":"milk","bbox":[0.15,0.1,0.75,0.95]}]}'::JSONB,
            'TEST'
        )
)
INSERT INTO cv_training_samples (
    product_id,
    image_url,
    annotations_json,
    split,
    verified_by
)
SELECT
    product.id,
    sample.image_url,
    sample.annotations_json,
    sample.split,
    account.id
FROM training_sample_seed AS sample
JOIN products AS product ON product.plu = sample.plu
JOIN users AS account ON account.username = 'admin'
WHERE NOT EXISTS (
    SELECT 1
    FROM cv_training_samples AS existing
    WHERE existing.product_id = product.id
        AND existing.image_url = sample.image_url
)
ON CONFLICT DO NOTHING;

WITH shelf_samples (plu, current_qty, min_qty, max_qty, shelf_location) AS (
    VALUES
        ('110001', 3.00::NUMERIC, 2.00::NUMERIC, 3.00::NUMERIC, 'A1-01'),
        ('110002', 2.00, 1.00, 2.00, 'A1-02'),
        ('160009', 5.00, 4.00, 6.00, 'B1-01'),
        ('160010', 1.00, 1.00, 1.00, 'B1-02'),
        ('200011', 3.00, 1.00, 2.00, 'C1-01'),
        ('200012', 2.00, 1.00, 3.00, 'C1-02'),
        ('220001', 4.00, 2.00, 6.00, 'D1-01'),
        ('220002', 1.00, 1.00, 2.00, 'D1-02'),
        ('230001', 5.00, 4.00, 6.00, 'E1-01'),
        ('230002', 2.00, 1.00, 3.00, 'F1-01'),
        ('240007', 1.00, 1.00, 1.00, 'G1-01'),
        ('240008', 3.00, 1.00, 2.00, 'H1-01'),
        ('320004', 6.00, 4.00, 6.00, 'I1-01'),
        ('320030', 2.00, 1.00, 3.00, 'J1-01'),
        ('320005', 4.00, 2.00, 6.00, 'K1-01')
)
INSERT INTO store_shelf_inventory (
    store_id,
    product_id,
    current_qty,
    min_qty,
    max_qty,
    shelf_location
)
SELECT
    store.id,
    product.id,
    sample.current_qty,
    sample.min_qty,
    sample.max_qty,
    sample.shelf_location
FROM shelf_samples AS sample
JOIN products AS product ON product.plu = sample.plu
CROSS JOIN stores AS store
WHERE store.store_code IN ('MS001', 'MS002')
ON CONFLICT (store_id, product_id) DO NOTHING;

INSERT INTO warehouse_orders (
    po_code,
    store_id,
    created_by,
    status,
    order_date,
    expected_delivery_date,
    note
)
SELECT
    'PO-SEED-0001',
    store.id,
    account.id,
    'IN_TRANSIT',
    CURRENT_DATE - 2,
    CURRENT_DATE + 2,
    'Sample base order from central warehouse'
FROM stores AS store
JOIN users AS account ON account.username = 'ms001'
WHERE store.store_code = 'MS001'
ON CONFLICT DO NOTHING;

WITH warehouse_item_seed (plu, ordered_uom_qty) AS (
    VALUES ('110001', 2), ('320005', 1)
)
INSERT INTO warehouse_order_items (
    wh_order_id,
    product_id,
    ordered_uom_qty,
    qty_per_uom_snapshot,
    expected_retail_qty,
    actual_received_retail_qty,
    item_status
)
SELECT
    warehouse_order.id,
    product.id,
    item.ordered_uom_qty,
    product.qty_per_uom,
    item.ordered_uom_qty * product.qty_per_uom,
    0,
    'PENDING'
FROM warehouse_item_seed AS item
JOIN products AS product ON product.plu = item.plu
JOIN warehouse_orders AS warehouse_order ON warehouse_order.po_code = 'PO-SEED-0001'
ON CONFLICT (wh_order_id, product_id) DO NOTHING;

WITH order_seed (order_code, store_code, username, total_amount, payment_method, created_at) AS (
    VALUES
        ('POS-SEED-0001', 'MS001', 'ms001', 6.60::NUMERIC, 'CASH', NOW() - INTERVAL '2 hours'),
        ('POS-SEED-0002', 'MS001', 'ms001', 8.00, 'VIETQR', NOW() - INTERVAL '1 hour')
)
INSERT INTO sales_orders (
    order_code,
    store_id,
    created_by,
    total_amount,
    payment_method,
    created_at
)
SELECT
    seed.order_code,
    store.id,
    account.id,
    seed.total_amount,
    seed.payment_method,
    seed.created_at
FROM order_seed AS seed
JOIN stores AS store ON store.store_code = seed.store_code
JOIN users AS account ON account.username = seed.username
ON CONFLICT DO NOTHING;

WITH sales_item_seed (order_code, plu, qty_sold, scan_mode) AS (
    VALUES
        ('POS-SEED-0001', '200011', 2.00::NUMERIC, 'BARCODE'),
        ('POS-SEED-0001', '160010', 2.00, 'PLU'),
        ('POS-SEED-0002', '110001', 1.00, 'WEIGHT_TAG'),
        ('POS-SEED-0002', '220001', 4.00, 'HID_SCANNER')
)
INSERT INTO sales_order_items (order_id, product_id, qty_sold, unit_price, line_total, scan_mode)
SELECT
    sales_order.id,
    product.id,
    item.qty_sold,
    product.selling_price,
    item.qty_sold * product.selling_price,
    item.scan_mode
FROM sales_item_seed AS item
JOIN sales_orders AS sales_order ON sales_order.order_code = item.order_code
JOIN products AS product ON product.plu = item.plu
WHERE NOT EXISTS (
    SELECT 1
    FROM sales_order_items AS existing
    WHERE existing.order_id = sales_order.id
        AND existing.product_id = product.id
        AND existing.scan_mode = item.scan_mode
)
ON CONFLICT DO NOTHING;

COMMIT;
