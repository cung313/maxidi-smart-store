import { randomUUID } from "node:crypto";
import { Router, type NextFunction, type Request, type Response } from "express";
import { z } from "zod";
import type { Database } from "./db";
import { inTransaction } from "./db";
import { requireStoreRole } from "./auth";
import { HttpError } from "./errors";
import { parse, uuidSchema } from "./validation";

const transferItemSchema = z.object({
  product_id: uuidSchema,
  qty: z.number().finite().positive().max(1_000_000)
    .refine((value) => Number.isInteger(value * 100), "qty supports at most two decimal places"),
  expiration_date: z.string().date().nullable().optional(),
  note: z.string().trim().max(1000).nullable().optional(),
});

const createTransferSchema = z.object({
  from_store_id: uuidSchema.optional(),
  to_store_id: uuidSchema,
  reason: z.string().trim().min(1).max(2000),
  items: z.array(transferItemSchema).min(1).max(100),
}).refine(
  (value) => new Set(value.items.map((item) => item.product_id)).size === value.items.length,
  "Each product may appear only once",
);

const statusSchema = z.object({
  status: z.enum(["APPROVED", "IN_TRANSIT", "RECEIVED"]),
});

const listSchema = z.object({
  q: z.string().trim().max(200).optional(),
  from_date: z.string().date().optional(),
  to_date: z.string().date().optional(),
  status: z.enum(["DRAFT", "PENDING", "POSTED", "CANCELLED", "APPROVED", "IN_TRANSIT", "RECEIVED"]).optional(),
  from_store_id: uuidSchema.optional(),
  to_store_id: uuidSchema.optional(),
  page: z.coerce.number().int().min(1).max(100000).optional(),
  limit: z.coerce.number().int().min(1).max(500).optional(),
}).refine((value) => !value.from_date || !value.to_date || value.from_date <= value.to_date);

const draftItemSchema = z.object({
  product_id: uuidSchema,
  qty: z.number().finite().positive().max(1_000_000)
    .refine((value) => Math.abs(value * 100 - Math.round(value * 100)) < 0.000001, "qty supports at most two decimal places"),
  unit_price: z.number().finite().nonnegative().max(1_000_000_000)
    .refine((value) => Math.abs(value * 100 - Math.round(value * 100)) < 0.000001, "unit_price supports at most two decimal places"),
});

const draftSchema = z.object({
  from_store_id: uuidSchema.optional(),
  to_store_id: uuidSchema,
  reason: z.string().trim().min(1).max(2000).default("Interstore transfer to Store"),
  posting_date: z.string().date(),
  document_date: z.string().date(),
  order_no: z.string().trim().max(80).nullable().optional(),
  remarks: z.string().trim().max(2000).nullable().optional(),
  items: z.array(draftItemSchema).min(1).max(100),
}).refine(
  (value) => new Set(value.items.map((item) => item.product_id)).size === value.items.length,
  "Each product may appear only once",
);

type DraftInput = z.infer<typeof draftSchema>;
type DraftHeader = {
  id: string;
  from_store_id: string;
  to_store_id: string;
  status: string;
};

type DraftSnapshot = {
  product_id: string;
  qty_per_uom: string;
  package_uom: string;
  retail_uom: string;
  product_name_snapshot: string;
};

