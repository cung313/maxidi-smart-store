import { Router } from "express";
import ExcelJS from "exceljs";
import multer from "multer";
import { z } from "zod";
import type { Database } from "./db";
import { inTransaction } from "./db";
import { requireAuth } from "./auth";
import { HttpError } from "./errors";
import { dateSchema, parse, uuidSchema } from "./validation";
import { lockOpenStoreDay } from "./pos-services";
import { dateVn, reportSheet } from "./report-workbook";

const upload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 10 * 1024 * 1024, files: 1, fields: 5, parts: 6 },
});

type DailyMetric = {
  date: string;
  total_sales: string | null;
  write_off_amount: string | null;
  discount_amount: string | null;
  input_disposal_amount: string | null;
  total_cost_amount: string | null;
  total_cost_pct: string | null;
  voucher_total: string | null;
  gross_sales: string | null;
  net_revenue: string | null;
  cash_total: string | null;
  qr_total: string | null;
  customer_count: number | null;
  staff_hours: string | null;
  items_sold_count: string;
  write_off_pct: string | null;
  discount_pct: string | null;
  cash_pct: string | null;
  qr_pct: string | null;
  avg_basket_value: string | null;
};

const dailyMetricsSql = (fillDates: boolean) => `
  WITH registers AS (
    SELECT register_date AS day, store_id,
           SUM(total_sales + CASE WHEN is_ebt_daily THEN 0 ELSE COALESCE(voucher_total, 0) END) AS total_sales,
           SUM(net_cash_receipt) AS cash_total,
           SUM(qr_pay_total) AS qr_total,
           SUM(discount_total) AS discount_total,
           SUM(write_off_total) AS write_off_total,
           SUM(input_disposal_total) AS input_disposal_total,
           SUM(voucher_total) AS voucher_total,
           SUM(customer_count)::INT AS customer_count,
           SUM(items_sold_count)::NUMERIC(14,3) AS items_sold_count,
           BOOL_OR(is_imported) AS imported,
           BOOL_OR(is_ebt_daily) AS ebt_daily
    FROM (
      SELECT reg.*,
             COALESCE(reg.remarks = 'Imported daily report', FALSE) AS is_imported,
             BOOL_OR(COALESCE(reg.remarks = 'Imported daily report', FALSE))
               OVER (PARTITION BY reg.register_date, reg.store_id) AS has_import,
             BOOL_OR(reg.is_ebt_daily) OVER (PARTITION BY reg.register_date, reg.store_id) AS has_ebt,
             BOOL_OR(NOT reg.is_ebt_daily AND
               (reg.total_sales IS NOT NULL OR reg.customer_count > 0 OR reg.net_cash_receipt IS NOT NULL
                OR reg.qr_pay_total IS NOT NULL))
               OVER (PARTITION BY reg.register_date, reg.store_id) AS has_live_register
      FROM store_cash_registers AS reg
      WHERE reg.register_date BETWEEN COALESCE($1::DATE, DATE '0001-01-01') AND COALESCE($2::DATE, DATE '9999-12-31')
        AND ($3::UUID IS NULL OR reg.store_id = $3::UUID)
    ) AS selected_registers
    WHERE CASE WHEN has_import THEN is_imported
               WHEN has_live_register THEN NOT is_ebt_daily
               WHEN has_ebt THEN is_ebt_daily
               ELSE TRUE END
    GROUP BY register_date, store_id
  ),
  pos_sales AS (
    SELECT (COALESCE(tx.paid_at, tx.created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE AS day,
           tx.store_id,
           SUM(tx.total_amount - COALESCE(refunds.amount, 0)) AS total_sales,
           SUM(CASE WHEN tx.payment_method = 'CASH' THEN tx.total_amount - COALESCE(refunds.amount, 0) ELSE 0 END) AS cash_total,
           SUM(CASE WHEN tx.payment_method = 'VIETQR' THEN tx.total_amount - COALESCE(refunds.amount, 0) ELSE 0 END) AS qr_total,
           SUM(tx.discount_amount - COALESCE(refunds.discount, 0)) AS discount_total,
           COUNT(DISTINCT tx.tx_number)::INT AS customer_count
    FROM pos_transactions AS tx
    LEFT JOIN LATERAL (
      SELECT CASE WHEN tx.refund_rounding_version = 0 THEN COALESCE(SUM(item.refunded_amount), 0)
                  ELSE COALESCE(ROUND(SUM(item.refunded_amount) * tx.total_amount /
                                      NULLIF(SUM(item.line_total), 0), 2), 0) END
               - COALESCE((SELECT SUM(event.amount) FROM pos_refund_events AS event WHERE event.transaction_id = tx.id), 0) AS amount,
             SUM(item.refunded_discount_amount)
               - COALESCE((SELECT SUM(event.discount_amount) FROM pos_refund_events AS event WHERE event.transaction_id = tx.id), 0) AS discount
      FROM pos_transaction_items AS item WHERE item.transaction_id = tx.id
    ) AS refunds ON TRUE
    WHERE tx.payment_status IN ('PAID', 'REFUNDED')
      AND (COALESCE(tx.paid_at, tx.created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE BETWEEN COALESCE($1::DATE, DATE '0001-01-01') AND COALESCE($2::DATE, DATE '9999-12-31')
      AND ($3::UUID IS NULL OR tx.store_id = $3::UUID)
    GROUP BY (COALESCE(tx.paid_at, tx.created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE, tx.store_id
  ),
  pos_items AS (
    SELECT (COALESCE(tx.paid_at, tx.created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE AS day,
           tx.store_id, COALESCE(SUM(item.qty - item.refunded_qty +
             COALESCE((SELECT SUM(refund_item.qty) FROM pos_refund_event_items AS refund_item WHERE refund_item.item_id = item.id), 0)), 0)::NUMERIC(14,3) AS items_sold_count
    FROM pos_transactions AS tx
    JOIN pos_transaction_items AS item ON item.transaction_id = tx.id
    WHERE tx.payment_status IN ('PAID', 'REFUNDED')
      AND (COALESCE(tx.paid_at, tx.created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE BETWEEN COALESCE($1::DATE, DATE '0001-01-01') AND COALESCE($2::DATE, DATE '9999-12-31')
      AND ($3::UUID IS NULL OR tx.store_id = $3::UUID)
    GROUP BY (COALESCE(tx.paid_at, tx.created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE, tx.store_id
  ),
  pos AS (
    SELECT sales.*, COALESCE(items.items_sold_count, 0)::NUMERIC(14,3) AS items_sold_count
    FROM pos_sales AS sales
    LEFT JOIN pos_items AS items USING (day, store_id)
  ),
  legacy_sales AS (
    SELECT (sales.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE AS day,
           sales.store_id,
           SUM(sales.total_amount) AS total_sales,
           SUM(CASE WHEN sales.payment_method = 'CASH' THEN sales.total_amount ELSE 0 END) AS cash_total,
           SUM(CASE WHEN sales.payment_method = 'VIETQR' THEN sales.total_amount ELSE 0 END) AS qr_total,
           COUNT(DISTINCT sales.order_code)::INT AS customer_count
    FROM sales_orders AS sales
    WHERE (sales.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE BETWEEN COALESCE($1::DATE, DATE '0001-01-01') AND COALESCE($2::DATE, DATE '9999-12-31')
      AND ($3::UUID IS NULL OR sales.store_id = $3::UUID)
    GROUP BY (sales.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE, sales.store_id
  ),
  legacy_items AS (
    SELECT (sales.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE AS day,
           sales.store_id, COALESCE(SUM(item.qty_sold), 0)::NUMERIC(14,3) AS items_sold_count
    FROM sales_orders AS sales
    JOIN sales_order_items AS item ON item.order_id = sales.id
    WHERE (sales.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE BETWEEN COALESCE($1::DATE, DATE '0001-01-01') AND COALESCE($2::DATE, DATE '9999-12-31')
      AND ($3::UUID IS NULL OR sales.store_id = $3::UUID)
    GROUP BY (sales.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE, sales.store_id
  ),
  legacy AS (
    SELECT sales.*, COALESCE(items.items_sold_count, 0)::NUMERIC(14,3) AS items_sold_count
    FROM legacy_sales AS sales
    LEFT JOIN legacy_items AS items USING (day, store_id)
  ),
  issues AS (
    SELECT issue.issue_date AS day, issue.store_id, SUM(issue.total_amount) AS total_amount
    FROM goods_issues AS issue
    WHERE issue.status = 'POSTED' AND issue.issue_date BETWEEN COALESCE($1::DATE, DATE '0001-01-01') AND COALESCE($2::DATE, DATE '9999-12-31')
      AND ($3::UUID IS NULL OR issue.store_id = $3::UUID)
    GROUP BY issue.issue_date, issue.store_id
  ),
  refund_events AS (
    SELECT (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE AS day, store_id,
           SUM(amount) AS amount,
           SUM(amount) FILTER (WHERE payment_method = 'CASH') AS cash_total,
           SUM(amount) FILTER (WHERE payment_method = 'VIETQR') AS qr_total,
           SUM(discount_amount) AS discount_total, SUM(qty) AS qty
    FROM pos_refund_events
    WHERE (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE BETWEEN COALESCE($1::DATE, DATE '0001-01-01') AND COALESCE($2::DATE, DATE '9999-12-31')
      AND ($3::UUID IS NULL OR store_id = $3::UUID)
    GROUP BY (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE, store_id
  ),
  combined AS (
    SELECT COALESCE(reg.day, pos.day, legacy.day, issues.day, refund.day) AS day,
           COALESCE(reg.store_id, pos.store_id, legacy.store_id, issues.store_id, refund.store_id) AS store_id,
           CASE WHEN reg.day IS NULL AND pos.day IS NULL AND legacy.day IS NULL AND refund.day IS NULL THEN NULL
                WHEN reg.ebt_daily AND (pos.day IS NOT NULL OR legacy.day IS NOT NULL OR refund.day IS NOT NULL)
                  THEN COALESCE(pos.total_sales, 0) + COALESCE(legacy.total_sales, 0)
                WHEN reg.imported THEN reg.total_sales
                WHEN reg.total_sales IS NOT NULL THEN reg.total_sales + COALESCE(legacy.total_sales, 0)
                ELSE COALESCE(pos.total_sales, 0) + COALESCE(legacy.total_sales, 0) END - COALESCE(refund.amount, 0) AS total_sales,
           CASE WHEN reg.day IS NULL AND pos.day IS NULL AND legacy.day IS NULL AND refund.day IS NULL THEN NULL
                WHEN reg.ebt_daily AND (pos.day IS NOT NULL OR legacy.day IS NOT NULL OR refund.day IS NOT NULL)
                  THEN COALESCE(pos.cash_total, 0) + COALESCE(legacy.cash_total, 0)
                WHEN reg.ebt_daily THEN reg.cash_total
                WHEN reg.imported THEN COALESCE(reg.cash_total, 0)
                WHEN reg.total_sales IS NOT NULL THEN COALESCE(reg.cash_total, 0) + COALESCE(legacy.cash_total, 0)
                ELSE COALESCE(pos.cash_total, 0) + COALESCE(legacy.cash_total, 0) END - COALESCE(refund.cash_total, 0) AS cash_total,
           CASE WHEN reg.day IS NULL AND pos.day IS NULL AND legacy.day IS NULL AND refund.day IS NULL THEN NULL
                WHEN reg.ebt_daily AND (pos.day IS NOT NULL OR legacy.day IS NOT NULL OR refund.day IS NOT NULL)
                  THEN COALESCE(pos.qr_total, 0) + COALESCE(legacy.qr_total, 0)
                WHEN reg.ebt_daily THEN reg.qr_total
                WHEN reg.imported THEN COALESCE(reg.qr_total, 0)
                WHEN reg.total_sales IS NOT NULL THEN COALESCE(reg.qr_total, 0) + COALESCE(legacy.qr_total, 0)
                ELSE COALESCE(pos.qr_total, 0) + COALESCE(legacy.qr_total, 0) END - COALESCE(refund.qr_total, 0) AS qr_total,
           CASE WHEN reg.day IS NULL AND pos.day IS NULL AND legacy.day IS NULL AND refund.day IS NULL THEN NULL
                WHEN reg.ebt_daily AND (pos.day IS NOT NULL OR legacy.day IS NOT NULL OR refund.day IS NOT NULL)
                  THEN COALESCE(pos.discount_total, 0)
                WHEN reg.total_sales IS NOT NULL THEN reg.discount_total
                ELSE COALESCE(pos.discount_total, 0) END - COALESCE(refund.discount_total, 0) AS discount_total,
           CASE WHEN reg.day IS NULL AND pos.day IS NULL AND legacy.day IS NULL AND refund.day IS NULL THEN NULL
                WHEN reg.ebt_daily AND (pos.day IS NOT NULL OR legacy.day IS NOT NULL OR refund.day IS NOT NULL)
                  THEN 0 ELSE reg.voucher_total END AS voucher_total,
           CASE WHEN reg.day IS NULL AND pos.day IS NULL AND legacy.day IS NULL AND refund.day IS NULL THEN NULL
                WHEN reg.ebt_daily AND (pos.day IS NOT NULL OR legacy.day IS NOT NULL OR refund.day IS NOT NULL)
                  THEN COALESCE(pos.customer_count, 0) + COALESCE(legacy.customer_count, 0)
                WHEN reg.imported THEN reg.customer_count
                WHEN reg.total_sales IS NOT NULL THEN reg.customer_count + COALESCE(legacy.customer_count, 0)
                ELSE COALESCE(pos.customer_count, 0) + COALESCE(legacy.customer_count, 0) END AS customer_count,
           CASE WHEN reg.ebt_daily AND (pos.day IS NOT NULL OR legacy.day IS NOT NULL OR refund.day IS NOT NULL)
                  THEN COALESCE(pos.items_sold_count, 0) + COALESCE(legacy.items_sold_count, 0)
                WHEN reg.imported THEN reg.items_sold_count
                WHEN reg.total_sales IS NOT NULL THEN reg.items_sold_count + COALESCE(legacy.items_sold_count, 0)
                ELSE COALESCE(pos.items_sold_count, 0) + COALESCE(legacy.items_sold_count, 0) END - COALESCE(refund.qty, 0) AS items_sold_count,
           COALESCE(issues.total_amount, reg.write_off_total) AS write_off_amount,
           reg.input_disposal_total
    FROM registers AS reg
    FULL JOIN pos ON pos.day = reg.day AND pos.store_id = reg.store_id
    FULL JOIN legacy ON legacy.day = COALESCE(reg.day, pos.day)
                    AND legacy.store_id = COALESCE(reg.store_id, pos.store_id)
    FULL JOIN issues ON issues.day = COALESCE(reg.day, pos.day, legacy.day)
                    AND issues.store_id = COALESCE(reg.store_id, pos.store_id, legacy.store_id)
    FULL JOIN refund_events AS refund ON refund.day = COALESCE(reg.day, pos.day, legacy.day, issues.day)
                    AND refund.store_id = COALESCE(reg.store_id, pos.store_id, legacy.store_id, issues.store_id)
  ),
  date_rows AS (
    ${fillDates ? "SELECT generate_series($1::DATE, $2::DATE, INTERVAL '1 day')::DATE AS day" : "SELECT DISTINCT day FROM combined"}
  )
  SELECT dates.day::TEXT AS date,
         CASE WHEN COUNT(data.day) > 0 AND COUNT(data.total_sales) = COUNT(data.day)
              THEN SUM(data.total_sales) END::NUMERIC(14,2)::TEXT AS total_sales,
         CASE WHEN COUNT(data.day) > 0 AND COUNT(data.write_off_amount) = COUNT(data.day)
              THEN SUM(data.write_off_amount) END::NUMERIC(14,2)::TEXT AS write_off_amount,
         CASE WHEN COUNT(data.day) > 0 AND COUNT(data.discount_total) = COUNT(data.day)
              THEN SUM(data.discount_total) END::NUMERIC(14,2)::TEXT AS discount_amount,
         CASE WHEN COUNT(data.day) > 0 AND COUNT(data.input_disposal_total) = COUNT(data.day)
              THEN SUM(data.input_disposal_total) END::NUMERIC(14,2)::TEXT AS input_disposal_amount,
         CASE WHEN COUNT(data.day) > 0 AND COUNT(data.input_disposal_total) = COUNT(data.day)
                   AND COUNT(data.write_off_amount) = COUNT(data.day)
                   AND COUNT(data.discount_total) = COUNT(data.day)
              THEN SUM(data.write_off_amount + data.discount_total + data.input_disposal_total)
         END::NUMERIC(14,2)::TEXT AS total_cost_amount,
         CASE WHEN SUM(data.total_sales) > 0 AND COUNT(data.total_sales) = COUNT(data.day)
                   AND COUNT(data.day) > 0 AND COUNT(data.input_disposal_total) = COUNT(data.day)
                   AND COUNT(data.write_off_amount) = COUNT(data.day)
                   AND COUNT(data.discount_total) = COUNT(data.day)
              THEN ROUND(SUM(data.write_off_amount + data.discount_total + data.input_disposal_total) * 100
                         / SUM(data.total_sales), 2)
         END::TEXT AS total_cost_pct,
         SUM(data.voucher_total)::NUMERIC(14,2)::TEXT AS voucher_total,
         CASE WHEN COUNT(data.day) > 0 AND COUNT(data.cash_total) = COUNT(data.day)
              THEN SUM(data.cash_total) END::NUMERIC(14,2)::TEXT AS cash_total,
         CASE WHEN COUNT(data.day) > 0 AND COUNT(data.qr_total) = COUNT(data.day)
              THEN SUM(data.qr_total) END::NUMERIC(14,2)::TEXT AS qr_total,
         CASE WHEN COUNT(data.day) > 0 AND COUNT(data.customer_count) = COUNT(data.day)
              THEN SUM(data.customer_count) END::INT AS customer_count,
         (SELECT SUM(hours.staff_hours) FROM store_cash_registers AS hours
                   WHERE hours.register_date = dates.day
                     AND ($3::UUID IS NULL OR hours.store_id = $3::UUID))::NUMERIC(14,2)::TEXT AS staff_hours,
         COALESCE(SUM(data.items_sold_count), 0)::NUMERIC(14,3)::TEXT AS items_sold_count,
         CASE WHEN SUM(data.total_sales) > 0 AND COUNT(data.total_sales) = COUNT(data.day) AND COUNT(data.write_off_amount) = COUNT(data.day)
              THEN ROUND(SUM(data.write_off_amount) * 100 / SUM(data.total_sales), 2) END::TEXT AS write_off_pct,
         CASE WHEN SUM(data.total_sales) > 0 AND COUNT(data.total_sales) = COUNT(data.day) AND COUNT(data.discount_total) = COUNT(data.day)
              THEN ROUND(SUM(data.discount_total) * 100 / SUM(data.total_sales), 2) END::TEXT AS discount_pct,
         CASE WHEN SUM(data.total_sales) > 0 AND COUNT(data.total_sales) = COUNT(data.day) AND COUNT(data.cash_total) = COUNT(data.day)
              THEN ROUND(SUM(data.cash_total) * 100 / SUM(data.total_sales), 2) END::TEXT AS cash_pct,
         CASE WHEN SUM(data.total_sales) > 0 AND COUNT(data.total_sales) = COUNT(data.day) AND COUNT(data.qr_total) = COUNT(data.day)
              THEN ROUND(SUM(data.qr_total) * 100 / SUM(data.total_sales), 2) END::TEXT AS qr_pct,
         CASE WHEN SUM(data.customer_count) > 0 AND COUNT(data.total_sales) = COUNT(data.day) AND COUNT(data.customer_count) = COUNT(data.day)
              THEN ROUND(SUM(data.total_sales) / SUM(data.customer_count), 2) END::TEXT AS avg_basket_value
  FROM date_rows AS dates
  LEFT JOIN combined AS data ON data.day = dates.day
  GROUP BY dates.day
  ORDER BY dates.day`;

