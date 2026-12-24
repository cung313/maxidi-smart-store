import { randomUUID } from "node:crypto";
import type { DbClient } from "./db";
import { HttpError } from "./errors";

export async function insertWarehouseOrder(
  client: DbClient,
  storeId: string,
  userId: string,
  items: Array<{ product_id: string; ordered_uom_qty: number }>,
  note: string | null,
) {
  const productIds = [...new Set(items.map((item) => item.product_id))].sort();
  if (!items.length || productIds.length !== items.length) {
    throw new HttpError(400, "Một sản phẩm không được xuất hiện nhiều lần trong đơn", "VALIDATION_ERROR");
  }
  const products = await client.query<{
    id: string; qty_per_uom: string; lead_time_days: number;
  }>(
    `SELECT product.id, COALESCE(NULLIF(product.qty_per_uom, 0), 1) AS qty_per_uom,
            CASE WHEN product.dispo_code = '19' THEN 4
                 ELSE COALESCE(dispo.lead_time_days, 2) END AS lead_time_days
     FROM products AS product
     JOIN dispo_groups AS dispo ON dispo.dispo_code = product.dispo_code
     WHERE product.id = ANY($1::UUID[]) AND product.is_active = TRUE
     ORDER BY product.id`,
    [productIds],
  );
  if (products.rowCount !== productIds.length) {
    throw new HttpError(400, "Một hoặc nhiều sản phẩm không tồn tại hoặc đã ngừng hoạt động", "INVALID_ORDER");
  }
  const productById = new Map(products.rows.map((product) => [product.id, product]));
  const leadTime = Math.max(...products.rows.map((product) => product.lead_time_days));
  const poCode = `PO-${Date.now()}-${randomUUID().slice(0, 8).toUpperCase()}`;
  const created = await client.query(
    `INSERT INTO warehouse_orders
       (po_code, store_id, created_by, status, order_date, expected_delivery_date, note)
       VALUES ($1, $2, $3, 'PENDING', CURRENT_DATE, CURRENT_DATE + $4::INTEGER, $5)
     RETURNING *`,
    [poCode, storeId, userId, leadTime, note],
  );
  const order = created.rows[0]!;
  for (const item of items) {
    const product = productById.get(item.product_id)!;
    await client.query(
      `INSERT INTO warehouse_order_items
         (wh_order_id, product_id, ordered_uom_qty, qty_per_uom_snapshot,
          expected_retail_qty, item_status)
       VALUES ($1, $2, $3, $4, $5, 'PENDING')`,
      [order.id, product.id, item.ordered_uom_qty, product.qty_per_uom, item.ordered_uom_qty * Number(product.qty_per_uom)],
    );
  }
  return order;
}
