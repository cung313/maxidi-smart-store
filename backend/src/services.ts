import { randomUUID } from "node:crypto";
import type { Database, DbClient } from "./db";
import { inTransaction } from "./db";
import { HttpError } from "./errors";
import { lockOpenStoreDay } from "./pos-services";

export interface SaleLineInput {
  productId: string;
  qty: number;
  scanMode: "BARCODE" | "HID_SCANNER" | "PLU" | "WEIGHT_TAG" | "CV_CAMERA";
}

export async function createSale(
  database: Database,
  input: { storeId: string; userId: string; paymentMethod: "CASH" | "VIETQR"; items: SaleLineInput[] },
) {
  return inTransaction(database, async (client) => {
    await lockOpenStoreDay(client, input.storeId);
    const productIds = [...new Set(input.items.map((item) => item.productId))].sort();
    const inventory = await client.query<{
      product_id: string; current_qty: string; selling_price: string;
    }>(
      `SELECT stock.product_id, stock.current_qty, product.selling_price
       FROM store_shelf_inventory AS stock
       JOIN products AS product ON product.id = stock.product_id
       WHERE stock.store_id = $1 AND stock.product_id = ANY($2::UUID[])
       ORDER BY stock.product_id
       FOR UPDATE OF stock`,
      [input.storeId, productIds],
    );
    const stockByProduct = new Map(inventory.rows.map((row) => [row.product_id, row]));
    const quantities = new Map<string, number>();
    for (const item of input.items) quantities.set(item.productId, (quantities.get(item.productId) ?? 0) + item.qty);
    for (const productId of quantities.keys()) {
      const stock = stockByProduct.get(productId);
      if (!stock) throw new HttpError(409, "Product is not stocked at this store", "INSUFFICIENT_STOCK");
    }

    const items = input.items.map((item) => {
      const stock = stockByProduct.get(item.productId)!;
      const unitPrice = Number(stock.selling_price);
      return { ...item, unitPrice, lineTotal: Number((unitPrice * item.qty).toFixed(2)) };
    });
    const total = Number(items.reduce((sum, item) => sum + item.lineTotal, 0).toFixed(2));
    const orderCode = `POS-${Date.now()}-${randomUUID().slice(0, 8).toUpperCase()}`;
    const order = await client.query<{ id: string; order_code: string; total_amount: string; created_at: Date }>(
      `INSERT INTO sales_orders (order_code, store_id, created_by, total_amount, payment_method)
       VALUES ($1, $2, $3, $4, $5)
       RETURNING id, order_code, total_amount, created_at`,
      [orderCode, input.storeId, input.userId, total, input.paymentMethod],
    );
    const createdOrder = order.rows[0]!;
    for (const item of items) {
      await client.query(
        `INSERT INTO sales_order_items (order_id, product_id, qty_sold, unit_price, line_total, scan_mode)
         VALUES ($1, $2, $3, $4, $5, $6)`,
        [createdOrder.id, item.productId, item.qty, item.unitPrice, item.lineTotal, item.scanMode],
      );
    }
    for (const [productId, qty] of quantities) {
      const update = await client.query<{ current_qty: string }>(
        `UPDATE store_shelf_inventory
         SET current_qty = current_qty - $3, updated_at = NOW()
         WHERE store_id = $1 AND product_id = $2
         RETURNING current_qty`,
        [input.storeId, productId, qty],
      );
      await client.query(
        `INSERT INTO inventory_history
           (store_id, product_id, change_type, qty_change, qty_after, reference_id, note, created_by)
         VALUES ($1, $2, 'SALE_POS', $3, $4, $5, $6, $7)`,
        [input.storeId, productId, -qty, update.rows[0]!.current_qty, createdOrder.id, "POS sale", input.userId],
      );
    }
    return { ...createdOrder, total_amount: total, items };
  });
}

export interface ForecastInput {
  currentQty: number;
  inTransitQty: number;
  minQty: number;
  maxQty: number;
  avgDailySales: number;
  leadTimeDays: number;
  qtyPerUom: number;
}