const normalizeHeader = (value: string) => value
  .normalize("NFD")
  .replace(/[\u0300-\u036f]/g, "")
  .replace(/[đĐ]/g, "d")
  .toLowerCase()
  .replace(/[^a-z0-9]+/g, " ")
  .trim();

const HEADER_ALIASES = {
  date: ["date", "ngay", "ngay ban", "ngay ket ca", "register date"],
  revenue: ["revenue", "total sales", "sales", "doanh thu", "tong doanh thu", "total revenue"],
  writeOff: ["write off", "writeoff", "huy", "huy hang", "gia tri huy", "write off amount"],
  discount: ["discount", "discount amount", "giam gia", "tong giam gia"],
  customers: ["customer", "customers", "bill", "bills", "customer count", "so khach", "so hoa don", "hoa don"],
  items: ["qty sold", "items sold", "item qty", "quantity sold", "so luong ban", "sl ban"],
  cash: ["cash", "cash total", "cash sales", "tien mat", "doanh thu tien mat"],
  qr: ["qr", "vietqr", "qr pay", "qr pay total", "tien qr", "vietqr total"],
  document: ["doc no", "document number", "so chung tu", "docno"],
} as const;

function parseCsv(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let value = "";
  let quoted = false;
  const source = text.replace(/^\uFEFF/, "");
  for (let index = 0; index < source.length; index += 1) {
    const character = source[index]!;
    if (quoted && character === '"' && source[index + 1] === '"') {
      value += '"';
      index += 1;
    } else if (character === '"') {
      quoted = !quoted;
    } else if (!quoted && character === ",") {
      row.push(value);
      value = "";
    } else if (!quoted && (character === "\n" || character === "\r")) {
      if (character === "\r" && source[index + 1] === "\n") index += 1;
      row.push(value);
      value = "";
      if (row.some((cell) => cell.trim() !== "")) rows.push(row);
      row = [];
    } else {
      value += character;
    }
  }
  if (quoted) throw new HttpError(400, "CSV contains an unclosed quoted field", "INVALID_IMPORT");
  if (value !== "" || row.length) {
    row.push(value);
    if (row.some((cell) => cell.trim() !== "")) rows.push(row);
  }
  return rows;
}

