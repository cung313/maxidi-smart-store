import request from "supertest";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import bcrypt from "bcryptjs";
import ExcelJS from "exceljs";
import type { Database } from "./db";
import { createApp } from "./app";

const admin = {
  id: "b2e9c04d-7b77-4a2d-b1ef-2a8b9b5531dd",
  username: "admin",
  email: "admin@maxidi.example",
  full_name: "MAXIDI Admin",
  role: "ADMIN" as const,
  store_id: null,
};
const ms = {
  id: "d16a2a3e-6383-4f4a-a2b9-e9b1f26ac818",
  username: "ms001",
  email: "ms001@maxidi.example",
  full_name: "Store Operator",
  role: "MS" as const,
  store_id: "ef8f6a8a-99e4-4b6f-8f3a-6cf4bba37710",
};
const pos = {
  id: "c46a5a55-3714-4ca9-8a24-6e9a80ec88b0",
  username: "pos001",
  email: "pos001@maxidi.example",
  full_name: "POS Cashier",
  role: "POS" as const,
  store_id: ms.store_id,
};

describe("authentication and role boundaries", () => {
  let app: ReturnType<typeof createApp>;
  let orderStatus = "PENDING";
  let posStock = "5";
  let legacyRoundedRefund = false;
  let transactionQuery: ReturnType<typeof vi.fn>;
  let databaseQuery: ReturnType<typeof vi.fn>;
  const adminHash = bcrypt.hashSync("correct-password", 4);
  const warehouseOrderId = "8d3f0b91-8f8a-4a63-a5d1-1b9cfb8d3249";
  const forecastProductId = "24b59d2b-12f3-4f4b-9c7c-44ee70b94d1a";

  beforeEach(() => {
    orderStatus = "PENDING";
    posStock = "5";
    legacyRoundedRefund = false;
    transactionQuery = vi.fn(async (text: string, values?: unknown[]) => {
      if (text.includes("SELECT id FROM stores WHERE id = $1 FOR UPDATE")) {
        return { rows: [{ id: ms.store_id }], rowCount: 1 };
      }
      if (text.includes("SELECT product.id AS product_id")) {
        return {
          rows: [{
            product_id: forecastProductId,
            plu: "0123",
            name: "Product 123",
            current_qty: posStock,
            selling_price: "10500",
          }],
          rowCount: 1,
        };
      }
      if (text.includes("INSERT INTO pos_transactions")) {
        return {
          rows: [{ id: "8a23c8a9-6597-4e16-a4cc-b83e8bc56134", created_at: new Date() }],
          rowCount: 1,
        };
      }
      if (text.includes("FROM pos_transactions WHERE id = $1 AND store_id = $2 FOR UPDATE")) {
        return {
          rows: [{
            id: "8a23c8a9-6597-4e16-a4cc-b83e8bc56134",
            store_id: pos.store_id,
            payment_method: "CASH",
            payment_status: "PAID",
            total_amount: "11000",
            rounding_diff: "500",
            refund_rounding_version: legacyRoundedRefund ? 0 : 1,
            same_day: true,
            created_at: new Date(),
          }],
          rowCount: 1,
        };
      }
      if (text.includes("FROM pos_transaction_items") && text.includes("FOR UPDATE")) {
        return {
          rows: [{
            id: "de9dbb16-277e-4d35-9f88-6c8c42f5e883",
            product_id: forecastProductId,
            plu: "0123",
            qty: "1",
            refunded_qty: legacyRoundedRefund ? "0.5" : "0",
            line_total: "10500",
            discount_amount: "0",
            refunded_amount: legacyRoundedRefund ? "5250" : "0",
            refunded_discount_amount: "0",
          }],
          rowCount: 1,
        };
      }
      if (text.includes("SELECT current_qty FROM store_shelf_inventory")) {
        return { rows: [{ current_qty: "4" }], rowCount: 1 };
      }
      if (text.includes("SELECT id, status FROM store_cash_registers")) {
        return { rows: [{ id: "b5a156a4-07a8-424f-8795-08ac26fce423", status: "Open" }], rowCount: 1 };
      }
      if (text.includes("SELECT role, pos_terminal, default_float_amount, device_mode")) {
        return {
          rows: [{
            role: "POS",
            pos_terminal: "POS 1",
            default_float_amount: "1500000",
            device_mode: "PHYSICAL_POS",
          }],
          rowCount: 1,
        };
      }
      if (text.includes("UPDATE store_shelf_inventory")) {
        return { rows: [{ current_qty: "4" }], rowCount: 1 };
      }
      if (text.includes("WITH source AS")) {
        const source = JSON.parse(String(values?.[0])) as Array<Record<string, unknown>>;
        return {
          rows: source.map((row) => ({
            ...row,
            id: "c4702b8a-44ac-4f07-9a6e-ec453af8f643",
          })),
          rowCount: source.length,
        };
      }
      if (text.includes("SELECT status FROM warehouse_orders")) {
        return { rows: [{ status: orderStatus }], rowCount: 1 };
      }
      if (text.includes("UPDATE warehouse_orders")) {
        orderStatus = String(values?.[1]);
        return {
          rows: [{ id: warehouseOrderId, status: orderStatus }],
          rowCount: 1,
        };
      }
      return { rows: [], rowCount: 1 };
    });
    databaseQuery = vi.fn(async (text: string, values?: unknown[]) => {
      if (text.includes("WITH sales AS")) {
        return {
          rows: [{
            store_id: ms.store_id,
            product_id: forecastProductId,
            plu: "0123",
            name: "Product 123",
            dispo_code: "19",
            current_qty: "0",
            in_transit_qty: "0",
            min_qty: "10",
            max_qty: "24",
            qty_per_uom: "12",
            lead_time_days: 4,
            avg_daily_sales: "1",
          }],
          rowCount: 1,
        };
      }
      if (text.includes("FROM users") && text.includes("password_hash")) {
        const user = values?.[0] === "admin"
          ? admin
          : values?.[0] === "ms001"
          ? ms
          : values?.[0] === "pos001"
          ? pos
          : null;
        return {
          rows: user ? [{ ...user, password_hash: adminHash }] : [],
          rowCount: user ? 1 : 0,
        };
      }
      if (text.includes("FROM user_sessions AS session") && text.includes("SELECT 1")) {
        return { rows: [{ "?column?": 1 }], rowCount: 1 };
      }
      if (text.includes("INSERT INTO user_sessions")) return { rows: [], rowCount: 1 };
      if (text.includes("FROM users WHERE id")) return { rows: [{ ...admin }], rowCount: 1 };
      if (text.includes("FROM users AS account")) return { rows: [{ ...ms }], rowCount: 1 };
      return { rows: [], rowCount: 0 };
    });
    const database = {
      query: databaseQuery,
      connect: vi.fn(async () => ({
        query: transactionQuery,
        release: vi.fn(),
      })),
    } as unknown as Database;
    app = createApp(database);
  });

  afterEach(() => {
    vi.unstubAllGlobals();
    vi.unstubAllEnvs();
  });

  it("allows ADMIN users to access admin endpoints", async () => {
    const login = await request(app).post("/api/auth/login").send({
      username: "admin",
      password: "correct-password",
    });
    expect(login.status).toBe(200);
    expect(login.body.user.role).toBe("ADMIN");
    const response = await request(app)
      .get("/api/admin/users")
      .set("Authorization", `Bearer ${login.body.access_token}`);
    expect(response.status).toBe(200);
    expect(response.body).toHaveLength(1);
  });

  it("blocks MS users from admin routes while allowing their own MS API", async () => {
    const login = await request(app).post("/api/auth/login").send({
      username: "ms001",
      password: "correct-password",
    });
    expect(login.status).toBe(200);
    expect(login.body.user.role).toBe("MS");
    const token = login.body.access_token as string;
    const adminResponse = await request(app)
      .get("/api/admin/users")
      .set("Authorization", `Bearer ${token}`);
    expect(adminResponse.status).toBe(403);

    const msResponse = await request(app)
      .get("/api/ms/products")
      .set("Authorization", `Bearer ${token}`);
    expect(msResponse.status).toBe(200);
  });

  it("allows store-scoped POS login and posts a rounded cash checkout transactionally", async () => {
    const login = await request(app).post("/api/auth/login").send({
      username: "pos001",
      password: "correct-password",
    });
    expect(login.status).toBe(200);
    expect(login.body.user.role).toBe("POS");
    const response = await request(app)
      .post("/api/pos/checkout")
      .set("Authorization", `Bearer ${login.body.access_token}`)
      .send({
        payment_method: "CASH",
        cash_received: 11000,
        items: [{ product_id: forecastProductId, qty: 1 }],
      });

    expect(response.status).toBe(201);
    expect(response.body).toMatchObject({
      payment_status: "PAID",
      totalAmount: 11000,
      vatAmount: 778,
      change_amount: 0,
    });
    expect(transactionQuery).toHaveBeenCalledWith(
      expect.stringContaining("FOR UPDATE OF stock, product"),
      [pos.store_id, [forecastProductId]],
    );
    expect(transactionQuery).toHaveBeenCalledWith(
      expect.stringContaining(
        "SELECT role, pos_terminal, default_float_amount, device_mode",
      ),
      [pos.id],
    );
    expect(transactionQuery).toHaveBeenCalledWith("COMMIT");
  });

  it("allows checkout at zero book stock and posts the inventory decrement", async () => {
    posStock = "0";
    const login = await request(app).post("/api/auth/login").send({
      username: "pos001",
      password: "correct-password",
    });
    const response = await request(app)
      .post("/api/pos/checkout")
      .set("Authorization", `Bearer ${login.body.access_token}`)
      .send({
        payment_method: "CASH",
        cash_received: 11000,
        items: [{ product_id: forecastProductId, qty: 1 }],
      });

    expect(response.status).toBe(201);
    expect(transactionQuery).toHaveBeenCalledWith(
      expect.stringContaining("SET current_qty = current_qty - $3"),
      [pos.store_id, forecastProductId, 1],
    );
    expect(transactionQuery).toHaveBeenCalledWith("COMMIT");
  });

  it("returns a locally renderable VietQR payload without an image service", async () => {
    vi.stubEnv("VIETQR_BANK_BIN", "970422");
    vi.stubEnv("VIETQR_ACCOUNT_NO", "1234567890");
    vi.stubEnv("VIETQR_ACCOUNT_NAME", "MAXIDI STORE");
    const login = await request(app).post("/api/auth/login").send({
      username: "pos001",
      password: "correct-password",
    });
    const response = await request(app)
      .post("/api/pos/checkout")
      .set("Authorization", `Bearer ${login.body.access_token}`)
      .send({
        payment_method: "VIETQR",
        items: [{ product_id: forecastProductId, qty: 1 }],
      });

    expect(response.status).toBe(201);
    expect(response.body.vietqr_configured).toBe(true);
    expect(response.body.vietqr_payload).toMatch(/^00020101021238/);
    expect(response.body.vietqr_payload).toMatch(/6304[0-9A-F]{4}$/);
    expect(response.body.vietqr_image_url).toBeUndefined();
  });

  it("supports partial POS refunds while restoring inventory in the transaction", async () => {
    const login = await request(app).post("/api/auth/login").send({
      username: "pos001",
      password: "correct-password",
    });

    const transactionId = "8a23c8a9-6597-4e16-a4cc-b83e8bc56134";
    const response = await request(app)
      .post(`/api/pos/transactions/${transactionId}/refund`)
      .set("Authorization", `Bearer ${login.body.access_token}`)
      .send({
        items: [{ item_id: "de9dbb16-277e-4d35-9f88-6c8c42f5e883", qty: 0.5 }],
      });

    expect(response.status).toBe(200);
    expect(response.body).toMatchObject({
      payment_status: "PAID",
      refunded_amount: 5500,
    });
    expect(transactionQuery).toHaveBeenCalledWith(
      expect.stringContaining("refunded_amount = refunded_amount + $3"),
      ["de9dbb16-277e-4d35-9f88-6c8c42f5e883", 0.5, 5250, 0],
    );
    expect(transactionQuery).toHaveBeenCalledWith("COMMIT");
  });

  it("requires reconciliation before continuing an old rounded partial refund", async () => {
    legacyRoundedRefund = true;
    const login = await request(app).post("/api/auth/login").send({
      username: "pos001",
      password: "correct-password",
    });
    const response = await request(app)
      .post("/api/pos/transactions/8a23c8a9-6597-4e16-a4cc-b83e8bc56134/refund")
      .set("Authorization", `Bearer ${login.body.access_token}`)
      .send({ items: [{ item_id: "de9dbb16-277e-4d35-9f88-6c8c42f5e883", qty: 0.5 }] });
    expect(response.status).toBe(409);
    expect(response.body.code).toBe("REFUND_RECONCILIATION_REQUIRED");
    expect(transactionQuery).toHaveBeenCalledWith("ROLLBACK");
  });

  it("imports a validated Excel daily report with flexible headers", async () => {
    const storeId = ms.store_id;
    databaseQuery.mockImplementation(async (text: string, values?: unknown[]) => {
      if (text.includes("FROM users AS account") && text.includes("password_hash")) {
        const user = values?.[0] === "admin" ? admin : null;
        return { rows: user ? [{ ...user, password_hash: adminHash }] : [], rowCount: user ? 1 : 0 };
      }
      if (text.includes("FROM user_sessions AS session") && text.includes("SELECT 1")) {
        return { rows: [{ "?column?": 1 }], rowCount: 1 };
      }
      if (text.includes("SELECT id FROM stores WHERE id = $1 AND is_active")) {
        return { rows: [{ id: storeId }], rowCount: 1 };
      }
      return { rows: [], rowCount: 0 };
    });
    const login = await request(app).post("/api/auth/login").send({
      username: "admin",
      password: "correct-password",
    });
    const workbook = new ExcelJS.Workbook();
    const sheet = workbook.addWorksheet("Daily");
    sheet.addRow(["Ngày", "Doanh thu", "Hủy", "Giảm giá", "Số hóa đơn", "SL bán"]);
    sheet.addRow(["2026-12-20", 37427990, 2500, 1000, 463, 4075]);
    const file = Buffer.from(await workbook.xlsx.writeBuffer());
    const response = await request(app)
      .post("/api/ms/sales-report/import")
      .set("Authorization", `Bearer ${login.body.access_token}`)
      .field("store_id", storeId)
      .attach("file", file, {
        filename: "daily.xlsx",
        contentType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
      });

    expect(response.status).toBe(201);
    expect(response.body.imported_rows).toBe(1);
    expect(transactionQuery).toHaveBeenCalledWith("COMMIT");
  });

    it("scopes staff-hour edits to the MS store and updates only the hours under lock", async () => {
      const login = await request(app).post("/api/auth/login").send({
        username: "ms001", password: "correct-password",
      });
      const token = `Bearer ${login.body.access_token}`;
      transactionQuery.mockClear();
      const otherStore = "41a4f124-b1af-407a-b920-d328c119e7fe";
      const denied = await request(app).put("/api/ms/sales-report/daily/2026-12-20/staff-hours")
        .set("Authorization", token).send({ store_id: otherStore, staff_hours: 50 });
      expect(denied.status).toBe(403);
      expect(transactionQuery).not.toHaveBeenCalled();
      const invalid = await request(app).put("/api/ms/sales-report/daily/2026-12-20/staff-hours")
        .set("Authorization", token).send({ staff_hours: -1 });
      expect(invalid.status).toBe(400);

      const base = transactionQuery.getMockImplementation()!;
      transactionQuery.mockImplementation(async (sql: string, values?: unknown[]) => {
        if (sql.includes("SELECT id FROM stores WHERE id = $1 AND is_active")) {
          return { rows: [{ id: ms.store_id }], rowCount: 1 };
        }
        if (sql.includes("SELECT id FROM store_cash_registers WHERE")) {
          return { rows: [{ id: "register-1" }, { id: "register-2" }], rowCount: 2 };
        }
        return base(sql, values);
      });
      const saved = await request(app).put("/api/ms/sales-report/daily/2026-12-20/staff-hours")
        .set("Authorization", token).send({ staff_hours: 50 });
      expect(saved.status).toBe(200);
      expect(transactionQuery).toHaveBeenCalledWith(
        expect.stringContaining("staff_hours = CASE"),
        [ms.store_id, "2026-12-20", "register-1", 50],
      );
      expect(transactionQuery).toHaveBeenCalledWith("COMMIT");
    });

    it("calculates productivity from sales and hours and checks report scope", async () => {
      const login = await request(app).post("/api/auth/login").send({
        username: "ms001", password: "correct-password",
      });
      const token = `Bearer ${login.body.access_token}`;
      const base = databaseQuery.getMockImplementation()!;
      databaseQuery.mockImplementation(async (sql: string, values?: unknown[]) => {
        if (sql.includes("WITH registers AS")) {
          return { rows: [{
            date: "2026-12-20", total_sales: "12345", discount_amount: "0", voucher_total: "0",
            write_off_amount: "0", customer_count: 7, staff_hours: "2",
          }], rowCount: 1 };
        }
        return base(sql, values);
      });
      const response = await request(app).get("/api/ms/sales-report/daily?from=2026-12-20&to=2026-12-20")
        .set("Authorization", token);
      expect(response.status).toBe(200);
      expect(response.body[0]).toMatchObject({ customer_count: 7, staff_hours: "2", productivity: 6173 });
      const denied = await request(app)
        .get("/api/ms/sales-report/daily?from=2026-12-20&to=2026-12-20&store_id=41a4f124-b1af-407a-b920-d328c119e7fe")
        .set("Authorization", token);
      expect(denied.status).toBe(403);
    });
    it("saves monthly checks as a single locked snapshot without changing stock", async () => {
      const login = await request(app).post("/api/auth/login").send({
        username: "ms001", password: "correct-password",
      });
      const token = `Bearer ${login.body.access_token}`;
      transactionQuery.mockClear();
      const base = transactionQuery.getMockImplementation()!;
      transactionQuery.mockImplementation(async (sql: string, values?: unknown[]) => {
        if (sql.includes("SELECT id FROM stores WHERE id = $1 AND is_active")) {
          return { rows: [{ id: ms.store_id }], rowCount: 1 };
        }
        if (sql.includes("FROM store_shelf_inventory AS stock JOIN products") && sql.includes("FOR UPDATE")) {
          return { rows: [
            { product_id: "p1", plu: "111", name: "Sữa", uom: "hộp", current_qty: "8" },
            { product_id: "p2", plu: "222", name: "Bánh", uom: "gói", current_qty: "5" },
          ], rowCount: 2 };
        }
        if (sql.includes("INSERT INTO monthly_inventory_checks")) return { rows: [{ id: "check-1" }], rowCount: 1 };
        return base(sql, values);
      });
      const response = await request(app).post("/api/inventory-checks/monthly")
        .set("Authorization", token)
        .send({ items: [{ plu: "111", actual_qty: 7 }, { plu: "222", actual_qty: 6 }] });
      expect(response.status).toBe(201);
      expect(transactionQuery).toHaveBeenCalledWith(
        expect.stringContaining("FOR UPDATE OF stock"), [ms.store_id, ["111", "222"]],
      );
      expect(transactionQuery.mock.calls.filter(([sql]) => String(sql).includes("INSERT INTO monthly_inventory_check_items"))).toHaveLength(2);
      expect(transactionQuery.mock.calls.some(([sql]) => String(sql).includes("UPDATE store_shelf_inventory"))).toBe(false);
      expect(transactionQuery).toHaveBeenCalledWith("COMMIT");
    });

    it("enforces STO store scope and stores product snapshots as one document", async () => {
      const login = await request(app).post("/api/auth/login").send({
        username: "ms001", password: "correct-password",
      });
      const token = `Bearer ${login.body.access_token}`;
      transactionQuery.mockClear();
      const denied = await request(app).post("/api/inventory-checks/sto")
        .set("Authorization", token).send({
          store_id: "41a4f124-b1af-407a-b920-d328c119e7fe", sto_number: "STO-1",
          items: [{ plu: "111", expected_qty: 8, actual_qty: 7 }],
        });
      expect(denied.status).toBe(403);
      expect(transactionQuery).not.toHaveBeenCalled();
      const base = transactionQuery.getMockImplementation()!;
      transactionQuery.mockImplementation(async (sql: string, values?: unknown[]) => {
        if (sql.includes("SELECT id FROM stores WHERE id = $1 AND is_active")) {
          return { rows: [{ id: ms.store_id }], rowCount: 1 };
        }
        if (sql.includes("SELECT plu, name, uom FROM products")) {
          return { rows: [{ plu: "111", name: "Sữa", uom: "hộp" }], rowCount: 1 };
        }
        if (sql.includes("INSERT INTO sto_receipt_checks")) return { rows: [{ id: "sto-1" }], rowCount: 1 };
        return base(sql, values);
      });
      const saved = await request(app).post("/api/inventory-checks/sto").set("Authorization", token)
        .send({ sto_number: "STO-1", items: [{ plu: "111", expected_qty: 8, actual_qty: 7, reason: "Thiếu" }] });
      expect(saved.status).toBe(201);
      expect(transactionQuery).toHaveBeenCalledWith(
        expect.stringContaining("INSERT INTO sto_receipt_check_items"),
        ["sto-1", "111", "Sữa", "hộp", 8, 7, "Thiếu"],
      );
      expect(transactionQuery).toHaveBeenCalledWith("COMMIT");
    });
  it("rolls back a monthly check when a line cannot be saved", async () => {
    const login = await request(app).post("/api/auth/login").send({
      username: "ms001", password: "correct-password",
    });
    const base = transactionQuery.getMockImplementation()!;
    transactionQuery.mockClear();
    transactionQuery.mockImplementation(async (sql: string, values?: unknown[]) => {
      if (sql.includes("SELECT id FROM stores WHERE id = $1 AND is_active")) {
        return { rows: [{ id: ms.store_id }], rowCount: 1 };
      }
      if (sql.includes("FROM store_shelf_inventory AS stock JOIN products") && sql.includes("FOR UPDATE")) {
        return { rows: [{ product_id: "p1", plu: "111", name: "Sữa", uom: "hộp", current_qty: "8" }], rowCount: 1 };
      }
      if (sql.includes("INSERT INTO monthly_inventory_checks")) return { rows: [{ id: "check-1" }], rowCount: 1 };
      if (sql.includes("INSERT INTO monthly_inventory_check_items")) throw new Error("database failure");
      return base(sql, values);
    });
    const response = await request(app).post("/api/inventory-checks/monthly")
      .set("Authorization", `Bearer ${login.body.access_token}`)
      .send({ items: [{ plu: "111", actual_qty: 7 }] });
    expect(response.status).toBe(500);
    expect(transactionQuery).toHaveBeenCalledWith("ROLLBACK");
    expect(transactionQuery).not.toHaveBeenCalledWith("COMMIT");
  });

  it("only advances warehouse orders from PENDING to APPROVED to IN_TRANSIT", async () => {
    const login = await request(app).post("/api/auth/login").send({
      username: "admin",
      password: "correct-password",
    });
    const token = login.body.access_token as string;
    const endpoint = `/api/admin/warehouse-orders/${warehouseOrderId}/status`;

    const approved = await request(app)
      .patch(endpoint)
      .set("Authorization", `Bearer ${token}`)
      .send({ status: "APPROVED" });
    expect(approved.status).toBe(200);
    expect(approved.body.status).toBe("APPROVED");

    const shipped = await request(app)
      .patch(endpoint)
      .set("Authorization", `Bearer ${token}`)
      .send({ status: "IN_TRANSIT" });
    expect(shipped.status).toBe(200);
    expect(shipped.body.status).toBe("IN_TRANSIT");

    const repeatedApproval = await request(app)
      .patch(endpoint)
      .set("Authorization", `Bearer ${token}`)
      .send({ status: "APPROVED" });
    expect(repeatedApproval.status).toBe(409);
    expect(transactionQuery).toHaveBeenCalledWith(
      "SELECT status FROM warehouse_orders WHERE id = $1 FOR UPDATE",
      [warehouseOrderId],
    );
  });

  it("requires a reason to reject a pending warehouse order", async () => {
    const login = await request(app).post("/api/auth/login").send({
      username: "admin",
      password: "correct-password",
    });
    const endpoint = `/api/admin/warehouse-orders/${warehouseOrderId}/status`;
    const authorization = `Bearer ${login.body.access_token}`;
    const missing = await request(app).patch(endpoint)
      .set("Authorization", authorization).send({ status: "REJECTED" });
    expect(missing.status).toBe(400);
    const rejected = await request(app).patch(endpoint)
      .set("Authorization", authorization)
      .send({ status: "REJECTED", reason: "Không đủ hàng" });
    expect(rejected.status).toBe(200);
    expect(rejected.body.status).toBe("REJECTED");
    expect(transactionQuery).toHaveBeenCalledWith(
      expect.stringContaining("status_reason = $3"),
      [warehouseOrderId, "REJECTED", "Không đủ hàng"],
    );
    const retry = await request(app).patch(endpoint)
      .set("Authorization", authorization)
      .send({ status: "REJECTED", reason: "Không đủ hàng" });
    expect(retry.status).toBe(409);
  });

  it("allows only ADMIN to cancel an unshipped warehouse order with a reason", async () => {
    const msLogin = await request(app).post("/api/auth/login").send({
      username: "ms001", password: "correct-password",
    });
    transactionQuery.mockClear();
    const forbidden = await request(app)
      .post(`/api/ms/warehouse-orders/${warehouseOrderId}/cancel`)
      .set("Authorization", `Bearer ${msLogin.body.access_token}`)
      .send({ reason: "Changed mind" });
    expect(forbidden.status).toBe(403);
    expect(transactionQuery).not.toHaveBeenCalled();

    const adminLogin = await request(app).post("/api/auth/login").send({
      username: "admin", password: "correct-password",
    });
    const endpoint = `/api/admin/warehouse-orders/${warehouseOrderId}/status`;
    const authorization = `Bearer ${adminLogin.body.access_token}`;
    expect((await request(app).patch(endpoint).set("Authorization", authorization)
      .send({ status: "CANCELLED" })).status).toBe(400);
    const cancelled = await request(app).patch(endpoint).set("Authorization", authorization)
      .send({ status: "CANCELLED", reason: "Không còn nhu cầu" });
    expect(cancelled.status).toBe(200);
    expect(cancelled.body.status).toBe("CANCELLED");
    expect(transactionQuery).toHaveBeenCalledWith(
      expect.stringContaining("status_reason = $3"),
      [warehouseOrderId, "CANCELLED", "Không còn nhu cầu"],
    );
    expect((await request(app).patch(endpoint).set("Authorization", authorization)
      .send({ status: "CANCELLED", reason: "Lặp lại" })).status).toBe(409);
  });

  it("creates an order for the JWT store with the Dispo lead time", async () => {
    const login = await request(app).post("/api/auth/login").send({
      username: "ms001", password: "correct-password",
    });
    const baseQuery = transactionQuery.getMockImplementation()!;
    transactionQuery.mockImplementation(async (text: string, values?: unknown[]) => {
      if (text.includes("SELECT product.id, COALESCE(NULLIF(product.qty_per_uom")) {
        return { rows: [{ id: forecastProductId, qty_per_uom: "1", lead_time_days: 4 }], rowCount: 1 };
      }
      if (text.includes("INSERT INTO warehouse_orders")) {
        return { rows: [{ id: warehouseOrderId, status: "PENDING" }], rowCount: 1 };
      }
      return baseQuery(text, values);
    });
    const response = await request(app).post("/api/ms/warehouse-orders")
      .set("Authorization", `Bearer ${login.body.access_token}`)
      .send({ items: [{ product_id: forecastProductId, ordered_uom_qty: 2 }] });
    expect(response.status).toBe(201);
    expect(transactionQuery).toHaveBeenCalledWith(
      expect.stringContaining("CURRENT_DATE + $4::INTEGER"),
      [expect.any(String), ms.store_id, ms.id, 4, null],
    );
    expect(transactionQuery).toHaveBeenCalledWith(
      expect.stringContaining("INSERT INTO warehouse_order_items"),
      [warehouseOrderId, forecastProductId, 2, "1", 2],
    );
    expect(transactionQuery).toHaveBeenCalledWith("COMMIT");
  });

  it("aggregates forecast data and saves all products in one batch", async () => {
    const login = await request(app).post("/api/auth/login").send({
      username: "ms001",
      password: "correct-password",
    });
    const forecast = await request(app)
      .post("/api/ms/forecast")
      .set("Authorization", `Bearer ${login.body.access_token}`)
      .send({});

    expect(forecast.status).toBe(200);
    expect(forecast.body).toHaveLength(1);
    expect(forecast.body[0].product_name).toBe("Product 123");
    const aggregateQuery = databaseQuery.mock.calls.find(([text]) =>
      text.includes("WITH sales AS"),
    )?.[0] as string;
    expect(aggregateQuery).not.toContain("LATERAL");
    expect(
      transactionQuery.mock.calls.filter(([text]) =>
        text.includes("WITH source AS"),
      ),
    ).toHaveLength(1);
  });

  it("analyzes a shelf image and calculates a Dispo 19 replenishment suggestion", async () => {
    vi.stubEnv("CV_SERVICE_URL", "https://vision.example/");
    const fetchMock = vi.fn(async (_url: string | URL | Request, options?: RequestInit) => {
      const body = options?.body as FormData;
      expect(body.get("conf")).toBe("0.25");
      expect(body.get("file")).toBeInstanceOf(Blob);
      return new Response(JSON.stringify({
        annotated_image_base64: "aW1hZ2U=",
        detected_by_plu: {
          "0123": { unit_count: 2, carton_count: 1, confidence: 0.85 },
        },
        empty_carton: { count: 1, estimated_missing_units: 0 },
        total_detections: 3,
        model_classes_count: 2,
      }), { headers: { "content-type": "application/json" } });
    });
    vi.stubGlobal("fetch", fetchMock);
    databaseQuery.mockImplementation(async (text: string, values?: unknown[]) => {
      if (text.includes("product.plu = ANY")) {
        expect(values?.[0]).toBe(ms.store_id);
        return {
          rows: [{
            id: forecastProductId,
            plu: "0123",
            name: "Product 123",
            dispo_code: "19",
            qty_per_uom: "12",
            current_qty: "3",
            min_qty: "6",
            max_qty: "24",
            in_transit_qty: "5",
            avg_daily_sales: "1",
          }],
          rowCount: 1,
        };
      }
      if (text.includes("FROM users") && text.includes("password_hash")) {
        return { rows: [{ ...ms, password_hash: adminHash }], rowCount: 1 };
      }
      if (text.includes("FROM user_sessions AS session") && text.includes("SELECT 1")) {
        return { rows: [{ "?column?": 1 }], rowCount: 1 };
      }
      return { rows: [], rowCount: 0 };
    });
    const login = await request(app).post("/api/auth/login").send({
      username: "ms001",
      password: "correct-password",
    });
    const response = await request(app)
      .post("/api/ms/shelf-audit/analyze")
      .set("Authorization", `Bearer ${login.body.access_token}`)
      .field("conf", "0.25")
      .attach("image", Buffer.from("image-data"), {
        filename: "shelf.jpg",
        contentType: "image/jpeg",
      });

    expect(response.status).toBe(200);
    expect(response.body.annotated_image_base64).toBe("aW1hZ2U=");
    expect(response.body.order_suggestions[0]).toMatchObject({
      product_id: forecastProductId,
      plu: "0123",
      detected_qty: 14,
      in_transit_qty: 5,
      lead_time_days: 4,
      suggested_uom: 1,
      source: "AI_DETECTED",
    });
    expect(fetchMock).toHaveBeenCalledWith(
      "https://vision.example/analyze",
      expect.objectContaining({ method: "POST" }),
    );
  });

  it("returns a Vietnamese 503 when the vision service is not configured", async () => {
    vi.stubEnv("CV_SERVICE_URL", "");
    const login = await request(app).post("/api/auth/login").send({
      username: "ms001",
      password: "correct-password",
    });
    const response = await request(app)
      .post("/api/ms/shelf-audit/analyze")
      .set("Authorization", `Bearer ${login.body.access_token}`)
      .attach("image", Buffer.from("image-data"), {
        filename: "shelf.jpg",
        contentType: "image/jpeg",
      });

    expect(response.status).toBe(503);
    expect(response.body.error).toContain("chưa được cấu hình");
  });

  it("adds low-stock database suggestions when detections are sparse or uncertain", async () => {
    vi.stubEnv("CV_SERVICE_URL", "https://vision.example");
    vi.stubGlobal("fetch", vi.fn(async () => new Response(JSON.stringify({
      detected_by_plu: {
        "0123": { unit_count: 1, carton_count: 0, confidence: 0.4 },
      },
      empty_carton: { estimated_missing_units: 0 },
      total_detections: 1,
    }), { headers: { "content-type": "application/json" } })));
    databaseQuery.mockImplementation(async (text: string, values?: unknown[]) => {
      if (text.includes("product.plu = ANY")) {
        expect(values?.[0]).toBe(ms.store_id);
        return {
          rows: [{
            id: forecastProductId,
            plu: "0123",
            name: "Detected product",
            dispo_code: "19",
            qty_per_uom: "12",
            current_qty: "3",
            min_qty: "6",
            max_qty: "24",
            in_transit_qty: "0",
            avg_daily_sales: "0",
          }],
          rowCount: 1,
        };
      }
      if (text.includes("status.current_qty < status.min_qty")) {
        return {
          rows: [{
            id: "c4702b8a-44ac-4f07-9a6e-ec453af8f643",
            plu: "5678",
            name: "Low stock product",
            dispo_code: "19",
            qty_per_uom: "12",
            current_qty: "2",
            min_qty: "6",
            max_qty: "24",
            in_transit_qty: "0",
            avg_daily_sales: "1",
          }],
          rowCount: 1,
        };
      }
      if (text.includes("FROM users") && text.includes("password_hash")) {
        return { rows: [{ ...ms, password_hash: adminHash }], rowCount: 1 };
      }
      if (text.includes("FROM user_sessions AS session") && text.includes("SELECT 1")) {
        return { rows: [{ "?column?": 1 }], rowCount: 1 };
      }
      return { rows: [], rowCount: 0 };
    });
    const login = await request(app).post("/api/auth/login").send({
      username: "ms001",
      password: "correct-password",
    });
    const response = await request(app)
      .post("/api/ms/shelf-audit/analyze")
      .set("Authorization", `Bearer ${login.body.access_token}`)
      .attach("image", Buffer.from("image-data"), {
        filename: "shelf.jpg",
        contentType: "image/jpeg",
      });

    expect(response.status).toBe(200);
    expect(response.body.low_confidence_warning).toBe(true);
    expect(response.body.order_suggestions[1]).toMatchObject({
      plu: "5678",
      detected_qty: 0,
      stock_qty: 2,
      lead_time_days: 4,
      suggested_uom: 3,
      source: "LOW_STOCK_DB",
    });
  });
});
