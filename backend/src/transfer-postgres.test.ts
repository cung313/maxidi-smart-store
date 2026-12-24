import { randomUUID } from "node:crypto";
import { readFile } from "node:fs/promises";
import path from "node:path";
import express from "express";
import ExcelJS from "exceljs";
import { Pool } from "pg";
import request from "supertest";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { errorHandler } from "./errors";
import { issueTokenPair } from "./auth";
import { createCashRegisterRouter } from "./cash-register-routes";
import { createSalesReportRouter, getDailyMetrics } from "./sales-report-routes";
import { createTransferRouter } from "./transfer-routes";

const connectionString = process.env.TEST_PG_URL;
const integration = connectionString ? describe : describe.skip;

integration("eBT transfer PostgreSQL integration", () => {
  const schema = `ebt_test_${randomUUID().replaceAll("-", "")}`;
  let admin: Pool;
  let database: Pool;
  let app: express.Express;
  let securedApp: express.Express;
  let senderToken: string;
  let receiverToken: string;
  let sender: string;
  let recipient: string;
  const manager = randomUUID();
  const receiver = randomUUID();
  const product = randomUUID();
  let draftId: string;

  beforeAll(async () => {
    const url = new URL(connectionString!);
    if (!["localhost", "127.0.0.1", "::1"].includes(url.hostname) ||
        url.pathname !== "/maxidi_ebt_test") {
      throw new Error("TEST_PG_URL must point to a local maxidi_ebt_test database");
    }
    admin = new Pool({ connectionString });
    await admin.query(`CREATE SCHEMA "${schema}"`);
    database = new Pool({ connectionString, options: `-c search_path=${schema},public` });
    const sql = async (name: string) => {
      const file = await readFile(path.resolve(process.cwd(), "..", "database", name), "utf8");
      await database.query(file);
    };
    await sql("schema/01_schema.sql");
    await sql("migrations/20261221_full_pos_map_weekly_sales.sql");
    await sql("migrations/20261221_codes_accounts_barcodes.sql");
    await sql("migrations/20261222_inventory_seed_and_erp_logic.sql");
    await sql("migrations/20261222_sto_staff_hours_erp.sql");
    await database.query("INSERT INTO dispo_groups (dispo_code, name) VALUES ('TEST', 'Test')");
    const codes = ["150101", "140129", "150134", "300036", "320088", "130072", "280017", "140128", "150106", "150009"];
    await database.query(
      `INSERT INTO products (plu, dispo_code, name, uom, qty_per_uom, selling_price)
       SELECT code, 'TEST', code, 'BOX', 1, 100 FROM unnest($1::TEXT[]) AS code`,
      [codes],
    );
    await sql("migrations/20261223_ebt_transfer_cash_register.sql");
    await sql("migrations/20261223_ebt_transfer_cash_register.sql");
    const stores = await database.query<{ id: string; store_code: string }>(
      "SELECT id, store_code FROM stores WHERE store_code IN ('2101', '2117')",
    );
    sender = stores.rows.find((row) => row.store_code === "2101")!.id;
    recipient = stores.rows.find((row) => row.store_code === "2117")!.id;
    await database.query(
      `INSERT INTO users (id, store_id, username, email, password_hash, full_name, role)
       VALUES ($1, $2, 'integration_sender', 'sender@example.invalid', 'test', 'Sender', 'MS'),
              ($3, $4, 'integration_receiver', 'receiver@example.invalid', 'test', 'Receiver', 'MS')`,
      [manager, sender, receiver, recipient],
    );
    const senderSession = randomUUID();
    const receiverSession = randomUUID();
    await database.query(
      `INSERT INTO user_sessions (id, user_id, refresh_token_hash, expires_at)
       VALUES ($1, $2, 'test', NOW() + INTERVAL '1 day'),
              ($3, $4, 'test', NOW() + INTERVAL '1 day')`,
      [senderSession, manager, receiverSession, receiver],
    );
    senderToken = issueTokenPair({ id: manager, role: "MS", store_id: sender }, senderSession).accessToken;
    receiverToken = issueTokenPair({ id: receiver, role: "MS", store_id: recipient }, receiverSession).accessToken;
    await database.query(
      `INSERT INTO products (id, plu, dispo_code, name, uom, qty_per_uom, retail_unit, selling_price)
       VALUES ($1, 'TEST-TRANSFER', 'TEST', 'Test product', 'BOX', 10, 'EA', 100)`,
      [product],
    );
    await database.query(
      "INSERT INTO store_shelf_inventory (store_id, product_id, current_qty) VALUES ($1, $2, 5)",
      [sender, product],
    );
    app = express();
    app.use(express.json());
    app.use((req, _res, next) => {
      const isSender = req.header("X-Store") === "sender";
      req.principal = {
        id: isSender ? manager : receiver,
        storeId: isSender ? sender : recipient,
        role: "MS",
        sessionId: randomUUID(),
        tokenUse: "access",
      };
      next();
    });
    app.use("/transfers", createTransferRouter(database));
    app.use(errorHandler);
    securedApp = express();
    securedApp.use(express.json());
    securedApp.use("/registers", createCashRegisterRouter(database));
    securedApp.use("/reports", createSalesReportRouter(database));
    securedApp.use(errorHandler);
  }, 120_000);

  afterAll(async () => {
    if (database) await database.end();
    if (admin) {
      await admin.query(`DROP SCHEMA IF EXISTS "${schema}" CASCADE`);
      await admin.end();
    }
  });

  it("reruns migration without duplicating the complete sample draft", async () => {
    const sample = await database.query(
      `SELECT t.total_amount, COUNT(i.id)::INT AS count
       FROM store_transfers t JOIN store_transfer_items i ON i.transfer_id = t.id
       WHERE t.doc_no = '00352194' GROUP BY t.id`,
    );
    expect(sample.rows[0]).toMatchObject({ total_amount: "1553100.00", count: 10 });
  });

  it("stops a store-code collision without modifying either store", async () => {
    await database.query("INSERT INTO stores (store_code, store_name) VALUES ('2074', 'Collision fixture')");
    const migration = await readFile(
      path.resolve(process.cwd(), "..", "database", "migrations", "20261223_ebt_transfer_cash_register.sql"), "utf8",
    );
    const client = await database.connect();
    try {
      await expect(client.query(migration)).rejects.toThrow("Both store codes 2074 and 2117 exist");
      await client.query("ROLLBACK");
      const stores = await client.query("SELECT store_code FROM stores WHERE store_code IN ('2074', '2117') ORDER BY store_code");
      expect(stores.rows.map((row) => row.store_code)).toEqual(["2074", "2117"]);
    } finally {
      await client.query("ROLLBACK");
      client.release();
      await database.query("DELETE FROM stores WHERE store_code = '2074'");
    }
  });

  it("uses verified register totals without adding voucher twice or inventing unknown metrics", async () => {
    const rows = await getDailyMetrics(database, "2026-12-21", "2026-12-22", sender);
    expect(rows[0]).toMatchObject({
      date: "2026-12-21", total_sales: "32082931.00", staff_hours: null, productivity: null,
    });
    expect(rows[1]).toMatchObject({
      date: "2026-12-22", total_sales: "33526370.00", customer_count: null,
      input_disposal_amount: null, total_cost_amount: null,
    });
    const register = await database.query(
      "SELECT net_cash_receipt, qr_pay_total, total_sales FROM store_cash_registers WHERE doc_no = '00022287'",
    );
    expect(register.rows[0]).toMatchObject({
      net_cash_receipt: "21633297.00", qr_pay_total: "11893073.00", total_sales: "33526370.00",
    });
  });

  it("prefers existing POS data rather than adding a daily snapshot twice", async () => {
    await database.query(
      `INSERT INTO store_cash_registers
         (register_date, store_id, pos_terminal, total_sales, voucher_total, customer_count)
       VALUES ('2026-12-22', $1, 'TEST_POS', 100, 30, 2)`,
      [sender],
    );
    const rows = await getDailyMetrics(database, "2026-12-22", "2026-12-22", sender);
    expect(rows[0]!.total_sales).toBe("130.00");
    expect(rows[0]!.customer_count).toBe(2);
    await database.query("DELETE FROM store_cash_registers WHERE store_id = $1 AND pos_terminal = 'TEST_POS'", [sender]);
  });

  it("exports the cash register and target columns without converting unknown values to zero", async () => {
    const result = await request(securedApp).get("/reports/export")
      .query({ from: "2026-12-21", to: "2026-12-22", week_start: "2026-12-21" })
      .set("Authorization", `Bearer ${senderToken}`).buffer(true)
      .parse((response, callback) => {
        const chunks: Buffer[] = [];
        response.on("data", (chunk: Buffer) => chunks.push(chunk));
        response.on("end", () => callback(null, Buffer.concat(chunks)));
      });
    expect(result.status).toBe(200);
    const workbook = new ExcelJS.Workbook();
    await workbook.xlsx.load(result.body);
    const cash = workbook.getWorksheet("Store Cash Registers")!;
    expect(cash).toBeDefined();
    const row = cash.getRows(4, cash.rowCount - 3)!.find((item) => item.getCell(3).value === "00022287")!;
    expect(row.getCell(7).value).toBe(21633297);
    expect(row.getCell(10).value).toBe(33526370);
    const daily = workbook.getWorksheet("Báo cáo ngày")!;
    expect(daily.getRow(3).values).toContain("% Total chi phí");
    const date22 = daily.getRows(4, 2)!.find((item) => item.getCell(1).value === "22/12/2026")!;
    expect(date22.getCell(3).value).toBeNull();
    expect(date22.getCell(7).value).toBeNull();
    expect(workbook.getWorksheet("Mục tiêu KPI")).toBeDefined();
  });

  it("scopes cash registers and applies drawer formulas when saving and closing", async () => {
    const body = {
      register_date: "2027-01-03", starting_drawer: 3000000, ending_drawer: 6000000,
      qr_pay_total: 500000, voucher_total: 100000, status: "Open",
    };
    const created = await request(securedApp).post("/registers")
      .set("Authorization", `Bearer ${senderToken}`).send(body);
    expect(created.status).toBe(201);
    expect(created.body).toMatchObject({ net_cash_receipt: "3000000.00", total_sales: "3600000.00" });
    const denied = await request(securedApp).put(`/registers/${created.body.id}`)
      .set("Authorization", `Bearer ${receiverToken}`).send(body);
    expect(denied.status).toBe(403);
    const closed = await request(securedApp).put(`/registers/${created.body.id}`)
      .set("Authorization", `Bearer ${senderToken}`).send({ ...body, status: "Closed" });
    expect(closed.status).toBe(200);
    const repeat = await request(securedApp).put(`/registers/${created.body.id}`)
      .set("Authorization", `Bearer ${senderToken}`).send(body);
    expect(repeat.status).toBe(409);
  });

  it("does not overwrite an existing historical sales total with incomplete drawer data", async () => {
    const record = await database.query<{ id: string }>(
      `INSERT INTO store_cash_registers
         (register_date, store_id, pos_terminal, starting_drawer, total_sales, status, is_ebt_daily)
       VALUES ('2027-01-04', $1, 'EBT_DAILY', NULL, 12345, 'Open', TRUE) RETURNING id`, [sender],
    );
    const id = record.rows[0]!.id;
    const result = await request(securedApp).put(`/registers/${id}`)
      .set("Authorization", `Bearer ${senderToken}`).send({
        register_date: "2027-01-04", starting_drawer: 3000000, ending_drawer: 3000001,
        qr_pay_total: 0, voucher_total: 0, status: "Open",
      });
    expect(result.status).toBe(409);
    const preserved = await database.query("SELECT total_sales FROM store_cash_registers WHERE id = $1", [id]);
    expect(preserved.rows[0].total_sales).toBe("12345.00");
  });

  it("allows only the sender to edit a draft without moving inventory", async () => {
    const body = {
      to_store_id: recipient,
      posting_date: "2026-12-22",
      document_date: "2026-12-22",
      items: [{ product_id: product, qty: 6, unit_price: 100 }],
    };
    const created = await request(app).post("/transfers/drafts").set("X-Store", "sender").send(body);
    expect(created.status).toBe(201);
    expect(created.body.doc_no).toMatch(/^\d{8}$/);
    draftId = created.body.id;
    for (const method of ["patch", "put", "delete"] as const) {
      const result = await request(app)[method](`/transfers/${draftId}`).set("X-Store", "receiver").send(body);
      expect(result.status).toBe(403);
    }
    const changed = await request(app).patch(`/transfers/drafts/${draftId}`)
      .set("X-Store", "sender").send({ ...body, items: [{ product_id: product, qty: 7, unit_price: 100 }] });
    expect(changed.status).toBe(200);
    expect(changed.body.total_amount).toBe("700.00");
    const stock = await database.query(
      "SELECT current_qty FROM store_shelf_inventory WHERE store_id = $1 AND product_id = $2",
      [sender, product],
    );
    expect(stock.rows[0].current_qty).toBe("5.00");
  });

  it("posts once under concurrent Add and makes the draft immutable", async () => {
    const add = () => request(app).post(`/transfers/drafts/${draftId}/add`).set("X-Store", "receiver");
    const results = await Promise.all([add(), add()]);
    expect(results.map((result) => result.status).sort()).toEqual([200, 409]);
    const stocks = await database.query<{ store_id: string; current_qty: string }>(
      "SELECT store_id, current_qty FROM store_shelf_inventory WHERE product_id = $1", [product],
    );
    expect(stocks.rows.find((row) => row.store_id === sender)?.current_qty).toBe("-2.00");
    expect(stocks.rows.find((row) => row.store_id === recipient)?.current_qty).toBe("7.00");
    const history = await database.query(
      "SELECT COUNT(*)::INT AS count FROM inventory_history WHERE reference_id = $1", [draftId],
    );
    expect(history.rows[0].count).toBe(2);
    const edit = await request(app).patch(`/transfers/${draftId}`).set("X-Store", "sender").send({});
    const cancel = await request(app).delete(`/transfers/${draftId}`).set("X-Store", "sender");
    expect(edit.status).toBe(409);
    expect(cancel.status).toBe(409);
  });

  it("rolls back both stores and the status if posting inventory history fails", async () => {
    const created = await request(app).post("/transfers/drafts").set("X-Store", "sender").send({
      to_store_id: recipient, posting_date: "2026-12-22", document_date: "2026-12-22",
      items: [{ product_id: product, qty: 0.29, unit_price: 100 }],
    });
    expect(created.status).toBe(201);
    const id = created.body.id as string;
    const before = await database.query(
      "SELECT store_id, current_qty FROM store_shelf_inventory WHERE product_id = $1 ORDER BY store_id", [product],
    );
    await database.query(`ALTER TABLE inventory_history ADD CONSTRAINT ebt_test_failure CHECK (reference_id <> '${id}') NOT VALID`);
    try {
      const result = await request(app).post(`/transfers/drafts/${id}/add`).set("X-Store", "receiver");
      expect(result.status).toBe(500);
      const after = await database.query(
        "SELECT store_id, current_qty FROM store_shelf_inventory WHERE product_id = $1 ORDER BY store_id", [product],
      );
      expect(after.rows).toEqual(before.rows);
      const header = await database.query("SELECT status FROM store_transfers WHERE id = $1", [id]);
      expect(header.rows[0].status).toBe("DRAFT");
    } finally {
      await database.query("ALTER TABLE inventory_history DROP CONSTRAINT ebt_test_failure");
    }
  });

  it("serializes concurrent draft updates and acceptance", async () => {
    const body = {
      to_store_id: recipient, posting_date: "2026-12-22", document_date: "2026-12-22",
      items: [{ product_id: product, qty: 2, unit_price: 100 }],
    };
    const created = await request(app).post("/transfers/drafts").set("X-Store", "sender").send(body);
    expect(created.status).toBe(201);
    const id = created.body.id as string;
    const before = await database.query<{ store_id: string; current_qty: string }>(
      "SELECT store_id, current_qty FROM store_shelf_inventory WHERE product_id = $1", [product],
    );
    const [updated, accepted] = await Promise.all([
      request(app).patch(`/transfers/drafts/${id}`).set("X-Store", "sender")
        .send({ ...body, items: [{ product_id: product, qty: 9, unit_price: 100 }] }),
      request(app).post(`/transfers/drafts/${id}/add`).set("X-Store", "receiver"),
    ]);
    expect(accepted.status).toBe(200);
    expect([200, 409]).toContain(updated.status);
    const qty = updated.status === 200 ? 9 : 2;
    const after = await database.query<{ store_id: string; current_qty: string }>(
      "SELECT store_id, current_qty FROM store_shelf_inventory WHERE product_id = $1", [product],
    );
    const stock = (rows: typeof before.rows, store: string) => Number(rows.find((row) => row.store_id === store)!.current_qty);
    expect(stock(after.rows, sender) - stock(before.rows, sender)).toBe(-qty);
    expect(stock(after.rows, recipient) - stock(before.rows, recipient)).toBe(qty);
  });
});