function parseDateCell(value: unknown): string {
  if (value instanceof Date && !Number.isNaN(value.valueOf())) {
    return `${value.getFullYear()}-${String(value.getMonth() + 1).padStart(2, "0")}-${String(value.getDate()).padStart(2, "0")}`;
  }
  const text = String(value ?? "").trim();
  const iso = /^(\d{4})-(\d{1,2})-(\d{1,2})$/.exec(text);
  const local = /^(\d{1,2})[/-](\d{1,2})[/-](\d{4})$/.exec(text);
  const match = iso
    ? [iso[1]!, iso[2]!, iso[3]!]
    : local ? [local[3]!, local[2]!, local[1]!] : null;
  if (!match) throw new HttpError(400, `Invalid report date: ${text}`, "INVALID_IMPORT");
  const [year, month, day] = match.map(Number);
  const date = new Date(Date.UTC(year!, month! - 1, day!));
  if (date.getUTCFullYear() !== year || date.getUTCMonth() !== month! - 1 || date.getUTCDate() !== day) {
    throw new HttpError(400, `Invalid report date: ${text}`, "INVALID_IMPORT");
  }
  return `${year!.toString().padStart(4, "0")}-${month!.toString().padStart(2, "0")}-${day!.toString().padStart(2, "0")}`;
}

