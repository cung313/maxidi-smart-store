BEGIN;

CREATE EXTENSION IF NOT EXISTS unaccent;

ALTER TABLE users
    ADD COLUMN IF NOT EXISTS pos_terminal VARCHAR(60),
    ADD COLUMN IF NOT EXISTS default_float_amount NUMERIC(14, 2) NOT NULL DEFAULT 0,
    ADD COLUMN IF NOT EXISTS device_mode VARCHAR(20) NOT NULL DEFAULT 'MOBILE_SIM';

ALTER TABLE users
    DROP CONSTRAINT IF EXISTS users_device_mode_check;
ALTER TABLE users
    ADD CONSTRAINT users_device_mode_check
        CHECK (device_mode IN ('PHYSICAL_POS', 'MOBILE_SIM'));

UPDATE users
SET default_float_amount = 1500000
WHERE role = 'POS'
  AND default_float_amount = 0;

WITH pos_accounts AS (
    SELECT id, store_id,
           ROW_NUMBER() OVER (PARTITION BY store_id ORDER BY created_at, id) AS terminal_number
    FROM users
    WHERE role = 'POS' AND pos_terminal IS NULL
)
UPDATE users AS account
SET pos_terminal = 'POS ' || pos_accounts.terminal_number
FROM pos_accounts
WHERE account.id = pos_accounts.id;

ALTER TABLE store_cash_registers
    ADD COLUMN IF NOT EXISTS pos_terminal VARCHAR(60) NOT NULL DEFAULT 'STORE';

ALTER TABLE store_cash_registers
    DROP CONSTRAINT IF EXISTS store_cash_registers_store_date_key;
CREATE UNIQUE INDEX IF NOT EXISTS store_cash_registers_store_date_terminal_key
    ON store_cash_registers (store_id, register_date, pos_terminal);

CREATE TEMPORARY TABLE store_code_map (
    old_code VARCHAR(20) NOT NULL,
    new_code VARCHAR(20) NOT NULL,
    store_name TEXT NOT NULL
) ON COMMIT DROP;

INSERT INTO store_code_map (old_code, new_code, store_name) VALUES
    ('02101', '2101', 'MAXIDI Nguyễn Thị Minh Khai'),
    ('2103', '2103', 'MAXIDI Bình Chuẩn'),
    ('TDM-CBD', '2008', 'MAXIDI Chợ Bình Điềm'),
    ('TDM-HVL', '2014', 'MAXIDI Huỳnh Văn Lũy'),
    ('TDM-TVO', '2021', 'MAXIDI Trần Văn Ơn'),
    ('TDM-NDT', '2035', 'MAXIDI Nguyễn Đức Thuận'),
    ('TDM-TD', '2042', 'MAXIDI Trương Định'),
    ('TDM-NB', '2056', 'MAXIDI Nguyễn Bình'),
    ('TDM-TQD', '2063', 'MAXIDI Thích Quảng Đức'),
    ('TDM-CPV', '2074', 'MAXIDI Chợ Phú Văn'),
    ('TDM-VMD', '2089', 'MAXIDI Chợ Võ Minh Đức'),
    ('TDM-TKH', '2112', 'MAXIDI Thủ Khoa Huân'),
    ('TDM-TKH2', '2118', 'MAXIDI Thủ Khoa Huân 2'),
    ('TDM-CN', '2127', 'MAXIDI Chợ Nhỏ - KDC'),
    ('TDM-CLP', '2134', 'MAXIDI Chợ Lâm Phát'),
    ('TDM-TBD', '2148', 'MAXIDI Chợ Thái Bình Dương'),
    ('TDM-CBT2', '2155', 'MAXIDI Chợ Bình Thuận 2'),
    ('TDM-CCM', '2169', 'MAXIDI Chợ Chánh Mỹ');

UPDATE stores AS store
SET store_code = 'MIG-20261221-' || code_map.new_code
FROM store_code_map AS code_map
WHERE store.store_code = code_map.old_code
  AND code_map.old_code <> code_map.new_code;

UPDATE stores AS store
SET store_code = code_map.new_code,
    store_name = code_map.store_name
FROM store_code_map AS code_map
WHERE store.store_code IN (code_map.old_code, code_map.new_code)
   OR store.store_code = 'MIG-20261221-' || code_map.new_code;

ALTER TABLE products
    ADD COLUMN IF NOT EXISTS barcode VARCHAR(64);

INSERT INTO product_barcodes (product_id, barcode, is_primary)
SELECT product.id, product.barcode, TRUE
FROM products AS product
WHERE product.barcode IS NOT NULL
  AND BTRIM(product.barcode) <> ''
ON CONFLICT (barcode) DO NOTHING;

WITH unassigned AS (
    SELECT product.id,
           '200' || LPAD(product.plu, 6, '0') || '000' AS payload
    FROM products AS product
    WHERE product.plu ~ '^[0-9]{1,6}$'
      AND product.barcode IS NULL
      AND NOT EXISTS (
          SELECT 1 FROM product_barcodes AS barcode
          WHERE barcode.product_id = product.id
      )
),
ean13 AS (
    SELECT candidate.id,
           candidate.payload ||
           ((10 - SUM(
               SUBSTRING(candidate.payload FROM digit.position FOR 1)::INT
               * CASE WHEN digit.position % 2 = 1 THEN 1 ELSE 3 END
           ) % 10) % 10)::TEXT AS barcode
    FROM unassigned AS candidate
    CROSS JOIN generate_series(1, 12) AS digit(position)
    GROUP BY candidate.id, candidate.payload
)
INSERT INTO product_barcodes (product_id, barcode, is_primary)
SELECT ean13.id, ean13.barcode, TRUE
FROM ean13
ON CONFLICT (barcode) DO NOTHING;

INSERT INTO product_barcodes (product_id, barcode, is_primary)
SELECT product.id,
       'MD' || product.plu || '-' || LEFT(REPLACE(product.id::TEXT, '-', ''), 16),
       TRUE
FROM products AS product
WHERE product.barcode IS NULL
  AND NOT EXISTS (
      SELECT 1 FROM product_barcodes AS barcode
      WHERE barcode.product_id = product.id
  )
ON CONFLICT (barcode) DO NOTHING;

WITH primary_codes AS (
    SELECT DISTINCT ON (barcode.product_id)
           barcode.product_id, barcode.barcode
    FROM product_barcodes AS barcode
    ORDER BY barcode.product_id, barcode.is_primary DESC, barcode.created_at, barcode.id
)
UPDATE products AS product
SET barcode = COALESCE(product.barcode, primary_codes.barcode)
FROM primary_codes
WHERE primary_codes.product_id = product.id;

CREATE UNIQUE INDEX IF NOT EXISTS products_barcode_unique_idx
    ON products (barcode)
    WHERE barcode IS NOT NULL;

COMMIT;