export function calculateForecast(input: ForecastInput) {
  const projectedQty = input.currentQty + input.inTransitQty - input.avgDailySales * input.leadTimeDays;
  const suggestedUomQty = projectedQty <= input.minQty
    ? Math.ceil(Math.max(0, input.maxQty - projectedQty) / input.qtyPerUom)
    : 0;
  return { projectedQty: Number(projectedQty.toFixed(2)), suggestedUomQty };
}

export function calculateWeightedEan(code: string): { plu: string; qty: number } | null {
  if (!/^[2][0-9]\d{11}$/.test(code)) return null;
  const checkDigit = Number(code[12]);
  const sum = [...code.slice(0, 12)].reduce((total, digit, index) => {
    const positionFromRight = 12 - index;
    return total + Number(digit) * (positionFromRight % 2 === 0 ? 3 : 1);
  }, 0);
  if ((10 - (sum % 10)) % 10 !== checkDigit) return null;
  return { plu: code.slice(2, 7), qty: Number(code.slice(7, 12)) / 1000 };
}

export async function lockWarehouseOrder(client: DbClient, storeId: string, orderId: string) {
  const order = await client.query<{
    id: string; po_code: string; status: string; store_id: string; received_at: Date | null;
  }>(
    `SELECT id, po_code, status, store_id, received_at
     FROM warehouse_orders
     WHERE id = $1 AND store_id = $2
     FOR UPDATE`,
    [orderId, storeId],
  );
  if (!order.rows[0]) throw new HttpError(404, "Warehouse order not found", "NOT_FOUND");
  if (!["SENT_TO_WH", "IN_TRANSIT", "SHIPPING", "DELIVERED", "RECEIVED_OK", "RECEIVED_ISSUE"].includes(order.rows[0].status)) {
    throw new HttpError(409, "Đơn hàng chưa giao hoặc đã bị hủy nên chưa thể kiểm nhận/báo sai sót", "INVALID_ORDER_STATE");
  }
  if (order.rows[0].status === "DELIVERED" && !await deliveryMigrationReady(client)) {
    throw new HttpError(409, "Delivered order requires migration and legacy receipt review", "MIGRATION_REQUIRED");
  }
  return order.rows[0];
}

let deliveryMigrationWarningLogged = false;

export async function deliveryMigrationReady(database: Pick<Database, "query">): Promise<boolean> {
  const migration = await database.query<{ ready: boolean }>(
    `SELECT EXISTS (
       SELECT 1 FROM pg_constraint AS constraint_row
       JOIN pg_attribute AS column_row
         ON column_row.attrelid = constraint_row.conrelid
        AND column_row.attname = 'delivered_at' AND NOT column_row.attisdropped
        AND column_row.atttypid = 'timestamptz'::regtype
       WHERE constraint_row.conrelid = to_regclass('warehouse_orders')
         AND constraint_row.conname = 'warehouse_orders_status_check'
         AND obj_description(constraint_row.oid, 'pg_constraint') = 'maxidi:warehouse_delivery_v1'
     ) AS ready`,
  );
  return migration.rows[0]?.ready === true;
}