function parseAmount(value: unknown, field: string, optional = false): number | null {
  if (value == null || String(value).trim() === "") {
    if (optional) return null;
    throw new HttpError(400, `Missing ${field} value`, "INVALID_IMPORT");
  }
  if (typeof value === "number") {
    if (!Number.isFinite(value) || value < 0) throw new HttpError(400, `Invalid ${field} value`, "INVALID_IMPORT");
    return Math.round(value * 100) / 100;
  }
  let text = String(value).trim().replace(/[\s\u00a0₫đ]/gi, "");
  if (/^-/.test(text)) throw new HttpError(400, `Invalid ${field} value`, "INVALID_IMPORT");
  const lastSeparator = Math.max(text.lastIndexOf(","), text.lastIndexOf("."));
  const decimalDigits = lastSeparator < 0 ? 0 : text.length - lastSeparator - 1;
  if (lastSeparator >= 0 && decimalDigits > 0 && decimalDigits <= 2) {
    const decimal = text.slice(lastSeparator + 1);
    text = `${text.slice(0, lastSeparator).replace(/[,.]/g, "")}.${decimal}`;
  } else {
    text = text.replace(/[,.]/g, "");
  }
  const amount = Number(text);
  if (!Number.isFinite(amount) || amount < 0) throw new HttpError(400, `Invalid ${field} value`, "INVALID_IMPORT");
  return Math.round(amount * 100) / 100;
}

function parseCount(value: unknown, field: string): number | null {
  const amount = parseAmount(value, field, true);
  if (amount === null) return null;
  if (!Number.isInteger(amount) || amount > 2_000_000_000) {
    throw new HttpError(400, `Invalid ${field} value`, "INVALID_IMPORT");
  }
  return amount;
}

function parseRows(rows: unknown[][]) {
  if (rows.length < 2) throw new HttpError(400, "The import file has no data rows", "INVALID_IMPORT");
  if (rows.length > 5001) throw new HttpError(400, "The import file may contain at most 5,000 rows", "INVALID_IMPORT");
  const headers = rows[0]!.map((cell) => normalizeHeader(String(cell ?? "")));
  const findHeader = (field: keyof typeof HEADER_ALIASES) =>
    headers.findIndex((header) => (HEADER_ALIASES[field] as readonly string[]).includes(header));
  const columns = {
    date: findHeader("date"),
    revenue: findHeader("revenue"),
    writeOff: findHeader("writeOff"),
    discount: findHeader("discount"),
    customers: findHeader("customers"),
    items: findHeader("items"),
    cash: findHeader("cash"),
    qr: findHeader("qr"),
    document: findHeader("document"),
  };
  if (columns.date < 0 || columns.revenue < 0) {
    throw new HttpError(400, "Required headers: Date/Ngày and Revenue/Doanh thu", "INVALID_IMPORT_HEADERS");
  }
  const parsed = rows.slice(1).map((cells, rowIndex) => {
    const cell = (index: number) => index < 0 ? null : cells[index] ?? null;
    const registerDate = parseDateCell(cell(columns.date));
    const totalSales = parseAmount(cell(columns.revenue), `Revenue on row ${rowIndex + 2}`)!;
    return {
      registerDate,
      totalSales,
      writeOffTotal: parseAmount(cell(columns.writeOff), "Write Off", true),
      discountTotal: parseAmount(cell(columns.discount), "Discount", true),
      customerCount: parseCount(cell(columns.customers), "Customer/Bill count"),
      itemsSoldCount: parseCount(cell(columns.items), "Quantity sold"),
      cashTotal: parseAmount(cell(columns.cash), "Cash", true),
      qrTotal: parseAmount(cell(columns.qr), "QR Pay", true),
      docNo: cell(columns.document) == null ? null : String(cell(columns.document)).trim().slice(0, 40) || null,
    };
  });
  if (new Set(parsed.map((row) => row.registerDate)).size !== parsed.length) {
    throw new HttpError(400, "Only one daily report per date is allowed in an import file", "INVALID_IMPORT");
  }
  return parsed;
}

