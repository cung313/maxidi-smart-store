import { Router } from "express";
import { z } from "zod";
import type { Database } from "./db";
import { inTransaction } from "./db";
import { requireAdmin } from "./auth";
import { HttpError } from "./errors";
import { parse, uuidSchema } from "./validation";

const createStoreSchema = z.object({
  store_code: z.string().trim().min(1).max(20),
  store_name: z.string().trim().min(1).max(200),
  address: z.string().trim().max(2000).nullable().optional(),
  latitude: z.number().finite().min(-90).max(90).nullable().optional(),
  longitude: z.number().finite().min(-180).max(180).nullable().optional(),
  region: z.string().trim().max(100).nullable().optional(),
  is_warehouse: z.boolean().default(false),
});

const updateStoreSchema = createStoreSchema.partial().extend({
  is_active: z.boolean().optional(),
});

function haversineKm(fromLat: number, fromLng: number, toLat: number, toLng: number) {
  const radians = (degrees: number) => degrees * Math.PI / 180;
  const latDelta = radians(toLat - fromLat);
  const lngDelta = radians(toLng - fromLng);
  const value = Math.sin(latDelta / 2) ** 2
    + Math.cos(radians(fromLat)) * Math.cos(radians(toLat)) * Math.sin(lngDelta / 2) ** 2;
  return 6371 * 2 * Math.atan2(Math.sqrt(value), Math.sqrt(1 - value));
}

type StoreMapRow = {
  id: string;
  store_code: string;
  store_name: string;
  address: string | null;
  latitude: string | null;
  longitude: string | null;
  region: string | null;
  is_warehouse: boolean;
  is_active: boolean;
  low_stock_count: number;
  top_shortage_plus: unknown;
  requested_plu: string | null;
  plu_stock_qty: string;
  plu_min_qty: string;
  plu_short: boolean;
  latest_sales: string | null;
  latest_sales_date: string | null;
};