export async function autoDeliverWarehouseOrders(database: Pick<Database, "query">, storeId?: string | null): Promise<boolean> {
  if (!await deliveryMigrationReady(database)) {
    if (!deliveryMigrationWarningLogged) {
      console.warn("Warehouse automatic delivery disabled: migration 20261224_order_delivery_and_transfer_filters.sql is required");
      deliveryMigrationWarningLogged = true;
    }
    return false;
  }
  deliveryMigrationWarningLogged = false;
  // Tự động chuyển các đơn đã giao hoặc hết ngày giao dự kiến (giờ VN) sang RECEIVED_OK
  // và cộng tồn kho nguyên tử đúng 1 lần (chống cộng đúp kể cả khi nhiều request chạy song song).
  await database.query(
    `WITH updated_orders AS (
       UPDATE warehouse_orders
       SET status = 'RECEIVED_OK',
           delivered_at = COALESCE(
             delivered_at,
             ((expected_delivery_date + 1)::timestamp AT TIME ZONE 'Asia/Ho_Chi_Minh') - INTERVAL '1 microsecond'
           ),
           received_at = COALESCE(received_at, NOW()),
           note = CASE
             WHEN note IS NULL OR btrim(note) = '' THEN 'Tự động nhập kho khi hết ngày giao dự kiến'
             ELSE note
           END
       WHERE status IN ('PENDING', 'SENT_TO_WH', 'IN_TRANSIT', 'SHIPPING', 'DELIVERED')
         AND received_at IS NULL
         AND (
           status = 'DELIVERED'
           OR expected_delivery_date < (NOW() AT TIME ZONE 'Asia/Ho_Chi_Minh')::date
         )
         AND ($1::uuid IS NULL OR store_id = $1)
       RETURNING id, store_id, created_by, po_code
     ),
     order_deltas AS (
       SELECT
         o.id AS wh_order_id,
         o.store_id,
         o.created_by,
         o.po_code,
         i.id AS item_id,
         i.product_id,
         GREATEST(i.expected_retail_qty - i.actual_received_retail_qty, 0) AS delta_qty
       FROM updated_orders AS o
       JOIN warehouse_order_items AS i ON i.wh_order_id = o.id
     ),
     updated_items AS (
       UPDATE warehouse_order_items AS i
       SET actual_received_retail_qty = i.expected_retail_qty,
           item_status = 'MATCHED'
       FROM order_deltas AS d
       WHERE i.id = d.item_id
       RETURNING i.id
     ),
     product_deltas AS (
       SELECT store_id, product_id, SUM(delta_qty) AS total_delta
       FROM order_deltas
       WHERE delta_qty > 0
       GROUP BY store_id, product_id
     ),
     upserted_stock AS (
       INSERT INTO store_shelf_inventory (store_id, product_id, current_qty)
       SELECT store_id, product_id, total_delta
       FROM product_deltas
       ON CONFLICT (store_id, product_id) DO UPDATE
         SET current_qty = store_shelf_inventory.current_qty + EXCLUDED.current_qty,
             updated_at = NOW()
       RETURNING store_id, product_id, current_qty
     )
     INSERT INTO inventory_history
       (store_id, product_id, change_type, qty_change, qty_after, reference_id, note, created_by)
     SELECT
       d.store_id,
       d.product_id,
       'WH_RECEIVE',
       d.delta_qty,
       s.current_qty,
       d.wh_order_id,
       'Tự động cộng tồn kho đơn ' || d.po_code,
       d.created_by
     FROM order_deltas AS d
     JOIN upserted_stock AS s
       ON s.store_id = d.store_id AND s.product_id = d.product_id
     WHERE d.delta_qty > 0`,
    [storeId ?? null],
  );
  return true;
}

