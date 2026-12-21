BEGIN;

CREATE EXTENSION IF NOT EXISTS pgcrypto;

ALTER TABLE users
    DROP CONSTRAINT IF EXISTS users_role_check,
    DROP CONSTRAINT IF EXISTS users_role_store_scope_check;

ALTER TABLE users
    ADD CONSTRAINT users_role_check
        CHECK (role IN ('ADMIN', 'MS', 'POS')),
    ADD CONSTRAINT users_role_store_scope_check
        CHECK (
            (role = 'ADMIN' AND store_id IS NULL)
            OR (role IN ('MS', 'POS') AND store_id IS NOT NULL)
        );

ALTER TABLE stores
    ADD COLUMN IF NOT EXISTS store_code VARCHAR(20),
    ADD COLUMN IF NOT EXISTS address TEXT,
    ADD COLUMN IF NOT EXISTS latitude NUMERIC(10, 7),
    ADD COLUMN IF NOT EXISTS longitude NUMERIC(10, 7),
    ADD COLUMN IF NOT EXISTS region TEXT,
    ADD COLUMN IF NOT EXISTS is_warehouse BOOLEAN NOT NULL DEFAULT FALSE;

CREATE UNIQUE INDEX IF NOT EXISTS stores_store_code_unique_idx
    ON stores (store_code);

ALTER TABLE products
    ADD COLUMN IF NOT EXISTS selling_price NUMERIC(12, 2),
    ADD COLUMN IF NOT EXISTS vat_rate NUMERIC(5, 2) NOT NULL DEFAULT 8;

ALTER TABLE products
    ALTER COLUMN selling_price DROP NOT NULL,
    ALTER COLUMN selling_price DROP DEFAULT;

ALTER TABLE inventory_history
    DROP CONSTRAINT IF EXISTS inventory_history_change_type_check;
ALTER TABLE inventory_history
    ADD CONSTRAINT inventory_history_change_type_check
        CHECK (change_type IN ('SALE_POS', 'WH_RECEIVE', 'SHELF_AUDIT', 'ADJUSTMENT', 'WASTE', 'TRANSFER'));

CREATE TABLE IF NOT EXISTS store_cash_registers (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    register_date DATE NOT NULL,
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    doc_no VARCHAR(40),
    starting_drawer NUMERIC(14, 2) NOT NULL DEFAULT 3000000,
    ending_drawer NUMERIC(14, 2),
    net_cash_receipt NUMERIC(14, 2),
    qr_pay_total NUMERIC(14, 2),
    voucher_total NUMERIC(14, 2),
    discount_total NUMERIC(14, 2) NOT NULL DEFAULT 0,
    write_off_total NUMERIC(14, 2) NOT NULL DEFAULT 0,
    total_sales NUMERIC(14, 2),
    customer_count INTEGER NOT NULL DEFAULT 0,
    items_sold_count NUMERIC(14, 3) NOT NULL DEFAULT 0,
    remarks TEXT,
    status VARCHAR(10) NOT NULL DEFAULT 'Open'
        CHECK (status IN ('Open', 'Closed')),
    opened_by UUID REFERENCES users(id) ON DELETE SET NULL,
    closed_by UUID REFERENCES users(id) ON DELETE SET NULL,
    opened_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    closed_at TIMESTAMPTZ,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT store_cash_registers_store_date_key UNIQUE (store_id, register_date),
    CONSTRAINT store_cash_registers_counts_check
        CHECK (customer_count >= 0 AND items_sold_count >= 0)
);

ALTER TABLE store_cash_registers
    ALTER COLUMN items_sold_count TYPE NUMERIC(14, 3)
    USING items_sold_count::NUMERIC(14, 3);

