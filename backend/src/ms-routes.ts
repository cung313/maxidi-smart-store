import { Router } from "express";
import { z } from "zod";
import type { Database } from "./db";
import { inTransaction } from "./db";
import { requireMS } from "./auth";
import { HttpError } from "./errors";
import { createAiShelfAuditRouter } from "./ai-shelf-audit";
import { autoDeliverWarehouseOrders, calculateForecast, calculateWeightedEan, createSale, deliveryMigrationReady, receiveWarehouseOrder } from "./services";
import { dateSchema, parse, uuidSchema } from "./validation";
import { getRevenueMetrics } from "./sales-report-routes";
import { insertWarehouseOrder } from "./warehouse-order";

const saleSchema = z.object({
  payment_method: z.enum(["CASH", "VIETQR"]),
  items: z.array(z.object({
    product_id: uuidSchema,
    qty: z.number().finite().positive().max(1_000_000),
    scan_mode: z.enum(["BARCODE", "HID_SCANNER", "PLU", "WEIGHT_TAG", "CV_CAMERA"]),
  })).min(1).max(100),
});

const shelfUpdateSchema = z.object({
  min_qty: z.number().finite().nonnegative().optional(),
  max_qty: z.number().finite().positive().optional(),
  current_qty: z.number().finite().nonnegative().optional(),
  shelf_location: z.string().trim().max(50).nullable().optional(),
}).refine((value) => Object.keys(value).length > 0, "Provide at least one field");

const forecastSchema = z.object({
  product_ids: z.array(uuidSchema).max(500).optional(),
});

const warehouseOrderSchema = z.object({
  note: z.string().trim().max(4000).optional(),
  items: z.array(z.object({
    product_id: uuidSchema,
    ordered_uom_qty: z.number().int().positive().max(1_000_000),
  })).min(1).max(500),
});

const receiptSchema = z.object({
  note: z.string().trim().max(4000).optional(),
  evidence_image_url: z.string().url().max(4000).optional(),
  items: z.array(z.object({
    product_id: uuidSchema,
    received_qty: z.number().finite().nonnegative(),
    damaged_qty: z.number().finite().nonnegative().default(0),
    note: z.string().trim().max(2000).optional(),
  })).min(1).max(500),
});

const shelfAuditSchema = z.object({
  product_id: uuidSchema,
  counted_qty: z.number().finite().nonnegative(),
  confidence: z.number().finite().min(0).max(1).nullable().optional(),
  method: z.enum(["CV_CAMERA", "BARCODE", "MANUAL"]).default("MANUAL"),
  image_url: z.string().max(3_000_000).refine(
    (value) => value.startsWith("data:image/")
      ? /^data:image\/(png|jpeg|webp);base64,[A-Za-z0-9+/]+={0,2}$/.test(value)
      : z.string().url().safeParse(value).success,
    "Expected an image URL or base64 image data URI",
  ).nullable().optional(),
  detected_boxes_json: z.unknown().optional(),
  model_id: uuidSchema.nullable().optional(),
  sync_inventory: z.boolean().default(false),
});

function optionalString(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined;
}

function parseDateFilters(request: { query: Record<string, unknown> }) {
  const from = optionalString(request.query.from);
  const to = optionalString(request.query.to);
  if (from) parse(dateSchema, from);
  if (to) parse(dateSchema, to);
  return { from, to };
}