export async function receiveWarehouseOrder(
  database: Database,
  input: {
    orderId: string;
    storeId: string;
    userId: string;
    note?: string;
    evidenceImageUrl?: string;
    items: Array<{ productId: string; receivedQty: number; damagedQty: number; note?: string }>;
  },
) {
  return inTransaction(database, async (client) => {
    const order = await lockWarehouseOrder(client, input.storeId, input.orderId);
    const orderItems = await client.query<{
      id: string; product_id: string; expected_retail_qty: string; actual_received_retail_qty: string;
    }>(
      `SELECT id, product_id, expected_retail_qty, actual_received_retail_qty
       FROM warehouse_order_items WHERE wh_order_id = $1
       ORDER BY product_id FOR UPDATE`,
      [order.id],
    );
    const prevHistory = await client.query<{ product_id: string; prev_good_qty: string }>(
      `SELECT product_id, COALESCE(SUM(qty_change), 0)::TEXT AS prev_good_qty
       FROM inventory_history
       WHERE reference_id = $1 AND change_type = 'WH_RECEIVE'
       GROUP BY product_id`,
      [order.id],
    );
    const prevGoodByProduct = new Map(
      prevHistory.rows.map((row) => [row.product_id, Number(row.prev_good_qty)]),
    );
    const received = new Map(input.items.map((item) => [item.productId, item]));
    if (received.size !== orderItems.rowCount || orderItems.rows.some((item) => !received.has(item.product_id))) {
      throw new HttpError(400, "Provide one receipt result for every order line", "INVALID_RECEIPT");
    }
    const discrepancies: Array<{ productId: string; expected: number; actual: number; missing: number; reason: string }> = [];
    for (const line of orderItems.rows) {
      const receipt = received.get(line.product_id)!;
      const expected = Number(line.expected_retail_qty);
      const totalReceived = receipt.receivedQty + receipt.damagedQty;
      if (totalReceived > expected) {
        throw new HttpError(400, "Received quantity cannot exceed the expected quantity", "INVALID_RECEIPT");
      }
      const missing = Math.max(0, expected - totalReceived);
      if (receipt.damagedQty > 0) {
        discrepancies.push({
          productId: line.product_id,
          expected,
          actual: receipt.damagedQty,
          missing: receipt.damagedQty,
          reason: "DAMAGED",
        });
      }
      if (missing > 0) {
        discrepancies.push({
          productId: line.product_id,
          expected,
          actual: receipt.receivedQty,
          missing,
          reason: "MISSING_ON_TRUCK",
        });
      }
      await client.query(
        `UPDATE warehouse_order_items
         SET actual_received_retail_qty = $2,
             item_status = CASE
               WHEN $2 = expected_retail_qty AND $3 = 0 THEN 'MATCHED'
               ELSE 'SHORTAGE'
             END
         WHERE id = $1`,
        [line.id, totalReceived, receipt.damagedQty],
      );
      // Chỉ cộng/trừ phần chênh lệch (delta) so với số lượng đã cộng tồn kho trước đó.
      const prevGood = prevGoodByProduct.get(line.product_id) ?? 0;
      const deltaQty = Number((receipt.receivedQty - prevGood).toFixed(4));
      if (deltaQty !== 0) {
        await client.query(
          `INSERT INTO store_shelf_inventory (store_id, product_id, current_qty)
           VALUES ($1, $2, 0)
           ON CONFLICT (store_id, product_id) DO NOTHING`,
          [input.storeId, line.product_id],
        );
        await client.query(
          `SELECT current_qty FROM store_shelf_inventory
           WHERE store_id = $1 AND product_id = $2 FOR UPDATE`,
          [input.storeId, line.product_id],
        );
        const stock = await client.query<{ current_qty: string }>(
          `UPDATE store_shelf_inventory
           SET current_qty = current_qty + $3, updated_at = NOW()
           WHERE store_id = $1 AND product_id = $2
           RETURNING current_qty`,
          [input.storeId, line.product_id, deltaQty],
        );
        await client.query(
          `INSERT INTO inventory_history
             (store_id, product_id, change_type, qty_change, qty_after, reference_id, note, created_by)
           VALUES ($1, $2, 'WH_RECEIVE', $3, $4, $5, $6, $7)`,
          [
            input.storeId,
            line.product_id,
            deltaQty,
            stock.rows[0]!.current_qty,
            order.id,
            receipt.note ?? input.note ?? (prevGood > 0 ? "Điều chỉnh kiểm nhận sai sót" : "Warehouse receipt"),
            input.userId,
          ],
        );
      }
    }
    const status = discrepancies.length > 0 ? "RECEIVED_ISSUE" : "RECEIVED_OK";
    await client.query(
      "UPDATE warehouse_orders SET status = $2, received_at = COALESCE(received_at, NOW()), note = COALESCE($3, note) WHERE id = $1",
      [order.id, status, input.note],
    );
    let reportId: string | null = null;
    if (discrepancies.length) {
      const report = await client.query<{ id: string }>(
        `INSERT INTO shortage_reports
           (report_code, wh_order_id, store_id, reported_by, status, note, evidence_image_url)
         VALUES ($1, $2, $3, $4, 'OPEN', $5, $6)
         RETURNING id`,
        [
          `SR-${Date.now()}-${randomUUID().slice(0, 8).toUpperCase()}`,
          order.id,
          input.storeId,
          input.userId,
          input.note ?? null,
          input.evidenceImageUrl ?? null,
        ],
      );
      reportId = report.rows[0]!.id;
      for (const discrepancy of discrepancies) {
        await client.query(
          `INSERT INTO shortage_report_items
             (report_id, product_id, expected_qty, actual_qty, missing_qty, reason)
           VALUES ($1, $2, $3, $4, $5, $6)`,
          [reportId, discrepancy.productId, discrepancy.expected, discrepancy.actual, discrepancy.missing, discrepancy.reason],
        );
      }
    }
    return { orderId: order.id, status, shortageReportId: reportId };
  });
}
