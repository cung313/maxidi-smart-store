import { Router } from "express";
import ExcelJS from "exceljs";
import { z } from "zod";
import type { Database } from "./db";
import { inTransaction } from "./db";
import { requireAdmin } from "./auth";
import { hashPassword } from "./auth";
import { HttpError } from "./errors";
import { parse, dateSchema, uuidSchema } from "./validation";
import { getRevenueMetrics } from "./sales-report-routes";
import { dateVn, reportSheet } from "./report-workbook";
import { autoDeliverWarehouseOrders } from "./services";

const storeSchema = z.object({
  store_code: z.string().trim().min(1).max(20),
  store_name: z.string().trim().min(1),
  address: z.string().trim().max(2000).nullable().optional(),
  latitude: z.number().finite().min(-90).max(90).nullable().optional(),
  longitude: z.number().finite().min(-180).max(180).nullable().optional(),
  region: z.string().trim().max(100).nullable().optional(),
  is_warehouse: z.boolean().optional(),
});
const msAccountSchema = z.object({
  store_id: uuidSchema,
  role: z.enum(["MS", "POS"]).default("MS"),
  username: z.string().trim().min(1).max(60),
  email: z.string().trim().email().max(255),
  full_name: z.string().trim().min(1),
  password: z.string().min(8).max(128),
  pos_terminal: z.string().trim().min(1).max(60).optional(),
  default_float_amount: z.number().finite().min(0).default(1500000),
  device_mode: z.enum(["PHYSICAL_POS", "MOBILE_SIM"]).default("PHYSICAL_POS"),
});
const deviceModeSchema = z.object({
  device_mode: z.enum(["PHYSICAL_POS", "MOBILE_SIM"]),
});
const passwordSchema = z.object({ password: z.string().min(8).max(128) });
const productSchema = z.object({
  plu: z.string().trim().min(1).max(20),
  dispo_code: z.string().trim().min(1).max(10),
  name: z.string().trim().min(1),
  uom: z.string().trim().min(1).max(30),
  qty_per_uom: z.coerce.number().positive().max(1_000_000).default(1),
  retail_unit: z.string().trim().min(1).max(20).default("sp"),
  is_weighted: z.boolean().default(false),
  cost_price: z.coerce.number().min(0).default(0),
  selling_price: z.coerce.number().min(0).default(0),
  cv_label: z.string().trim().max(80).nullable().optional(),
  is_active: z.boolean().default(true),
  barcodes: z.array(z.string().trim().min(1).max(64)).max(30).default([]),
});
const dispoSchema = z.object({
  dispo_code: z.string().trim().min(1).max(10),
  name: z.string().trim().min(1),
  storage_temp: z.string().trim().max(30).nullable().optional(),
  lead_time_days: z.number().int().positive().default(2),
});
const shortageUpdateSchema = z.object({
  status: z.enum(["OPEN", "RESOLVED"]),
  note: z.string().trim().max(4000).nullable().optional(),
});
const warehouseOrderStatusSchema = z.object({
  status: z.enum(["APPROVED", "IN_TRANSIT", "REJECTED", "CANCELLED"]),
  reason: z.string().trim().min(1).max(2000).optional(),
}).refine((value) => !["REJECTED", "CANCELLED"].includes(value.status) || !!value.reason, {
  message: "Vui lòng nhập lý do từ chối hoặc hủy",
  path: ["reason"],
});
const activeSchema = z.object({ is_active: z.boolean() });
const productPriceSchema = z.object({
  selling_price: z.number().finite().min(0).nullable(),
});

function queryString(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined;
}

function filters(request: { query: Record<string, unknown> }) {
  const from = queryString(request.query.from);
  const to = queryString(request.query.to);
  if (from) parse(dateSchema, from);
  if (to) parse(dateSchema, to);
  return { from, to };
}

