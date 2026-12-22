import { Router } from "express";
import { z } from "zod";
import { requireAuth } from "./auth";
import type { Database } from "./db";
import { inTransaction } from "./db";
import { HttpError } from "./errors";
import { parse, uuidSchema } from "./validation";

const quantity = z.number().finite().min(0).max(1_000_000)
  .refine((value) => Math.abs(value * 100 - Math.round(value * 100)) < 0.000001,
    "Quantity supports at most two decimal places");
const plu = z.string().trim().min(1).max(20);
const common = {
  store_id: uuidSchema.optional(),
  note: z.string().trim().max(2000).optional(),
};
const monthlySchema = z.object({
  ...common,
  items: z.array(z.object({ plu, actual_qty: quantity })).min(1).max(200),
}).refine((value) => new Set(value.items.map((item) => item.plu)).size === value.items.length, {
  message: "Duplicate PLU",
});
const stoSchema = z.object({
  ...common,
  sto_number: z.string().trim().min(1).max(80),
  photo_base64: z.string().max(3_000_000).regex(
    /^data:image\/(png|jpeg|webp);base64,[A-Za-z0-9+/]+={0,2}$/,
  ).nullable().optional(),
  items: z.array(z.object({
    plu, expected_qty: quantity, actual_qty: quantity,
    reason: z.string().trim().max(2000).optional(),
  })).min(1).max(200),
}).refine((value) => new Set(value.items.map((item) => item.plu)).size === value.items.length, {
  message: "Duplicate PLU",
});

