import { randomUUID } from "node:crypto";
import { Router } from "express";
import { z } from "zod";
import type { Database, DbClient } from "./db";
import { inTransaction } from "./db";
import { requireStoreRole } from "./auth";
import { HttpError } from "./errors";
import { calculateWeightedEan } from "./services";
import { parse, uuidSchema } from "./validation";
import {
  calculatePosAmounts,
  calculateRefundPayment,
  calculateRevenue,
  lockOpenStoreDay,
  lockPosInventory,
  openDailyRegister,
  postPosInventory,
  recordPosPayment,
  splitDiscount,
  type PosSaleLine,
} from "./pos-services";

const checkoutSchema = z.object({
  payment_method: z.enum(["CASH", "VIETQR"]),
  pos_terminal: z.string().trim().min(1).max(60).default("POS 1"),
  discount_amount: z.number().finite().min(0).default(0),
  cash_received: z.number().finite().min(0).optional(),
  items: z.array(z.object({
    product_id: uuidSchema,
    qty: z.number().finite().positive().max(1_000_000),
    unit_price: z.number().finite().min(0).optional(),
  })).min(1).max(100),
});

const refundSchema = z.object({
  items: z.array(z.object({
    item_id: uuidSchema,
    qty: z.number().finite().positive().max(1_000_000),
  })).min(1).max(100),
});

const closeRegisterSchema = z.object({
  ending_drawer_counted: z.number().finite().nonnegative().max(1_000_000_000_000),
  voucher_total: z.number().finite().nonnegative().max(1_000_000_000_000).default(0),
  remarks: z.string().trim().max(2000).optional(),
});

async function ensurePhysicalRegisters(client: DbClient, storeId: string) {
  await client.query(
    `INSERT INTO store_cash_registers
       (register_date, store_id, pos_terminal, starting_drawer, opened_by)
     SELECT DISTINCT ON (account.pos_terminal)
       (NOW() AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE, account.store_id,
       account.pos_terminal, account.default_float_amount, account.id
     FROM users AS account
     WHERE account.store_id = $1 AND account.role = 'POS' AND account.is_active = TRUE
       AND account.device_mode = 'PHYSICAL_POS' AND account.pos_terminal IS NOT NULL
     ORDER BY account.pos_terminal, account.id
     ON CONFLICT (store_id, register_date, pos_terminal) DO NOTHING`,
    [storeId],
  );
}

function localDateSql() {
  return "(NOW() AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE";
}

function vietQrPayload(txNumber: string, amount: number) {
  const { VIETQR_BANK_BIN: bankBin, VIETQR_ACCOUNT_NO: accountNo, VIETQR_ACCOUNT_NAME: accountName } = process.env;
  if (!bankBin || !accountNo) return { vietqr_configured: false, vietqr_payload: null };
  const tlv = (tag: string, value: string) =>
    `${tag}${Buffer.byteLength(value, "utf8").toString().padStart(2, "0")}${value}`;
  const accountNameAscii = (accountName ?? "")
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .replace(/đ/gi, "D")
    .toUpperCase()
    .replace(/[^A-Z0-9 ]/g, "")
    .trim()
    .slice(0, 25);
  const merchantAccount =
    tlv("00", "A000000727") +
    tlv("01", "11") +
    tlv("02", bankBin.trim()) +
    tlv("03", accountNo.trim());
  const additionalData = tlv("08", txNumber);
  const payload =
    `${tlv("00", "01")}${tlv("01", "12")}${tlv("38", merchantAccount)}` +
    `${tlv("52", "0000")}${tlv("53", "704")}${tlv("54", String(Math.round(amount)))}` +
    `${tlv("58", "VN")}${accountNameAscii ? tlv("59", accountNameAscii) : ""}` +
    `${tlv("62", additionalData)}6304`;
  let crc = 0xffff;
  for (const byte of Buffer.from(payload, "utf8")) {
    crc ^= byte << 8;
    for (let bit = 0; bit < 8; bit++) {
      crc = (crc & 0x8000) !== 0 ? (crc << 1) ^ 0x1021 : crc << 1;
      crc &= 0xffff;
    }
  }
  return {
    vietqr_configured: true,
    vietqr_payload: `${payload}${crc.toString(16).toUpperCase().padStart(4, "0")}`,
  };
}

