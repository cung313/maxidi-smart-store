import { Router } from "express";
import { z } from "zod";
import { requireAuth } from "./auth";
import type { Database } from "./db";
import { inTransaction } from "./db";
import { HttpError } from "./errors";
import { dateSchema, parse, uuidSchema } from "./validation";

const moneySchema = z.number().finite().min(0).max(1_000_000_000_000)
  .refine((value) => Math.abs(value * 100 - Math.round(value * 100)) < 0.000001,
    "Amount supports at most two decimal places");

const cashSchema = z.object({
  register_date: dateSchema,
  starting_drawer: moneySchema.default(3_000_000),
  ending_drawer: moneySchema.nullable(),
  qr_pay_total: moneySchema.default(0),
  voucher_total: moneySchema.default(0),
  remarks: z.string().trim().max(2000).nullable().optional(),
  status: z.enum(["Open", "Closed"]).default("Open"),
}).refine((value) => value.status !== "Closed" || value.ending_drawer !== null, {
  message: "Ending drawer is required to close the register",
});

export function calculateCashRegister(
  startingDrawer: number, endingDrawer: number | null, qrPay: number, voucher: number,
) {
  if (endingDrawer === null) return { netCashReceipt: null, totalSales: null };
  const cents = (value: number) => Math.round(value * 100);
  const net = cents(endingDrawer) - cents(startingDrawer);
  return { netCashReceipt: net / 100, totalSales: (net + cents(qrPay) + cents(voucher)) / 100 };
}