export function createInventoryCheckRouter(database: Database) {
  const router = Router();
  router.use(requireAuth(database));
  router.use((request, _response, next) => {
    if (request.principal?.role !== "ADMIN" && request.principal?.role !== "MS") {
      return next(new HttpError(403, "MS or administrator access required", "FORBIDDEN"));
    }
    return next();
  });

  function scope(principal: { role: string; storeId: string | null }, requested?: string) {
    if (principal.role === "ADMIN") return requested ?? null;
    if (requested && requested !== principal.storeId) throw new HttpError(403, "Store access denied", "FORBIDDEN");
    if (!principal.storeId) throw new HttpError(403, "Store account has no store", "FORBIDDEN");
    return principal.storeId;
  }

  router.get("/products", async (request, response) => {
    const requested = typeof request.query.store_id === "string" ? parse(uuidSchema, request.query.store_id) : undefined;
    const storeId = scope(request.principal!, requested);
    if (!storeId) throw new HttpError(400, "Choose a store", "VALIDATION_ERROR");
    const result = await database.query(
      `SELECT product.id, product.plu, product.name, product.uom, product.barcode,
              stock.current_qty AS book_qty
       FROM products AS product
       LEFT JOIN store_shelf_inventory AS stock ON stock.product_id = product.id AND stock.store_id = $1
       WHERE product.is_active = TRUE ORDER BY product.name`,
      [storeId],
    );
    response.json(result.rows);
  });

  router.get("/:kind", async (request, response) => {
    const requested = typeof request.query.store_id === "string" ? parse(uuidSchema, request.query.store_id) : undefined;
    const storeId = scope(request.principal!, requested);
    const monthly = parse(z.enum(["monthly", "sto"]), request.params.kind) === "monthly";
    const table = monthly ? "monthly_inventory_checks" : "sto_receipt_checks";
    const lines = monthly ? "monthly_inventory_check_items" : "sto_receipt_check_items";
    const extra = monthly ? "" : ", check_row.sto_number, check_row.status";
    const result = await database.query(
      `SELECT check_row.id, check_row.store_id, check_row.note, check_row.created_at,
              store.store_code, store.store_name, COUNT(item.id)::INT AS item_count${extra}
       FROM ${table} AS check_row JOIN stores AS store ON store.id = check_row.store_id
       LEFT JOIN ${lines} AS item ON item.check_id = check_row.id
       WHERE ($1::UUID IS NULL OR check_row.store_id = $1)
       GROUP BY check_row.id, store.store_code, store.store_name
       ORDER BY check_row.created_at DESC LIMIT 500`,
      [storeId],
    );
    response.json(result.rows);
  });

  router.get("/:kind/:id", async (request, response) => {
    const id = parse(uuidSchema, request.params.id);
    const storeId = scope(request.principal!);
    const monthly = parse(z.enum(["monthly", "sto"]), request.params.kind) === "monthly";
    const table = monthly ? "monthly_inventory_checks" : "sto_receipt_checks";
    const lines = monthly ? "monthly_inventory_check_items" : "sto_receipt_check_items";
    const header = await database.query(
      `SELECT check_row.*, store.store_code, store.store_name
       FROM ${table} AS check_row JOIN stores AS store ON store.id = check_row.store_id
       WHERE check_row.id = $1 AND ($2::UUID IS NULL OR check_row.store_id = $2)`,
      [id, storeId],
    );
    if (!header.rows[0]) throw new HttpError(404, "Inventory check not found", "NOT_FOUND");
    const items = await database.query(`SELECT * FROM ${lines} WHERE check_id = $1 ORDER BY plu`, [id]);
    response.json({ ...header.rows[0], items: items.rows });
  });

  router.post("/monthly", async (request, response) => {
    const body = parse(monthlySchema, request.body);
    const storeId = scope(request.principal!, body.store_id);
    if (!storeId) throw new HttpError(400, "Choose a store", "VALIDATION_ERROR");
    const header = await inTransaction(database, async (client) => {
      const store = await client.query("SELECT id FROM stores WHERE id = $1 AND is_active = TRUE FOR UPDATE", [storeId]);
      if (!store.rowCount) throw new HttpError(404, "Active store not found", "NOT_FOUND");
      const stocks = await client.query<{
        product_id: string; plu: string; name: string; uom: string; current_qty: string;
      }>(
        `SELECT product.id AS product_id, product.plu, product.name, product.uom, stock.current_qty
         FROM store_shelf_inventory AS stock JOIN products AS product ON product.id = stock.product_id
         WHERE stock.store_id = $1 AND product.plu = ANY($2::TEXT[]) AND product.is_active = TRUE
         ORDER BY product.id FOR UPDATE OF stock`,
        [storeId, body.items.map((item) => item.plu).sort()],
      );
      if (stocks.rows.length !== body.items.length) {
        throw new HttpError(400, "Một hoặc nhiều sản phẩm không có tồn sổ tại cửa hàng", "INVALID_PRODUCT");
      }
      const byPlu = new Map(stocks.rows.map((row) => [row.plu, row]));
      const result = await client.query(
        `INSERT INTO monthly_inventory_checks (store_id, note, created_by)
         VALUES ($1, $2, $3) RETURNING *`,
        [storeId, body.note ?? null, request.principal!.id],
      );
      for (const item of body.items) {
        const product = byPlu.get(item.plu)!;
        await client.query(
          `INSERT INTO monthly_inventory_check_items
           (check_id, product_id, plu, product_name, uom, book_qty, actual_qty)
           VALUES ($1, $2, $3, $4, $5, $6, $7)`,
          [result.rows[0].id, product.product_id, product.plu, product.name, product.uom, product.current_qty, item.actual_qty],
        );
      }
      return result.rows[0];
    });
    response.status(201).json(header);
  });

  router.post("/sto", async (request, response) => {
    const body = parse(stoSchema, request.body);
    const storeId = scope(request.principal!, body.store_id);
    if (!storeId) throw new HttpError(400, "Choose a store", "VALIDATION_ERROR");
    const header = await inTransaction(database, async (client) => {
      const store = await client.query("SELECT id FROM stores WHERE id = $1 AND is_active = TRUE FOR UPDATE", [storeId]);
      if (!store.rowCount) throw new HttpError(404, "Active store not found", "NOT_FOUND");
      const products = await client.query<{ plu: string; name: string; uom: string }>(
        "SELECT plu, name, uom FROM products WHERE plu = ANY($1::TEXT[]) AND is_active = TRUE ORDER BY plu",
        [body.items.map((item) => item.plu).sort()],
      );
      if (products.rows.length !== body.items.length) {
        throw new HttpError(400, "Một hoặc nhiều sản phẩm không hợp lệ", "INVALID_PRODUCT");
      }
      const byPlu = new Map(products.rows.map((row) => [row.plu, row]));
      const result = await client.query(
        `INSERT INTO sto_receipt_checks (sto_number, store_id, note, photo_base64, created_by)
         VALUES ($1, $2, $3, $4, $5) RETURNING *`,
        [body.sto_number, storeId, body.note ?? null, body.photo_base64 ?? null, request.principal!.id],
      );
      for (const item of body.items) {
        const product = byPlu.get(item.plu)!;
        await client.query(
          `INSERT INTO sto_receipt_check_items
           (check_id, plu, product_name, uom, expected_qty, actual_qty, reason)
           VALUES ($1, $2, $3, $4, $5, $6, $7)`,
          [result.rows[0].id, product.plu, product.name, product.uom,
            item.expected_qty, item.actual_qty, item.reason ?? null],
        );
      }
      return result.rows[0];
    });
    response.status(201).json(header);
  });
  return router;
}