export function createPosRouter(database: Database) {
  const router = Router();
  router.use(requireStoreRole);

  router.get("/products/lookup", async (request, response) => {
    const query = typeof request.query.q === "string" ? request.query.q.trim() : "";
    if (!query || query.length > 64) {
      throw new HttpError(400, "A barcode, PLU, or product name is required", "VALIDATION_ERROR");
    }
    const weighted = calculateWeightedEan(query);
    const result = await database.query(
      `SELECT product.id, product.plu, product.name, product.uom, product.is_weighted,
              product.selling_price, barcode.barcode, product.barcode AS product_barcode,
              stock.current_qty,
              (product.selling_price IS NULL OR product.selling_price <= 0) AS missing_price
       FROM products AS product
       LEFT JOIN product_barcodes AS barcode ON barcode.product_id = product.id
       LEFT JOIN store_shelf_inventory AS stock
         ON stock.product_id = product.id AND stock.store_id = $1
       WHERE product.is_active = TRUE
         AND (barcode.barcode = $2 OR product.barcode = $2 OR product.plu = $3)
       ORDER BY CASE WHEN barcode.barcode = $2 OR product.barcode = $2 THEN 0
                     WHEN product.plu = $3 THEN 1 ELSE 2 END
       LIMIT 50`,
      [request.principal!.storeId, query, weighted?.plu ?? query],
    );
    response.json(result.rows.map((row) => {
      const exactBarcode = row.barcode === query || row.product_barcode === query;
      const isWeighted = weighted !== null && !exactBarcode;
      return {
        ...row,
        scanned_code: query,
        weighed_qty: isWeighted ? weighted.qty : null,
        ...(isWeighted ? { scan_mode: "WEIGHT_TAG" } : {}),
      };
    }));
  });

  router.get("/products", async (request, response) => {
    const search = typeof request.query.search === "string" ? request.query.search.trim() : "";
    if (search.length > 64) throw new HttpError(400, "Search is too long", "VALIDATION_ERROR");
    const dispo = typeof request.query.dispo_code === "string" ? request.query.dispo_code.trim() : "";
    const result = await database.query(
      `SELECT product.id, product.plu, product.name, product.uom, product.dispo_code, product.is_weighted,
              product.selling_price, stock.current_qty,
              COALESCE(product.barcode, (
                SELECT product_barcode.barcode
                FROM product_barcodes AS product_barcode
                WHERE product_barcode.product_id = product.id
                ORDER BY product_barcode.is_primary DESC, product_barcode.created_at
                LIMIT 1
              )) AS barcode,
              (product.selling_price IS NULL OR product.selling_price <= 0) AS missing_price
       FROM products AS product
       LEFT JOIN store_shelf_inventory AS stock
         ON stock.product_id = product.id AND stock.store_id = $1
       WHERE product.is_active = TRUE
         AND ($2::TEXT = '' OR product.plu ILIKE '%' || $2 || '%'
              OR unaccent(LOWER(product.name)) LIKE unaccent(LOWER('%' || $2 || '%'))
              OR EXISTS (
                SELECT 1 FROM product_barcodes AS barcode
                WHERE barcode.product_id = product.id AND barcode.barcode ILIKE '%' || $2 || '%'
              ))
         AND ($3::TEXT = '' OR product.dispo_code = $3)
       ORDER BY product.name
       LIMIT 500`,
      [request.principal!.storeId, search, dispo],
    );
    response.json(result.rows);
  });

  router.post("/checkout", async (request, response) => {
    const body = parse(checkoutSchema, request.body);
    const storeId = request.principal!.storeId!;
    const userId = request.principal!.id;
    const result = await inTransaction(database, async (client) => {
      await lockOpenStoreDay(client, storeId);
      const account = await client.query<{
        role: "MS" | "POS";
        pos_terminal: string | null;
        default_float_amount: string;
        device_mode: "PHYSICAL_POS" | "MOBILE_SIM";
      }>(
        `SELECT role, pos_terminal, default_float_amount, device_mode
         FROM users WHERE id = $1 FOR SHARE`,
        [userId],
      );
      const cashier = account.rows[0];
      if (!cashier) throw new HttpError(401, "POS account is no longer active", "UNAUTHORIZED");
      const posTerminal = cashier.role === "POS" ? cashier.pos_terminal ?? "POS 1" : "MS";
      const startingDrawer = cashier.role === "POS" && cashier.device_mode === "PHYSICAL_POS"
        ? Number(cashier.default_float_amount)
        : 0;
      const productIds = [...new Set(body.items.map((item) => item.product_id))].sort();
      const products = await lockPosInventory(client, storeId, productIds);
      for (const item of body.items) {
        const product = products.get(item.product_id);
        if (!product) throw new HttpError(409, "Product is not stocked at this store", "INSUFFICIENT_STOCK");
        if (product.selling_price == null || Number(product.selling_price) <= 0) {
          if (item.unit_price === undefined || item.unit_price <= 0) {
            throw new HttpError(400, `Set a retail price for ${product.plu} before checkout`, "MISSING_PRICE");
          }
        } else if (item.unit_price !== undefined && Math.round(item.unit_price * 100) !== Math.round(Number(product.selling_price) * 100)) {
          throw new HttpError(400, "Manual price is allowed only when the product has no retail price", "PRICE_OVERRIDE_NOT_ALLOWED");
        }
      }

      const rawLines = body.items.map((item) => {
        const product = products.get(item.product_id)!;
        const unitPrice = product.selling_price == null || Number(product.selling_price) <= 0
          ? item.unit_price!
          : Number(product.selling_price);
        const gross = Math.round(unitPrice * item.qty * 100) / 100;
        return {
          productId: product.product_id,
          plu: product.plu,
          productName: product.name,
          qty: item.qty,
          unitPrice,
          gross,
        };
      });
      const subtotal = rawLines.reduce((sum, line) => sum + line.gross, 0);
      const amounts = calculatePosAmounts(subtotal, body.discount_amount, body.payment_method === "CASH");
      if (body.payment_method === "CASH" &&
          (body.cash_received === undefined || body.cash_received < amounts.totalAmount)) {
        throw new HttpError(400, "Cash received must cover the rounded total", "INSUFFICIENT_CASH");
      }
      const discounts = splitDiscount(rawLines, amounts.discountAmount);
      const lines: PosSaleLine[] = rawLines.map((line, index) => ({
        ...line,
        discountAmount: discounts[index]!,
        lineTotal: Math.round((line.gross - discounts[index]!) * 100) / 100,
      }));
      const txNumber = `TX-${Date.now()}-${randomUUID().slice(0, 8).toUpperCase()}`;
      const transaction = await client.query<{ id: string; created_at: Date }>(
        `INSERT INTO pos_transactions
           (tx_number, store_id, cashier_user_id, pos_terminal, payment_method, payment_status,
            subtotal, discount_amount, rounding_diff, vat_rate, vat_amount, total_amount,
            cash_received, change_amount, paid_at)
         VALUES ($1, $2, $3, $4, $5, $6::VARCHAR, $7, $8, $9, $10, $11, $12, $13, $14,
                 CASE WHEN $6::VARCHAR = 'PAID' THEN NOW() ELSE NULL END)
         RETURNING id, created_at`,
        [
          txNumber, storeId, userId, posTerminal, body.payment_method,
          body.payment_method === "CASH" ? "PAID" : "PENDING",
          amounts.subtotal, amounts.discountAmount, amounts.roundingDiff,
          amounts.vatRate, amounts.vatAmount, amounts.totalAmount,
          body.payment_method === "CASH" ? body.cash_received : null,
          body.payment_method === "CASH" ? body.cash_received! - amounts.totalAmount : 0,
        ],
      );
      const txId = transaction.rows[0]!.id;
      for (const line of lines) {
        await client.query(
          `INSERT INTO pos_transaction_items
             (transaction_id, product_id, plu, product_name, qty, unit_price,
              discount_amount, line_total)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8)`,
          [txId, line.productId, line.plu, line.productName, line.qty, line.unitPrice, line.discountAmount, line.lineTotal],
        );
      }
      if (body.payment_method === "CASH") {
        await postPosInventory(client, { storeId, userId, transactionId: txId, lines });
        await recordPosPayment(client, {
          storeId,
          userId,
          transactionId: txId,
          totalAmount: amounts.totalAmount,
          discountAmount: amounts.discountAmount,
          paymentMethod: "CASH",
          itemCount: lines.reduce((sum, line) => sum + line.qty, 0),
          posTerminal,
          startingDrawer,
        });
      }
      return {
        id: txId,
        tx_number: txNumber,
        created_at: transaction.rows[0]!.created_at,
        payment_method: body.payment_method,
        payment_status: body.payment_method === "CASH" ? "PAID" : "PENDING",
        items: lines,
        ...amounts,
        cash_received: body.payment_method === "CASH" ? body.cash_received : null,
        change_amount: body.payment_method === "CASH" ? body.cash_received! - amounts.totalAmount : 0,
      };
    });
    response.status(201).json({
      ...result,
      ...(result.payment_method === "VIETQR" ? vietQrPayload(result.tx_number, result.totalAmount) : {}),
    });
  });

  router.post("/transactions/:id/confirm-transfer", async (request, response) => {
    const transactionId = parse(uuidSchema, request.params.id);
    const result = await inTransaction(database, async (client) => {
      await lockOpenStoreDay(client, request.principal!.storeId!);
      const transaction = await client.query<{
        id: string; store_id: string; pos_terminal: string; payment_method: "CASH" | "VIETQR";
        payment_status: string; total_amount: string; discount_amount: string; cashier_user_id: string;
      }>(
        `SELECT id, store_id, pos_terminal, payment_method, payment_status, total_amount, discount_amount, cashier_user_id
         FROM pos_transactions WHERE id = $1 AND store_id = $2 FOR UPDATE`,
        [transactionId, request.principal!.storeId],
      );
      const tx = transaction.rows[0];
      if (!tx) throw new HttpError(404, "POS transaction not found", "NOT_FOUND");
      if (tx.payment_status === "PAID") return { id: tx.id, payment_status: "PAID", already_paid: true };
      if (tx.payment_status !== "PENDING" || tx.payment_method !== "VIETQR") {
        throw new HttpError(409, "Only pending VietQR transactions can be confirmed", "INVALID_PAYMENT_STATE");
      }
      const items = await client.query<{
        product_id: string; plu: string; product_name: string; qty: string;
        unit_price: string; discount_amount: string; line_total: string;
      }>(
        `SELECT product_id, plu, product_name, qty, unit_price, discount_amount, line_total
         FROM pos_transaction_items WHERE transaction_id = $1 ORDER BY product_id FOR UPDATE`,
        [tx.id],
      );
      const lines = items.rows.map((item) => ({
        productId: item.product_id,
        plu: item.plu,
        productName: item.product_name,
        qty: Number(item.qty),
        unitPrice: Number(item.unit_price),
        discountAmount: Number(item.discount_amount),
        lineTotal: Number(item.line_total),
      }));
      const cashier = await client.query<{ device_mode: string; default_float_amount: string }>(
        "SELECT device_mode, default_float_amount FROM users WHERE id = $1",
        [tx.cashier_user_id],
      );
      if (!cashier.rows[0]) throw new HttpError(409, "Không tìm thấy tài khoản thu ngân", "CASHIER_NOT_FOUND");
      await postPosInventory(client, {
        storeId: tx.store_id,
        userId: request.principal!.id,
        transactionId: tx.id,
        lines,
      });
      await client.query(
        "UPDATE pos_transactions SET payment_status = 'PAID', paid_at = NOW() WHERE id = $1",
        [tx.id],
      );
      await recordPosPayment(client, {
        storeId: tx.store_id,
        userId: request.principal!.id,
        transactionId: tx.id,
        totalAmount: Number(tx.total_amount),
        discountAmount: Number(tx.discount_amount),
        paymentMethod: "VIETQR",
        itemCount: lines.reduce((sum, line) => sum + line.qty, 0),
        posTerminal: tx.pos_terminal,
        startingDrawer: cashier.rows[0].device_mode === "PHYSICAL_POS"
          ? Number(cashier.rows[0].default_float_amount)
          : 0,
      });
      return { id: tx.id, payment_status: "PAID", already_paid: false };
    });
    response.json(result);
  });

  router.post("/transactions/:id/refund", async (request, response) => {
    const transactionId = parse(uuidSchema, request.params.id);
    const body = parse(refundSchema, request.body);
    if (new Set(body.items.map((item) => item.item_id)).size !== body.items.length) {
      throw new HttpError(400, "Duplicate refund lines are not allowed", "VALIDATION_ERROR");
    }
    const result = await inTransaction(database, async (client) => {
      await lockOpenStoreDay(client, request.principal!.storeId!);
      const txResult = await client.query<{
        id: string; store_id: string; payment_method: "CASH" | "VIETQR";
        payment_status: string; created_at: Date; paid_at: Date | null; pos_terminal: string; total_amount: string;
        rounding_diff: string; refund_rounding_version: number; same_day: boolean;
      }>(
        `SELECT id, store_id, payment_method, payment_status, created_at, paid_at, pos_terminal, total_amount,
                rounding_diff, refund_rounding_version,
                (COALESCE(paid_at, created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE = ${localDateSql()} AS same_day
         FROM pos_transactions WHERE id = $1 AND store_id = $2 FOR UPDATE`,
        [transactionId, request.principal!.storeId],
      );
      const tx = txResult.rows[0];
      if (!tx) throw new HttpError(404, "POS transaction not found", "NOT_FOUND");
      if (tx.payment_status !== "PAID") {
        throw new HttpError(409, "Only paid transactions can be refunded", "INVALID_PAYMENT_STATE");
      }
      const lines = await client.query<{
        id: string; product_id: string | null; plu: string; qty: string;
        refunded_qty: string; line_total: string; discount_amount: string;
        refunded_amount: string; refunded_discount_amount: string;
      }>(
        `SELECT id, product_id, plu, qty, refunded_qty, line_total, discount_amount,
                refunded_amount, refunded_discount_amount
         FROM pos_transaction_items
         WHERE transaction_id = $1 ORDER BY id FOR UPDATE`,
        [tx.id],
      );
      const byId = new Map(lines.rows.map((line) => [line.id, line]));
      const originalLineTotal = lines.rows.reduce((sum, line) => sum + Number(line.line_total), 0);
      const previouslyRefunded = lines.rows.reduce((sum, line) => sum + Number(line.refunded_amount), 0);
      if (tx.refund_rounding_version === 0 && Number(tx.rounding_diff) !== 0 &&
          lines.rows.some((line) => Number(line.refunded_qty) > 0)) {
        throw new HttpError(409, "Hóa đơn đã hoàn một phần theo cách tính cũ; cần đối soát thủ công trước khi hoàn tiếp", "REFUND_RECONCILIATION_REQUIRED");
      }
      let totalRefund = 0;
      let totalRefundDiscount = 0;
      let totalRefundQty = 0;
      const eventItems: Array<{ itemId: string; productId: string; qty: number; amount: number; discount: number }> = [];
      for (const requested of body.items) {
        const line = byId.get(requested.item_id);
        if (!line || !line.product_id) throw new HttpError(400, "Refund item is not part of this receipt", "INVALID_REFUND");
        const requestedMillis = Math.round(requested.qty * 1000);
        if (requestedMillis === 0 || Math.abs(requested.qty * 1000 - requestedMillis) > 0.000001) {
          throw new HttpError(400, "Số lượng hoàn chỉ được có tối đa 3 chữ số thập phân", "INVALID_REFUND");
        }
        const remainingMillis = Math.round(Number(line.qty) * 1000) - Math.round(Number(line.refunded_qty) * 1000);
        if (requestedMillis > remainingMillis) throw new HttpError(400, "Refund quantity exceeds the unrefunded quantity", "INVALID_REFUND");
        const remainingAmount = Number(line.line_total) - Number(line.refunded_amount);
        const refundAmount = requestedMillis === remainingMillis
          ? Math.round(remainingAmount * 100) / 100
          : Math.max(0, Math.min(remainingAmount,
            Math.round(Number(line.line_total) * (Number(line.refunded_qty) + requested.qty) / Number(line.qty) * 100) / 100
              - Number(line.refunded_amount)));
        const remainingDiscount = Number(line.discount_amount) - Number(line.refunded_discount_amount);
        const refundDiscount = requestedMillis === remainingMillis
          ? Math.round(remainingDiscount * 100) / 100
          : Math.max(0, Math.min(remainingDiscount,
            Math.round(Number(line.discount_amount) * (Number(line.refunded_qty) + requested.qty) / Number(line.qty) * 100) / 100
              - Number(line.refunded_discount_amount)));
        totalRefund += refundAmount;
        totalRefundDiscount += refundDiscount;
        totalRefundQty += requested.qty;
        eventItems.push({ itemId: line.id, productId: line.product_id, qty: requested.qty, amount: refundAmount, discount: refundDiscount });
        await client.query(
          `INSERT INTO store_shelf_inventory (store_id, product_id, current_qty)
           VALUES ($1, $2, 0) ON CONFLICT (store_id, product_id) DO NOTHING`,
          [tx.store_id, line.product_id],
        );
        const stock = await client.query<{ current_qty: string }>(
          `SELECT current_qty FROM store_shelf_inventory
           WHERE store_id = $1 AND product_id = $2 FOR UPDATE`,
          [tx.store_id, line.product_id],
        );
        if (!stock.rows[0]) throw new Error("Refund inventory row was not created");
        const updatedStock = await client.query<{ current_qty: string }>(
          `UPDATE store_shelf_inventory
           SET current_qty = current_qty + $3, updated_at = NOW()
           WHERE store_id = $1 AND product_id = $2 RETURNING current_qty`,
          [tx.store_id, line.product_id, requested.qty],
        );
        await client.query(
          `INSERT INTO inventory_history
             (store_id, product_id, change_type, qty_change, qty_after, reference_id, note, created_by)
           VALUES ($1, $2, 'ADJUSTMENT', $3, $4, $5, $6, $7)`,
          [tx.store_id, line.product_id, requested.qty, updatedStock.rows[0]!.current_qty, tx.id, `POS refund ${line.plu}`, request.principal!.id],
        );
        const refundedQty = Number(line.refunded_qty) + requested.qty;
        await client.query(
          `UPDATE pos_transaction_items
           SET refunded_qty = $2,
               refunded_amount = refunded_amount + $3,
               refunded_discount_amount = refunded_discount_amount + $4,
               is_refunded = ($2 >= qty)
           WHERE id = $1`,
          [line.id, refundedQty, refundAmount, refundDiscount],
        );
      }
      const fullyRefunded = lines.rows.every((line) => {
        const requested = body.items.find((item) => item.item_id === line.id);
        return Math.round(Number(line.refunded_qty) * 1000) + Math.round((requested?.qty ?? 0) * 1000)
          >= Math.round(Number(line.qty) * 1000);
      });
      totalRefund = calculateRefundPayment(
        Number(tx.total_amount), originalLineTotal, previouslyRefunded, totalRefund,
      );
      await client.query(
        `UPDATE pos_transactions SET payment_status = $2, refund_rounding_version = 1
         WHERE id = $1`,
        [tx.id, fullyRefunded ? "REFUNDED" : "PAID"],
      );
      if (tx.same_day) {
        const registerDate = tx.paid_at ?? tx.created_at;
        await client.query(
          `UPDATE store_cash_registers
           SET total_sales = GREATEST(COALESCE(total_sales, 0) - $3, 0),
               net_cash_receipt = CASE WHEN $4 = 'CASH'
                 THEN GREATEST(COALESCE(net_cash_receipt, 0) - $3, 0) ELSE net_cash_receipt END,
               qr_pay_total = CASE WHEN $4 = 'VIETQR'
                 THEN GREATEST(COALESCE(qr_pay_total, 0) - $3, 0) ELSE qr_pay_total END,
               discount_total = GREATEST(COALESCE(discount_total, 0) - $5, 0),
               items_sold_count = GREATEST(items_sold_count - $6, 0),
               updated_at = NOW()
           WHERE store_id = $1 AND register_date = ($2 AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE
             AND pos_terminal = $7
           `,
          [
            tx.store_id, registerDate, totalRefund, tx.payment_method,
            totalRefundDiscount, totalRefundQty, tx.pos_terminal,
          ],
        );
      } else {
        const event = await client.query<{ id: string }>(
          `INSERT INTO pos_refund_events
             (transaction_id, store_id, payment_method, amount, discount_amount, qty, created_by)
           VALUES ($1, $2, $3, $4, $5, $6, $7) RETURNING id`,
          [tx.id, tx.store_id, tx.payment_method, totalRefund, totalRefundDiscount, totalRefundQty, request.principal!.id],
        );
        for (const item of eventItems) {
          await client.query(
            `INSERT INTO pos_refund_event_items (refund_id, item_id, product_id, qty, base_amount, discount_amount)
             VALUES ($1, $2, $3, $4, $5, $6)`,
            [event.rows[0]!.id, item.itemId, item.productId, item.qty, item.amount, item.discount],
          );
        }
      }
      return { id: tx.id, payment_status: fullyRefunded ? "REFUNDED" : "PAID", refunded_amount: totalRefund };
    });
    response.json(result);
  });

  router.get("/summary/today", async (request, response) => {
    const result = await database.query(
      `SELECT (COALESCE(SUM(reg.total_sales), 0) - COALESCE(MAX(refunds.total), 0))::NUMERIC(14,2) AS total_sales,
              COALESCE(SUM(reg.customer_count), 0)::INT AS bill_count,
              (COALESCE(SUM(reg.net_cash_receipt), 0) - COALESCE(MAX(refunds.cash_total), 0))::NUMERIC(14,2) AS cash_total,
              (COALESCE(SUM(reg.qr_pay_total), 0) - COALESCE(MAX(refunds.qr_total), 0))::NUMERIC(14,2) AS qr_total,
              (COALESCE(SUM(reg.discount_total), 0) - COALESCE(MAX(refunds.discount_total), 0))::NUMERIC(14,2) AS discount_total,
              (COALESCE(SUM(reg.items_sold_count), 0) - COALESCE(MAX(refunds.qty), 0))::NUMERIC(14,3) AS items_sold_count,
              CASE WHEN COALESCE(SUM(reg.customer_count), 0) = 0 THEN 0
                   ELSE (COALESCE(SUM(reg.total_sales), 0) - COALESCE(MAX(refunds.total), 0)) / SUM(reg.customer_count) END AS average_basket,
              CASE WHEN BOOL_OR(reg.status = 'Open') THEN 'Open' ELSE 'Closed' END AS status
       FROM (SELECT $1::UUID AS store_id) AS target
       LEFT JOIN store_cash_registers AS reg ON reg.store_id = target.store_id AND reg.register_date = ${localDateSql()}
         AND NOT reg.is_ebt_daily
       LEFT JOIN LATERAL (
         SELECT SUM(amount) AS total, SUM(discount_amount) AS discount_total, SUM(qty) AS qty,
                SUM(amount) FILTER (WHERE payment_method = 'CASH') AS cash_total,
                SUM(amount) FILTER (WHERE payment_method = 'VIETQR') AS qr_total
         FROM pos_refund_events WHERE store_id = target.store_id
           AND (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE = ${localDateSql()}
       ) AS refunds ON TRUE`,
      [request.principal!.storeId],
    );
    response.json(result.rows[0] ?? {
      total_sales: 0, bill_count: 0, cash_total: 0, qr_total: 0,
      discount_total: 0, items_sold_count: 0, average_basket: 0, status: "Open",
    });
  });

  router.post("/registers/today/open", async (request, response) => {
    if (request.principal!.role !== "MS") throw new HttpError(403, "Chỉ quản lý cửa hàng được đối soát", "FORBIDDEN");
    await inTransaction(database, async (client) => {
      await lockOpenStoreDay(client, request.principal!.storeId!);
      await ensurePhysicalRegisters(client, request.principal!.storeId!);
    });
    response.json({ status: "Open" });
  });

  router.get("/registers/today", async (request, response) => {
    if (request.principal!.role !== "MS") throw new HttpError(403, "Chỉ quản lý cửa hàng được đối soát", "FORBIDDEN");
    const storeId = request.principal!.storeId!;
    const result = await database.query<{
      starting_drawer: string; cash_sales_net: string; vietqr_sales_net: string;
      discount_total: string; voucher_total: string; total_sales: string;
      write_off_total: string; bill_count: number;
      ending_drawer_counted: string | null; closed_at: Date | null;
    }>(
      `SELECT COALESCE(SUM(reg.starting_drawer), 0)::TEXT AS starting_drawer,
              (COALESCE(SUM(reg.net_cash_receipt), 0) + COALESCE(MAX(legacy.cash_total), 0) - COALESCE(MAX(refunds.cash_total), 0))::TEXT AS cash_sales_net,
              (COALESCE(SUM(reg.qr_pay_total), 0) + COALESCE(MAX(legacy.qr_total), 0) - COALESCE(MAX(refunds.qr_total), 0))::TEXT AS vietqr_sales_net,
              COALESCE(MAX(refunds.cash_total), 0)::TEXT AS cash_refunds_previous_days,
              COALESCE(MAX(refunds.qr_total), 0)::TEXT AS qr_refunds_previous_days,
              (COALESCE(SUM(reg.discount_total), 0) - COALESCE(MAX(refunds.discount_total), 0))::TEXT AS discount_total,
              COALESCE(SUM(reg.voucher_total), 0)::TEXT AS voucher_total,
              (COALESCE(SUM(reg.total_sales), 0) + COALESCE(MAX(legacy.total_sales), 0) - COALESCE(MAX(refunds.total), 0))::TEXT AS total_sales,
              COALESCE((SELECT SUM(issue.total_amount) FROM goods_issues AS issue
                        WHERE issue.store_id = $1 AND issue.issue_date = ${localDateSql()}
                          AND issue.status = 'POSTED'), SUM(reg.write_off_total), 0)::TEXT AS write_off_total,
              (COALESCE(SUM(reg.customer_count), 0) + COALESCE(MAX(legacy.bill_count), 0))::INT AS bill_count,
              closure.ending_drawer_counted::TEXT, closure.closed_at
       FROM (SELECT $1::UUID AS store_id) AS target
       LEFT JOIN store_cash_registers AS reg ON reg.store_id = target.store_id
          AND reg.register_date = ${localDateSql()} AND NOT reg.is_ebt_daily
       LEFT JOIN store_day_closures AS closure ON closure.store_id = target.store_id
          AND closure.register_date = ${localDateSql()}
       LEFT JOIN LATERAL (
         SELECT SUM(total_amount) AS total_sales,
                SUM(total_amount) FILTER (WHERE payment_method = 'CASH') AS cash_total,
                SUM(total_amount) FILTER (WHERE payment_method = 'VIETQR') AS qr_total,
                COUNT(*) AS bill_count
         FROM sales_orders
         WHERE store_id = target.store_id
           AND (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE = ${localDateSql()}
       ) AS legacy ON TRUE
       LEFT JOIN LATERAL (
         SELECT SUM(amount) AS total, SUM(discount_amount) AS discount_total,
                SUM(amount) FILTER (WHERE payment_method = 'CASH') AS cash_total,
                SUM(amount) FILTER (WHERE payment_method = 'VIETQR') AS qr_total
         FROM pos_refund_events
         WHERE store_id = target.store_id
           AND (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE = ${localDateSql()}
       ) AS refunds ON TRUE
       GROUP BY closure.ending_drawer_counted, closure.closed_at`,
      [storeId],
    );
    const row = result.rows[0]!;
    const amounts = calculateRevenue(Number(row.total_sales), Number(row.discount_total),
      Number(row.voucher_total), Number(row.write_off_total));
    const expected = Number(row.starting_drawer) + Number(row.cash_sales_net);
    response.json({
      ...row,
      gross_sales: amounts.grossSales,
      net_revenue: amounts.netRevenue,
      expected_ending_cash: expected,
      cash_variance: row.ending_drawer_counted == null ? null : Number(row.ending_drawer_counted) - expected,
      status: row.closed_at ? "Closed" : "Open",
    });
  });

  router.post("/registers/today/close", async (request, response) => {
    if (request.principal!.role !== "MS") throw new HttpError(403, "Chỉ quản lý cửa hàng được chốt ca", "FORBIDDEN");
    const body = parse(closeRegisterSchema, request.body);
    const storeId = request.principal!.storeId!;
    await inTransaction(database, async (client) => {
      await lockOpenStoreDay(client, storeId);
      await ensurePhysicalRegisters(client, storeId);
      const pending = await client.query(
        `SELECT id FROM pos_transactions
         WHERE store_id = $1 AND payment_status = 'PENDING'
         LIMIT 1`,
        [storeId],
      );
      if (pending.rows[0]) throw new HttpError(409, "Còn giao dịch VietQR chưa xác nhận", "PENDING_PAYMENT");
      await client.query(
        `INSERT INTO store_cash_registers (register_date, store_id, pos_terminal, starting_drawer, opened_by)
         VALUES (${localDateSql()}, $1, 'MS', 0, $2)
         ON CONFLICT (store_id, register_date, pos_terminal) DO NOTHING`,
        [storeId, request.principal!.id],
      );
      await client.query(
        `UPDATE store_cash_registers
         SET voucher_total = CASE WHEN pos_terminal = 'MS' THEN $2 ELSE voucher_total END,
             status = 'Closed', closed_by = $3, closed_at = NOW(), updated_at = NOW()
         WHERE store_id = $1 AND register_date = ${localDateSql()} AND NOT is_ebt_daily`,
        [storeId, body.voucher_total, request.principal!.id],
      );
      await client.query(
        `INSERT INTO store_day_closures (store_id, register_date, ending_drawer_counted, remarks, closed_by)
         VALUES ($1, ${localDateSql()}, $2, $3, $4)`,
        [storeId, body.ending_drawer_counted, body.remarks ?? null, request.principal!.id],
      );
    });
    response.json({ status: "Closed" });
  });

  router.get("/transactions", async (request, response) => {
    const limit = parse(z.coerce.number().int().min(1).max(200).default(50), request.query.limit);
    const result = await database.query(
      `SELECT tx.*,
              COALESCE(json_agg(json_build_object(
                'id', item.id, 'plu', item.plu, 'product_name', item.product_name,
                'qty', item.qty, 'unit_price', item.unit_price,
                'discount_amount', item.discount_amount, 'line_total', item.line_total,
                'is_refunded', item.is_refunded, 'refunded_qty', item.refunded_qty
              ) ORDER BY item.id) FILTER (WHERE item.id IS NOT NULL), '[]'::JSON) AS items
       FROM pos_transactions AS tx
       LEFT JOIN pos_transaction_items AS item ON item.transaction_id = tx.id
       WHERE tx.store_id = $1
       GROUP BY tx.id ORDER BY tx.created_at DESC LIMIT $2`,
      [request.principal!.storeId, limit],
    );
    response.json(result.rows);
  });

  return router;
}

export { openDailyRegister };