async function workbookRows(buffer: Buffer, extension: string): Promise<unknown[][]> {
  if (extension === ".csv") return parseCsv(buffer.toString("utf8"));
  const workbook = new ExcelJS.Workbook();
  const ownedBuffer = new ArrayBuffer(buffer.byteLength);
  new Uint8Array(ownedBuffer).set(buffer);
  await workbook.xlsx.load(ownedBuffer);
  const sheet = workbook.worksheets[0];
  if (!sheet) throw new HttpError(400, "The workbook does not contain a worksheet", "INVALID_IMPORT");
  if (sheet.rowCount > 5001 || sheet.columnCount > 64) {
    throw new HttpError(400, "The workbook is too large for a daily report import", "INVALID_IMPORT");
  }
  const rows: unknown[][] = [];
  sheet.eachRow({ includeEmpty: false }, (row) => {
    const values: unknown[] = [];
    row.eachCell({ includeEmpty: true }, (cell, columnNumber) => {
      const value = cell.value;
      if (value && typeof value === "object" && !(value instanceof Date)) {
        const cellValue = value as { formula?: string; sharedFormula?: string; result?: unknown; text?: string };
        if (cellValue.formula || cellValue.sharedFormula) {
          throw new HttpError(400, "Formula cells are not allowed in imported reports", "INVALID_IMPORT");
        }
        values[columnNumber - 1] = cellValue.result ?? cellValue.text ?? "";
      } else {
        values[columnNumber - 1] = value;
      }
    });
    rows.push(values);
  });
  return rows;
}

export async function getDailyMetrics(database: Database, from: string, to: string, storeId: string | null) {
  const result = await database.query<DailyMetric>(dailyMetricsSql(true), [from, to, storeId]);
  return result.rows.map((row) => {
    const sales = row.total_sales === null ? null : Number(row.total_sales);
    return {
      ...row,
      gross_sales: sales === null || row.discount_amount === null
        ? null : (sales + Number(row.discount_amount)).toFixed(2),
      net_revenue: sales === null || row.write_off_amount === null
        ? null : (sales - Number(row.write_off_amount)).toFixed(2),
      productivity: sales !== null && Number(row.staff_hours) > 0
        ? Math.round(sales / Number(row.staff_hours))
        : null,
    };
  });
}

export async function getRevenueMetrics(
  database: Database, from: string | null, to: string | null, storeId: string | null,
) {
  const result = await database.query<DailyMetric>(dailyMetricsSql(false), [from, to, storeId]);
  const summary = result.rows.reduce((acc, row) => {
    acc.totalRevenue += Number(row.total_sales);
    acc.orderCount += Number(row.customer_count);
    return acc;
  }, { totalRevenue: 0, orderCount: 0 });
  return {
    total_revenue: summary.totalRevenue.toFixed(2),
    order_count: summary.orderCount,
    average_order_value: (summary.orderCount ? summary.totalRevenue / summary.orderCount : 0).toFixed(2),
  };
}

function total(rows: DailyMetric[], field: "total_sales" | "write_off_amount" | "discount_amount" | "cash_total" | "qr_total" | "customer_count" | "items_sold_count" | "gross_sales" | "net_revenue") {
  return rows.some((row) => row[field] === null)
    ? null : rows.reduce((sum, row) => sum + Number(row[field]), 0);
}

function dateOffset(date: string, days: number) {
  const result = new Date(`${date}T00:00:00Z`);
  result.setUTCDate(result.getUTCDate() + days);
  return result.toISOString().slice(0, 10);
}

function mondayFor(date: string) {
  const parsed = new Date(`${date}T00:00:00Z`);
  if (parsed.getUTCDay() !== 1) {
    throw new HttpError(400, "week_start must be a Monday", "VALIDATION_ERROR");
  }
  return date;
}