CREATE TABLE IF NOT EXISTS pos_transactions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    tx_number VARCHAR(40) NOT NULL,
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    cashier_user_id UUID REFERENCES users(id) ON DELETE SET NULL,
    pos_terminal VARCHAR(60) NOT NULL,
    payment_method VARCHAR(20) NOT NULL
        CHECK (payment_method IN ('CASH', 'VIETQR')),
    payment_status VARCHAR(20) NOT NULL DEFAULT 'PENDING'
        CHECK (payment_status IN ('PENDING', 'PAID', 'REFUNDED')),
    subtotal NUMERIC(14, 2) NOT NULL DEFAULT 0,
    discount_amount NUMERIC(14, 2) NOT NULL DEFAULT 0,
    rounding_diff NUMERIC(14, 2) NOT NULL DEFAULT 0,
    vat_rate NUMERIC(5, 2) NOT NULL DEFAULT 8,
    vat_amount NUMERIC(14, 2) NOT NULL DEFAULT 0,
    total_amount NUMERIC(14, 2) NOT NULL DEFAULT 0,
    cash_received NUMERIC(14, 2),
    change_amount NUMERIC(14, 2) NOT NULL DEFAULT 0,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    paid_at TIMESTAMPTZ,
    CONSTRAINT pos_transactions_store_tx_key UNIQUE (store_id, tx_number)
);

CREATE TABLE IF NOT EXISTS pos_transaction_items (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    transaction_id UUID NOT NULL REFERENCES pos_transactions(id) ON DELETE CASCADE,
    product_id UUID REFERENCES products(id) ON DELETE SET NULL,
    plu VARCHAR(20) NOT NULL,
    product_name TEXT NOT NULL,
    qty NUMERIC(12, 3) NOT NULL CHECK (qty > 0),
    unit_price NUMERIC(14, 2) NOT NULL CHECK (unit_price >= 0),
    discount_amount NUMERIC(14, 2) NOT NULL DEFAULT 0,
    line_total NUMERIC(14, 2) NOT NULL DEFAULT 0,
    is_refunded BOOLEAN NOT NULL DEFAULT FALSE,
    refunded_qty NUMERIC(12, 3) NOT NULL DEFAULT 0 CHECK (refunded_qty >= 0),
    refunded_amount NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (refunded_amount >= 0),
    refunded_discount_amount NUMERIC(14, 2) NOT NULL DEFAULT 0
        CHECK (refunded_discount_amount >= 0)
);

