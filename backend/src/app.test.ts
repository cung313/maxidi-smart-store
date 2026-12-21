import request from "supertest";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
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