async function getWeeklyReport(database: Database, weekStart: string, storeId: string | null) {
  const metrics = await getDailyMetrics(database, dateOffset(weekStart, -7), dateOffset(weekStart, 6), storeId);
  const byDate = new Map(metrics.map((row) => [row.date, row]));
  const days = Array.from({ length: 7 }, (_, index) => {
    const date = dateOffset(weekStart, index);
    const current = byDate.get(date)!;
    const previous = byDate.get(dateOffset(date, -7))!;
    const lastSales = previous.total_sales === null ? null : Number(previous.total_sales);
    const sales = current.total_sales === null ? null : Number(current.total_sales);
    return {
      date,
      total_sales: sales,
      last_week_sales: lastSales,
      wow_pct: lastSales === null || lastSales === 0 || sales === null
        ? null : Math.round((sales - lastSales) / lastSales * 10_000) / 100,
      write_off_amount: current.write_off_amount === null ? null : Number(current.write_off_amount),
      last_week_write_off_amount: previous.write_off_amount === null ? null : Number(previous.write_off_amount),
      discount_amount: current.discount_amount === null ? null : Number(current.discount_amount),
      last_week_discount_amount: previous.discount_amount === null ? null : Number(previous.discount_amount),
      gross_sales: current.gross_sales === null ? null : Number(current.gross_sales),
      net_revenue: current.net_revenue === null ? null : Number(current.net_revenue),
      write_off_pct: current.write_off_pct === null ? null : Number(current.write_off_pct),
      discount_pct: current.discount_pct === null ? null : Number(current.discount_pct),
      customer_count: current.customer_count,
      last_week_customer_count: previous.customer_count,
      items_sold_count: current.items_sold_count,
      last_week_items_sold_count: previous.items_sold_count,
    };
  });
  const current = metrics.filter((row) => row.date >= weekStart && row.date <= dateOffset(weekStart, 6));
  const previous = metrics.filter((row) => row.date >= dateOffset(weekStart, -7) && row.date < weekStart);
  const products = await database.query<{
    store_id: string;
    store_code: string;
    store_name: string;
    product_id: string;
    plu: string;
    name: string;
    uom: string;
    qty_per_uom: string;
    lead_time_days: number;
    stock_qty: string;
    min_qty: string;
    week_qty: string;
    last_week_qty: string;
    avg_daily_qty: string;
    last_week_avg_daily_qty: string;
  }>(
    `WITH sold AS (
       SELECT tx.store_id, item.product_id,
              SUM(item.qty - item.refunded_qty + COALESCE(refunds.qty, 0)) FILTER (
                WHERE (COALESCE(tx.paid_at, tx.created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE >= $1::DATE
                  AND (COALESCE(tx.paid_at, tx.created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE < $1::DATE + 7
              ) AS current_qty,
              SUM(item.qty - item.refunded_qty + COALESCE(refunds.qty, 0)) FILTER (
                WHERE (COALESCE(tx.paid_at, tx.created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE >= $1::DATE - 7
                  AND (COALESCE(tx.paid_at, tx.created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE < $1::DATE
              ) AS last_qty
       FROM pos_transactions AS tx
       JOIN pos_transaction_items AS item ON item.transaction_id = tx.id
       LEFT JOIN LATERAL (
         SELECT SUM(qty) AS qty FROM pos_refund_event_items WHERE item_id = item.id
       ) AS refunds ON TRUE
       WHERE tx.payment_status IN ('PAID', 'REFUNDED')
         AND (COALESCE(tx.paid_at, tx.created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE >= $1::DATE - 7
         AND (COALESCE(tx.paid_at, tx.created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE < $1::DATE + 7
         AND ($2::UUID IS NULL OR tx.store_id = $2::UUID)
       GROUP BY tx.store_id, item.product_id
       UNION ALL
       SELECT event.store_id, item.product_id,
              -SUM(item.qty) FILTER (
                WHERE (event.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE >= $1::DATE
                  AND (event.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE < $1::DATE + 7
              ),
              -SUM(item.qty) FILTER (
                WHERE (event.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE >= $1::DATE - 7
                  AND (event.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE < $1::DATE
              )
       FROM pos_refund_events AS event JOIN pos_refund_event_items AS item ON item.refund_id = event.id
       WHERE (event.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE >= $1::DATE - 7
         AND (event.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE < $1::DATE + 7
         AND ($2::UUID IS NULL OR event.store_id = $2::UUID)
       GROUP BY event.store_id, item.product_id
       UNION ALL
       SELECT sales.store_id, item.product_id,
              SUM(item.qty_sold) FILTER (
                WHERE (sales.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE >= $1::DATE
                  AND (sales.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE < $1::DATE + 7
              ),
              SUM(item.qty_sold) FILTER (
                WHERE (sales.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE >= $1::DATE - 7
                  AND (sales.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE < $1::DATE
              )
       FROM sales_orders AS sales
       JOIN sales_order_items AS item ON item.order_id = sales.id
       WHERE (sales.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE >= $1::DATE - 7
         AND (sales.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE < $1::DATE + 7
         AND ($2::UUID IS NULL OR sales.store_id = $2::UUID)
       GROUP BY sales.store_id, item.product_id
     ),
     quantities AS (
       SELECT store_id, product_id, SUM(current_qty) AS current_qty, SUM(last_qty) AS last_qty
       FROM sold GROUP BY store_id, product_id
     )
     SELECT store.id AS store_id, store.store_code, store.store_name,
            product.id AS product_id, product.plu, product.name, product.uom,
            product.qty_per_uom, dispo.lead_time_days,
            COALESCE(stock.current_qty, 0)::NUMERIC(14,2) AS stock_qty,
            COALESCE(stock.min_qty, 0)::NUMERIC(14,2) AS min_qty,
            COALESCE(quantities.current_qty, 0)::NUMERIC(14,2) AS week_qty,
            COALESCE(quantities.last_qty, 0)::NUMERIC(14,2) AS last_week_qty,
            COALESCE(quantities.current_qty, 0) / 7.0 AS avg_daily_qty,
            COALESCE(quantities.last_qty, 0) / 7.0 AS last_week_avg_daily_qty
     FROM quantities
     JOIN stores AS store ON store.id = quantities.store_id
     JOIN products AS product ON product.id = quantities.product_id AND product.is_active = TRUE
     JOIN dispo_groups AS dispo ON dispo.dispo_code = product.dispo_code
     LEFT JOIN store_shelf_inventory AS stock
       ON stock.store_id = store.id AND stock.product_id = product.id
     ORDER BY store.store_code, week_qty DESC, product.name`,
    [weekStart, storeId],
  );
  const productRatios = products.rows.map((row) => {
    const average = Number(row.avg_daily_qty);
    const lastAverage = Number(row.last_week_avg_daily_qty);
    const suggestedQty = Math.max(
      0,
      average * Number(row.lead_time_days) + Number(row.min_qty) - Number(row.stock_qty),
    );
    return {
      ...row,
      wow_pct: lastAverage === 0 ? null : Math.round((average - lastAverage) / lastAverage * 10_000) / 100,
      suggested_order_ratio: lastAverage === 0 ? null : Math.round(average / lastAverage * 100) / 100,
      suggested_uom: Math.ceil(suggestedQty / Math.max(Number(row.qty_per_uom), 1)),
    };
  });
  return {
    week_start: weekStart,
    week_end: dateOffset(weekStart, 6),
    current_week: {
      total_sales: total(current, "total_sales"),
      gross_sales: total(current, "gross_sales"),
      net_revenue: total(current, "net_revenue"),
      write_off_amount: total(current, "write_off_amount"),
      discount_amount: total(current, "discount_amount"),
      customer_count: total(current, "customer_count"),
      items_sold_count: total(current, "items_sold_count"),
    },
    last_week: {
      total_sales: total(previous, "total_sales"),
      gross_sales: total(previous, "gross_sales"),
      net_revenue: total(previous, "net_revenue"),
      write_off_amount: total(previous, "write_off_amount"),
      discount_amount: total(previous, "discount_amount"),
      customer_count: total(previous, "customer_count"),
      items_sold_count: total(previous, "items_sold_count"),
    },
    days,
    product_order_ratios: productRatios,
  };
}

function selectedScope(request: {
  principal?: { role: string; storeId: string | null };
  query: Record<string, unknown>;
}) {
  const requested = request.query.store_id === undefined
    ? null
    : parse(uuidSchema, request.query.store_id);
  if (request.principal?.role !== "ADMIN" && requested && requested !== request.principal?.storeId) {
    throw new HttpError(403, "Store accounts may only view their own report", "FORBIDDEN");
  }
  return request.principal?.role === "ADMIN" ? requested : request.principal?.storeId ?? null;
}

