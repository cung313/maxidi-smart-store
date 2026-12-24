BEGIN;

-- Requires 20261221_full_pos_map_weekly_sales.sql,
-- 20261221_codes_accounts_barcodes.sql and 20261222_inventory_seed_and_erp_logic.sql.
DO $$
DECLARE
    old_store UUID;
    new_store UUID;
BEGIN
    SELECT id INTO old_store FROM stores WHERE store_code = '2074' FOR UPDATE;
    SELECT id INTO new_store FROM stores WHERE store_code = '2117' FOR UPDATE;
    IF old_store IS NOT NULL AND new_store IS NOT NULL THEN
        RAISE EXCEPTION 'Both store codes 2074 and 2117 exist; resolve the store identity conflict before migration';
    END IF;
    IF old_store IS NOT NULL THEN
        IF EXISTS (
            SELECT 1
            FROM users old_account
            JOIN users conflicting ON conflicting.id <> old_account.id AND (
                conflicting.username = replace(old_account.username, '2074', '2117')
                OR (old_account.email = old_account.username || '@maxidi.store'
                    AND conflicting.email = replace(old_account.email, '2074', '2117'))
            )
            WHERE old_account.store_id = old_store
              AND old_account.username IN ('ms_2074', 'pos_2074_01', 'pos_2074_02')
        ) THEN
            RAISE EXCEPTION 'A 2117 login or email already exists; resolve the account conflict before migration';
        END IF;

        UPDATE users
        SET email = CASE WHEN email = username || '@maxidi.store'
                         THEN replace(email, '2074', '2117') ELSE email END,
            username = replace(username, '2074', '2117'),
            updated_at = NOW()
        WHERE store_id = old_store
          AND username IN ('ms_2074', 'pos_2074_01', 'pos_2074_02');
        UPDATE stores SET store_code = '2117' WHERE id = old_store;
    END IF;
END $$;

CREATE SEQUENCE IF NOT EXISTS ebt_transfer_document_seq
    AS BIGINT START WITH 1 MAXVALUE 99999999 NO CYCLE;
CREATE SEQUENCE IF NOT EXISTS ebt_cash_document_seq
    AS BIGINT START WITH 1 MAXVALUE 99999999 NO CYCLE;

ALTER TABLE store_cash_registers
    ADD COLUMN IF NOT EXISTS is_ebt_daily BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN IF NOT EXISTS input_disposal_total NUMERIC(14, 2);
ALTER TABLE store_cash_registers
    ALTER COLUMN starting_drawer DROP NOT NULL,
    ALTER COLUMN staff_hours DROP NOT NULL,
    ALTER COLUMN customer_count DROP NOT NULL,
    ALTER COLUMN write_off_total DROP NOT NULL,
    ALTER COLUMN discount_total DROP NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS store_cash_registers_ebt_day_idx
    ON store_cash_registers (store_id, register_date) WHERE is_ebt_daily;
CREATE UNIQUE INDEX IF NOT EXISTS store_cash_registers_ebt_doc_idx
    ON store_cash_registers (doc_no) WHERE is_ebt_daily AND doc_no IS NOT NULL;

ALTER TABLE store_transfers
    ADD COLUMN IF NOT EXISTS editable_by_store_id UUID REFERENCES stores(id) ON DELETE RESTRICT,
    ADD COLUMN IF NOT EXISTS posting_date DATE,
    ADD COLUMN IF NOT EXISTS document_date DATE,
    ADD COLUMN IF NOT EXISTS order_no VARCHAR(80),
    ADD COLUMN IF NOT EXISTS remarks TEXT,
    ADD COLUMN IF NOT EXISTS total_amount NUMERIC(16, 2),
    ADD COLUMN IF NOT EXISTS accepted_by UUID REFERENCES users(id) ON DELETE RESTRICT,
    ADD COLUMN IF NOT EXISTS accepted_at TIMESTAMPTZ;

ALTER TABLE store_transfers DROP CONSTRAINT IF EXISTS store_transfers_status_check;
ALTER TABLE store_transfers ADD CONSTRAINT store_transfers_status_check
    CHECK (status IN ('PENDING', 'APPROVED', 'IN_TRANSIT', 'RECEIVED', 'DRAFT', 'POSTED', 'CANCELLED'));

ALTER TABLE store_transfer_items
    ADD COLUMN IF NOT EXISTS package_qty NUMERIC(14, 3),
    ADD COLUMN IF NOT EXISTS qty_per_uom NUMERIC(14, 3),
    ADD COLUMN IF NOT EXISTS package_uom VARCHAR(30),
    ADD COLUMN IF NOT EXISTS retail_uom VARCHAR(30),
    ADD COLUMN IF NOT EXISTS package_price NUMERIC(16, 2),
    ADD COLUMN IF NOT EXISTS unit_price NUMERIC(16, 2),
    ADD COLUMN IF NOT EXISTS line_total NUMERIC(16, 2),
    ADD COLUMN IF NOT EXISTS product_name_snapshot TEXT;

CREATE INDEX IF NOT EXISTS store_transfers_ebt_incoming_idx
    ON store_transfers (to_store_id, created_at DESC) WHERE status = 'DRAFT';

DO $$
DECLARE
    draft_id UUID;
    sender_id UUID;
    recipient_id UUID;