export function createCashRegisterRouter(database: Database) {
  const router = Router();
  router.use(requireAuth(database));
  router.use((request, _response, next) => {
    if (request.principal?.role !== "MS" && request.principal?.role !== "ADMIN") {
      next(new HttpError(403, "Store manager access required", "FORBIDDEN"));
      return;
    }
    next();
  });

  router.get("/", async (request, response) => {
    const principal = request.principal!;
    const requested = request.query.store_id === undefined
      ? null : parse(uuidSchema, request.query.store_id);
    if (principal.role !== "ADMIN" && requested && requested !== principal.storeId) {
      throw new HttpError(403, "Store access denied", "FORBIDDEN");
    }
    const storeId = principal.role === "ADMIN" ? requested : principal.storeId;
    const from = request.query.from === undefined ? null : parse(dateSchema, request.query.from);
    const to = request.query.to === undefined ? null : parse(dateSchema, request.query.to);
    const result = await database.query(
      `SELECT reg.*, reg.register_date::TEXT AS register_date, store.store_code, store.store_name,
              (EXISTS (SELECT 1 FROM store_cash_registers AS other
                       WHERE other.store_id = reg.store_id AND other.register_date = reg.register_date
                         AND NOT other.is_ebt_daily AND
                         (other.total_sales IS NOT NULL OR other.customer_count > 0))
               OR EXISTS (SELECT 1 FROM sales_orders AS sale WHERE sale.store_id = reg.store_id
                          AND (sale.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE = reg.register_date)
               OR EXISTS (SELECT 1 FROM pos_transactions AS tx WHERE tx.store_id = reg.store_id
                          AND (COALESCE(tx.paid_at, tx.created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE = reg.register_date)
               OR EXISTS (SELECT 1 FROM pos_refund_events AS refund WHERE refund.store_id = reg.store_id
                          AND (refund.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE = reg.register_date))
                AS has_source_conflict
       FROM store_cash_registers AS reg JOIN stores AS store ON store.id = reg.store_id
       WHERE reg.is_ebt_daily AND ($1::UUID IS NULL OR reg.store_id = $1)
         AND ($2::DATE IS NULL OR reg.register_date >= $2)
         AND ($3::DATE IS NULL OR reg.register_date <= $3)
       ORDER BY reg.register_date DESC, store.store_code`,
      [storeId, from, to],
    );
    response.json(result.rows);
  });

  router.post("/", async (request, response) => {
    const principal = request.principal!;
    if (principal.role !== "MS" || !principal.storeId) {
      throw new HttpError(403, "Only a store manager may create a register", "FORBIDDEN");
    }
    const body = parse(cashSchema, request.body);
    const amounts = calculateCashRegister(body.starting_drawer, body.ending_drawer, body.qr_pay_total, body.voucher_total);
    const result = await inTransaction(database, async (client) => {
      await client.query("SELECT id FROM stores WHERE id = $1 FOR UPDATE", [principal.storeId]);
      const existing = await client.query(
        "SELECT id FROM store_cash_registers WHERE store_id = $1 AND register_date = $2 AND is_ebt_daily FOR UPDATE",
        [principal.storeId, body.register_date],
      );
      if (existing.rowCount) throw new HttpError(409, "Register already exists for this date", "REGISTER_EXISTS");
      for (let attempt = 0; attempt < 10; attempt++) {
        const inserted = await client.query(
          `INSERT INTO store_cash_registers
             (register_date, store_id, pos_terminal, doc_no, starting_drawer, ending_drawer,
              net_cash_receipt, qr_pay_total, voucher_total, total_sales, remarks,
              status, opened_by, closed_by, closed_at, is_ebt_daily)
           SELECT $1, $2, 'EBT_DAILY', number.doc_no, $3, $4, $5, $6, $7, $8, $9, $10::VARCHAR,
                  $11::UUID, CASE WHEN $10::VARCHAR = 'Closed' THEN $11::UUID ELSE NULL END,
                  CASE WHEN $10::VARCHAR = 'Closed' THEN NOW() ELSE NULL END, TRUE
           FROM (SELECT LPAD(nextval('ebt_cash_document_seq')::TEXT, 8, '0') AS doc_no) AS number
           WHERE NOT EXISTS (SELECT 1 FROM store_cash_registers WHERE doc_no = number.doc_no)
           ON CONFLICT DO NOTHING RETURNING *`,
          [body.register_date, principal.storeId, body.starting_drawer, body.ending_drawer,
            amounts.netCashReceipt, body.qr_pay_total, body.voucher_total, amounts.totalSales,
            body.remarks ?? null, body.status, principal.id],
        );
        if (inserted.rows[0]) return inserted.rows[0];
      }
      throw new HttpError(409, "Could not create register; check the date and terminal", "REGISTER_CONFLICT");
    });
    response.status(201).json(result);
  });

  router.put("/:id", async (request, response) => {
    const principal = request.principal!;
    if (principal.role !== "MS" || !principal.storeId) {
      throw new HttpError(403, "Only a store manager may update a register", "FORBIDDEN");
    }
    const id = parse(uuidSchema, request.params.id);
    const body = parse(cashSchema, request.body);
    const amounts = calculateCashRegister(body.starting_drawer, body.ending_drawer, body.qr_pay_total, body.voucher_total);
    const result = await inTransaction(database, async (client) => {
      await client.query("SELECT id FROM stores WHERE id = $1 FOR UPDATE", [principal.storeId]);
      const found = await client.query<{
        store_id: string; status: string; ending_drawer: string | null; total_sales: string | null;
      }>(
        `SELECT store_id, status, ending_drawer, total_sales
         FROM store_cash_registers WHERE id = $1 AND is_ebt_daily FOR UPDATE`,
        [id],
      );
      const current = found.rows[0];
      if (!current) throw new HttpError(404, "Register not found", "NOT_FOUND");
      if (current.store_id !== principal.storeId) throw new HttpError(403, "Store access denied", "FORBIDDEN");
      if (current.status !== "Open") throw new HttpError(409, "Register is closed", "REGISTER_CLOSED");
      if (current.ending_drawer === null && current.total_sales !== null &&
          (amounts.totalSales === null || Math.round(Number(current.total_sales) * 100) !== Math.round(amounts.totalSales * 100))) {
        throw new HttpError(409, "The existing historical sales total must be preserved", "HISTORICAL_TOTAL_CONFLICT");
      }
      const updated = await client.query(
        `UPDATE store_cash_registers SET starting_drawer = $2, ending_drawer = $3,
             net_cash_receipt = $4, qr_pay_total = $5, voucher_total = $6, total_sales = $7,
             remarks = $8, status = $9::VARCHAR, updated_at = NOW(),
             closed_by = CASE WHEN $9::VARCHAR = 'Closed' THEN $10::UUID ELSE NULL END,
             closed_at = CASE WHEN $9::VARCHAR = 'Closed' THEN NOW() ELSE NULL END
         WHERE id = $1 AND register_date = $11::DATE RETURNING *`,
        [id, body.starting_drawer, body.ending_drawer, amounts.netCashReceipt, body.qr_pay_total,
          body.voucher_total, amounts.totalSales, body.remarks ?? null, body.status,
          principal.id, body.register_date],
      );
      if (!updated.rows[0]) throw new HttpError(400, "Register date cannot change", "VALIDATION_ERROR");
      return updated.rows[0];
    });
    response.json(result);
  });

  return router;
}
