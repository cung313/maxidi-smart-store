BEGIN;

CREATE TABLE IF NOT EXISTS shelf_planograms (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE CASCADE,
    zone_code TEXT NOT NULL,
    zone_name TEXT NOT NULL,
    image_data BYTEA,
    mime_type TEXT,
    target_config_json JSONB NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(target_config_json) = 'array'),
    updated_by UUID REFERENCES users(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE UNIQUE INDEX IF NOT EXISTS shelf_planograms_store_zone_idx ON shelf_planograms (store_id, zone_code);

CREATE TABLE IF NOT EXISTS shift_shelf_reports (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id UUID NOT NULL REFERENCES stores(id) ON DELETE CASCADE,
    zone_code TEXT NOT NULL,
    planogram_id UUID REFERENCES shelf_planograms(id) ON DELETE SET NULL,
    image_data BYTEA NOT NULL,
    mime_type TEXT NOT NULL,
    uploaded_by UUID NOT NULL REFERENCES users(id) ON DELETE RESTRICT,
    shift_date DATE NOT NULL DEFAULT (NOW() AT TIME ZONE 'Asia/Ho_Chi_Minh')::date,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    expires_at TIMESTAMPTZ NOT NULL DEFAULT (NOW() + INTERVAL '7 days'),
    analysis_status TEXT NOT NULL DEFAULT 'PENDING' CHECK (analysis_status IN ('PENDING', 'ANALYZED', 'FAILED')),
    analysis_result_json JSONB,
    suggested_order_id UUID REFERENCES warehouse_orders(id) ON DELETE SET NULL,
    error_message TEXT,
    analyzed_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS shift_shelf_reports_expiry_idx ON shift_shelf_reports (expires_at);
CREATE INDEX IF NOT EXISTS shift_shelf_reports_store_date_idx ON shift_shelf_reports (store_id, shift_date);

CREATE OR REPLACE FUNCTION cleanup_expired_shift_shelf_reports()
RETURNS BIGINT LANGUAGE plpgsql AS $$
DECLARE deleted_count BIGINT;
BEGIN
    DELETE FROM shift_shelf_reports WHERE expires_at <= NOW();
    GET DIAGNOSTICS deleted_count = ROW_COUNT;
    RETURN deleted_count;
END;
$$;

INSERT INTO shelf_planograms (store_id, zone_code, zone_name, target_config_json)
SELECT store.id, seed.zone_code, seed.zone_name, seed.targets::jsonb
FROM stores AS store
CROSS JOIN (VALUES
    ('BEVERAGE_BAY_1', 'Kệ Bia & Nước giải khát', '[
      {"plu":null,"product_name":"Sting Việt Quất","target_layers":3,"uom":"THUNG"},
      {"plu":null,"product_name":"Warrior vị nho","target_layers":3,"uom":"THUNG"},
      {"plu":null,"product_name":"Coca-Cola lon","target_layers":3,"uom":"THUNG"},
      {"plu":null,"product_name":"Sting dâu/hồng sâm","target_layers":3,"uom":"THUNG"},
      {"plu":null,"product_name":"Bia Saigon Lager","target_layers":5,"uom":"THUNG"},
      {"plu":null,"product_name":"Pepsi không đường chanh","target_layers":3,"uom":"THUNG"}
    ]'),
    ('DAIRY_BAY_1', 'Kệ Sữa', '[
      {"plu":null,"product_name":"Lothamilk","target_layers":2,"uom":"THUNG"},
      {"plu":null,"product_name":"Vinamilk có đường","target_layers":2,"uom":"THUNG"},
      {"plu":null,"product_name":"Milo hộp","target_layers":2,"uom":"THUNG"},
      {"plu":null,"product_name":"TH true MILK","target_layers":3,"uom":"THUNG"},
      {"plu":null,"product_name":"Fami Canxi","target_layers":4,"uom":"THUNG"},
      {"plu":null,"product_name":"Fami Nguyên Chất","target_layers":4,"uom":"THUNG"},
      {"plu":null,"product_name":"Vinamilk Sữa Dinh Dưỡng","target_layers":3,"uom":"THUNG"}
    ]'),
    ('NOODLE_BAY_1', 'Kệ Mì gói & Mì ly', '[
      {"plu":null,"product_name":"Mì ly Modern","target_layers":2,"uom":"THUNG"},
      {"plu":null,"product_name":"Omachi","target_layers":2,"uom":"THUNG"},
      {"plu":null,"product_name":"Gấu Đỏ cháo thịt bằm","target_layers":2,"uom":"THUNG"},
      {"plu":null,"product_name":"Vifon cháo gà","target_layers":2,"uom":"THUNG"},
      {"plu":null,"product_name":"Hảo Hảo","target_layers":5,"uom":"THUNG"},
      {"plu":null,"product_name":"Gấu Đỏ mì","target_layers":4,"uom":"THUNG"},
      {"plu":null,"product_name":"3 Miền","target_layers":4,"uom":"THUNG"},
      {"plu":null,"product_name":"Siukay","target_layers":3,"uom":"THUNG"}
    ]')
) AS seed(zone_code, zone_name, targets)
WHERE store.store_code = '2101'
ON CONFLICT (store_id, zone_code) DO NOTHING;

COMMIT;