BEGIN
    SELECT id INTO sender_id FROM stores WHERE store_code = '2101';
    SELECT id INTO recipient_id FROM stores WHERE store_code = '2117';
    IF sender_id IS NULL OR recipient_id IS NULL OR (
        SELECT COUNT(*) FROM products
        WHERE plu IN ('150101', '140129', '150134', '300036', '320088',
                      '130072', '280017', '140128', '150106', '150009')
    ) <> 10 THEN
        RAISE NOTICE 'Example transfer not inserted: a store or product is missing';
        RETURN;
    END IF;

    INSERT INTO store_transfers
        (doc_no, from_store_id, to_store_id, status, reason, editable_by_store_id,
         posting_date, document_date, remarks, total_amount)
    VALUES ('00352194', sender_id, recipient_id, 'DRAFT', 'Interstore transfer to Store',
            sender_id, DATE '2026-12-22', DATE '2026-12-22', '2101-22/12-103318', 1553100)
    ON CONFLICT (doc_no) DO NOTHING RETURNING id INTO draft_id;
    IF draft_id IS NULL THEN
        RAISE NOTICE 'Example transfer not inserted: document number already exists';
        RETURN;
    END IF;

    INSERT INTO store_transfer_items
        (transfer_id, product_id, qty, package_qty, qty_per_uom, package_uom,
         retail_uom, package_price, unit_price, line_total, product_name_snapshot)
    SELECT draft_id, product.id, sample.qty, ROUND(sample.qty / sample.pack, 3),
           sample.pack, product.uom, sample.unit, sample.package_price,
           sample.unit_price, sample.qty * sample.unit_price, product.name
    FROM (VALUES
        ('150101', 35::NUMERIC, 24::NUMERIC, 'THANH', 228000::NUMERIC, 9500::NUMERIC),
        ('140129', 30, 160, 'GOI', 800000, 5000),
        ('150134', 40, 20, 'THANH', 80000, 4000),
        ('300036', 6, 6, 'CHAI', 65400, 10900),
        ('320088', 4, 6, 'CHAI', 41400, 6900),
        ('130072', 12, 6, 'HŨ', 35400, 5900),
        ('280017', 2, 8, 'CHAI', 1056000, 132000),
        ('140128', 20, 100, 'GOI', 500000, 5000),
        ('150106', 10, 12, 'CAI', 36000, 3000),
        ('150009', 72, 72, 'CAI', 352800, 4900)
    ) AS sample(plu, qty, pack, unit, package_price, unit_price)
    JOIN products AS product ON product.plu = sample.plu;
END $$;

DO $$
DECLARE
    target_store UUID;
    sample RECORD;
BEGIN
    SELECT id INTO target_store FROM stores WHERE store_code = '2101';
    IF target_store IS NULL THEN
        RAISE NOTICE 'Verified sales not inserted: store 2101 is missing';
        RETURN;
    END IF;
    FOR sample IN
        SELECT * FROM (VALUES
            (DATE '2026-12-18', NULL::TEXT, 25359525::NUMERIC, 407, 232690::NUMERIC, 215578::NUMERIC, 30::NUMERIC),
            (DATE '2026-12-19', NULL, 38615769, 479, 254810, 272814, 35),
            (DATE '2026-12-20', NULL, 37427990, 463, 299080, 200496, 35),
            (DATE '2026-12-21', NULL, 32082931, 452, 293520, 270412, NULL),
            (DATE '2026-12-22', '00022287', 33526370, NULL, NULL, NULL, NULL)
        ) AS source(day, doc, sales, customers, disposal, discount, hours)
    LOOP
        IF EXISTS (SELECT 1 FROM store_cash_registers WHERE store_id = target_store AND register_date = sample.day)
           OR EXISTS (SELECT 1 FROM sales_orders WHERE store_id = target_store
                      AND (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE = sample.day)
           OR EXISTS (SELECT 1 FROM pos_transactions WHERE store_id = target_store
                      AND (COALESCE(paid_at, created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE = sample.day)
           OR EXISTS (SELECT 1 FROM pos_refund_events WHERE store_id = target_store
                      AND (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE = sample.day)
           OR EXISTS (SELECT 1 FROM goods_issues WHERE store_id = target_store AND issue_date = sample.day)
           OR (sample.doc IS NOT NULL AND EXISTS (SELECT 1 FROM store_cash_registers WHERE doc_no = sample.doc))
        THEN
            RAISE NOTICE 'Verified sales for % skipped: existing financial records require review', sample.day;
            CONTINUE;
        END IF;
        INSERT INTO store_cash_registers
            (register_date, store_id, pos_terminal, doc_no, starting_drawer, ending_drawer,
             net_cash_receipt, qr_pay_total, voucher_total, total_sales, customer_count,
             write_off_total, discount_total, staff_hours, remarks, status, is_ebt_daily)
        VALUES
            (sample.day, target_store, 'EBT_DAILY', sample.doc,
             CASE WHEN sample.doc IS NOT NULL THEN 3000000 ELSE NULL END,
             CASE WHEN sample.doc IS NOT NULL THEN 24633297 ELSE NULL END,
             CASE WHEN sample.doc IS NOT NULL THEN 21633297 ELSE NULL END,
             CASE WHEN sample.doc IS NOT NULL THEN 11893073 ELSE NULL END,
             CASE WHEN sample.doc IS NOT NULL THEN 0 ELSE NULL END,
             sample.sales, sample.customers, sample.disposal,
             sample.discount, sample.hours,
             CASE WHEN sample.doc IS NOT NULL THEN '2101-bao cao doanh thu ngay 22/12/2026'
                  ELSE 'Verified daily sales report' END,
             CASE WHEN sample.doc IS NOT NULL THEN 'Open' ELSE 'Closed' END, TRUE)
        ON CONFLICT DO NOTHING;
    END LOOP;
END $$;

COMMIT;