async function insertDraftItems(
  client: import("./db").DbClient,
  transferId: string,
  items: DraftInput["items"],
  snapshots: Map<string, DraftSnapshot> = new Map(),
) {
  for (const item of items) {
    const snapshot = snapshots.get(item.product_id);
    const result = await client.query(
      `INSERT INTO store_transfer_items
         (transfer_id, product_id, qty, package_qty, qty_per_uom, package_uom,
          retail_uom, package_price, unit_price, line_total, product_name_snapshot)
       SELECT $1, product.id, $3, ROUND($3::NUMERIC / COALESCE($5::NUMERIC, product.qty_per_uom), 3),
              COALESCE($5::NUMERIC, product.qty_per_uom), COALESCE($6, product.uom),
              COALESCE($7, product.retail_unit),
              ROUND($4::NUMERIC * COALESCE($5::NUMERIC, product.qty_per_uom), 2), $4,
              ROUND($3::NUMERIC * $4::NUMERIC, 2), COALESCE($8, product.name)
       FROM products AS product
       WHERE product.id = $2 AND (product.is_active = TRUE OR $5::NUMERIC IS NOT NULL)
         AND COALESCE($5::NUMERIC, product.qty_per_uom) > 0
       RETURNING id`,
      [transferId, item.product_id, item.qty, item.unit_price, snapshot?.qty_per_uom ?? null,
        snapshot?.package_uom ?? null, snapshot?.retail_uom ?? null,
        snapshot?.product_name_snapshot ?? null],
    );
    if (!result.rows[0]) {
      throw new HttpError(400, "Active product with a valid pack size required", "INVALID_PRODUCT");
    }
  }
  await client.query(
    `UPDATE store_transfers SET total_amount = (
       SELECT SUM(line_total) FROM store_transfer_items WHERE transfer_id = $1
     ) WHERE id = $1`,
    [transferId],
  );
}

async function lockDraft(client: import("./db").DbClient, transferId: string) {
  const result = await client.query<DraftHeader>(
    `SELECT id, from_store_id, to_store_id, status
     FROM store_transfers WHERE id = $1 FOR UPDATE`,
    [transferId],
  );
  if (!result.rows[0]) throw new HttpError(404, "Transfer not found", "NOT_FOUND");
  return result.rows[0];
}

function assertDraft(status: string) {
  if (status !== "DRAFT") {
    throw new HttpError(409, "Transfer is no longer a draft", "INVALID_STATUS_TRANSITION");
  }
}

type TransferStatus = "PENDING" | "APPROVED" | "IN_TRANSIT" | "RECEIVED";

