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
import { createMSRouter } from "./ms-routes";
import { createAdminRouter } from "./admin-routes";
import { createApp } from "./app";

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
    await sql("migrations/20261224_order_delivery_and_transfer_filters.sql");
    await sql("migrations/20261224_order_delivery_and_transfer_filters.sql");
    await sql("migrations/20261224_shift_shelf_vision.sql");
    await sql("migrations/20261224_shift_shelf_vision.sql");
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
        role: req.header("X-Admin") === "true" ? "ADMIN" : "MS",
        sessionId: randomUUID(),
        tokenUse: "access",
      };
      next();
    });
    app.use("/transfers", createTransferRouter(database));
    app.use("/ms", createMSRouter(database));
    app.use("/admin", createAdminRouter(database));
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
  }, 120_000);

  it("reruns migration without duplicating the complete sample draft", async () => {
    const sample = await database.query(
      `SELECT t.total_amount, COUNT(i.id)::INT AS count
       FROM store_transfers t JOIN store_transfer_items i ON i.transfer_id = t.id
       WHERE t.doc_no = '00352194' GROUP BY t.id`,
    );
    expect(sample.rows[0]).toMatchObject({ total_amount: "1553100.00", count: 10 });
  });

  it("keeps old-schema lists and receiving operational, then enables automatic delivery after migration", async () => {
    const legacySchema = `delivery_legacy_${randomUUID().replaceAll("-", "")}`;
    await admin.query(`CREATE SCHEMA "${legacySchema}"`);
    const legacy = new Pool({ connectionString, options: `-c search_path=${legacySchema},public` });
    try {
      const sql = async (name: string) => legacy.query(
        await readFile(path.resolve(process.cwd(), "..", "database", name), "utf8"),
      );
      await sql("schema/01_schema.sql");
      await sql("migrations/20261221_full_pos_map_weekly_sales.sql");
      await sql("migrations/20261221_codes_accounts_barcodes.sql");
      await sql("migrations/20261222_inventory_seed_and_erp_logic.sql");
      await sql("migrations/20261222_sto_staff_hours_erp.sql");
      await sql("migrations/20261223_ebt_transfer_cash_register.sql");
      const store = randomUUID();
      const user = randomUUID();
      const productId = randomUUID();
      await legacy.query("INSERT INTO stores (id,store_code,store_name) VALUES ($1,'LEGACY','Legacy store')", [store]);
      await legacy.query("INSERT INTO users (id,store_id,username,email,password_hash,full_name,role) VALUES ($1,$2,'legacy','legacy@example.invalid','test','Legacy','MS')", [user, store]);
      await legacy.query("INSERT INTO dispo_groups (dispo_code,name) VALUES ('LEG','Legacy')");
      await legacy.query("INSERT INTO products (id,plu,dispo_code,name,uom,qty_per_uom) VALUES ($1,'LEGACY-PLU','LEG','Legacy product','EA',1)", [productId]);
      await legacy.query("INSERT INTO store_shelf_inventory (store_id,product_id,current_qty) VALUES ($1,$2,3)", [store, productId]);
      const legacyApp = express();
      legacyApp.use(express.json());
      legacyApp.use((req, _res, next) => {
        req.principal = { id: user, storeId: store, role: req.header("X-Admin") ? "ADMIN" : "MS",
          sessionId: randomUUID(), tokenUse: "access" };
        next();
      });
      legacyApp.use("/ms", createMSRouter(legacy));
      legacyApp.use("/admin", createAdminRouter(legacy));
      legacyApp.use(errorHandler);
      const insertOrder = async (code: string) => {
        const inserted = await legacy.query<{ id: string }>(
          `INSERT INTO warehouse_orders (po_code,store_id,created_by,status,expected_delivery_date)
           VALUES ($1,$2,$3,'IN_TRANSIT',(NOW() AT TIME ZONE 'Asia/Ho_Chi_Minh')::date - 1) RETURNING id`,
          [code, store, user],
        );
        const id = inserted.rows[0]!.id;
        await legacy.query(`INSERT INTO warehouse_order_items
          (wh_order_id,product_id,ordered_uom_qty,qty_per_uom_snapshot,expected_retail_qty)
          VALUES ($1,$2,5,1,5)`, [id, productId]);
        return id;
      };
      const oldOrder = await insertOrder("LEGACY-BEFORE");
      const oldList = await request(legacyApp).get("/ms/warehouse-orders");
      expect(oldList.status).toBe(200);
      expect(oldList.headers["x-maxidi-delivery-automation"]).toBe("migration-required");
      expect(oldList.body[0].status).toBe("IN_TRANSIT");
      const oldDetail = await request(legacyApp).get(`/admin/warehouse-orders/${oldOrder}`).set("X-Admin", "true");
      expect(oldDetail.status).toBe(200);
      expect(oldDetail.headers["x-maxidi-delivery-automation"]).toBe("migration-required");
      const unsupported = await request(legacyApp).get("/ms/warehouse-orders").query({ status: "DELIVERED" });
      expect(unsupported.status).toBe(503);
      expect(unsupported.body.code).toBe("MIGRATION_REQUIRED");
      const receive = (id: string) => request(legacyApp).post(`/ms/warehouse-orders/${id}/receive`)
        .send({ items: [{ product_id: productId, received_qty: 5, damaged_qty: 0 }] });
      await legacy.query(`ALTER TABLE warehouse_orders DROP CONSTRAINT warehouse_orders_status_check;
        ALTER TABLE warehouse_orders ADD CONSTRAINT warehouse_orders_status_check
        CHECK (status IN ('IN_TRANSIT', 'DELIVERED', 'RECEIVED_OK', 'RECEIVED_ISSUE'))`);
      const ambiguous = await insertOrder("LEGACY-AMBIGUOUS");
      await legacy.query("UPDATE warehouse_orders SET status='DELIVERED' WHERE id=$1", [ambiguous]);
      const blockedReceipt = await receive(ambiguous);
      expect(blockedReceipt.status).toBe(409);
      expect(blockedReceipt.body.code).toBe("MIGRATION_REQUIRED");
      const oldForecast = await request(legacyApp).post("/ms/forecast").send({ product_ids: [productId] });
      expect(oldForecast.status).toBe(200);
      expect(Number(oldForecast.body[0].in_transit_qty)).toBe(5);
      const migrationSql = await readFile(path.resolve(process.cwd(), "..", "database",
        "migrations/20261224_order_delivery_and_transfer_filters.sql"), "utf8");
      const migrationClient = await legacy.connect();
      try {
        await expect(migrationClient.query(migrationSql)).rejects.toThrow("Legacy DELIVERED orders");
        await migrationClient.query("ROLLBACK");
      } finally {
        migrationClient.release();
      }
      await legacy.query("DELETE FROM warehouse_order_items WHERE wh_order_id=$1", [ambiguous]);
      await legacy.query("DELETE FROM warehouse_orders WHERE id=$1", [ambiguous]);
      await legacy.query("ALTER TABLE warehouse_orders ADD COLUMN delivered_at timestamp");
      const wrongTypeClient = await legacy.connect();
      try {
        await expect(wrongTypeClient.query(migrationSql)).rejects.toThrow("delivered_at must be timestamptz");
        await wrongTypeClient.query("ROLLBACK");
      } finally {
        wrongTypeClient.release();
      }
      await legacy.query("ALTER TABLE warehouse_orders DROP COLUMN delivered_at");
      expect((await receive(oldOrder)).status).toBe(200);
      expect((await receive(oldOrder)).status).toBe(409);
      const newOrder = await insertOrder("LEGACY-AFTER");
      await sql("migrations/20261224_order_delivery_and_transfer_filters.sql");
      await sql("migrations/20261224_order_delivery_and_transfer_filters.sql");
      const newList = await request(legacyApp).get("/ms/warehouse-orders").query({ status: "DELIVERED" });
      expect(newList.status).toBe(200);
      expect(newList.headers["x-maxidi-delivery-automation"]).toBe("active");
      expect(newList.body.map((row: { id: string }) => row.id)).toContain(newOrder);
      const newForecast = await request(legacyApp).post("/ms/forecast").send({ product_ids: [productId] });
      expect(newForecast.status).toBe(200);
      expect(Number(newForecast.body[0].in_transit_qty)).toBe(5);
      const receipts = await Promise.all([receive(newOrder), receive(newOrder)]);
      expect(receipts.map((result) => result.status).sort()).toEqual([200, 409]);
      const stock = await legacy.query("SELECT current_qty FROM store_shelf_inventory WHERE store_id=$1 AND product_id=$2", [store, productId]);
      expect(stock.rows[0].current_qty).toBe("13.00");
    } finally {
      await legacy.end();
      await admin.query(`DROP SCHEMA IF EXISTS "${legacySchema}" CASCADE`);
    }
  }, 120_000);

  it("auto-delivers only overdue orders and preserves receipt and stock idempotency", async () => {
    const item = randomUUID();
    await database.query(
      `INSERT INTO products (id, plu, dispo_code, name, uom, qty_per_uom)
       VALUES ($1, 'DELIVERY-TEST', 'TEST', 'Delivery test', 'EA', 1)`, [item],
    );
    await database.query(
      "INSERT INTO store_shelf_inventory (store_id, product_id, current_qty) VALUES ($1, $2, 3)",
      [sender, item],
    );
    const orders = await database.query<{ id: string; po_code: string }>(
      `INSERT INTO warehouse_orders (po_code, store_id, created_by, status, expected_delivery_date)
       SELECT x.code, $1, $2, x.status, (NOW() AT TIME ZONE 'Asia/Ho_Chi_Minh')::date + x.days
       FROM (VALUES ('OVERDUE-TEST','IN_TRANSIT',-1), ('TODAY-TEST','IN_TRANSIT',0),
                    ('FUTURE-TEST','IN_TRANSIT',1), ('CANCEL-TEST','CANCELLED',-1),
                    ('PENDING-TEST','PENDING',-1), ('SENT-TEST','SENT_TO_WH',-1),
                    ('CLOSED-TEST','CLOSED',-1), ('COMPLETE-TEST','COMPLETED',-1)) AS x(code,status,days)
       RETURNING id, po_code`, [sender, manager],
    );
    const overdue = orders.rows.find((row) => row.po_code === "OVERDUE-TEST")!.id;
    await database.query(
      `INSERT INTO warehouse_order_items
       (wh_order_id, product_id, ordered_uom_qty, qty_per_uom_snapshot, expected_retail_qty)
       VALUES ($1, $2, 5, 1, 5)`, [overdue, item],
    );
    const otherOrder = await database.query<{ id: string }>(
      `INSERT INTO warehouse_orders (po_code, store_id, created_by, status, expected_delivery_date)
       VALUES ('OTHER-STORE-TEST', $1, $2, 'IN_TRANSIT',
               (NOW() AT TIME ZONE 'Asia/Ho_Chi_Minh')::date - 1) RETURNING id`,
      [recipient, receiver],
    );
    const listing = await request(app).get("/ms/warehouse-orders").set("X-Store", "sender")
      .query({ status: "DELIVERED" });
    expect(listing.status).toBe(200);
    expect(listing.body.some((row: { id: string }) => row.id === overdue)).toBe(true);
    const otherBefore = await database.query("SELECT status FROM warehouse_orders WHERE id=$1", [otherOrder.rows[0]!.id]);
    expect(otherBefore.rows[0].status).toBe("IN_TRANSIT");
    const detail = await request(app).get(`/admin/warehouse-orders/${overdue}`).set("X-Admin", "true");
    expect(detail.status).toBe(200);
    expect(detail.body.status).toBe("DELIVERED");
    const otherAfter = await database.query("SELECT status FROM warehouse_orders WHERE id=$1", [otherOrder.rows[0]!.id]);
    expect(otherAfter.rows[0].status).toBe("DELIVERED");
    const states = await database.query(
      "SELECT po_code, status, delivered_at FROM warehouse_orders WHERE id = ANY($1::uuid[])",
      [orders.rows.map((row) => row.id)],
    );
    expect(states.rows.find((row) => row.po_code === "OVERDUE-TEST")).toMatchObject({ status: "DELIVERED", delivered_at: expect.any(Date) });
    expect(states.rows.find((row) => row.po_code === "TODAY-TEST").status).toBe("IN_TRANSIT");
    expect(states.rows.find((row) => row.po_code === "FUTURE-TEST").status).toBe("IN_TRANSIT");
    expect(states.rows.find((row) => row.po_code === "CANCEL-TEST").status).toBe("CANCELLED");
    expect(states.rows.find((row) => row.po_code === "PENDING-TEST").status).toBe("DELIVERED");
    expect(states.rows.find((row) => row.po_code === "SENT-TEST").status).toBe("DELIVERED");
    expect(states.rows.find((row) => row.po_code === "CLOSED-TEST").status).toBe("CLOSED");
    expect(states.rows.find((row) => row.po_code === "COMPLETE-TEST").status).toBe("COMPLETED");
    const deliveryTime = await database.query(
      `SELECT (delivered_at AT TIME ZONE 'Asia/Ho_Chi_Minh') =
              expected_delivery_date::timestamp + interval '1 day' - interval '1 microsecond' AS matches
       FROM warehouse_orders WHERE id = $1`, [overdue],
    );
    expect(deliveryTime.rows[0].matches).toBe(true);
    const transit = () => database.query("SELECT in_transit_qty, current_qty FROM v_store_shelf_status WHERE store_id=$1 AND product_id=$2", [sender, item]);
    expect((await transit()).rows[0]).toMatchObject({ in_transit_qty: "5.00", current_qty: "3.00" });
    const forecast = () => request(app).post("/ms/forecast").set("X-Store", "sender").send({ product_ids: [item] });
    const beforeForecast = await forecast();
    expect(beforeForecast.status).toBe(200);
    expect(beforeForecast.body[0].in_transit_qty).toBe("5.00");
    const receipt = () => request(app).post(`/ms/warehouse-orders/${overdue}/receive`).set("X-Store", "sender")
      .send({ items: [{ product_id: item, received_qty: 5, damaged_qty: 0 }] });
    const outcomes = await Promise.all([receipt(), receipt()]);
    expect(outcomes.map((result) => result.status).sort()).toEqual([200, 409]);
    expect((await transit()).rows[0]).toMatchObject({ in_transit_qty: "0.00", current_qty: "8.00" });
    const afterForecast = await forecast();
    expect(afterForecast.status).toBe(200);
    expect(afterForecast.body[0].in_transit_qty).toBe("0.00");
    const history = await database.query("SELECT COUNT(*)::int AS count FROM inventory_history WHERE reference_id=$1", [overdue]);
    expect(history.rows[0].count).toBe(1);
  });

  it("refuses ambiguous legacy partial receipt quantities without changing stock", async () => {
    const item = randomUUID();
    const order = randomUUID();
    await database.query("INSERT INTO products (id, plu, dispo_code, name, uom, qty_per_uom) VALUES ($1,'LEGACY-RECEIPT','TEST','Legacy','EA',1)", [item]);
    await database.query("INSERT INTO warehouse_orders (id, po_code, store_id, created_by, status, expected_delivery_date) VALUES ($1,'LEGACY-ORDER',$2,$3,'DELIVERED',CURRENT_DATE)", [order, sender, manager]);
    await database.query(`INSERT INTO warehouse_order_items
      (wh_order_id, product_id, ordered_uom_qty, qty_per_uom_snapshot, expected_retail_qty, actual_received_retail_qty)
      VALUES ($1,$2,5,1,5,2)`, [order, item]);
    const result = await request(app).post(`/ms/warehouse-orders/${order}/receive`).set("X-Store", "sender")
      .send({ items: [{ product_id: item, received_qty: 5, damaged_qty: 0 }] });
    expect(result.status).toBe(409);
    const history = await database.query("SELECT COUNT(*)::int AS count FROM inventory_history WHERE reference_id=$1", [order]);
    expect(history.rows[0].count).toBe(0);
    const row = await database.query("SELECT status, received_at FROM warehouse_orders WHERE id=$1", [order]);
    expect(row.rows[0]).toMatchObject({ status: "DELIVERED", received_at: null });
  });

  it("filters transfer documents by search, inclusive dates, status and store without leaking scope", async () => {
    const body = {
      to_store_id: recipient, posting_date: "2026-12-24", document_date: "2026-12-24",
      remarks: "unique filter note 100%_test",
      items: [{ product_id: product, qty: 1, unit_price: 100 }],
    };
    const created = await request(app).post("/transfers/drafts").set("X-Store", "sender").send(body);
    expect(created.status).toBe(201);
    const id = created.body.id;
    for (const q of [created.body.doc_no, "unique filter note", "TEST-TRANSFER", "Test product", "2117"]) {
      const result = await request(app).get("/transfers").set("X-Store", "sender")
        .query({ q, from_date: "2026-12-24", to_date: "2026-12-24", status: "DRAFT",
          from_store_id: sender, to_store_id: recipient, page: 1, limit: 1 });
      expect(result.status).toBe(200);
      expect(result.body.map((row: { id: string }) => row.id)).toEqual([id]);
    }
    const outside = await request(app).get("/transfers").set("X-Store", "sender")
      .query({ q: "unique filter note", to_date: "2026-12-23" });
    expect(outside.body).toEqual([]);
    const wrongStatus = await request(app).get("/transfers").set("X-Store", "sender")
      .query({ q: "unique filter note", status: "POSTED" });
    expect(wrongStatus.body).toEqual([]);
    const literalWildcard = await request(app).get("/transfers").set("X-Store", "sender")
      .query({ q: "%_" });
    expect(literalWildcard.body.map((row: { id: string }) => row.id)).toEqual([id]);
    const injection = await request(app).get("/transfers").set("X-Store", "sender")
      .query({ q: "' OR TRUE --" });
    expect(injection.body).toEqual([]);
    const badRange = await request(app).get("/transfers").set("X-Store", "sender")
      .query({ from_date: "2026-12-25", to_date: "2026-12-24" });
    expect(badRange.status).toBe(400);
    const unauthorized = await request(app).get("/transfers").set("X-Store", "receiver")
      .query({ store_id: sender });
    expect(unauthorized.status).toBe(403);
  });

  it("uses Vietnam calendar dates for legacy transfers with no posting date", async () => {
    await database.query(
      `INSERT INTO store_transfers (doc_no, from_store_id, to_store_id, status, created_at)
       VALUES ('TZ-OUTSIDE', $1, $2, 'PENDING', '2026-12-23 16:59:59.999999+00'),
              ('TZ-START', $1, $2, 'PENDING', '2026-12-23 17:00:00+00'),
              ('TZ-END', $1, $2, 'PENDING', '2026-12-24 16:59:59.999999+00'),
              ('TZ-NEXT', $1, $2, 'PENDING', '2026-12-24 17:00:00+00')`,
      [sender, recipient],
    );
    const result = await request(app).get("/transfers").set("X-Store", "sender")
      .query({ q: "TZ-", from_date: "2026-12-24", to_date: "2026-12-24" });
    expect(result.status).toBe(200);
    expect(result.body.map((row: { doc_no: string }) => row.doc_no).sort()).toEqual(["TZ-END", "TZ-START"]);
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

  it("seeds planograms idempotently and removes only expired shelf reports", async () => {
    const plans = await database.query("SELECT id, image_data FROM shelf_planograms WHERE store_id = $1", [sender]);
    expect(plans.rows).toHaveLength(3);
    expect(plans.rows.every((plan) => plan.image_data === null)).toBe(true);
    const reports = await database.query<{ id: string }>(
      `INSERT INTO shift_shelf_reports (store_id, zone_code, planogram_id, image_data, mime_type, uploaded_by, expires_at)
       VALUES ($1, 'BEVERAGE_BAY_1', $2, decode('ffd8ff','hex'), 'image/jpeg', $3, NOW() - INTERVAL '1 second'),
              ($1, 'BEVERAGE_BAY_1', $2, decode('ffd8ff','hex'), 'image/jpeg', $3, NOW() + INTERVAL '7 days')
       RETURNING id`, [sender, plans.rows[0].id, manager],
    );
    await database.query("SELECT cleanup_expired_shift_shelf_reports()");
    await database.query("SELECT cleanup_expired_shift_shelf_reports()");
    const remaining = await database.query("SELECT id FROM shift_shelf_reports WHERE id = ANY($1::uuid[])", [reports.rows.map((row) => row.id)]);
    expect(remaining.rows.map((row) => row.id)).toEqual([reports.rows[1]!.id]);
  });

  it("creates a shelf report order using the real warehouse schema and store authorization", async () => {
    const report = await database.query<{ id: string }>(
      `INSERT INTO shift_shelf_reports
       (store_id, zone_code, image_data, mime_type, uploaded_by, analysis_status, analysis_result_json)
       VALUES ($1, 'TEST', decode('ffd8ff','hex'), 'image/jpeg', $2, 'ANALYZED', $3)
       RETURNING id`,
      [sender, manager, JSON.stringify({ items: [{ product_id: product }] })],
    );
    const url = `/api/shift-reports/${report.rows[0]!.id}/create-order`;
    const body = { items: [{ product_id: product, ordered_uom_qty: 2 }] };
    const fullApp = createApp(database);
    expect((await request(fullApp).post(url).set("Authorization", `Bearer ${receiverToken}`).send(body)).status).toBe(403);
    const response = await request(fullApp).post(url).set("Authorization", `Bearer ${senderToken}`).send(body);
    expect(response.status).toBe(201);
    const order = await database.query(
      `SELECT o.store_id, o.status, i.ordered_uom_qty, i.qty_per_uom_snapshot, i.expected_retail_qty
       FROM warehouse_orders o JOIN warehouse_order_items i ON i.wh_order_id = o.id WHERE o.id = $1`,
      [response.body.id],
    );
    expect(order.rows[0]).toMatchObject({
      store_id: sender, status: "PENDING", ordered_uom_qty: 2,
      qty_per_uom_snapshot: "10.00", expected_retail_qty: "20.00",
    });
    expect((await request(fullApp).post(url).set("Authorization", `Bearer ${senderToken}`).send(body)).status).toBe(409);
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
