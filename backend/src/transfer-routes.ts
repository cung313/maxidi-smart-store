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

type TransferStatus = "PENDING" | "APPROVED" | "IN_TRANSIT" | "RECEIVED";

export function createTransferRouter(database: Database) {
  const router = Router();
  router.use(transferStoreRole);

  router.get("/", async (request, response) => {
    const principal = request.principal!;
    const requestedStoreId = typeof request.query.store_id === "string"
      ? parse(uuidSchema, request.query.store_id)
      : null;
    if (principal.role !== "ADMIN" && requestedStoreId &&
        requestedStoreId !== principal.storeId) {
      throw new HttpError(403, "Store accounts may only view their own transfers", "FORBIDDEN");
    }
    const storeFilter = principal.role === "ADMIN" ? requestedStoreId : principal.storeId;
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
           'note', line.note
         ) ORDER BY product.plu) AS lines
         FROM store_transfer_items AS line
         JOIN products AS product ON product.id = line.product_id
         WHERE line.transfer_id = transfer.id
       ) AS items ON TRUE
       WHERE ($1::UUID IS NULL OR transfer.from_store_id = $1 OR transfer.to_store_id = $1)
       ORDER BY transfer.created_at DESC
       LIMIT 500`,
      [storeFilter],
    );
    response.json(result.rows);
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