export function createStoreRouter(database: Database) {
  const router = Router();

  router.get("/:storeId/inventory", async (request, response) => {
    const principal = request.principal!;
    const storeId = parse(uuidSchema, request.params.storeId);
    if (principal.role !== "ADMIN" &&
        (principal.role !== "MS" || principal.storeId !== storeId)) {
      throw new HttpError(403, "Store account access is limited to its own inventory", "FORBIDDEN");
    }
    const search = typeof request.query.search === "string" ? request.query.search.trim() : "";
    if (search.length > 64) throw new HttpError(400, "Search is too long", "VALIDATION_ERROR");
    const result = await database.query(
      `SELECT product.id AS product_id, product.plu, product.name, product.uom,
              stock.current_qty, stock.min_qty, product.selling_price
       FROM store_shelf_inventory AS stock
       JOIN products AS product ON product.id = stock.product_id
       WHERE stock.store_id = $1 AND stock.current_qty > 0
         AND product.is_active = TRUE
         AND ($2::TEXT = '' OR product.plu ILIKE '%' || $2 || '%'
              OR product.name ILIKE '%' || $2 || '%')
       ORDER BY product.name`,
      [storeId, search],
    );
    response.json(result.rows);
  });

  router.get("/map", async (request, response) => {
    const plu = typeof request.query.plu === "string" ? request.query.plu.trim() : "";
    if (plu.length > 20) throw new HttpError(400, "plu is too long", "VALIDATION_ERROR");
    const requestedFromStore = typeof request.query.from_store_id === "string"
      ? parse(uuidSchema, request.query.from_store_id)
      : null;
    if (request.principal?.role !== "ADMIN" && requestedFromStore &&
        requestedFromStore !== request.principal?.storeId) {
      throw new HttpError(403, "Store accounts may only view distance from their own store", "FORBIDDEN");
    }
    const fromStoreId = request.principal?.role === "ADMIN"
      ? requestedFromStore
      : request.principal?.storeId ?? null;
    const result = await database.query<StoreMapRow>(
      `SELECT store.id, store.store_code, store.store_name, store.address,
              store.latitude, store.longitude, store.region, store.is_warehouse,
              store.is_active,
              latest_sales.amount AS latest_sales, latest_sales.register_date AS latest_sales_date,
              COALESCE(shortages.low_stock_count, 0)::INT AS low_stock_count,
              COALESCE(shortages.top_shortage_plus, '[]'::JSON) AS top_shortage_plus,
              chosen.plu AS requested_plu,
              COALESCE(target_stock.current_qty, 0)::NUMERIC(14,2) AS plu_stock_qty,
              COALESCE(target_stock.min_qty, 0)::NUMERIC(14,2) AS plu_min_qty,
              CASE WHEN chosen.id IS NULL THEN FALSE
                   ELSE target_stock.id IS NULL OR target_stock.current_qty < target_stock.min_qty END
                AS plu_short
       FROM stores AS store
       LEFT JOIN LATERAL (
         SELECT days.register_date,
                COALESCE(reg.sales, 0) + CASE WHEN reg.imported THEN 0 ELSE COALESCE(legacy.sales, 0) END
                  - COALESCE(issues.amount, reg.write_off, 0) - COALESCE(refunds.amount, 0) AS amount
         FROM (
           SELECT register_date FROM store_cash_registers
           WHERE store_id = store.id AND pos_terminal <> 'STAFF_HOURS' AND NOT is_ebt_daily
           UNION
           SELECT (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE
           FROM sales_orders WHERE store_id = store.id
           UNION
           SELECT issue_date FROM goods_issues WHERE store_id = store.id AND status = 'POSTED'
           UNION
           SELECT (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE
           FROM pos_refund_events WHERE store_id = store.id
         ) AS days
         LEFT JOIN LATERAL (
           SELECT SUM(total_sales + COALESCE(voucher_total, 0)) AS sales,
                  SUM(write_off_total) AS write_off, BOOL_OR(is_imported) AS imported
           FROM (
             SELECT r.*,
                    COALESCE(r.remarks = 'Imported daily report', FALSE) AS is_imported,
                    BOOL_OR(COALESCE(r.remarks = 'Imported daily report', FALSE)) OVER () AS has_import
             FROM store_cash_registers AS r
             WHERE r.store_id = store.id AND r.register_date = days.register_date AND NOT r.is_ebt_daily
           ) AS selected WHERE NOT has_import OR is_imported
         ) AS reg ON TRUE
         LEFT JOIN LATERAL (
           SELECT SUM(total_amount) AS sales FROM sales_orders
           WHERE store_id = store.id
             AND (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE = days.register_date
         ) AS legacy ON TRUE
         LEFT JOIN LATERAL (
           SELECT SUM(total_amount) AS amount FROM goods_issues
           WHERE store_id = store.id AND issue_date = days.register_date AND status = 'POSTED'
         ) AS issues ON TRUE
         LEFT JOIN LATERAL (
           SELECT SUM(amount) AS amount FROM pos_refund_events
           WHERE store_id = store.id
             AND (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE = days.register_date
         ) AS refunds ON TRUE
         ORDER BY days.register_date DESC LIMIT 1
       ) AS latest_sales ON TRUE
       LEFT JOIN LATERAL (
         SELECT COUNT(*) FILTER (WHERE stock.current_qty < stock.min_qty)::INT AS low_stock_count,
                (
                  SELECT COALESCE(json_agg(json_build_object(
                    'plu', low.plu, 'name', low.name,
                    'current_qty', low.current_qty, 'min_qty', low.min_qty,
                    'shortage_qty', GREATEST(low.min_qty - low.current_qty, 0)
                  ) ORDER BY GREATEST(low.min_qty - low.current_qty, 0) DESC, low.plu), '[]'::JSON)
                  FROM (
                    SELECT product.plu, product.name, stock.current_qty, stock.min_qty
                    FROM store_shelf_inventory AS stock
                    JOIN products AS product ON product.id = stock.product_id
                    WHERE stock.store_id = store.id AND stock.current_qty < stock.min_qty
                    ORDER BY stock.min_qty - stock.current_qty DESC, product.plu
                    LIMIT 5
                  ) AS low
                ) AS top_shortage_plus
         FROM store_shelf_inventory AS stock
         WHERE stock.store_id = store.id
       ) AS shortages ON TRUE
       LEFT JOIN products AS chosen ON chosen.plu = $1 AND chosen.is_active = TRUE
       LEFT JOIN store_shelf_inventory AS target_stock
         ON target_stock.store_id = store.id AND target_stock.product_id = chosen.id
       WHERE store.is_active = TRUE
       ORDER BY store.store_code`,
      [plu || null],
    );
    let origin: { latitude: number; longitude: number } | null = null;
    if (fromStoreId) {
      const source = result.rows.find((row) => row.id === fromStoreId);
      if (source && source.latitude != null && source.longitude != null) {
        origin = { latitude: Number(source.latitude), longitude: Number(source.longitude) };
      }
    }
    const stores = result.rows.map((store) => {
      const latitude = store.latitude == null ? null : Number(store.latitude);
      const longitude = store.longitude == null ? null : Number(store.longitude);
      return {
        ...store,
        is_alert_red: Number(store.low_stock_count) > 0,
        distance_km: origin && latitude !== null && longitude !== null
          ? Math.round(haversineKm(origin.latitude, origin.longitude, latitude, longitude) * 100) / 100
          : null,
      };
    });
    if (plu) {
      stores.sort((left, right) => {
        if (left.plu_short !== right.plu_short) return left.plu_short ? -1 : 1;
        const leftDistance = left.distance_km ?? Number.POSITIVE_INFINITY;
        const rightDistance = right.distance_km ?? Number.POSITIVE_INFINITY;
        return leftDistance - rightDistance || left.store_code.localeCompare(right.store_code);
      });
    }
    response.json(stores);
  });

  router.post("/", requireAdmin, async (request, response) => {
    const body = parse(createStoreSchema, request.body);
    const store = await inTransaction(database, async (client) => {
      const result = await client.query(
        `INSERT INTO stores
         (store_code, store_name, address, latitude, longitude, region, is_warehouse)
       VALUES ($1, $2, $3, $4, $5, $6, $7)
       RETURNING id, store_code, store_name, address, latitude, longitude, region,
                 is_warehouse, is_active, created_at`,
        [
          body.store_code, body.store_name, body.address ?? null, body.latitude ?? null,
          body.longitude ?? null, body.region ?? null, body.is_warehouse,
        ],
      );
      if (!body.is_warehouse) {
        await client.query(
          `INSERT INTO store_shelf_inventory (store_id, product_id, current_qty)
         SELECT $1, id, 0 FROM products WHERE is_active = TRUE
         ON CONFLICT (store_id, product_id) DO NOTHING`,
          [result.rows[0]!.id],
        );
      }
      return result.rows[0];
    });
    response.status(201).json(store);
  });

  router.patch("/:id", requireAdmin, async (request, response) => {
    const storeId = parse(uuidSchema, request.params.id);
    const body = parse(updateStoreSchema, request.body);
    const columns = [
      "store_code", "store_name", "address", "latitude", "longitude",
      "region", "is_warehouse", "is_active",
    ] as const;
    const assignments: string[] = [];
    const values: unknown[] = [storeId];
    for (const column of columns) {
      if (body[column] !== undefined) {
        values.push(body[column]);
        assignments.push(`${column} = $${values.length}`);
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

  return router;
}
