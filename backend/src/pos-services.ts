import type { DbClient, Database } from "./db";
import { inTransaction } from "./db";
import { HttpError } from "./errors";

export interface PosInventoryLine {
  product_id: string;
  plu: string;
  name: string;
  current_qty: string;
  selling_price: string | null;
}

export interface PosSaleLine {
  productId: string;
  plu: string;
  productName: string;
  qty: number;
  unitPrice: number;
  discountAmount: number;
  lineTotal: number;
}

export function calculatePosAmounts(subtotal: number, discountAmount: number, cash: boolean) {
  const cents = (value: number) => Math.round(value * 100);
  const subtotalCents = cents(subtotal);
  const discountCents = cents(discountAmount);
  if (subtotalCents < 0 || discountCents < 0 || discountCents > subtotalCents) {
    throw new HttpError(400, "Discount must be between zero and the subtotal", "INVALID_DISCOUNT");
  }
  const discountedCents = subtotalCents - discountCents;
  const vatAmount = Math.round((discountedCents / 100) * 8 / 108);
  const remainder = discountedCents % 100_000;
  const roundingDiffCents = cash
    ? (remainder >= 50_000 ? 100_000 - remainder : -remainder)
    : 0;
  return {
    subtotal: subtotalCents / 100,
    discountAmount: discountCents / 100,
    roundingDiff: roundingDiffCents / 100,
    vatRate: 8,
    vatAmount,
    totalAmount: (discountedCents + roundingDiffCents) / 100,
  };
}

export function splitDiscount(lines: Array<{ gross: number }>, discountAmount: number) {
  const discountCents = Math.round(discountAmount * 100);
  const grossCents = lines.map((line) => Math.round(line.gross * 100));
  const totalCents = grossCents.reduce((sum, amount) => sum + amount, 0);
  let allocated = 0;
  return grossCents.map((amount, index) => {
    const discount = index === grossCents.length - 1
      ? discountCents - allocated
      : totalCents === 0 ? 0 : Math.round(discountCents * amount / totalCents);
    allocated += discount;
    return discount / 100;
  });
}

export async function openDailyRegister(
  database: Database,
  storeId: string,
  userId: string,
  posTerminal = "STORE",
  startingDrawer = 0,
) {
  return inTransaction(database, async (client) => {
    const result = await client.query(
      `INSERT INTO store_cash_registers
         (register_date, store_id, pos_terminal, starting_drawer, opened_by)
       VALUES ((NOW() AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE, $1, $2, $3, $4)
       ON CONFLICT (store_id, register_date, pos_terminal) DO NOTHING
       RETURNING *`,
      [storeId, posTerminal, startingDrawer, userId],
    );
    if (result.rows[0]) return result.rows[0];
    const existing = await client.query(
      `SELECT * FROM store_cash_registers
       WHERE store_id = $1 AND register_date = (NOW() AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE
         AND pos_terminal = $2
       FOR UPDATE`,
      [storeId, posTerminal],
    );
    return existing.rows[0];
  });
}

export async function lockPosInventory(
  client: DbClient,
  storeId: string,
  productIds: string[],
): Promise<Map<string, PosInventoryLine>> {
  const result = await client.query<PosInventoryLine>(
    `SELECT product.id AS product_id, product.plu, product.name, stock.current_qty,
            product.selling_price
     FROM store_shelf_inventory AS stock
     JOIN products AS product ON product.id = stock.product_id
     WHERE stock.store_id = $1 AND product.id = ANY($2::UUID[])
     ORDER BY product.id
     FOR UPDATE OF stock, product`,
    [storeId, productIds],
  );
  return new Map(result.rows.map((row) => [row.product_id, row]));
}

export async function postPosInventory(
  client: DbClient,
  input: {
    storeId: string;
    userId: string;
    transactionId: string;
    lines: PosSaleLine[];
  },
) {
  const quantities = new Map<string, number>();
  for (const line of input.lines) {
    quantities.set(line.productId, (quantities.get(line.productId) ?? 0) + line.qty);
  }
  const stocks = await lockPosInventory(client, input.storeId, [...quantities.keys()].sort());
  for (const [productId, qty] of quantities) {
    const stock = stocks.get(productId);
    if (!stock) throw new HttpError(409, "Product is not stocked at this store", "INSUFFICIENT_STOCK");
    if (Number(stock.current_qty) < qty) {
      throw new HttpError(409, "Insufficient shelf stock", "INSUFFICIENT_STOCK");
    }
  }
  for (const [productId, qty] of quantities) {
    const updated = await client.query<{ current_qty: string }>(
      `UPDATE store_shelf_inventory
       SET current_qty = current_qty - $3, updated_at = NOW()
       WHERE store_id = $1 AND product_id = $2
       RETURNING current_qty`,
      [input.storeId, productId, qty],
    );
    await client.query(
      `INSERT INTO inventory_history
         (store_id, product_id, change_type, qty_change, qty_after, reference_id, note, created_by)
       VALUES ($1, $2, 'SALE_POS', $3, $4, $5, 'POS transaction', $6)`,
      [input.storeId, productId, -qty, updated.rows[0]!.current_qty, input.transactionId, input.userId],
    );
  }
}

export async function recordPosPayment(
  client: DbClient,
  input: {
    storeId: string;
    userId: string;
    transactionId: string;
    totalAmount: number;
    discountAmount: number;
    paymentMethod: "CASH" | "VIETQR";
    itemCount: number;
    posTerminal: string;
    startingDrawer: number;
  },
) {
  await client.query(
    `INSERT INTO store_cash_registers
       (register_date, store_id, pos_terminal, starting_drawer, opened_by)
     VALUES ((NOW() AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE, $1, $2, $3, $4)
     ON CONFLICT (store_id, register_date, pos_terminal) DO NOTHING`,
    [input.storeId, input.posTerminal, input.startingDrawer, input.userId],
  );
  const register = await client.query(
    `SELECT id FROM store_cash_registers
     WHERE store_id = $1 AND register_date = (NOW() AT TIME ZONE 'Asia/Ho_Chi_Minh')::DATE
       AND pos_terminal = $2
     FOR UPDATE`,
    [input.storeId, input.posTerminal],
  );
  if (!register.rows[0]) throw new Error("Daily cash register was not created");
  await client.query(
    `UPDATE store_cash_registers
     SET total_sales = COALESCE(total_sales, 0) + $2,
         net_cash_receipt = CASE WHEN $3 = 'CASH'
           THEN COALESCE(net_cash_receipt, 0) + $2 ELSE net_cash_receipt END,
         qr_pay_total = CASE WHEN $3 = 'VIETQR'
           THEN COALESCE(qr_pay_total, 0) + $2 ELSE qr_pay_total END,
         discount_total = discount_total + $4,
         customer_count = customer_count + 1,
         items_sold_count = items_sold_count + $5,
         updated_at = NOW()
     WHERE id = $1`,
    [register.rows[0].id, input.totalAmount, input.paymentMethod, input.discountAmount, input.itemCount],
  );
}