export function createTransferRouter(database: Database) {
  const router = Router();
  router.use(transferStoreRole);

  router.get("/", async (request, response) => {
    const principal = request.principal!;
    const filters = parse(listSchema, request.query);
    const requestedStoreId = typeof request.query.store_id === "string"
      ? parse(uuidSchema, request.query.store_id)
      : null;
    if (principal.role !== "ADMIN" && requestedStoreId &&
        requestedStoreId !== principal.storeId) {
      throw new HttpError(403, "Store accounts may only view their own transfers", "FORBIDDEN");
    }
    const storeFilter = principal.role === "ADMIN" ? requestedStoreId : principal.storeId;
    const ebtOnly = request.query.ebt_only === "true";
    const search = filters.q
      ? `%${filters.q.replace(/[\\%_]/g, "\\$&")}%`
      : null;
    const paginated = filters.page !== undefined || filters.limit !== undefined;
    const limit = paginated ? (filters.limit ?? 50) : (ebtOnly ? null : 500);
    const offset = paginated ? ((filters.page ?? 1) - 1) * (filters.limit ?? 50) : 0;
    const result = await database.query(
      `SELECT transfer.*,
              sender.store_code AS from_store_code, sender.store_name AS from_store_name,
              recipient.store_code AS to_store_code, recipient.store_name AS to_store_name,
              COALESCE(items.lines, '[]'::JSON) AS items
       FROM store_transfers AS transfer
       JOIN stores AS sender ON sender.id = transfer.from_store_id
       JOIN stores AS recipient ON recipient.id = transfer.to_store_id
       LEFT JOIN LATERAL (
         SELECT json_agg(json_build_object(
           'id', line.id, 'product_id', line.product_id, 'plu', product.plu,
           'product_name', product.name, 'qty', line.qty,
           'received_qty', line.received_qty, 'expiration_date', line.expiration_date,
           'note', line.note, 'package_qty', line.package_qty,
           'qty_per_uom', line.qty_per_uom, 'package_uom', line.package_uom,
           'retail_uom', line.retail_uom, 'package_price', line.package_price,
           'unit_price', line.unit_price, 'line_total', line.line_total,
           'product_name_snapshot', line.product_name_snapshot
         ) ORDER BY product.plu) AS lines
         FROM store_transfer_items AS line
         JOIN products AS product ON product.id = line.product_id
         WHERE line.transfer_id = transfer.id
       ) AS items ON TRUE
       WHERE ($1::UUID IS NULL OR transfer.from_store_id = $1 OR transfer.to_store_id = $1)
         AND (NOT $2::BOOLEAN OR transfer.status IN ('DRAFT', 'POSTED', 'CANCELLED'))
         AND ($3::TEXT IS NULL OR transfer.doc_no ILIKE $3 OR sender.store_code ILIKE $3
           OR sender.store_name ILIKE $3 OR recipient.store_code ILIKE $3
           OR recipient.store_name ILIKE $3 OR transfer.reason ILIKE $3
           OR transfer.remarks ILIKE $3 OR transfer.order_no ILIKE $3
           OR EXISTS (
             SELECT 1 FROM store_transfer_items AS search_line
             JOIN products AS search_product ON search_product.id = search_line.product_id
             WHERE search_line.transfer_id = transfer.id
               AND (search_product.plu ILIKE $3 OR search_product.name ILIKE $3
                    OR search_line.product_name_snapshot ILIKE $3 OR search_line.note ILIKE $3)
           ))
         AND ($4::DATE IS NULL OR COALESCE(transfer.posting_date,
               (transfer.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE) >= $4::DATE)
         AND ($5::DATE IS NULL OR COALESCE(transfer.posting_date,
               (transfer.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE) <= $5::DATE)
         AND ($6::TEXT IS NULL OR transfer.status = $6)
         AND ($7::UUID IS NULL OR transfer.from_store_id = $7)
         AND ($8::UUID IS NULL OR transfer.to_store_id = $8)
       ORDER BY transfer.created_at DESC, transfer.id DESC
       LIMIT $9::INTEGER OFFSET $10::INTEGER`,
      [storeFilter, ebtOnly, search, filters.from_date ?? null, filters.to_date ?? null,
        filters.status ?? null, filters.from_store_id ?? null, filters.to_store_id ?? null,
        limit, offset],
    );
    response.json(result.rows);
  });

  router.get("/products", async (request, response) => {
    if (request.principal?.role !== "MS") {
      throw new HttpError(403, "Store manager access required", "FORBIDDEN");
    }
    const search = parse(z.string().trim().max(100), request.query.search ?? "");
    const page = parse(z.coerce.number().int().min(0).max(4000), request.query.page ?? 0);
    const result = await database.query(
      `SELECT id, plu, name, uom, retail_unit, qty_per_uom, selling_price
       FROM products
       WHERE is_active = TRUE AND
         ($1 = '' OR plu ILIKE '%' || $1 || '%'
          OR unaccent(LOWER(name)) LIKE unaccent(LOWER('%' || $1 || '%')))
       ORDER BY name, id LIMIT 26 OFFSET $2`,
      [search, page * 25],
    );
    response.json({ items: result.rows.slice(0, 25), has_more: result.rows.length > 25 });
  });

  router.use("/drafts", (request, _response, next) => {
    if (request.principal?.role !== "MS") {
      next(new HttpError(403, "Store manager access required", "FORBIDDEN"));
      return;
    }
    next();
  });

  router.post("/drafts", async (request, response) => {
    const principal = request.principal!;
    const body = parse(draftSchema, request.body);
    const fromStoreId = principal.role === "ADMIN" ? body.from_store_id : principal.storeId;
    if (!fromStoreId) throw new HttpError(400, "from_store_id is required", "VALIDATION_ERROR");
    if (fromStoreId === body.to_store_id) {
      throw new HttpError(400, "Transfer stores must be different", "VALIDATION_ERROR");
    }
    const transfer = await inTransaction(database, async (client) => {
      const stores = await client.query(
        `SELECT id FROM stores WHERE id = ANY($1::UUID[])
           AND is_active = TRUE AND is_warehouse = FALSE ORDER BY id FOR UPDATE`,
        [[fromStoreId, body.to_store_id]],
      );
      if (stores.rowCount !== 2) throw new HttpError(404, "Active retail store not found", "NOT_FOUND");
      let header: { id: string } | undefined;
      for (let attempt = 0; attempt < 10 && !header; attempt++) {
        const inserted = await client.query<{ id: string }>(
          `INSERT INTO store_transfers
             (doc_no, from_store_id, to_store_id, status, reason, created_by,
              editable_by_store_id, posting_date, document_date, order_no, remarks)
           VALUES (LPAD(nextval('ebt_transfer_document_seq')::TEXT, 8, '0'),
                   $1, $2, 'DRAFT', $3, $4, $1, $5, $6, $7, $8)
           ON CONFLICT (doc_no) DO NOTHING RETURNING id`,
          [fromStoreId, body.to_store_id, body.reason, principal.id, body.posting_date,
            body.document_date, body.order_no ?? null, body.remarks ?? null],
        );
        header = inserted.rows[0];
      }
      if (!header) throw new HttpError(409, "Could not allocate transfer number", "DOCUMENT_NUMBER_CONFLICT");
      await insertDraftItems(client, header.id, body.items);
      const result = await client.query("SELECT * FROM store_transfers WHERE id = $1", [header.id]);
      return result.rows[0];
    });
    response.status(201).json(transfer);
  });

  const updateDraft = async (request: Request, response: Response) => {
    const principal = request.principal!;
    if (principal.role !== "MS") throw new HttpError(403, "Store manager access required", "FORBIDDEN");
    const transferId = parse(uuidSchema, request.params.id);
    const transfer = await inTransaction(database, async (client) => {
      const current = await lockDraft(client, transferId);
      if (principal.role !== "ADMIN" && principal.storeId !== current.from_store_id) {
        throw new HttpError(403, "Only the sending store may edit a draft", "FORBIDDEN");
      }
      assertDraft(current.status);
      const body = parse(draftSchema, request.body);
      if (body.to_store_id !== current.to_store_id ||
          (body.from_store_id && body.from_store_id !== current.from_store_id)) {
        throw new HttpError(400, "A draft's stores cannot be changed", "VALIDATION_ERROR");
      }
      await client.query(
        `UPDATE store_transfers
         SET reason = $2, posting_date = $3, document_date = $4, order_no = $5, remarks = $6
         WHERE id = $1`,
        [transferId, body.reason, body.posting_date, body.document_date, body.order_no ?? null, body.remarks ?? null],
      );
      const oldItems = await client.query<DraftSnapshot>(
        `SELECT product_id, qty_per_uom, package_uom, retail_uom, product_name_snapshot
         FROM store_transfer_items WHERE transfer_id = $1 FOR UPDATE`,
        [transferId],
      );
      await client.query("DELETE FROM store_transfer_items WHERE transfer_id = $1", [transferId]);
      await insertDraftItems(client, transferId, body.items,
        new Map(oldItems.rows.map((item) => [item.product_id, item])));
      const result = await client.query("SELECT * FROM store_transfers WHERE id = $1", [transferId]);
      return result.rows[0];
    });
    response.json(transfer);
  };
  router.patch(["/drafts/:id", "/:id"], updateDraft);
  router.put(["/drafts/:id", "/:id"], updateDraft);

  router.delete(["/drafts/:id", "/:id"], async (request, response) => {
    const principal = request.principal!;
    if (principal.role !== "MS") throw new HttpError(403, "Store manager access required", "FORBIDDEN");
    const transferId = parse(uuidSchema, request.params.id);
    const transfer = await inTransaction(database, async (client) => {
      const current = await lockDraft(client, transferId);
      if (principal.role !== "ADMIN" && principal.storeId !== current.from_store_id) {
        throw new HttpError(403, "Only the sending store may cancel a draft", "FORBIDDEN");
      }
      assertDraft(current.status);
      const result = await client.query(
        `UPDATE store_transfers SET status = 'CANCELLED', editable_by_store_id = NULL
         WHERE id = $1 RETURNING *`, [transferId],
      );
      return result.rows[0];
    });
    response.json(transfer);
  });

  router.post("/drafts/:id/add", async (request, response) => {
    const principal = request.principal!;
    const transferId = parse(uuidSchema, request.params.id);
    const transfer = await inTransaction(database, async (client) => {
      const current = await lockDraft(client, transferId);
      if (principal.role !== "ADMIN" && principal.storeId !== current.to_store_id) {
        throw new HttpError(403, "Only the receiving store may accept a draft", "FORBIDDEN");
      }
      assertDraft(current.status);
      const lines = await client.query<{ product_id: string; qty: string }>(
        `SELECT product_id, qty FROM store_transfer_items
         WHERE transfer_id = $1 ORDER BY product_id FOR UPDATE`, [transferId],
      );
      if (!lines.rows.length) throw new HttpError(409, "Transfer has no items", "EMPTY_TRANSFER");
      const productIds = lines.rows.map((line) => line.product_id);
      const stores = [current.from_store_id, current.to_store_id].sort();
      await client.query(
        `INSERT INTO store_shelf_inventory (store_id, product_id, current_qty)
         SELECT stores.store_id, products.product_id, 0
         FROM unnest($1::UUID[]) AS stores(store_id)
         CROSS JOIN unnest($2::UUID[]) AS products(product_id)
         ORDER BY stores.store_id, products.product_id
         ON CONFLICT (store_id, product_id) DO NOTHING`,
        [stores, productIds],
      );
      await client.query(
        `SELECT store_id, product_id FROM store_shelf_inventory
         WHERE store_id = ANY($1::UUID[]) AND product_id = ANY($2::UUID[])
         ORDER BY store_id, product_id FOR UPDATE`,
        [stores, productIds],
      );
      for (const line of lines.rows) {
        for (const [storeId, direction] of [[current.from_store_id, -1], [current.to_store_id, 1]] as const) {
          const stock = await client.query<{ current_qty: string }>(
            `UPDATE store_shelf_inventory SET current_qty = current_qty + $3::NUMERIC * $4,
                    updated_at = NOW()
             WHERE store_id = $1 AND product_id = $2 RETURNING current_qty`,
            [storeId, line.product_id, line.qty, direction],
          );
          await client.query(
            `INSERT INTO inventory_history
               (store_id, product_id, change_type, qty_change, qty_after, reference_id, note, created_by)
             VALUES ($1, $2, 'TRANSFER', $3::NUMERIC * $4, $5, $6, 'eBT transfer', $7)`,
            [storeId, line.product_id, line.qty, direction, stock.rows[0]!.current_qty, transferId, principal.id],
          );
        }
        await client.query(
          "UPDATE store_transfer_items SET received_qty = qty WHERE transfer_id = $1 AND product_id = $2",
          [transferId, line.product_id],
        );
      }
      const result = await client.query(
        `UPDATE store_transfers SET status = 'POSTED', editable_by_store_id = NULL,
                accepted_by = $2, accepted_at = NOW()
         WHERE id = $1 RETURNING *`, [transferId, principal.id],
      );
      return result.rows[0];
    });
    response.json(transfer);
  });

  router.post("/", async (request, response) => {
    const principal = request.principal!;
    const body = parse(createTransferSchema, request.body);
    const fromStoreId = principal.role === "ADMIN" ? body.from_store_id : principal.storeId;
    if (!fromStoreId) throw new HttpError(400, "from_store_id is required", "VALIDATION_ERROR");
    if (fromStoreId === body.to_store_id) {
      throw new HttpError(400, "Transfer stores must be different", "VALIDATION_ERROR");
    }
    const transfer = await inTransaction(database, async (client) => {
      const stores = await client.query<{ id: string }>(
        `SELECT id FROM stores
         WHERE id = ANY($1::UUID[]) AND is_active = TRUE
         ORDER BY id FOR UPDATE`,
        [[fromStoreId, body.to_store_id]],
      );
      if (stores.rowCount !== 2) throw new HttpError(404, "Active transfer store not found", "NOT_FOUND");
      const productIds = body.items.map((item) => item.product_id).sort();
      const stocks = await client.query<{ product_id: string; current_qty: string }>(
        `SELECT product_id, current_qty
         FROM store_shelf_inventory
         WHERE store_id = $1 AND product_id = ANY($2::UUID[])
         ORDER BY product_id FOR UPDATE`,
        [fromStoreId, productIds],
      );
      const available = new Map(stocks.rows.map((row) => [row.product_id, Number(row.current_qty)]));
      for (const item of body.items) {
        if (!available.has(item.product_id) || available.get(item.product_id)! < item.qty) {
          throw new HttpError(409, "Transfer quantity exceeds available shelf stock", "INSUFFICIENT_STOCK");
        }
      }
      const docNo = `TR-${randomUUID().slice(0, 8).toUpperCase()}`;
      const header = await client.query(
        `INSERT INTO store_transfers
           (doc_no, from_store_id, to_store_id, reason, created_by)
         VALUES ($1, $2, $3, $4, $5)
         RETURNING *`,
        [docNo, fromStoreId, body.to_store_id, body.reason, principal.id],
      );
      for (const item of body.items) {
        await client.query(
          `INSERT INTO store_transfer_items
             (transfer_id, product_id, qty, expiration_date, note)
           VALUES ($1, $2, $3, $4, $5)`,
          [header.rows[0].id, item.product_id, item.qty, item.expiration_date ?? null, item.note ?? null],
        );
      }
      return header.rows[0];
    });
    response.status(201).json(transfer);
  });

  router.patch("/:id/status", async (request, response) => {
    const principal = request.principal!;
    const transferId = parse(uuidSchema, request.params.id);
    const { status: nextStatus } = parse(statusSchema, request.body);
    const transfer = await inTransaction(database, async (client) => {
      const locked = await client.query<{
        id: string;
        from_store_id: string;
        to_store_id: string;
        status: TransferStatus;
      }>(
        `SELECT id, from_store_id, to_store_id, status
         FROM store_transfers WHERE id = $1 FOR UPDATE`,
        [transferId],
      );
      const current = locked.rows[0];
      if (!current) throw new HttpError(404, "Transfer not found", "NOT_FOUND");
      if (principal.role !== "ADMIN" &&
          principal.storeId !== current.from_store_id &&
          principal.storeId !== current.to_store_id) {
        throw new HttpError(403, "Transfer is outside your store scope", "FORBIDDEN");
      }
      const allowedNext: Record<TransferStatus, TransferStatus | null> = {
        PENDING: "APPROVED",
        APPROVED: "IN_TRANSIT",
        IN_TRANSIT: "RECEIVED",
        RECEIVED: null,
      };
      if (allowedNext[current.status] !== nextStatus) {
        throw new HttpError(409, "Invalid transfer status transition", "INVALID_STATUS_TRANSITION");
      }
      if (nextStatus === "APPROVED" && principal.role !== "ADMIN" &&
          principal.storeId !== current.from_store_id) {
        throw new HttpError(403, "Only the sending store may approve this transfer", "FORBIDDEN");
      }
      if (nextStatus === "IN_TRANSIT" && principal.role !== "ADMIN" &&
          principal.storeId !== current.from_store_id) {
        throw new HttpError(403, "Only the sending store may dispatch this transfer", "FORBIDDEN");
      }
      if (nextStatus === "RECEIVED" && principal.role !== "ADMIN" &&
          principal.storeId !== current.to_store_id) {
        throw new HttpError(403, "Only the receiving store may receive this transfer", "FORBIDDEN");
      }
      if (nextStatus === "RECEIVED") {
        const lines = await client.query<{ product_id: string; qty: string }>(
          `SELECT product_id, qty FROM store_transfer_items
           WHERE transfer_id = $1 ORDER BY product_id FOR UPDATE`,
          [transferId],
        );
        const productIds = lines.rows.map((line) => line.product_id);
        await client.query(
          `INSERT INTO store_shelf_inventory (store_id, product_id, current_qty)
           SELECT $1, ids.product_id, 0 FROM unnest($2::UUID[]) AS ids(product_id)
           ON CONFLICT (store_id, product_id) DO NOTHING`,
          [current.to_store_id, productIds],
        );
        const stocks = await client.query<{ store_id: string; product_id: string; current_qty: string }>(
          `SELECT store_id, product_id, current_qty
           FROM store_shelf_inventory
           WHERE store_id = ANY($1::UUID[]) AND product_id = ANY($2::UUID[])
           ORDER BY store_id, product_id FOR UPDATE`,
          [[current.from_store_id, current.to_store_id], productIds],
        );
        const byKey = new Map(stocks.rows.map((stock) => [
          `${stock.store_id}:${stock.product_id}`,
          Number(stock.current_qty),
        ]));
        for (const line of lines.rows) {
          const currentQty = byKey.get(`${current.from_store_id}:${line.product_id}`);
          if (currentQty === undefined || currentQty < Number(line.qty)) {
            throw new HttpError(409, "Sending store no longer has enough stock", "INSUFFICIENT_STOCK");
          }
        }
        for (const line of lines.rows) {
          const quantity = Number(line.qty);
          const sender = await client.query<{ current_qty: string }>(
            `UPDATE store_shelf_inventory
             SET current_qty = current_qty - $3, updated_at = NOW()
             WHERE store_id = $1 AND product_id = $2 RETURNING current_qty`,
            [current.from_store_id, line.product_id, quantity],
          );
          await client.query(
            `INSERT INTO inventory_history
               (store_id, product_id, change_type, qty_change, qty_after, reference_id, note, created_by)
             VALUES ($1, $2, 'TRANSFER', $3, $4, $5, $6, $7)`,
            [
              current.from_store_id, line.product_id, -quantity, sender.rows[0]!.current_qty,
              transferId, `Transfer ${transferId} sent`, principal.id,
            ],
          );
          const recipient = await client.query<{ current_qty: string }>(
            `UPDATE store_shelf_inventory
             SET current_qty = current_qty + $3, updated_at = NOW()
             WHERE store_id = $1 AND product_id = $2 RETURNING current_qty`,
            [current.to_store_id, line.product_id, quantity],
          );
          await client.query(
            `INSERT INTO inventory_history
               (store_id, product_id, change_type, qty_change, qty_after, reference_id, note, created_by)
             VALUES ($1, $2, 'TRANSFER', $3, $4, $5, $6, $7)`,
            [
              current.to_store_id, line.product_id, quantity, recipient.rows[0]!.current_qty,
              transferId, `Transfer ${transferId} received`, principal.id,
            ],
          );
          await client.query(
            "UPDATE store_transfer_items SET received_qty = $3 WHERE transfer_id = $1 AND product_id = $2",
            [transferId, line.product_id, quantity],
          );
        }
      }
      const updated = await client.query(
        `UPDATE store_transfers
         SET status = $2,
             approved_by = CASE WHEN $2 = 'APPROVED' THEN $3 ELSE approved_by END,
             received_by = CASE WHEN $2 = 'RECEIVED' THEN $3 ELSE received_by END,
             received_at = CASE WHEN $2 = 'RECEIVED' THEN NOW() ELSE received_at END
         WHERE id = $1 RETURNING *`,
        [transferId, nextStatus, principal.id],
      );
      return updated.rows[0];
    });
    response.json(transfer);
  });

  return router;
}

export function transferStoreRole(request: Request, response: Response, next: NextFunction) {
  if (request.principal?.role === "ADMIN") {
    next();
    return;
  }
  requireStoreRole(request, response, next);
}
