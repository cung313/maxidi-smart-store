import { randomUUID } from "node:crypto";
import { Router } from "express";
import { z } from "zod";
import type { Database } from "./db";
import { inTransaction } from "./db";
import { requireStoreRole } from "./auth";
import { HttpError } from "./errors";
import { parse, dateSchema, uuidSchema } from "./validation";
import { lockOpenStoreDay } from "./pos-services";

const issueItemSchema = z.object({
  plu: z.string().trim().min(1).max(20),
  qty: z.number().finite().positive().max(1_000_000)
    .refine((value) => Number.isInteger(value * 100), "qty supports at most two decimal places"),
});

const createIssueSchema = z.object({
  store_id: uuidSchema.optional(),
  issue_date: dateSchema.optional(),
  doc_no: z.string().trim().min(1).max(80).optional(),
  remarks: z.string().trim().min(1).max(2000),
  items: z.array(issueItemSchema).min(1).max(200),
}).refine(
  (value) => new Set(value.items.map((item) => item.plu)).size === value.items.length,
  "Each PLU may appear only once",
);

export function createGoodsIssueRouter(database: Database) {
  const router = Router();
  router.use((request, response, next) => {
    if (request.principal?.role === "ADMIN") return next();
    return requireStoreRole(request, response, next);
  });

  router.get("/", async (request, response) => {
    const principal = request.principal!;
    const requestedStoreId = typeof request.query.store_id === "string"
      ? parse(uuidSchema, request.query.store_id)
      : null;
    if (principal.role !== "ADMIN" && requestedStoreId &&
        requestedStoreId !== principal.storeId) {
      throw new HttpError(403, "Store accounts may only view their own write-offs", "FORBIDDEN");
    }
    const storeId = principal.role === "ADMIN" ? requestedStoreId : principal.storeId;
    const result = await database.query(
      `SELECT issue.*,
              store.store_code, store.store_name,
              COALESCE(lines.items, '[]'::JSON) AS items
       FROM goods_issues AS issue
       JOIN stores AS store ON store.id = issue.store_id
       LEFT JOIN LATERAL (
         SELECT json_agg(json_build_object(
           'id', line.id, 'plu', line.plu, 'product_name', line.product_name,
           'qty', line.qty, 'uom', line.uom, 'unit_cost', line.unit_cost,
           'line_total', line.line_total
         ) ORDER BY line.plu) AS items
         FROM goods_issue_items AS line
         WHERE line.issue_id = issue.id
       ) AS lines ON TRUE
       WHERE ($1::UUID IS NULL OR issue.store_id = $1)
       ORDER BY issue.issue_date DESC, issue.created_at DESC
       LIMIT 500`,
      [storeId],
    );
    response.json(result.rows);
  });

  router.post("/", async (request, response) => {
    const principal = request.principal!;
    const body = parse(createIssueSchema, request.body);
    const storeId = principal.role === "ADMIN" ? body.store_id : principal.storeId;
    if (!storeId) throw new HttpError(400, "store_id is required", "VALIDATION_ERROR");
    if (principal.role !== "ADMIN" && body.store_id && body.store_id !== storeId) {
      throw new HttpError(403, "Store accounts may only write off their own inventory", "FORBIDDEN");
    }
    const result = await inTransaction(database, async (client) => {
      await lockOpenStoreDay(client, storeId, body.issue_date ? new Date(`${body.issue_date}T12:00:00+07:00`) : undefined);
      const store = await client.query("SELECT id FROM stores WHERE id = $1 AND is_active = TRUE", [storeId]);
      if (!store.rowCount) throw new HttpError(404, "Active store not found", "NOT_FOUND");
      const requestedPlus = body.items.map((item) => item.plu).sort();
      const stocks = await client.query<{
        product_id: string;
        plu: string;
        name: string;
        uom: string;
        cost_price: string;
        current_qty: string;
      }>(
        `SELECT product.id AS product_id, product.plu, product.name, product.uom,
                product.cost_price, stock.current_qty
         FROM store_shelf_inventory AS stock
         JOIN products AS product ON product.id = stock.product_id
         WHERE stock.store_id = $1 AND product.plu = ANY($2::TEXT[])
         ORDER BY product.id FOR UPDATE OF stock, product`,
        [storeId, requestedPlus],
      );
      const byPlu = new Map(stocks.rows.map((item) => [item.plu, item]));
      let totalAmount = 0;
      for (const item of body.items) {
        const product = byPlu.get(item.plu);
        if (!product) throw new HttpError(404, `Product ${item.plu} is not stocked at this store`, "NOT_FOUND");
        if (Number(product.current_qty) < item.qty) {
          throw new HttpError(409, `Insufficient stock for PLU ${item.plu}`, "INSUFFICIENT_STOCK");
        }
        totalAmount += Math.round(Number(product.cost_price) * item.qty * 100) / 100;
      }
      const docNo = body.doc_no ?? `WI-${randomUUID().slice(0, 8).toUpperCase()}`;
      const header = await client.query(
        `INSERT INTO goods_issues
           (store_id, issue_date, doc_no, remarks, total_amount, created_by)
         VALUES ($1, COALESCE($2::DATE, (NOW() AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE), $3, $4, $5, $6)
         RETURNING *`,
        [storeId, body.issue_date ?? null, docNo, body.remarks, totalAmount, principal.id],
      );
      for (const item of body.items) {
        const product = byPlu.get(item.plu)!;
        const lineTotal = Math.round(Number(product.cost_price) * item.qty * 100) / 100;
        const updated = await client.query<{ current_qty: string }>(
          `UPDATE store_shelf_inventory
           SET current_qty = current_qty - $3, updated_at = NOW()
           WHERE store_id = $1 AND product_id = $2
           RETURNING current_qty`,
          [storeId, product.product_id, item.qty],
        );
        await client.query(
          `INSERT INTO goods_issue_items
             (issue_id, product_id, plu, product_name, qty, uom, unit_cost, line_total)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8)`,
          [
            header.rows[0].id, product.product_id, product.plu, product.name,
            item.qty, product.uom, product.cost_price, lineTotal,
          ],
        );
        await client.query(
          `INSERT INTO inventory_history
             (store_id, product_id, change_type, qty_change, qty_after, reference_id, note, created_by)
           VALUES ($1, $2, 'WASTE', $3, $4, $5, $6, $7)`,
          [
            storeId, product.product_id, -item.qty, updated.rows[0]!.current_qty,
            header.rows[0].id, body.remarks, principal.id,
          ],
        );
      }
      await client.query(
        `INSERT INTO store_cash_registers
           (register_date, store_id, pos_terminal, starting_drawer, opened_by)
         VALUES ($1, $2, 'MS', 0, $3)
         ON CONFLICT (store_id, register_date, pos_terminal) DO NOTHING`,
        [header.rows[0].issue_date, storeId, principal.id],
      );
      const register = await client.query<{ id: string }>(
        `SELECT id FROM store_cash_registers
        WHERE store_id = $1 AND register_date = $2 AND pos_terminal = 'MS' FOR UPDATE`,
        [storeId, header.rows[0].issue_date],
      );
      await client.query(
        `UPDATE store_cash_registers
         SET write_off_total = write_off_total + $2, updated_at = NOW()
         WHERE id = $1`,
        [register.rows[0]!.id, totalAmount],
      );
      return header.rows[0];
    });
    response.status(201).json(result);
  });

  return router;
}