ALTER TABLE pos_transaction_items
    ADD COLUMN IF NOT EXISTS refunded_amount NUMERIC(14, 2) NOT NULL DEFAULT 0,
    ADD COLUMN IF NOT EXISTS refunded_discount_amount NUMERIC(14, 2) NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS goods_issues (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    issue_date DATE NOT NULL DEFAULT CURRENT_DATE,
    doc_no VARCHAR(80) NOT NULL,
    remarks TEXT,
    total_amount NUMERIC(14, 2),
    status VARCHAR(20) NOT NULL DEFAULT 'POSTED'
        CHECK (status IN ('DRAFT', 'POSTED', 'CANCELLED')),
    created_by UUID REFERENCES users(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT goods_issues_store_doc_key UNIQUE (store_id, doc_no)
);

CREATE TABLE IF NOT EXISTS goods_issue_items (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    issue_id UUID NOT NULL REFERENCES goods_issues(id) ON DELETE CASCADE,
    product_id UUID REFERENCES products(id) ON DELETE SET NULL,
    plu VARCHAR(20) NOT NULL,
    product_name TEXT NOT NULL,
    qty NUMERIC(12, 3) NOT NULL CHECK (qty > 0),
    uom VARCHAR(30) NOT NULL,
    unit_cost NUMERIC(14, 2),
    line_total NUMERIC(14, 2),
    CONSTRAINT goods_issue_items_issue_plu_key UNIQUE (issue_id, plu)
);

CREATE TABLE IF NOT EXISTS store_transfers (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    doc_no VARCHAR(50) NOT NULL UNIQUE,
    from_store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    to_store_id UUID NOT NULL REFERENCES stores(id) ON DELETE RESTRICT,
    status VARCHAR(20) NOT NULL DEFAULT 'PENDING'
        CHECK (status IN ('PENDING', 'APPROVED', 'IN_TRANSIT', 'RECEIVED')),
    reason TEXT,
    created_by UUID REFERENCES users(id) ON DELETE SET NULL,
    approved_by UUID REFERENCES users(id) ON DELETE SET NULL,
    received_by UUID REFERENCES users(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    received_at TIMESTAMPTZ,
    CONSTRAINT store_transfers_distinct_stores_check CHECK (from_store_id <> to_store_id)
);

CREATE TABLE IF NOT EXISTS store_transfer_items (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    transfer_id UUID NOT NULL REFERENCES store_transfers(id) ON DELETE CASCADE,
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE RESTRICT,
    qty NUMERIC(12, 3) NOT NULL CHECK (qty > 0),
    received_qty NUMERIC(12, 3),
    expiration_date DATE,
    note TEXT,
    CONSTRAINT store_transfer_items_transfer_product_key UNIQUE (transfer_id, product_id)
);

CREATE INDEX IF NOT EXISTS idx_pos_transactions_store_created
    ON pos_transactions (store_id, created_at);
CREATE INDEX IF NOT EXISTS idx_pos_transactions_status_created
    ON pos_transactions (payment_status, created_at);
CREATE INDEX IF NOT EXISTS idx_pos_transaction_items_transaction
    ON pos_transaction_items (transaction_id);
CREATE INDEX IF NOT EXISTS idx_registers_date_store
    ON store_cash_registers (register_date, store_id);
CREATE INDEX IF NOT EXISTS idx_goods_issues_store_date
    ON goods_issues (store_id, issue_date);
CREATE INDEX IF NOT EXISTS idx_store_transfers_route_status
    ON store_transfers (from_store_id, to_store_id, status);
CREATE INDEX IF NOT EXISTS idx_transfer_items_product
    ON store_transfer_items (product_id, transfer_id);

INSERT INTO stores
    (store_code, store_name, address, latitude, longitude, region, is_warehouse)
VALUES
    ('02101', 'MAXIDI Nguyễn Thị Minh Khai', 'Số 104, Hẻm 93 Nguyễn Thị Minh Khai, TDM', 10.9798, 106.6788, 'Bình Dương', FALSE),
    ('2103', 'MAXIDI Bình Chuẩn 2103', 'Bình Chuẩn, Bình Dương', 10.9852, 106.6975, 'Bình Dương', FALSE),
    ('DC-LA', 'Kho Liên Anh (DC)', '189/8 Lê Hồng Phong, Tân Đông Hiệp, Dĩ An', 10.9167, 106.7689, 'Bình Dương', TRUE),
    ('TDM-CBD', 'MAXIDI Chợ Bình Điềm', '8/2 Khu 08, TDM', 10.9812, 106.6650, 'Bình Dương', FALSE),
    ('TDM-HVL', 'MAXIDI Huỳnh Văn Lũy', '206 Huỳnh Văn Lũy, TDM', 10.9922, 106.6578, 'Bình Dương', FALSE),
    ('TDM-TVO', 'MAXIDI Trần Văn Ơn', '135 Trần Văn Ơn, TDM', 10.9772, 106.6592, 'Bình Dương', FALSE),
    ('TDM-NDT', 'MAXIDI Nguyễn Đức Thuận', 'Nguyễn Đức Thuận, TDM', 10.9985, 106.6375, 'Bình Dương', FALSE),
    ('TDM-TD', 'MAXIDI Trương Định', 'Trương Định, TDM', 10.9950, 106.6442, 'Bình Dương', FALSE),
    ('TDM-NB', 'MAXIDI Nguyễn Bình', 'Nguyễn Bình, TDM', 10.9920, 106.6508, 'Bình Dương', FALSE),
    ('TDM-TQD', 'MAXIDI Thích Quảng Đức', 'Thích Quảng Đức, TDM', 10.9778, 106.6408, 'Bình Dương', FALSE),
    ('TDM-CPV', 'MAXIDI Chợ Phú Văn', 'Chợ Phú Văn, TDM', 10.9610, 106.6572, 'Bình Dương', FALSE),
    ('TDM-VMD', 'MAXIDI Chợ Võ Minh Đức', 'Chợ Võ Minh Đức, TDM', 10.9585, 106.6462, 'Bình Dương', FALSE),
    ('TDM-TKH', 'MAXIDI Thủ Khoa Huân', 'Thủ Khoa Huân, Thuận An', 10.9638, 106.6995, 'Bình Dương', FALSE),
    ('TDM-TKH2', 'MAXIDI Thủ Khoa Huân 2', 'Ngã tư Thủ Khoa Huân', 10.9778, 106.7115, 'Bình Dương', FALSE),
    ('TDM-CN', 'MAXIDI Chợ Nhỏ - KDC', 'Chợ Nhỏ - KDC', 10.9645, 106.7068, 'Bình Dương', FALSE),
    ('TDM-CLP', 'MAXIDI Chợ Lâm Phát', 'Chợ Lâm Phát', 10.9578, 106.7072, 'Bình Dương', FALSE),
    ('TDM-TBD', 'MAXIDI Chợ Thái Bình Dương', 'Chợ Thái Bình Dương', 10.9552, 106.6992, 'Bình Dương', FALSE),
    ('TDM-CBT2', 'MAXIDI Chợ Bình Thuận 2', 'Chợ Bình Thuận 2', 10.9675, 106.7192, 'Bình Dương', FALSE),
    ('TDM-CCM', 'MAXIDI Chợ Chánh Mỹ', 'Chợ Chánh Mỹ, TDM', 10.9895, 106.6285, 'Bình Dương', FALSE)
ON CONFLICT (store_code) DO UPDATE SET
    store_name = EXCLUDED.store_name,
    address = EXCLUDED.address,
    latitude = EXCLUDED.latitude,
    longitude = EXCLUDED.longitude,
    region = EXCLUDED.region,
    is_warehouse = EXCLUDED.is_warehouse;

-- TDM-* codes and all supplied coordinates are provisional inputs for Admin review.
INSERT INTO store_cash_registers
    (register_date, store_id, doc_no, starting_drawer, ending_drawer,
     net_cash_receipt, qr_pay_total, voucher_total, total_sales,
     customer_count, items_sold_count, remarks, status)
SELECT DATE '2026-12-20', store.id, '00022146', 3000000, 28603206,
       25603206, 11824784, 0, 37427990, 463, 4075,
       '2101-bao cao doanh thu ngay 20/12/2026', 'Closed'
FROM stores AS store
WHERE store.store_code = '02101'
ON CONFLICT (store_id, register_date) DO NOTHING;

INSERT INTO store_cash_registers
    (register_date, store_id, starting_drawer, total_sales, discount_total,
     customer_count, items_sold_count, status)
SELECT DATE '2026-12-18', store.id, 3000000, 25359525, 575453, 407, 2981, 'Closed'
FROM stores AS store
WHERE store.store_code = '02101'
ON CONFLICT (store_id, register_date) DO NOTHING;

INSERT INTO pos_transactions
    (tx_number, store_id, cashier_user_id, pos_terminal, payment_method,
     payment_status, subtotal, vat_rate, vat_amount, total_amount, created_at, paid_at)
SELECT '23385', store.id, cashier.id, 'POS 6', 'VIETQR', 'PAID',
       408900, 8, 30289, 408900,
       TIMESTAMPTZ '2026-12-19 00:00:00+07', TIMESTAMPTZ '2026-12-19 00:00:00+07'
FROM stores AS store
LEFT JOIN LATERAL (
    SELECT account.id
    FROM users AS account
    WHERE account.store_id = store.id AND account.role = 'MS'
    ORDER BY account.created_at, account.id
    LIMIT 1
) AS cashier ON TRUE
WHERE store.store_code = '02101'
ON CONFLICT (store_id, tx_number) DO NOTHING;

WITH issue AS (
    INSERT INTO goods_issues (store_id, issue_date, doc_no, remarks, status)
    SELECT store.id, DATE '2026-12-20', '2101-20/12-huy hu hong dau vao',
           '2101-20/12-huy hu hong dau vao', 'POSTED'
    FROM stores AS store
    WHERE store.store_code = '02101'
    ON CONFLICT (store_id, doc_no) DO NOTHING
    RETURNING id
),
target_issue AS (
    SELECT id FROM issue
    UNION ALL
    SELECT existing.id
    FROM goods_issues AS existing
    JOIN stores AS store ON store.id = existing.store_id
    WHERE store.store_code = '02101'
      AND existing.doc_no = '2101-20/12-huy hu hong dau vao'
    LIMIT 1
),
lines(plu, product_name, qty, uom) AS (
    VALUES
        ('240008', 'Dưa hấu Hắc Mỹ Nhân', 9.20::NUMERIC, 'KG'),
        ('230007', 'Khoai Tây', 2.10::NUMERIC, 'KG'),
        ('230019', 'Giá đỗ 200g', 11.00::NUMERIC, 'GOI'),
        ('230030', 'Khoai lang giống nhật', 1.60::NUMERIC, 'KG'),
        ('220003', 'Thịt heo xay', 0.24::NUMERIC, 'KG'),
        ('240009', 'Ổi Đài Loan', 7.10::NUMERIC, 'KG'),
        ('230001', 'Cà Chua', 3.20::NUMERIC, 'KG'),
        ('230034', 'Nấm kim châm 150g', 10.00::NUMERIC, 'GOI'),
        ('230048', 'Nấm Bào Ngư Xám 200gr', 2.00::NUMERIC, 'GOI')
)
INSERT INTO goods_issue_items
    (issue_id, product_id, plu, product_name, qty, uom, unit_cost, line_total)
SELECT issue.id, product.id, lines.plu, lines.product_name, lines.qty, lines.uom,
       product.cost_price, product.cost_price * lines.qty
FROM target_issue AS issue
CROSS JOIN lines
LEFT JOIN products AS product ON product.plu = lines.plu
ON CONFLICT (issue_id, plu) DO NOTHING;

UPDATE goods_issues AS issue
SET total_amount = totals.total_amount
FROM (
    SELECT issue_id, SUM(line_total)::NUMERIC(14, 2) AS total_amount
    FROM goods_issue_items
    GROUP BY issue_id
) AS totals
WHERE issue.id = totals.issue_id
  AND issue.doc_no = '2101-20/12-huy hu hong dau vao';

UPDATE products AS product
SET selling_price = prices.selling_price,
    updated_at = NOW()
FROM (VALUES
    ('230042', 'Ớt hiểm 50g', 2900::NUMERIC),
    ('230022', 'Hành tím 200g', 13900::NUMERIC),
    ('310001', 'Bia Tiger Bạc 330ml', 17500::NUMERIC),
    ('190041', 'Tương ớt Chinsu 250g', 16800::NUMERIC),
    ('110059', 'Sữa đậu nành Fami nguyên chất 200ml*6', 24900::NUMERIC),
    ('230001', 'Cà Chua', 19900::NUMERIC),
    ('230024', 'Hành Tây', 16900::NUMERIC),
    ('230044', 'Me chua 60g', 3500::NUMERIC),
    ('230036', 'Đậu bắp vỉ 250g', 7000::NUMERIC),
    ('180054', 'LỐC - Tỏi phi 25g', 4900::NUMERIC),
    ('130050', 'Cải chua Qmeal 400g', 6500::NUMERIC),
    ('120035', 'Lườn cá hồi đông lạnh 300g', 33000::NUMERIC),
    ('220046', 'Chả cốm 300g', 29900::NUMERIC),
    ('290006', 'PIN CON Ó - AA', 6900::NUMERIC),
    ('190071', 'Muối ớt đỏ ĐV 130g', 12900::NUMERIC),
    ('230031', 'Tỏi 250g', 11500::NUMERIC),
    ('110039', 'Sữa TTT TH True Milk có đường 180ml*4', 39000::NUMERIC)
) AS prices(plu, expected_name, selling_price)
WHERE product.plu = prices.plu
  AND LOWER(BTRIM(product.name)) = LOWER(BTRIM(prices.expected_name));

COMMIT;