export function createSalesReportRouter(database: Database) {
  const router = Router();
  router.use(requireAuth(database));
  router.use((request, _response, next) => {
    if (request.principal?.role !== "ADMIN" && request.principal?.role !== "MS") {
      next(new HttpError(403, "MS or administrator access required", "FORBIDDEN"));
      return;
    }
    next();
  });

  router.get("/daily", async (request, response) => {
    const today = new Date().toISOString().slice(0, 10);
    const from = typeof request.query.from === "string" ? request.query.from : today;
    const to = typeof request.query.to === "string" ? request.query.to : from;
    parse(dateSchema, from);
    parse(dateSchema, to);
    if (from > to) throw new HttpError(400, "from must be on or before to", "VALIDATION_ERROR");
    const range = (new Date(`${to}T00:00:00Z`).valueOf() - new Date(`${from}T00:00:00Z`).valueOf()) / 86_400_000;
    if (range > 366) throw new HttpError(400, "Date range cannot exceed 367 days", "VALIDATION_ERROR");
    response.json(await getDailyMetrics(database, from, to, selectedScope(request)));
  });

  router.put("/daily/:date/staff-hours", async (request, response) => {
    const date = parse(dateSchema, request.params.date);
    const body = parse(z.object({
      store_id: uuidSchema.optional(),
      staff_hours: z.number().finite().min(0).max(1_000_000)
        .refine((value) => Math.abs(value * 100 - Math.round(value * 100)) < 0.000001,
          "staff_hours supports at most two decimal places"),
    }), request.body);
    const storeId = request.principal!.role === "ADMIN" ? body.store_id : request.principal!.storeId;
    if (!storeId) throw new HttpError(400, "Choose a store", "VALIDATION_ERROR");
    if (request.principal!.role !== "ADMIN" && body.store_id && body.store_id !== storeId) {
      throw new HttpError(403, "Store accounts may only edit their own hours", "FORBIDDEN");
    }
    await inTransaction(database, async (client) => {
      const store = await client.query("SELECT id FROM stores WHERE id = $1 AND is_active = TRUE FOR UPDATE", [storeId]);
      if (!store.rowCount) throw new HttpError(404, "Active store not found", "NOT_FOUND");
      const registers = await client.query<{ id: string }>(
        `SELECT id FROM store_cash_registers WHERE store_id = $1 AND register_date = $2
         ORDER BY (pos_terminal = 'MS') DESC, (remarks = 'Imported daily report') DESC NULLS LAST, id FOR UPDATE`,
        [storeId, date],
      );
      if (registers.rows.length) {
        await client.query(
          `UPDATE store_cash_registers SET staff_hours = CASE WHEN id = $3 THEN $4 ELSE 0 END,
                  updated_at = NOW()
           WHERE store_id = $1 AND register_date = $2`,
          [storeId, date, registers.rows[0]!.id, body.staff_hours],
        );
      } else {
        await client.query(
          `INSERT INTO store_cash_registers
             (register_date, store_id, pos_terminal, starting_drawer, status, opened_by, staff_hours)
           VALUES ($1, $2, 'STAFF_HOURS', 0, 'Closed', $3, $4)`,
          [date, storeId, request.principal!.id, body.staff_hours],
        );
      }
    });
    response.json({ store_id: storeId, date, staff_hours: body.staff_hours });
  });

  router.get("/weekly", async (request, response) => {
    const weekStart = parse(dateSchema, request.query.week_start);
    response.json(await getWeeklyReport(database, mondayFor(weekStart), selectedScope(request)));
  });

  router.post("/import", upload.single("file"), async (request, response) => {
    const file = request.file;
    if (!file) throw new HttpError(400, "Attach one .xlsx or .csv file in the file field", "INVALID_IMPORT");
    const extension = file.originalname.toLowerCase().slice(file.originalname.lastIndexOf("."));
    const allowedMimeTypes = new Set([
      "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
      "text/csv",
      "application/csv",
      "application/vnd.ms-excel",
      "application/octet-stream",
    ]);
    if (![".xlsx", ".csv"].includes(extension) || !allowedMimeTypes.has(file.mimetype)) {
      throw new HttpError(415, "Only .xlsx and .csv report files are accepted", "UNSUPPORTED_FILE_TYPE");
    }
    const rows = parseRows(await workbookRows(file.buffer, extension));
    const isAdmin = request.principal!.role === "ADMIN";
    const storeId = isAdmin
      ? parse(uuidSchema, request.body.store_id)
      : request.principal!.storeId;
    if (!storeId) throw new HttpError(400, "Choose a store for this import", "VALIDATION_ERROR");
    const existingStore = await database.query("SELECT id FROM stores WHERE id = $1 AND is_active = TRUE", [storeId]);
    if (!existingStore.rowCount) throw new HttpError(404, "Active store not found", "NOT_FOUND");
    await inTransaction(database, async (client) => {
      for (const row of rows) {
        await lockOpenStoreDay(client, storeId, new Date(`${row.registerDate}T00:00:00+07:00`), true);
        const existingSales = await client.query(
          `SELECT 1 FROM sales_orders
           WHERE store_id = $1 AND (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE = $2::DATE
           UNION ALL
           SELECT 1 FROM pos_transactions
           WHERE store_id = $1 AND (COALESCE(paid_at, created_at) AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE = $2::DATE
           UNION ALL
           SELECT 1 FROM pos_refund_events
           WHERE store_id = $1 AND (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE = $2::DATE
           UNION ALL
           SELECT 1 FROM store_cash_registers
           WHERE store_id = $1 AND register_date = $2::DATE
             AND (total_sales IS NOT NULL OR is_ebt_daily)
           LIMIT 1`,
          [storeId, row.registerDate],
        );
        if (existingSales.rows.length) {
          throw new HttpError(409, `Ngày ${row.registerDate} đã có giao dịch; không thể nhập đè báo cáo`, "REPORT_CONFLICT");
        }
        const inserted = await client.query(
          `INSERT INTO store_cash_registers
             (register_date, store_id, pos_terminal, doc_no, starting_drawer, total_sales,
              write_off_total, discount_total, customer_count, items_sold_count,
              net_cash_receipt, qr_pay_total, remarks, status, opened_by, closed_by, closed_at)
           VALUES ($1, $2, 'STORE', $3, 3000000, $4, COALESCE($5, 0), COALESCE($6, 0),
                   COALESCE($7, 0), COALESCE($8, 0), $9, $10, 'Imported daily report',
                   'Closed', $11, $11, NOW())
           ON CONFLICT (store_id, register_date, pos_terminal) DO NOTHING
           RETURNING id`,
          [
            row.registerDate, storeId, row.docNo, row.totalSales, row.writeOffTotal,
            row.discountTotal, row.customerCount, row.itemsSoldCount, row.cashTotal,
            row.qrTotal, request.principal!.id,
          ],
        );
        if (!inserted.rowCount) {
          throw new HttpError(409, `Ngày ${row.registerDate} đã có két STORE; không thể nhập đè`, "REPORT_CONFLICT");
        }
      }
    });
    response.status(201).json({ imported_rows: rows.length, store_id: storeId });
  });

  router.get("/export", async (request, response) => {
    const today = new Date().toISOString().slice(0, 10);
    const from = typeof request.query.from === "string" ? request.query.from : today;
    const to = typeof request.query.to === "string" ? request.query.to : from;
    const weekStart = typeof request.query.week_start === "string"
      ? parse(dateSchema, request.query.week_start)
      : mondayFor(dateOffset(today, -((new Date(`${today}T00:00:00Z`).getUTCDay() + 6) % 7)));
    parse(dateSchema, from);
    parse(dateSchema, to);
    if (from > to) throw new HttpError(400, "from must be on or before to", "VALIDATION_ERROR");
    if ((new Date(`${to}T00:00:00Z`).valueOf() - new Date(`${from}T00:00:00Z`).valueOf()) / 86_400_000 > 366) {
      throw new HttpError(400, "Date range cannot exceed 367 days", "VALIDATION_ERROR");
    }
    const scope = selectedScope(request);
    const daily = await getDailyMetrics(database, from, to, scope);
    const weekly = await getWeeklyReport(database, mondayFor(weekStart), scope);
    const workbook = new ExcelJS.Workbook();
    const sum = (field: keyof typeof daily[number]) => daily.reduce((value, row) => value + Number(row[field] ?? 0), 0);
    const knownSum = (field: keyof typeof daily[number]) =>
      daily.every((row) => row[field] != null) ? sum(field) : null;
    const numeric = (value: string | number | null) => value === null ? null : Number(value);
    const sales = sum("total_sales");
    const gross = sum("gross_sales");
    const hours = sum("staff_hours");
    const ratio = (numerator: number, denominator: number) => denominator === 0 ? 0 : numerator / denominator;
    reportSheet(workbook, "Báo cáo ngày", "BÁO CÁO BÁN HÀNG THEO NGÀY",
      `${dateVn(from)} – ${dateVn(to)}`, [
        { title: "Date", kind: "text" }, { title: "Revenue", kind: "money" },
        { title: "Transaction", kind: "number" }, { title: "Average bill", kind: "money" },
        { title: "Hủy", kind: "money" }, { title: "% Disposal", kind: "percent" },
        { title: "Hủy đầu vào", kind: "money" }, { title: "Giảm giá", kind: "money" },
        { title: "% Discount", kind: "percent" }, { title: "Total chi phí", kind: "money" },
        { title: "% Total chi phí", kind: "percent" }, { title: "Productivity", kind: "productivity" },
        { title: "Số giờ công", kind: "number" },
      ], daily.map((row) => [
        dateVn(row.date), numeric(row.total_sales), row.customer_count, numeric(row.avg_basket_value),
        numeric(row.write_off_amount), row.write_off_pct === null ? null : Number(row.write_off_pct) / 100,
        numeric(row.input_disposal_amount), numeric(row.discount_amount),
        row.discount_pct === null ? null : Number(row.discount_pct) / 100, numeric(row.total_cost_amount),
        row.total_cost_pct === null ? null : Number(row.total_cost_pct) / 100,
        row.productivity, numeric(row.staff_hours),
      ]), [
        "Tổng cộng", knownSum("total_sales"), knownSum("customer_count"),
        knownSum("total_sales") !== null && knownSum("customer_count") !== null && sum("customer_count") > 0
          ? sales / sum("customer_count") : null,
        knownSum("write_off_amount"), knownSum("write_off_amount") !== null && sales > 0
          ? ratio(sum("write_off_amount"), sales) : null,
        knownSum("input_disposal_amount"), knownSum("discount_amount"),
        knownSum("discount_amount") !== null && sales > 0 ? ratio(sum("discount_amount"), sales) : null,
        knownSum("total_cost_amount"), knownSum("total_cost_amount") !== null && sales > 0
          ? ratio(sum("total_cost_amount"), sales) : null,
        knownSum("total_sales") !== null && knownSum("staff_hours") !== null && hours > 0
          ? Math.round(sales / hours) : null, knownSum("staff_hours"),
      ]);
    reportSheet(workbook, "Mục tiêu KPI", "MỤC TIÊU VẬN HÀNH", `${dateVn(from)} – ${dateVn(to)}`, [
      { title: "Chỉ tiêu", kind: "text" }, { title: "Mục tiêu", kind: "text" },
    ], [
      ["% Disposal", "≤ 0,80%"], ["% Discount", "≤ 0,80%"],
      ["% Total chi phí", "≤ 1,60%"], ["Productivity", "≥ 1.100.000 đ/giờ"],
      ["Kiểm kê Fresh", "1,75%"], ["Kiểm kê Ambient", "0,35%"],
    ]);
    const registers = await database.query<{
      register_date: string; doc_no: string | null; store_code: string; status: string;
      starting_drawer: string | null; ending_drawer: string | null;
      net_cash_receipt: string | null; qr_pay_total: string | null;
      voucher_total: string | null; total_sales: string | null; remarks: string | null;
    }>(
      `SELECT reg.register_date::TEXT, reg.doc_no, store.store_code, reg.status,
              reg.starting_drawer, reg.ending_drawer, reg.net_cash_receipt,
              reg.qr_pay_total, reg.voucher_total, reg.total_sales, reg.remarks
       FROM store_cash_registers AS reg JOIN stores AS store ON store.id = reg.store_id
       WHERE reg.is_ebt_daily AND reg.register_date BETWEEN $1::DATE AND $2::DATE
         AND ($3::UUID IS NULL OR reg.store_id = $3)
       ORDER BY reg.register_date, store.store_code`,
      [from, to, scope],
    );
    reportSheet(workbook, "Store Cash Registers", "STORE CASH REGISTERS", `${dateVn(from)} – ${dateVn(to)}`, [
      { title: "Date", kind: "text" }, { title: "Store", kind: "text" },
      { title: "No.", kind: "text" }, { title: "Status", kind: "text" },
      { title: "Starting Drawer", kind: "money" }, { title: "Ending Drawer", kind: "money" },
      { title: "Net Cash Receipt", kind: "money" }, { title: "QR Pay", kind: "money" },
      { title: "Voucher", kind: "money" }, { title: "Total Sales", kind: "money" },
      { title: "Remarks", kind: "text" },
    ], registers.rows.map((row) => [
      dateVn(row.register_date), row.store_code, row.doc_no, row.status,
      numeric(row.starting_drawer), numeric(row.ending_drawer), numeric(row.net_cash_receipt),
      numeric(row.qr_pay_total), numeric(row.voucher_total), numeric(row.total_sales), row.remarks,
    ]));
    reportSheet(workbook, "Báo cáo tuần", "BÁO CÁO BÁN HÀNG THEO TUẦN",
      `${dateVn(weekly.week_start)} – ${dateVn(weekly.week_end)}`, [
        { title: "Ngày", kind: "text" }, { title: "Doanh thu tuần này", kind: "money" },
        { title: "Doanh thu tuần trước", kind: "money" }, { title: "WoW", kind: "percent" },
        { title: "Hủy", kind: "money" }, { title: "Giảm", kind: "money" },
        { title: "Số khách", kind: "number" }, { title: "Số lượng bán", kind: "number" },
      ], weekly.days.map((row) => [
        dateVn(row.date), row.total_sales, row.last_week_sales, row.wow_pct === null ? null : row.wow_pct / 100,
        row.write_off_amount, row.discount_amount, row.customer_count, Number(row.items_sold_count),
      ]), [
        "Tổng cộng", weekly.current_week.total_sales, weekly.last_week.total_sales,
        weekly.last_week.total_sales === null || weekly.current_week.total_sales === null || weekly.last_week.total_sales === 0 ? null
          : (weekly.current_week.total_sales - weekly.last_week.total_sales) / weekly.last_week.total_sales,
        weekly.current_week.write_off_amount, weekly.current_week.discount_amount,
        weekly.current_week.customer_count, weekly.current_week.items_sold_count,
      ]);
    reportSheet(workbook, "Đề xuất sản phẩm", "TỶ LỆ BÁN VÀ ĐỀ XUẤT NHẬP",
      `${dateVn(weekly.week_start)} – ${dateVn(weekly.week_end)}`, [
        { title: "Cửa hàng", kind: "text" }, { title: "PLU", kind: "text" },
        { title: "Sản phẩm", kind: "text" }, { title: "SL TB/ngày", kind: "number" },
        { title: "SL TB/ngày tuần trước", kind: "number" }, { title: "WoW", kind: "percent" },
        { title: "Tỷ lệ đề xuất", kind: "number" }, { title: "SL đề xuất", kind: "number" },
        { title: "Đơn vị", kind: "text" },
      ], weekly.product_order_ratios.map((row) => [
        `${row.store_code} · ${row.store_name}`, row.plu, row.name, Number(row.avg_daily_qty),
        Number(row.last_week_avg_daily_qty), row.wow_pct === null ? null : row.wow_pct / 100,
        row.suggested_order_ratio, row.suggested_uom, row.uom,
      ]));
    const buffer = await workbook.xlsx.writeBuffer();
    response
      .status(200)
      .type("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
      .set("Content-Disposition", `attachment; filename="maxidi-sales-report-${from}-${to}.xlsx"`)
      .send(Buffer.from(buffer));
  });

  return router;
}