export function createAdminRouter(database: Database) {
  const router = Router();
  router.use(requireAdmin);

  router.get("/stores", async (_request, response) => {
    const result = await database.query(
      `SELECT store.*, COUNT(account.id)::INT AS user_count
       FROM stores AS store
       LEFT JOIN users AS account ON account.store_id = store.id
       GROUP BY store.id ORDER BY store.store_code`,
    );
    response.json(result.rows);
  });

  router.post("/stores", async (request, response) => {
    const body = parse(storeSchema, request.body);
    const result = await database.query(
      `INSERT INTO stores
         (store_code, store_name, address, latitude, longitude, region, is_warehouse)
       VALUES ($1, $2, $3, $4, $5, $6, $7)
       RETURNING id, store_code, store_name, address, latitude, longitude, region,
                 is_warehouse, is_active, created_at`,
      [
        body.store_code, body.store_name, body.address ?? null, body.latitude ?? null,
        body.longitude ?? null, body.region ?? null, body.is_warehouse ?? false,
      ],
    );
    response.status(201).json(result.rows[0]);
  });

  router.patch("/stores/:storeId", async (request, response) => {
    const storeId = parse(uuidSchema, request.params.storeId);
    const body = parse(storeSchema.partial().extend({ is_active: z.boolean().optional() }), request.body);
    const fields = [
      "store_code", "store_name", "address", "latitude", "longitude",
      "region", "is_warehouse", "is_active",
    ] as const;
    const assignments: string[] = [];
    const values: unknown[] = [storeId];
    for (const field of fields) {
      if (body[field] !== undefined) {
        values.push(body[field]);
        assignments.push(`${field} = $${values.length}`);
      }
    }
    if (!assignments.length) throw new HttpError(400, "Provide at least one store field", "VALIDATION_ERROR");
    const result = await database.query(
      `UPDATE stores SET ${assignments.join(", ")}
       WHERE id = $1
       RETURNING id, store_code, store_name, address, latitude, longitude, region,
                 is_warehouse, is_active, created_at`,
      values,
    );
    if (!result.rows[0]) throw new HttpError(404, "Store not found", "NOT_FOUND");
    response.json(result.rows[0]);
  });

  router.get("/users", async (request, response) => {
    const search = queryString(request.query.search);
    const storeId = queryString(request.query.store_id);
    if (storeId) parse(uuidSchema, storeId);
    const result = await database.query(
      `SELECT account.id, account.username, account.email, account.full_name,
              account.role, account.store_id, store.store_code, store.store_name,
              account.is_active, account.created_at, account.pos_terminal,
              account.default_float_amount, account.device_mode
       FROM users AS account
       LEFT JOIN stores AS store ON store.id = account.store_id
       WHERE ($1::TEXT IS NULL OR account.username ILIKE '%' || $1 || '%'
              OR account.email ILIKE '%' || $1 || '%' OR account.full_name ILIKE '%' || $1 || '%')
         AND ($2::UUID IS NULL OR account.store_id = $2)
       ORDER BY account.created_at DESC`,
      [search ?? null, storeId ?? null],
    );
    response.json(result.rows);
  });

  router.post("/users", async (request, response) => {
    const body = parse(msAccountSchema, request.body);
    const passwordHash = await hashPassword(body.password);
    const result = await database.query(
      `INSERT INTO users
         (store_id, username, email, password_hash, full_name, role,
          pos_terminal, default_float_amount, device_mode)
       SELECT store.id, $2, $3, $4, $5, $6, $7, $8, $9
       FROM stores AS store WHERE store.id = $1 AND store.is_active = TRUE
       RETURNING id, store_id, username, email, full_name, role, is_active, created_at,
                 pos_terminal, default_float_amount, device_mode`,
      [
        body.store_id, body.username, body.email, passwordHash, body.full_name,
        body.role, body.role === "POS" ? body.pos_terminal ?? "POS 1" : null,
        body.role === "POS" ? body.default_float_amount : 0,
        body.role === "POS" ? body.device_mode : "MOBILE_SIM",
      ],
    );
    if (!result.rows[0]) throw new HttpError(404, "Active store not found", "NOT_FOUND");
    response.status(201).json(result.rows[0]);
  });

  router.patch("/users/:userId/active", async (request, response) => {
    const userId = parse(uuidSchema, request.params.userId);
    const body = parse(activeSchema, request.body);
    const result = await database.query(
      `UPDATE users SET is_active = $2, updated_at = NOW()
       WHERE id = $1 AND role IN ('MS', 'POS')
       RETURNING id, username, email, full_name, role, store_id, is_active`,
      [userId, body.is_active],
    );
    if (!result.rows[0]) throw new HttpError(404, "Store account not found", "NOT_FOUND");
    if (!body.is_active) {
      await database.query(
        "UPDATE user_sessions SET revoked_at = NOW() WHERE user_id = $1 AND revoked_at IS NULL",
        [userId],
      );
    }
    response.json(result.rows[0]);
  });

  router.patch("/users/:userId/device-mode", async (request, response) => {
    const userId = parse(uuidSchema, request.params.userId);
    const body = parse(deviceModeSchema, request.body);
    const result = await database.query(
      `UPDATE users SET device_mode = $2, updated_at = NOW()
       WHERE id = $1 AND role = 'POS'
       RETURNING id, username, pos_terminal, default_float_amount, device_mode`,
      [userId, body.device_mode],
    );
    if (!result.rows[0]) throw new HttpError(404, "POS account not found", "NOT_FOUND");
    response.json(result.rows[0]);
  });

  router.patch("/users/:userId/password", async (request, response) => {
    const userId = parse(uuidSchema, request.params.userId);
    const body = parse(passwordSchema, request.body);
    const passwordHash = await hashPassword(body.password);
    const result = await database.query(
      `UPDATE users SET password_hash = $2, updated_at = NOW()
       WHERE id = $1 AND role IN ('MS', 'POS') RETURNING id`,
      [userId, passwordHash],
    );
    if (!result.rowCount) throw new HttpError(404, "MS account not found", "NOT_FOUND");
    await database.query(
      "UPDATE user_sessions SET revoked_at = NOW() WHERE user_id = $1 AND revoked_at IS NULL",
      [userId],
    );
    response.status(204).end();
  });

  router.get("/dispo-groups", async (_request, response) => {
    const result = await database.query("SELECT * FROM dispo_groups ORDER BY dispo_code");
    response.json(result.rows);
  });

  router.post("/dispo-groups", async (request, response) => {
    const body = parse(dispoSchema, request.body);
    const result = await database.query(
      `INSERT INTO dispo_groups (dispo_code, name, storage_temp, lead_time_days)
       VALUES ($1, $2, $3, $4) RETURNING *`,
      [body.dispo_code, body.name, body.storage_temp ?? null, body.lead_time_days],
    );
    response.status(201).json(result.rows[0]);
  });

  router.patch("/dispo-groups/:code", async (request, response) => {
    const code = parse(z.string().min(1).max(10), request.params.code);
    const body = parse(dispoSchema.partial().omit({ dispo_code: true }), request.body);
    const result = await database.query(
      `UPDATE dispo_groups SET
         name = COALESCE($2, name),
         storage_temp = CASE WHEN $3::BOOLEAN THEN $4 ELSE storage_temp END,
         lead_time_days = COALESCE($5, lead_time_days)
       WHERE dispo_code = $1 RETURNING *`,
      [code, body.name ?? null, body.storage_temp !== undefined, body.storage_temp ?? null, body.lead_time_days ?? null],
    );
    if (!result.rows[0]) throw new HttpError(404, "Dispo group not found", "NOT_FOUND");
    response.json(result.rows[0]);
  });

  router.get("/products", async (request, response) => {
    const search = queryString(request.query.search);
    const dispoCode = queryString(request.query.dispo_code);
    const active = queryString(request.query.is_active);
    const result = await database.query(
      `SELECT product.*,
              COALESCE(json_agg(json_build_object(
                'barcode', barcode.barcode, 'is_primary', barcode.is_primary
              )) FILTER (WHERE barcode.id IS NOT NULL), '[]'::JSON) AS barcodes
       FROM products AS product
       LEFT JOIN product_barcodes AS barcode ON barcode.product_id = product.id
       WHERE ($1::TEXT IS NULL OR product.plu ILIKE '%' || $1 || '%'
              OR unaccent(LOWER(product.name)) LIKE unaccent(LOWER('%' || $1 || '%')))
         AND ($2::TEXT IS NULL OR product.dispo_code = $2)
         AND ($3::BOOLEAN IS NULL OR product.is_active = $3)
       GROUP BY product.id ORDER BY product.plu`,
      [search ?? null, dispoCode ?? null, active === undefined ? null : active === "true"],
    );
    response.json(result.rows);
  });

  router.post("/products", async (request, response) => {
    const body = parse(productSchema, request.body);
    const result = await inTransaction(database, async (client) => {
      const product = await client.query(
        `INSERT INTO products
           (plu, dispo_code, name, uom, qty_per_uom, retail_unit, is_weighted,
            cost_price, selling_price, cv_label, is_active)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)
         RETURNING *`,
        [
          body.plu, body.dispo_code, body.name, body.uom, body.qty_per_uom, body.retail_unit,
          body.is_weighted, body.cost_price, body.selling_price, body.cv_label ?? null, body.is_active,
        ],
      );
      await insertBarcodes(client, product.rows[0]!.id, body.barcodes);
      return product.rows[0];
    });
    response.status(201).json(result);
  });

  router.patch("/products/:productId", async (request, response) => {
    const productId = parse(uuidSchema, request.params.productId);
    const body = parse(productSchema.partial().omit({ barcodes: true }), request.body);
    const fields = [
      "plu", "dispo_code", "name", "uom", "qty_per_uom", "retail_unit", "is_weighted",
      "cost_price", "selling_price", "cv_label", "is_active",
    ] as const;
    const assignments: string[] = [];
    const values: unknown[] = [productId];
    for (const field of fields) {
      if (body[field] !== undefined) {
        values.push(body[field]);
        assignments.push(`${field} = $${values.length}`);
      }
    }
    if (!assignments.length) throw new HttpError(400, "Provide at least one product field", "VALIDATION_ERROR");
    assignments.push("updated_at = NOW()");
    const result = await database.query(
      `UPDATE products SET ${assignments.join(", ")} WHERE id = $1 RETURNING *`,
      values,
    );
    if (!result.rows[0]) throw new HttpError(404, "Product not found", "NOT_FOUND");
    response.json(result.rows[0]);
  });

  router.patch("/products/:plu/price", async (request, response) => {
    const plu = parse(z.string().trim().min(1).max(20), request.params.plu);
    const body = parse(productPriceSchema, request.body);
    const result = await database.query(
      `UPDATE products SET selling_price = $2, updated_at = NOW()
       WHERE plu = $1 RETURNING id, plu, name, selling_price, vat_rate`,
      [plu, body.selling_price],
    );
    if (!result.rows[0]) throw new HttpError(404, "Product not found", "NOT_FOUND");
    response.json(result.rows[0]);
  });

  router.patch("/products/:productId/retail", async (request, response) => {
    const productId = parse(uuidSchema, request.params.productId);
    const body = parse(z.object({
      selling_price: z.number().finite().positive().max(1_000_000_000).optional(),
      barcode: z.string().trim().min(1).max(64).optional(),
    }).refine((value) => value.selling_price !== undefined || value.barcode !== undefined), request.body);
    const product = await inTransaction(database, async (client) => {
      const current = await client.query("SELECT id FROM products WHERE id = $1 FOR UPDATE", [productId]);
      if (!current.rows[0]) throw new HttpError(404, "Không tìm thấy sản phẩm", "NOT_FOUND");
      if (body.barcode !== undefined) {
        const conflict = await client.query(
          `SELECT 1 FROM product_barcodes WHERE barcode = $1 AND product_id <> $2
           UNION ALL SELECT 1 FROM products WHERE barcode = $1 AND id <> $2 LIMIT 1`,
          [body.barcode, productId],
        );
        if (conflict.rows[0]) throw new HttpError(409, "Mã vạch đã thuộc sản phẩm khác", "BARCODE_CONFLICT");
        await client.query("UPDATE product_barcodes SET is_primary = FALSE WHERE product_id = $1", [productId]);
        const barcode = await client.query(
          `INSERT INTO product_barcodes (product_id, barcode, is_primary) VALUES ($1, $2, TRUE)
           ON CONFLICT (barcode) DO UPDATE SET is_primary = TRUE
           WHERE product_barcodes.product_id = EXCLUDED.product_id
           RETURNING id`,
          [productId, body.barcode],
        );
        if (!barcode.rows[0]) throw new HttpError(409, "Mã vạch đã thuộc sản phẩm khác", "BARCODE_CONFLICT");
      }
      const updated = await client.query(
        `UPDATE products SET selling_price = COALESCE($2, selling_price),
                             barcode = COALESCE($3, barcode), updated_at = NOW()
         WHERE id = $1 RETURNING *`,
        [productId, body.selling_price ?? null, body.barcode ?? null],
      );
      return updated.rows[0];
    }).catch((error: unknown) => {
      if (error && typeof error === "object" && "code" in error && error.code === "23505") {
        console.error("Retail barcode conflict", error);
        throw new HttpError(409, "Mã vạch đã thuộc sản phẩm khác", "BARCODE_CONFLICT");
      }
      throw error;
    });
    response.json(product);
  });

  router.post("/products/:productId/barcodes", async (request, response) => {
    const productId = parse(uuidSchema, request.params.productId);
    const body = parse(z.object({
      barcodes: z.array(z.object({
        barcode: z.string().trim().min(1).max(64),
        is_primary: z.boolean().default(false),
      })).min(1).max(30),
    }), request.body);
    const created = await inTransaction(database, async (client) => {
      const product = await client.query("SELECT id FROM products WHERE id = $1 FOR UPDATE", [productId]);
      if (!product.rowCount) throw new HttpError(404, "Product not found", "NOT_FOUND");
      for (const item of body.barcodes) {
        if (item.is_primary) {
          await client.query("UPDATE product_barcodes SET is_primary = FALSE WHERE product_id = $1", [productId]);
        }
        await client.query(
          "INSERT INTO product_barcodes (product_id, barcode, is_primary) VALUES ($1, $2, $3)",
          [productId, item.barcode, item.is_primary],
        );
      }
      return client.query(
        "SELECT id, product_id, barcode, is_primary, created_at FROM product_barcodes WHERE product_id = $1 ORDER BY created_at",
        [productId],
      );
    });
    response.status(201).json(created.rows);
  });

  router.get("/revenue", async (request, response) => {
    const { from, to } = filters(request);
    const [summary, stores] = await Promise.all([
      getRevenueMetrics(database, from ?? null, to ?? null, null),
      database.query<{ count: number }>("SELECT COUNT(*)::INT AS count FROM stores WHERE is_active = TRUE AND COALESCE(is_warehouse, FALSE) = FALSE"),
    ]);
    response.json({ ...summary, store_count: stores.rows[0]?.count ?? 0 });
  });

  async function revenueByStore(from?: string, to?: string) {
    const result = await database.query<{
      store_id: string; store_code: string; store_name: string;
      user_id: string | null; username: string | null; full_name: string | null;
    }>(
      `SELECT store.id AS store_id, store.store_code, store.store_name,
              account.id AS user_id, account.username, account.full_name
       FROM stores AS store
       LEFT JOIN LATERAL (
         SELECT id, username, full_name FROM users
         WHERE store_id = store.id AND role = 'MS' ORDER BY is_active DESC, id LIMIT 1
       ) AS account ON TRUE
       WHERE store.is_active = TRUE AND COALESCE(store.is_warehouse, FALSE) = FALSE
       ORDER BY store.store_code`,
    );
    const rows = await Promise.all(result.rows.map(async (store) => ({
      ...store,
      ...await getRevenueMetrics(database, from ?? null, to ?? null, store.store_id),
    })));
    rows.sort((a, b) => Number(b.total_revenue) - Number(a.total_revenue));
    return rows;
  }

  async function topProducts(from?: string, to?: string) {
    const result = await database.query(
      `SELECT product.id AS product_id, product.plu, product.name, product.dispo_code,
              SUM(item.qty)::NUMERIC(14,2) AS qty_sold,
              SUM(item.amount)::NUMERIC(14,2) AS revenue
       FROM (
         SELECT item.product_id, item.qty_sold AS qty, item.line_total AS amount
         FROM sales_order_items AS item
         JOIN sales_orders AS sale ON sale.id = item.order_id
         WHERE ($1::DATE IS NULL OR (sale.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE >= $1::DATE)
           AND ($2::DATE IS NULL OR (sale.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE <= $2::DATE)
         UNION ALL
         SELECT item.product_id,
                item.qty - item.refunded_qty + COALESCE(refunds.qty, 0),
                item.line_total - item.refunded_amount + COALESCE(refunds.base_amount, 0)
         FROM pos_transaction_items AS item
         JOIN pos_transactions AS tx ON tx.id = item.transaction_id
         LEFT JOIN LATERAL (
           SELECT SUM(qty) AS qty, SUM(base_amount) AS base_amount
           FROM pos_refund_event_items WHERE item_id = item.id
         ) AS refunds ON TRUE
         WHERE tx.payment_status IN ('PAID', 'REFUNDED')
           AND ($1::DATE IS NULL OR (COALESCE(tx.paid_at, tx.created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE >= $1::DATE)
           AND ($2::DATE IS NULL OR (COALESCE(tx.paid_at, tx.created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE <= $2::DATE)
         UNION ALL
         SELECT item.product_id, -item.qty, -item.base_amount
         FROM pos_refund_event_items AS item JOIN pos_refund_events AS refund ON refund.id = item.refund_id
         WHERE ($1::DATE IS NULL OR (refund.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE >= $1::DATE)
           AND ($2::DATE IS NULL OR (refund.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE <= $2::DATE)
       ) AS item
       JOIN products AS product ON product.id = item.product_id
       GROUP BY product.id ORDER BY qty_sold DESC LIMIT 50`,
      [from ?? null, to ?? null],
    );
    return result.rows;
  }

  router.get("/revenue/by-store", async (request, response) => {
    const { from, to } = filters(request);
    response.json(await revenueByStore(from, to));
  });

  router.get("/revenue/top-products", async (request, response) => {
    const { from, to } = filters(request);
    response.json(await topProducts(from, to));
  });

  router.get("/revenue/export", async (request, response) => {
    const { from, to } = filters(request);
    if (!from || !to || from > to) throw new HttpError(400, "A valid date range is required", "VALIDATION_ERROR");
    const [summary, stores, products] = await Promise.all([
      getRevenueMetrics(database, from, to, null),
      revenueByStore(from, to),
      topProducts(from, to),
    ]);
    const workbook = new ExcelJS.Workbook();
    const total = Number(summary.total_revenue);
    const period = `${dateVn(from)} – ${dateVn(to)}`;
    reportSheet(workbook, "Theo cửa hàng", "TỔNG QUAN DOANH THU TOÀN CHUỖI", period, [
      { title: "Cửa hàng", kind: "text" }, { title: "Doanh thu ròng", kind: "money" },
      { title: "Tỷ trọng", kind: "percent" }, { title: "Số khách", kind: "number" },
      { title: "Giá trị trung bình", kind: "money" },
    ], stores.map((store) => [
      `${store.store_code} · ${store.store_name}`, Number(store.total_revenue),
      total === 0 ? 0 : Number(store.total_revenue) / total,
      Number(store.order_count), Number(store.average_order_value),
    ]), [
      "Tổng cộng", total, total === 0 ? 0 : 1, Number(summary.order_count),
      Number(summary.average_order_value),
    ]);
    reportSheet(workbook, "Sản phẩm", "SẢN PHẨM BÁN CHẠY", period, [
      { title: "PLU", kind: "text" }, { title: "Sản phẩm", kind: "text" },
      { title: "Dispo", kind: "text" }, { title: "Doanh thu", kind: "money" },
      { title: "Tỷ trọng trên doanh thu ròng", kind: "percent" }, { title: "Số lượng bán", kind: "number" },
    ], products.map((product) => [
      String(product.plu), String(product.name), String(product.dispo_code),
      Number(product.revenue), total === 0 ? 0 : Number(product.revenue) / total, Number(product.qty_sold),
    ]));
    const buffer = await workbook.xlsx.writeBuffer();
    response.status(200).type("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
      .set("Content-Disposition", `attachment; filename="maxidi-admin-revenue-${from}-${to}.xlsx"`)
      .send(Buffer.from(buffer));
  });

  router.get("/warehouse-orders", async (request, response) => {
    const status = queryString(request.query.status);
    const deliveryReady = await autoDeliverWarehouseOrders(database);
    response.set("X-Maxidi-Delivery-Automation", deliveryReady ? "active" : "migration-required");
    if (!deliveryReady && status === "DELIVERED") {
      throw new HttpError(503, "Tự cập nhật trạng thái giao hàng chưa khả dụng: cần áp dụng migration 20261224_order_delivery_and_transfer_filters.sql", "MIGRATION_REQUIRED");
    }
    const result = await database.query(
      `SELECT order_row.*, store.store_code, store.store_name,
              account.username AS created_by_username,
              COUNT(item.id)::INT AS item_count
       FROM warehouse_orders AS order_row
       JOIN stores AS store ON store.id = order_row.store_id
       JOIN users AS account ON account.id = order_row.created_by
       LEFT JOIN warehouse_order_items AS item ON item.wh_order_id = order_row.id
       WHERE ($1::TEXT IS NULL OR order_row.status = $1)
       GROUP BY order_row.id, store.store_code, store.store_name, account.username
       ORDER BY order_row.order_date DESC, order_row.id DESC`,
      [status ?? null],
    );
    response.json(result.rows);
  });

  router.get("/warehouse-orders/:orderId", async (request, response) => {
    const orderId = parse(uuidSchema, request.params.orderId);
    response.set("X-Maxidi-Delivery-Automation",
      await autoDeliverWarehouseOrders(database) ? "active" : "migration-required");
    const order = await database.query(
      `SELECT wh.*, store.store_code, store.store_name
       FROM warehouse_orders AS wh JOIN stores AS store ON store.id = wh.store_id
       WHERE wh.id = $1`,
      [orderId],
    );
    if (!order.rows[0]) throw new HttpError(404, "Warehouse order not found", "NOT_FOUND");
    const items = await database.query(
      `SELECT line.*, product.plu, product.name AS product_name, product.uom
       FROM warehouse_order_items AS line
       JOIN products AS product ON product.id = line.product_id
       WHERE line.wh_order_id = $1 ORDER BY product.plu`,
      [orderId],
    );
    response.json({ ...order.rows[0], items: items.rows });
  });

  router.patch("/warehouse-orders/:orderId/status", async (request, response) => {
    const discrepancyReviewSchema = z.object({
    action: z.enum(["APPROVE", "REJECT"]),
    review_note: z.string().trim().max(2000).optional(),
  });

  router.get("/warehouse-order-discrepancies", async (request, response) => {
    const status = queryString(request.query.status);
    const result = await database.query(
      `SELECT d.*, wh.po_code, s.store_code, s.store_name, u.username AS reported_by_username
       FROM warehouse_order_discrepancies AS d
       JOIN warehouse_orders AS wh ON wh.id = d.wh_order_id
       JOIN stores AS s ON s.id = d.store_id
       JOIN users AS u ON u.id = d.reported_by
       WHERE ($1::TEXT IS NULL OR d.status = $1)
       ORDER BY d.created_at DESC`,
      [status ?? null],
    );
    response.json(result.rows);
  });

  router.post("/warehouse-orders/:orderId/discrepancy/review", async (request, response) => {
    const orderId = parse(uuidSchema, request.params.orderId);
    const body = parse(discrepancyReviewSchema, request.body);
    const reviewerId = request.principal!.userId;

    const outcome = await inTransaction(database, async (client) => {
      const discRes = await client.query<{
        id: string;
        store_id: string;
        items_json: Array<{ product_id: string; plu?: string; missing_qty: number }>;
      }>(
        `SELECT id, store_id, items_json
         FROM warehouse_order_discrepancies
         WHERE wh_order_id = $1 AND status = 'PENDING'
         ORDER BY created_at DESC
         LIMIT 1
         FOR UPDATE`,
        [orderId],
      );
      const disc = discRes.rows[0];
      if (!disc) {
        throw new HttpError(404, "Không có phiếu sai sót nào đang chờ duyệt.", "NOT_FOUND");
      }

      if (body.action === "APPROVE") {
        // Trừ đúng số thiếu trên tồn kho cửa hàng và cập nhật actual_received trên đơn kho
        for (const item of disc.items_json) {
          const qty = Number(item.missing_qty);
          if (!Number.isFinite(qty) || qty <= 0) continue;

          await client.query(
            `UPDATE store_shelf_inventory
             SET current_qty = GREATEST(0, current_qty - $3),
                 updated_at = NOW()
             WHERE store_id = $1 AND product_id = $2`,
            [disc.store_id, item.product_id, qty],
          );

          await client.query(
            `UPDATE warehouse_order_items
             SET actual_received_retail_qty = GREATEST(0, actual_received_retail_qty - $3)
             WHERE wh_order_id = $1 AND product_id = $2`,
            [orderId, item.product_id, qty],
          );
        }

        await client.query(
          `UPDATE warehouse_order_discrepancies
           SET status = 'APPROVED', reviewed_by = $2, review_note = $3, reviewed_at = NOW()
           WHERE id = $1`,
          [disc.id, reviewerId, body.review_note ?? null],
        );

        await client.query(
          `UPDATE warehouse_orders
           SET status = 'RECEIVED_OK',
               status_reason = $2
           WHERE id = $1`,
          [orderId, body.review_note ?? "Admin đã duyệt báo sai sót và trừ tồn kho tương ứng"],
        );
      } else {
        await client.query(
          `UPDATE warehouse_order_discrepancies
           SET status = 'REJECTED', reviewed_by = $2, review_note = $3, reviewed_at = NOW()
           WHERE id = $1`,
          [disc.id, reviewerId, body.review_note ?? null],
        );

        await client.query(
          `UPDATE warehouse_orders
           SET status = 'RECEIVED_OK',
               status_reason = $2
           WHERE id = $1`,
          [orderId, body.review_note ?? "Admin từ chối phiếu báo sai sót (giữ nguyên tồn kho)"],
        );
      }

      return { order_id: orderId, discrepancy_id: disc.id, action: body.action };
    });

    response.json(outcome);
  });
    const orderId = parse(uuidSchema, request.params.orderId);
    const body = parse(warehouseOrderStatusSchema, request.body);
    const order = await inTransaction(database, async (client) => {
      const current = await client.query<{ status: string }>(
        "SELECT status FROM warehouse_orders WHERE id = $1 FOR UPDATE",
        [orderId],
      );
      const currentStatus = current.rows[0]?.status;
      if (!currentStatus) {
        throw new HttpError(404, "Warehouse order not found", "NOT_FOUND");
      }
      const allowed = body.status === "REJECTED" || body.status === "CANCELLED"
        ? ["PENDING", "APPROVED"].includes(currentStatus)
        : currentStatus === (body.status === "APPROVED" ? "PENDING" : "APPROVED");
      if (!allowed) {
        throw new HttpError(409, "Invalid warehouse order status transition", "INVALID_STATUS_TRANSITION");
      }
      const updated = await client.query(
        "UPDATE warehouse_orders SET status = $2, status_reason = $3 WHERE id = $1 RETURNING *",
        [orderId, body.status, body.reason ?? null],
      );
      return updated.rows[0];
    });
    response.json(order);
  });

  router.get("/shortage-reports", async (request, response) => {
    const status = queryString(request.query.status);
    const result = await database.query(
      `SELECT report.*, store.store_code, store.store_name, reporter.username AS reported_by_username,
              order_row.po_code, COUNT(item.id)::INT AS item_count
       FROM shortage_reports AS report
       JOIN stores AS store ON store.id = report.store_id
       JOIN users AS reporter ON reporter.id = report.reported_by
       JOIN warehouse_orders AS order_row ON order_row.id = report.wh_order_id
       LEFT JOIN shortage_report_items AS item ON item.report_id = report.id
       WHERE ($1::TEXT IS NULL OR report.status = $1)
       GROUP BY report.id, store.store_code, store.store_name, reporter.username, order_row.po_code
       ORDER BY report.created_at DESC`,
      [status ?? null],
    );
    response.json(result.rows);
  });

  router.get("/shortage-reports/:reportId", async (request, response) => {
    const reportId = parse(uuidSchema, request.params.reportId);
    const report = await database.query(
      `SELECT report.*, store.store_code, store.store_name, reporter.username AS reported_by_username,
              order_row.po_code
       FROM shortage_reports AS report
       JOIN stores AS store ON store.id = report.store_id
       JOIN users AS reporter ON reporter.id = report.reported_by
       JOIN warehouse_orders AS order_row ON order_row.id = report.wh_order_id
       WHERE report.id = $1`,
      [reportId],
    );
    if (!report.rows[0]) throw new HttpError(404, "Shortage report not found", "NOT_FOUND");
    const items = await database.query(
      `SELECT detail.*, product.plu, product.name AS product_name
       FROM shortage_report_items AS detail
       JOIN products AS product ON product.id = detail.product_id
       WHERE detail.report_id = $1 ORDER BY product.plu`,
      [reportId],
    );
    response.json({ ...report.rows[0], items: items.rows });
  });

  router.patch("/shortage-reports/:reportId", async (request, response) => {
    const reportId = parse(uuidSchema, request.params.reportId);
    const body = parse(shortageUpdateSchema, request.body);
    const result = await database.query(
      `UPDATE shortage_reports SET status = $2, note = COALESCE($3, note),
         resolved_at = CASE WHEN $2 = 'RESOLVED' THEN NOW() ELSE NULL END
       WHERE id = $1 RETURNING *`,
      [reportId, body.status, body.note ?? null],
    );
    if (!result.rows[0]) throw new HttpError(404, "Shortage report not found", "NOT_FOUND");
    response.json(result.rows[0]);
  });

  router.get("/cv/models", async (_request, response) => {
    const result = await database.query("SELECT * FROM cv_models ORDER BY trained_at DESC");
    response.json(result.rows);
  });

  router.get("/cv/samples", async (request, response) => {
    const result = await database.query(
      `SELECT sample.*, product.plu, product.name AS product_name, account.username AS verified_by_username
       FROM cv_training_samples AS sample
       JOIN products AS product ON product.id = sample.product_id
       JOIN users AS account ON account.id = sample.verified_by
       ORDER BY sample.created_at DESC LIMIT 500`,
    );
    response.json(result.rows);
  });

  return router;
}

async function insertBarcodes(client: { query: Database["query"] }, productId: string, barcodes: string[]) {
  for (const [index, barcode] of barcodes.entries()) {
    await client.query(
      "INSERT INTO product_barcodes (product_id, barcode, is_primary) VALUES ($1, $2, $3)",
      [productId, barcode, index === 0],
    );
  }
}