export function createMSRouter(database: Database) {
  const router = Router();
  router.use(createAiShelfAuditRouter(database));
  router.use(requireMS);

  router.get("/products/lookup", async (request, response) => {
    const code = optionalString(request.query.code)?.trim();
    if (!code || code.length > 64) throw new HttpError(400, "A product code is required", "VALIDATION_ERROR");
    const weighted = calculateWeightedEan(code);
    const lookupCode = weighted?.plu ?? code;
    const result = await database.query(
      `SELECT product.id, product.plu, product.name, product.dispo_code,
              product.uom, product.qty_per_uom, product.retail_unit, product.is_weighted,
              product.selling_price, COALESCE(barcode.barcode, product.barcode) AS barcode,
              stock.current_qty, stock.min_qty, stock.max_qty
       FROM products AS product
       LEFT JOIN product_barcodes AS barcode
         ON barcode.product_id = product.id AND barcode.barcode = $1
       LEFT JOIN store_shelf_inventory AS stock
         ON stock.product_id = product.id AND stock.store_id = $2
       WHERE product.is_active = TRUE
         AND (barcode.id IS NOT NULL OR product.barcode = $1 OR product.plu = $3)
       LIMIT 1`,
      [code, request.principal!.storeId, lookupCode],
    );
    const product = result.rows[0];
    if (!product) throw new HttpError(404, "Product not found", "NOT_FOUND");
    response.json({
      ...product,
      scanned_code: code,
      weighed_qty: weighted && product.barcode !== code ? weighted.qty : null,
      ...(weighted && product.barcode !== code ? { scan_mode: "WEIGHT_TAG" } : {}),
    });
  });

  router.get("/products", async (request, response) => {
    const search = optionalString(request.query.search)?.trim();
    const dispoCode = optionalString(request.query.dispo_code);
    const result = await database.query(
      `SELECT product.id, product.plu, product.name, product.dispo_code,
              product.uom, product.qty_per_uom, product.retail_unit, product.is_weighted,
              product.selling_price, COALESCE(barcode.barcode, product.barcode) AS barcode,
              stock.current_qty, stock.min_qty, stock.max_qty,
              dispo.lead_time_days,
              stock.shelf_location, status.fill_percent AS fill_percentage,
              status.status_color, status.in_transit_qty, status.suggested_uom_qty
       FROM products AS product
       JOIN dispo_groups AS dispo ON dispo.dispo_code = product.dispo_code
       LEFT JOIN store_shelf_inventory AS stock
         ON stock.product_id = product.id AND stock.store_id = $1
       LEFT JOIN v_store_shelf_status AS status
         ON status.product_id = product.id AND status.store_id = $1
       LEFT JOIN LATERAL (
         SELECT product_barcode.barcode
         FROM product_barcodes AS product_barcode
         WHERE product_barcode.product_id = product.id
         ORDER BY product_barcode.is_primary DESC, product_barcode.created_at
         LIMIT 1
       ) AS barcode ON TRUE
       WHERE product.is_active = TRUE
         AND ($2::TEXT IS NULL OR product.dispo_code = $2)
         AND ($3::TEXT IS NULL OR product.plu ILIKE '%' || $3 || '%'
              OR unaccent(LOWER(product.name)) LIKE unaccent(LOWER('%' || $3 || '%')))
       ORDER BY product.name LIMIT CASE WHEN $4::BOOLEAN THEN NULL ELSE 1000 END`,
      [request.principal!.storeId, dispoCode ?? null, search || null, request.query.all === "true"],
    );
    response.json(result.rows);
  });

  router.post("/sales", async (request, response) => {
    const body = parse(saleSchema, request.body);
    const sale = await createSale(database, {
      storeId: request.principal!.storeId!,
      userId: request.principal!.id,
      paymentMethod: body.payment_method,
      items: body.items.map((item) => ({
        productId: item.product_id,
        qty: item.qty,
        scanMode: item.scan_mode,
      })),
    });
    response.status(201).json(sale);
  });

  router.get("/sales", async (request, response) => {
    const { from, to } = parseDateFilters(request);
    const result = await database.query(
      `SELECT order_row.id, order_row.order_code, order_row.total_amount,
              order_row.payment_method, order_row.created_at,
              json_agg(json_build_object(
                'product_id', product.id, 'plu', product.plu, 'name', product.name,
                'qty_sold', item.qty_sold, 'unit_price', item.unit_price,
                'line_total', item.line_total, 'scan_mode', item.scan_mode
              ) ORDER BY product.name) AS items
       FROM sales_orders AS order_row
       JOIN sales_order_items AS item ON item.order_id = order_row.id
       JOIN products AS product ON product.id = item.product_id
       WHERE order_row.store_id = $1
         AND ($2::DATE IS NULL OR order_row.created_at >= $2::DATE)
         AND ($3::DATE IS NULL OR order_row.created_at < $3::DATE + INTERVAL '1 day')
       GROUP BY order_row.id ORDER BY order_row.created_at DESC LIMIT 500`,
      [request.principal!.storeId, from ?? null, to ?? null],
    );
    response.json(result.rows);
  });

  router.get("/revenue", async (request, response) => {
    const { from, to } = parseDateFilters(request);
    response.json(await getRevenueMetrics(database, from ?? null, to ?? null, request.principal!.storeId!));
  });

  router.get("/shelf", async (request, response) => {
    const dispoCode = optionalString(request.query.dispo_code);
    const color = optionalString(request.query.status_color)?.toUpperCase();
    const search = optionalString(request.query.search)?.trim();
    if (color && !["RED", "YELLOW", "GREEN"].includes(color)) {
      throw new HttpError(400, "status_color must be RED, YELLOW, or GREEN", "VALIDATION_ERROR");
    }
    const result = await database.query(
      `SELECT status.*, product.uom,
              COALESCE(NULLIF(product.qty_per_uom, 0), 1) AS qty_per_uom,
              product.dispo_code, product.selling_price,
              COALESCE(barcode.barcode, product.barcode) AS barcode,
              dispo.lead_time_days,
              status.fill_percent AS fill_percentage
       FROM v_store_shelf_status AS status
       JOIN products AS product ON product.id = status.product_id
       JOIN dispo_groups AS dispo ON dispo.dispo_code = product.dispo_code
       LEFT JOIN LATERAL (
         SELECT product_barcode.barcode
         FROM product_barcodes AS product_barcode
         WHERE product_barcode.product_id = product.id
         ORDER BY product_barcode.is_primary DESC, product_barcode.created_at
         LIMIT 1
       ) AS barcode ON TRUE
       WHERE status.store_id = $1
         AND ($2::TEXT IS NULL OR product.dispo_code = $2)
         AND ($3::TEXT IS NULL OR status.status_color = $3)
         AND ($4::TEXT IS NULL OR product.plu ILIKE '%' || $4 || '%'
              OR unaccent(LOWER(product.name)) LIKE unaccent(LOWER('%' || $4 || '%')))
       ORDER BY product.dispo_code, product.name`,
      [request.principal!.storeId, dispoCode ?? null, color ?? null, search || null],
    );
    response.json(result.rows);
  });

  router.patch("/shelf/:productId", async (request, response) => {
    const productId = parse(uuidSchema, request.params.productId);
    const body = parse(shelfUpdateSchema, request.body);
    const result = await inTransaction(database, async (client) => {
      const current = await client.query<{
        current_qty: string; min_qty: string; max_qty: string; shelf_location: string | null;
      }>(
        `SELECT current_qty, min_qty, max_qty, shelf_location
         FROM store_shelf_inventory
         WHERE store_id = $1 AND product_id = $2
         FOR UPDATE`,
        [request.principal!.storeId, productId],
      );
      const stock = current.rows[0];
      if (!stock) throw new HttpError(404, "Shelf inventory not found", "NOT_FOUND");
      const minQty = body.min_qty ?? Number(stock.min_qty);
      const maxQty = body.max_qty ?? Number(stock.max_qty);
      const currentQty = body.current_qty ?? Number(stock.current_qty);
      if (minQty > maxQty) throw new HttpError(400, "min_qty cannot exceed max_qty", "VALIDATION_ERROR");
      const updated = await client.query(
        `UPDATE store_shelf_inventory SET min_qty = $3, max_qty = $4, current_qty = $5,
           shelf_location = $6, updated_at = NOW()
         WHERE store_id = $1 AND product_id = $2 RETURNING *`,
        [
          request.principal!.storeId,
          productId,
          minQty,
          maxQty,
          currentQty,
          body.shelf_location === undefined ? stock.shelf_location : body.shelf_location,
        ],
      );
      if (body.current_qty !== undefined && body.current_qty !== Number(stock.current_qty)) {
        await client.query(
          `INSERT INTO inventory_history
             (store_id, product_id, change_type, qty_change, qty_after, note, created_by)
           VALUES ($1, $2, 'ADJUSTMENT', $3, $4, 'Shelf quantity adjusted', $5)`,
          [
            request.principal!.storeId,
            productId,
            body.current_qty - Number(stock.current_qty),
            body.current_qty,
            request.principal!.id,
          ],
        );
      }
      return updated.rows[0];
    });
    response.json(result);
  });

  router.get("/inventory-history", async (request, response) => {
    const productId = optionalString(request.query.product_id);
    if (productId) parse(uuidSchema, productId);
    const result = await database.query(
      `SELECT history.*, product.plu, product.name AS product_name, account.username AS created_by_username
       FROM inventory_history AS history
       JOIN products AS product ON product.id = history.product_id
       JOIN users AS account ON account.id = history.created_by
       WHERE history.store_id = $1 AND ($2::UUID IS NULL OR history.product_id = $2)
       ORDER BY history.created_at DESC LIMIT 1000`,
      [request.principal!.storeId, productId ?? null],
    );
    response.json(result.rows);
  });

  router.post("/forecast", async (request, response) => {
    const body = parse(forecastSchema, request.body ?? {});
    const deliveryReady = await deliveryMigrationReady(database);
    const result = await database.query<{
      store_id: string; product_id: string; plu: string; name: string; dispo_code: string; uom: string;
      current_qty: string; in_transit_qty: string; min_qty: string; max_qty: string;
      qty_per_uom: string; lead_time_days: number; avg_daily_sales: string;
    }>(
      `WITH sales AS (
         SELECT order_row.store_id, item.product_id, SUM(item.qty_sold) AS qty_sold
         FROM sales_order_items AS item
         JOIN sales_orders AS order_row ON order_row.id = item.order_id
         WHERE order_row.store_id = $1
           AND order_row.created_at >= NOW() - INTERVAL '30 days'
           AND ($2::UUID[] IS NULL OR item.product_id = ANY($2::UUID[]))
         GROUP BY order_row.store_id, item.product_id
       ),
       transit AS (
         SELECT wh_order.store_id, wh_item.product_id,
                SUM(GREATEST(wh_item.expected_retail_qty - wh_item.actual_received_retail_qty, 0)) AS in_transit_qty
         FROM warehouse_orders AS wh_order
         JOIN warehouse_order_items AS wh_item ON wh_item.wh_order_id = wh_order.id
         WHERE wh_order.store_id = $1
           AND wh_order.received_at IS NULL
           AND (wh_order.status IN ('SENT_TO_WH', 'IN_TRANSIT')
             OR ($3::BOOLEAN AND wh_order.status IN ('SHIPPING', 'DELIVERED')))
           AND ($2::UUID[] IS NULL OR wh_item.product_id = ANY($2::UUID[]))
         GROUP BY wh_order.store_id, wh_item.product_id
       )
       SELECT stock.store_id, product.id AS product_id, product.plu, product.name, product.uom,
              product.dispo_code,
              stock.current_qty, stock.min_qty, stock.max_qty,
              COALESCE(NULLIF(product.qty_per_uom, 0), 1) AS qty_per_uom,
              dispo.lead_time_days,
              COALESCE(sales.qty_sold / 30.0, 0)::NUMERIC(10,2) AS avg_daily_sales,
              COALESCE(transit.in_transit_qty, 0)::NUMERIC(12,2) AS in_transit_qty
       FROM store_shelf_inventory AS stock
       JOIN products AS product ON product.id = stock.product_id
       JOIN dispo_groups AS dispo ON dispo.dispo_code = product.dispo_code
       LEFT JOIN sales ON sales.store_id = stock.store_id AND sales.product_id = product.id
       LEFT JOIN transit ON transit.store_id = stock.store_id AND transit.product_id = product.id
       WHERE stock.store_id = $1 AND product.is_active = TRUE
         AND ($2::UUID[] IS NULL OR product.id = ANY($2::UUID[]))
       ORDER BY product.dispo_code, product.name`,
      [request.principal!.storeId, body.product_ids ?? null, deliveryReady],
    );
    const forecasts = result.rows.map((row) => {
      const values = {
        currentQty: Number(row.current_qty),
        inTransitQty: Number(row.in_transit_qty),
        minQty: Number(row.min_qty),
        maxQty: Number(row.max_qty),
        avgDailySales: Number(row.avg_daily_sales),
        leadTimeDays: row.lead_time_days,
        qtyPerUom: Number(row.qty_per_uom),
      };
      const projectedQty = values.currentQty + values.inTransitQty
        - values.avgDailySales * values.leadTimeDays;
      const forecast = calculateForecast(values);
      return {
        ...row,
        projected_qty_at_delivery: projectedQty,
        suggested_uom_qty: forecast.suggestedUomQty,
        status: forecast.suggestedUomQty > 0 ? "PENDING" : "DISMISSED",
      };
    });
    const saved = await inTransaction(database, async (client) => {
      if (forecasts.length === 0) return [];
      const inserted = await client.query(
        `WITH source AS (
           SELECT * FROM jsonb_to_recordset($1::JSONB) AS value(
             store_id UUID, product_id UUID, avg_daily_sales NUMERIC,
             current_qty NUMERIC, in_transit_qty NUMERIC,
             projected_qty_at_delivery NUMERIC, suggested_uom_qty INTEGER,
             status TEXT, plu TEXT, product_name TEXT, lead_time_days INTEGER,
             dispo_code TEXT, uom TEXT, min_qty NUMERIC, max_qty NUMERIC, qty_per_uom NUMERIC
           )
         ),
         saved AS (
           INSERT INTO replenishment_forecasts
             (store_id, product_id, avg_daily_sales, current_qty, in_transit_qty,
              projected_qty_at_delivery, suggested_uom_qty, status)
           SELECT store_id, product_id, avg_daily_sales, current_qty, in_transit_qty,
                  projected_qty_at_delivery, suggested_uom_qty, status
           FROM source
           RETURNING *
         )
         SELECT saved.*, source.plu, source.product_name, source.lead_time_days,
                source.dispo_code, source.uom, source.min_qty, source.max_qty, source.qty_per_uom
         FROM saved
         JOIN source USING (store_id, product_id)
         ORDER BY source.dispo_code, source.product_name`,
        [
          JSON.stringify(forecasts.map((forecast) => ({
            store_id: forecast.store_id,
            product_id: forecast.product_id,
            avg_daily_sales: forecast.avg_daily_sales,
            current_qty: forecast.current_qty,
            in_transit_qty: forecast.in_transit_qty,
            projected_qty_at_delivery: forecast.projected_qty_at_delivery,
            suggested_uom_qty: forecast.suggested_uom_qty,
            status: forecast.status,
            plu: forecast.plu,
            product_name: forecast.name,
            lead_time_days: forecast.lead_time_days,
            dispo_code: forecast.dispo_code,
            uom: forecast.uom,
            min_qty: forecast.min_qty,
            max_qty: forecast.max_qty,
            qty_per_uom: forecast.qty_per_uom,
          }))),
        ],
      );
      if (inserted.rows.length !== forecasts.length) {
        throw new Error("Forecast insert count did not match calculated products");
      }
      return inserted.rows;
    });
    response.json(saved);
  });

  router.post("/warehouse-orders", async (request, response) => {
    const parsed = warehouseOrderSchema.safeParse(request.body);
    if (!parsed.success) {
      throw new HttpError(400, "Đơn kho phải có sản phẩm hợp lệ và số lượng nguyên lớn hơn 0", "VALIDATION_ERROR");
    }
    const body = parsed.data;
    const productIds = [...new Set(body.items.map((item) => item.product_id))].sort();
    if (productIds.length !== body.items.length) {
      throw new HttpError(400, "Một sản phẩm không được xuất hiện nhiều lần trong đơn", "VALIDATION_ERROR");
    }
    const order = await inTransaction(database, async (client) => {
      return insertWarehouseOrder(client, request.principal!.storeId!, request.principal!.id, body.items, body.note ?? null);
    }).catch((error: unknown) => {
      if (error instanceof HttpError) throw error;
      if (error && typeof error === "object" && "code" in error && typeof error.code === "string") {
        const messages: Record<string, [number, string]> = {
          "23502": [400, "Thiếu thông tin bắt buộc của đơn kho"],
          "23503": [409, "Sản phẩm hoặc cửa hàng không còn hợp lệ"],
          "23505": [409, "Đơn kho hoặc sản phẩm trong đơn đã tồn tại"],
          "23514": [400, "Thông tin đơn kho không thỏa mãn quy định dữ liệu"],
          "22003": [400, "Số lượng đặt hàng vượt giới hạn cho phép"],
        };
        const failure = messages[error.code];
        if (failure) {
          console.error("Warehouse order SQL error", error);
          throw new HttpError(failure[0], failure[1], "INVALID_ORDER");
        }
      }
      throw error;
    });
    response.status(201).json(order);
  });

  router.get("/warehouse-orders", async (request, response) => {
    const status = optionalString(request.query.status);
    const deliveryReady = await autoDeliverWarehouseOrders(database, request.principal!.storeId);
    response.set("X-Maxidi-Delivery-Automation", deliveryReady ? "active" : "migration-required");
    if (!deliveryReady && status === "DELIVERED") {
      throw new HttpError(503, "Tự cập nhật trạng thái giao hàng chưa khả dụng: cần áp dụng migration 20261224_order_delivery_and_transfer_filters.sql", "MIGRATION_REQUIRED");
    }
    const result = await database.query(
      `SELECT order_row.*, COUNT(item.id)::INT AS item_count,
              SUM(item.expected_retail_qty)::NUMERIC(14,2) AS expected_retail_qty,
              SUM(item.actual_received_retail_qty)::NUMERIC(14,2) AS actual_received_retail_qty
       FROM warehouse_orders AS order_row
       LEFT JOIN warehouse_order_items AS item ON item.wh_order_id = order_row.id
       WHERE order_row.store_id = $1 AND ($2::TEXT IS NULL OR order_row.status = $2)
       GROUP BY order_row.id ORDER BY order_row.order_date DESC, order_row.id DESC`,
      [request.principal!.storeId, status ?? null],
    );
    response.json(result.rows);
  });

  router.get("/warehouse-orders/:orderId", async (request, response) => {
    const orderId = parse(uuidSchema, request.params.orderId);
    response.set("X-Maxidi-Delivery-Automation",
      await autoDeliverWarehouseOrders(database, request.principal!.storeId) ? "active" : "migration-required");
    const order = await database.query(
      `SELECT * FROM warehouse_orders WHERE id = $1 AND store_id = $2`,
      [orderId, request.principal!.storeId],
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

  router.post("/warehouse-orders/:orderId/cancel", async () => {
    throw new HttpError(403, "Chỉ ADMIN được hủy đơn kho", "FORBIDDEN");
  });

  router.post("/warehouse-orders/:orderId/receive", async (request, response) => {
    const orderId = parse(uuidSchema, request.params.orderId);
    const body = parse(receiptSchema, request.body);
    const uniqueIds = new Set(body.items.map((item) => item.product_id));
    if (uniqueIds.size !== body.items.length) {
      throw new HttpError(400, "Duplicate receipt lines are not allowed", "VALIDATION_ERROR");
    }
    const receipt = await receiveWarehouseOrder(database, {
      orderId,
      storeId: request.principal!.storeId!,
      userId: request.principal!.id,
      note: body.note,
      evidenceImageUrl: body.evidence_image_url,
      items: body.items.map((item) => ({
        productId: item.product_id,
        receivedQty: item.received_qty,
        damagedQty: item.damaged_qty,
        note: item.note,
      })),
    });
    response.json(receipt);
  });

  const discrepancySchema = z.object({
    note: z.string().trim().max(4000).optional(),
    evidence_image_url: z.string().url().max(4000).optional(),
    items: z.array(z.object({
      product_id: uuidSchema,
      missing_qty: z.number().finite().positive().max(1_000_000),
      note: z.string().trim().max(2000).optional(),
    })).min(1).max(500),
  });

  router.post("/warehouse-orders/:orderId/discrepancy", async (request, response) => {
    const orderId = parse(uuidSchema, request.params.orderId);
    const body = parse(discrepancySchema, request.body);
    const uniqueIds = new Set(body.items.map((item) => item.product_id));
    if (uniqueIds.size !== body.items.length) {
      throw new HttpError(400, "Không được báo trùng sản phẩm trong cùng một phiếu.", "VALIDATION_ERROR");
    }
    const storeId = request.principal!.storeId!;
    const userId = request.principal!.id;

    const created = await inTransaction(database, async (client) => {
      const orderRes = await client.query<{ status: string; store_id: string }>(
        "SELECT status, store_id FROM warehouse_orders WHERE id = $1 FOR UPDATE",
        [orderId],
      );
      const order = orderRes.rows[0];
      if (!order || order.store_id !== storeId) {
        throw new HttpError(404, "Warehouse order not found", "NOT_FOUND");
      }
      if (!["RECEIVED_OK", "DELIVERED"].includes(order.status)) {
        throw new HttpError(409, "Chỉ báo sai sót cho đơn đã nhận.", "INVALID_STATUS_TRANSITION");
      }

      const pendingRes = await client.query(
        "SELECT id FROM warehouse_order_discrepancies WHERE wh_order_id = $1 AND status = 'PENDING' LIMIT 1",
        [orderId],
      );
      if (pendingRes.rows[0]) {
        throw new HttpError(409, "Đơn này đang có phiếu sai sót chờ Admin duyệt.", "DUPLICATE_DISCREPANCY");
      }

      const lineRes = await client.query<{
        product_id: string;
        expected_retail_qty: string;
        actual_received_retail_qty: string | null;
        plu: string;
        product_name: string;
      }>(
        `SELECT line.product_id, line.expected_retail_qty, line.actual_received_retail_qty,
                p.plu, p.name AS product_name
         FROM warehouse_order_items AS line
         JOIN products AS p ON p.id = line.product_id
         WHERE line.wh_order_id = $1`,
        [orderId],
      );
      const lineByProduct = new Map(lineRes.rows.map((row) => [row.product_id, row]));

      const normalizedItems = body.items.map((item) => {
        const line = lineByProduct.get(item.product_id);
        if (!line) {
          throw new HttpError(400, "Sản phẩm không nằm trong đơn hàng.", "VALIDATION_ERROR");
        }
        const actualQty = line.actual_received_retail_qty == null ? 0 : Number(line.actual_received_retail_qty);
        const receivedSoFar = actualQty > 0 ? actualQty : Number(line.expected_retail_qty);
        if (item.missing_qty > receivedSoFar) {
          throw new HttpError(
            400,
            `Số lượng báo thiếu của ${line.plu} (${item.missing_qty}) vượt quá số đã nhận (${receivedSoFar}).`,
            "VALIDATION_ERROR",
          );
        }
        return {
          product_id: item.product_id,
          plu: line.plu,
          product_name: line.product_name,
          missing_qty: item.missing_qty,
          note: item.note ?? null,
        };
      });

      const inserted = await client.query(
        `INSERT INTO warehouse_order_discrepancies
           (wh_order_id, store_id, status, note, evidence_image_url, items_json, reported_by)
         VALUES ($1, $2, 'PENDING', $3, $4, $5::jsonb, $6)
         RETURNING *`,
        [
          orderId,
          storeId,
          body.note ?? null,
          body.evidence_image_url ?? null,
          JSON.stringify(normalizedItems),
          userId,
        ],
      );

      await client.query(
        "UPDATE warehouse_orders SET status = 'RECEIVED_ISSUE', status_reason = $2 WHERE id = $1",
        [orderId, body.note ?? "Cửa hàng báo thiếu/hư hỏng, chờ Admin duyệt"],
      );

      return inserted.rows[0];
    });

    response.status(201).json(created);
  });

  router.get("/shortage-reports", async (request, response) => {
    const result = await database.query(
      `SELECT report.*, order_row.po_code, COUNT(item.id)::INT AS item_count
       FROM shortage_reports AS report
       JOIN warehouse_orders AS order_row ON order_row.id = report.wh_order_id
       LEFT JOIN shortage_report_items AS item ON item.report_id = report.id
       WHERE report.store_id = $1
       GROUP BY report.id, order_row.po_code ORDER BY report.created_at DESC`,
      [request.principal!.storeId],
    );
    response.json(result.rows);
  });

  router.post("/shelf-audit/analyze", async (request, response) => {
    const body = parse(shelfAuditSchema, request.body);
    if (!body.image_url && body.method === "CV_CAMERA") {
      throw new HttpError(400, "Provide an image URL or base64 image data URI", "VALIDATION_ERROR");
    }
    let expectedQty = 0;
    const audit = await inTransaction(database, async (client) => {
      const product = await client.query("SELECT id FROM products WHERE id = $1 AND is_active = TRUE", [body.product_id]);
      if (!product.rowCount) throw new HttpError(404, "Product not found", "NOT_FOUND");
      if (body.model_id) {
        const model = await client.query("SELECT id FROM cv_models WHERE id = $1", [body.model_id]);
        if (!model.rowCount) throw new HttpError(404, "CV model not found", "NOT_FOUND");
      }
      if (body.sync_inventory) {
        await client.query(
          `INSERT INTO store_shelf_inventory (store_id, product_id, current_qty)
           VALUES ($1, $2, 0) ON CONFLICT (store_id, product_id) DO NOTHING`,
          [request.principal!.storeId, body.product_id],
        );
      }
      const current = await client.query<{ current_qty: string }>(
        `SELECT current_qty FROM store_shelf_inventory
         WHERE store_id = $1 AND product_id = $2 FOR UPDATE`,
        [request.principal!.storeId, body.product_id],
      );
      expectedQty = Number(current.rows[0]?.current_qty ?? 0);
      if (body.sync_inventory) {
        const stock = await client.query<{ current_qty: string }>(
          `UPDATE store_shelf_inventory SET current_qty = $3, updated_at = NOW()
           WHERE store_id = $1 AND product_id = $2
           RETURNING current_qty`,
          [request.principal!.storeId, body.product_id, body.counted_qty],
        );
        await client.query(
          `INSERT INTO inventory_history
             (store_id, product_id, change_type, qty_change, qty_after, note, created_by)
           VALUES ($1, $2, 'SHELF_AUDIT', $3, $4, 'Shelf audit inventory sync', $5)`,
          [
            request.principal!.storeId,
            body.product_id,
            body.counted_qty - expectedQty,
            stock.rows[0]!.current_qty,
            request.principal!.id,
          ],
        );
      }
      const inserted = await client.query(
        `INSERT INTO shelf_audit_logs
           (store_id, product_id, model_id, counted_qty, confidence,
            detected_boxes_json, method, image_url, created_by)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)
         RETURNING *`,
        [
          request.principal!.storeId,
          body.product_id,
          body.model_id ?? null,
          body.counted_qty,
          body.confidence ?? null,
          body.detected_boxes_json === undefined ? null : JSON.stringify(body.detected_boxes_json),
          body.method,
          body.image_url ?? null,
          request.principal!.id,
        ],
      );
      return inserted.rows[0];
    });
    response.status(201).json({
      ...audit,
      expected_qty: expectedQty,
      analysis_source: "client-provided-count",
      message: "No server-side vision inference was run; the supplied count was recorded.",
    });
  });

  router.get("/shelf-audit", async (request, response) => {
    const productId = optionalString(request.query.product_id);
    if (productId) parse(uuidSchema, productId);
    const result = await database.query(
      `SELECT audit.*, product.plu, product.name AS product_name, model.model_name, model.version
       FROM shelf_audit_logs AS audit
       JOIN products AS product ON product.id = audit.product_id
       LEFT JOIN cv_models AS model ON model.id = audit.model_id
       WHERE audit.store_id = $1 AND ($2::UUID IS NULL OR audit.product_id = $2)
       ORDER BY audit.created_at DESC LIMIT 500`,
      [request.principal!.storeId, productId ?? null],
    );
    response.json(result.rows);
  });

  router.get("/cv/models", async (_request, response) => {
    const result = await database.query("SELECT * FROM cv_models ORDER BY trained_at DESC");
    response.json(result.rows);
  });

  return router;
}
