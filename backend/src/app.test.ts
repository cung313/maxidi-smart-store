import request from "supertest";
import { beforeEach, describe, expect, it, vi } from "vitest";
import bcrypt from "bcryptjs";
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

describe("authentication and role boundaries", () => {
  let app: ReturnType<typeof createApp>;
  let orderStatus = "PENDING";
  let transactionQuery: ReturnType<typeof vi.fn>;
  let databaseQuery: ReturnType<typeof vi.fn>;
  const adminHash = bcrypt.hashSync("correct-password", 4);
  const warehouseOrderId = "8d3f0b91-8f8a-4a63-a5d1-1b9cfb8d3249";
  const forecastProductId = "24b59d2b-12f3-4f4b-9c7c-44ee70b94d1a";

  beforeEach(() => {
    orderStatus = "PENDING";
    transactionQuery = vi.fn(async (text: string, values?: unknown[]) => {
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
        const user = values?.[0] === "admin" ? admin : values?.[0] === "ms001" ? ms : null;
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
});
