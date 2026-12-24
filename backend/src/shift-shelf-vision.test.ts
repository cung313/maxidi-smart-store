import express from "express";
import request from "supertest";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { Database } from "./db";
import { issueTokenPair, type Principal } from "./auth";
import { errorHandler } from "./errors";
import { cleanupExpiredShiftReports, createShiftShelfVisionRouter, parseGeminiResult } from "./shift-shelf-vision";
import { createApp } from "./app";

const storeId = "ef8f6a8a-99e4-4b6f-8f3a-6cf4bba37710";
const reportId = "8d3f0b91-8f8a-4a63-a5d1-1b9cfb8d3249";
const principal: Principal = {
  id: "d16a2a3e-6383-4f4a-a2b9-e9b1f26ac818",
  role: "MS", storeId, sessionId: reportId, tokenUse: "access",
};
const targets = [{ product_name: "Sting Việt Quất", plu: null, target_layers: 3, uom: "THUNG" }];
const aiResult = {
  summary: "Thiếu hàng", shelf_fill_percent: 66,
  items: [{ product_name: "Sting Việt Quất", current_layers: 2, confidence: 0.88, note: "Thiếu" }],
};

function fixture(user: Principal, reportStore = storeId) {
  const query = vi.fn(async (sql: string) => {
    if (sql.includes("SELECT * FROM shift_shelf_reports")) {
      return { rows: [{ id: reportId, store_id: reportStore, uploaded_by: user.id, image_data: Buffer.from("image"), mime_type: "image/jpeg" }], rowCount: 1 };
    }
    return { rows: [], rowCount: 0 };
  });
  const database = { query } as unknown as Database;
  const app = express();
  app.use((req, _res, next) => { req.principal = user; next(); });
  app.use("/api", createShiftShelfVisionRouter(database));
  app.use(errorHandler);
  return { app, query, database };
}

describe("shift shelf vision", () => {
  afterEach(() => { delete process.env.GEMINI_API_KEY; delete process.env.GEMINI_MODEL; vi.unstubAllGlobals(); vi.restoreAllMocks(); });

  it("parses plain or fenced JSON and enforces the configured target", () => {
    for (const text of [JSON.stringify(aiResult), `\`\`\`json\n${JSON.stringify(aiResult)}\n\`\`\``]) {
      const result = parseGeminiResult(text, targets);
      expect(result.items[0]).toMatchObject({ reference_layers: 3, current_layers: 2, missing_layers: 1, suggested_order_qty: 1 });
    }
  });

  it("rejects malformed or missing product results", () => {
    expect(() => parseGeminiResult("not json", targets)).toThrow();
    expect(() => parseGeminiResult(JSON.stringify({ ...aiResult, items: [] }), targets)).toThrow();
  });

  it("runs the database cleanup function", async () => {
    const { database, query } = fixture(principal);
    await cleanupExpiredShiftReports(database);
    expect(query).toHaveBeenCalledWith("SELECT cleanup_expired_shift_shelf_reports()");
  });

  it("runs cleanup before each specified endpoint", async () => {
    const { app, query } = fixture(principal);
    expect((await request(app).get("/api/shift-reports")).status).toBe(200);
    expect((await request(app).post("/api/shift-reports")).status).toBe(400);
    expect((await request(app).get(`/api/shift-reports/${reportId}/image`)).status).toBe(200);
    expect((await request(app).post(`/api/shift-reports/${reportId}/analyze`)).status).toBe(503);
    expect((await request(app).post(`/api/shift-reports/${reportId}/create-order`)).status).toBe(400);
    expect(query.mock.calls.filter(([sql]) => sql.includes("cleanup_expired_shift_shelf_reports"))).toHaveLength(5);
  });

  it("returns 503 without a Gemini key", async () => {
    delete process.env.GEMINI_API_KEY;
    const { app } = fixture(principal);
    const response = await request(app).post(`/api/shift-reports/${reportId}/analyze`);
    expect(response.status).toBe(503);
    expect(response.body.error).toBe("Chưa cấu hình GEMINI_API_KEY trên máy chủ");
  });

  it("blocks POS from analysis", async () => {
    const { app } = fixture({ ...principal, role: "POS" });
    expect((await request(app).post(`/api/shift-reports/${reportId}/analyze`)).status).toBe(403);
    expect((await request(app).post(`/api/shift-reports/${reportId}/create-order`)).status).toBe(403);
    expect((await request(app).put("/api/planograms")).status).toBe(403);
    expect((await request(app).delete(`/api/planograms/${reportId}`)).status).toBe(403);
  });

  it("blocks cross-store access", async () => {
    const { app } = fixture(principal, "01eaee24-056b-4ad0-a00b-7f6f35628b16");
    expect((await request(app).post(`/api/shift-reports/${reportId}/analyze`)).status).toBe(403);
  });

  it("limits POS to their own reports and rejects an explicit different store", async () => {
    const user = { ...principal, role: "POS" as const };
    const query = vi.fn(async (sql: string, _values?: readonly unknown[]) => {
      if (sql.includes("SELECT * FROM shift_shelf_reports")) return { rows: [{
        id: reportId, store_id: storeId, uploaded_by: reportId, image_data: Buffer.from("image"), mime_type: "image/jpeg",
      }], rowCount: 1 };
      return { rows: [], rowCount: 0 };
    });
    const app = express();
    app.use((req, _res, next) => { req.principal = user; next(); });
    app.use("/api", createShiftShelfVisionRouter({ query } as unknown as Database));
    app.use(errorHandler);
    expect((await request(app).get(`/api/shift-reports/${reportId}/image`)).status).toBe(403);
    expect((await request(app).get("/api/planograms").query({ store_id: reportId })).status).toBe(403);
    expect((await request(app).get("/api/shift-reports")).status).toBe(200);
    const listQuery = query.mock.calls.find(([sql]) => sql.includes("FROM shift_shelf_reports WHERE store_id"));
    expect(listQuery).toBeDefined();
    expect(listQuery?.[1]?.[1]).toBe(user.id);
  });

  it("enforces JWT authentication and store access through the application", async () => {
    const query = vi.fn(async (sql: string) => {
      if (sql.includes("FROM user_sessions")) return { rows: [{}], rowCount: 1 };
      if (sql.includes("SELECT * FROM shift_shelf_reports")) {
        return { rows: [{ id: reportId, store_id: "01eaee24-056b-4ad0-a00b-7f6f35628b16" }], rowCount: 1 };
      }
      return { rows: [], rowCount: 0 };
    });
    const app = createApp({ query } as unknown as Database);
    const token = issueTokenPair({ id: principal.id, role: principal.role, store_id: storeId }, principal.sessionId).accessToken;
    expect((await request(app).post(`/api/shift-reports/${reportId}/analyze`)).status).toBe(401);
    expect((await request(app).post(`/api/shift-reports/${reportId}/analyze`).set("Authorization", `Bearer ${token}`)).status).toBe(403);
  });

  it("enforces POS ownership and manager-only actions with JWTs", async () => {
    const query = vi.fn(async (sql: string) => {
      if (sql.includes("FROM user_sessions")) return { rows: [{}], rowCount: 1 };
      if (sql.includes("SELECT * FROM shift_shelf_reports")) return { rows: [{
        id: reportId, store_id: storeId, uploaded_by: principal.id,
        image_data: Buffer.from("image"), mime_type: "image/jpeg",
      }], rowCount: 1 };
      return { rows: [], rowCount: 0 };
    });
    const app = createApp({ query } as unknown as Database);
    const tokenFor = (id: string) => issueTokenPair({ id, role: "POS", store_id: storeId }, reportId).accessToken;
    const own = `Bearer ${tokenFor(principal.id)}`;
    const other = `Bearer ${tokenFor(reportId)}`;
    expect((await request(app).get(`/api/shift-reports/${reportId}/image`).set("Authorization", own)).status).toBe(200);
    expect((await request(app).get(`/api/shift-reports/${reportId}/image`).set("Authorization", other)).status).toBe(403);
    expect((await request(app).post(`/api/shift-reports/${reportId}/analyze`).set("Authorization", own)).status).toBe(403);
    expect((await request(app).put("/api/planograms").set("Authorization", own)).status).toBe(403);
  });

  it("sends both images to Gemini and persists configured quantities with matched products", async () => {
    process.env.GEMINI_API_KEY = "test-key";
    const mockFetch = vi.fn(async () => new Response(JSON.stringify({
      candidates: [{ content: { parts: [{ text: `\`\`\`json\n${JSON.stringify(aiResult)}\n\`\`\`` }] } }],
    }), { status: 200 }));
    vi.stubGlobal("fetch", mockFetch);
    const productId = "24b59d2b-12f3-4f4b-9c7c-44ee70b94d1a";
    const query = vi.fn(async (sql: string) => {
      if (sql.includes("SELECT * FROM shift_shelf_reports")) return { rows: [{
        id: reportId, store_id: storeId, planogram_id: reportId, zone_code: "BEVERAGE_BAY_1",
        image_data: Buffer.from("report"), mime_type: "image/png",
      }], rowCount: 1 };
      if (sql.includes("SELECT * FROM shelf_planograms")) return { rows: [{
        image_data: Buffer.from("reference"), mime_type: "image/jpeg", target_config_json: targets,
      }], rowCount: 1 };
      if (sql.includes("FROM products WHERE")) return { rows: [{
        id: productId, plu: "0123", name: "Sting Việt Quất", cost_price: "10000",
      }], rowCount: 1 };
      if (sql.includes("UPDATE shift_shelf_reports")) return { rows: [{ id: reportId }], rowCount: 1 };
      return { rows: [], rowCount: 0 };
    });
    const app = express();
    app.use((req, _res, next) => { req.principal = principal; next(); });
    app.use("/api", createShiftShelfVisionRouter({ query } as unknown as Database));
    app.use(errorHandler);
    const response = await request(app).post(`/api/shift-reports/${reportId}/analyze`);
    expect(response.status).toBe(200);
    expect(response.body.items[0]).toMatchObject({ product_id: productId, plu: "0123", reference_layers: 3, missing_layers: 1 });
    const [url, options] = mockFetch.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe("https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent");
    expect(url).not.toContain("test-key");
    expect(options.headers).toMatchObject({ "x-goog-api-key": "test-key" });
    const parts = JSON.parse(String(options.body)).contents[0].parts;
    expect(parts[1].inline_data.data).toBe(Buffer.from("reference").toString("base64"));
    expect(parts[2].inline_data.data).toBe(Buffer.from("report").toString("base64"));
  });

  it("requires a reference image before analysis", async () => {
    process.env.GEMINI_API_KEY = "test-key";
    const query = vi.fn(async (sql: string) => {
      if (sql.includes("SELECT * FROM shift_shelf_reports")) return { rows: [{ id: reportId, store_id: storeId }], rowCount: 1 };
      if (sql.includes("SELECT * FROM shelf_planograms")) return { rows: [{ image_data: null }], rowCount: 1 };
      return { rows: [], rowCount: 0 };
    });

    const app = express();
    app.use((req, _res, next) => { req.principal = principal; next(); });
    app.use("/api", createShiftShelfVisionRouter({ query } as unknown as Database));
    app.use(errorHandler);
    const response = await request(app).post(`/api/shift-reports/${reportId}/analyze`);
    expect(response.status).toBe(400);
    expect(response.body.error).toContain("tải ảnh mẫu");
  });

  it("does not log upstream errors that may contain the API key", async () => {
    process.env.GEMINI_API_KEY = "test-key";
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    vi.stubGlobal("fetch", vi.fn(async () => { throw new Error("test-key"); }));
    const query = vi.fn(async (sql: string) => {
      if (sql.includes("SELECT * FROM shift_shelf_reports")) return { rows: [{
        id: reportId, store_id: storeId, image_data: Buffer.from("report"), mime_type: "image/png",
      }], rowCount: 1 };
      if (sql.includes("SELECT * FROM shelf_planograms")) return { rows: [{
        image_data: Buffer.from("reference"), mime_type: "image/png", target_config_json: targets,
      }], rowCount: 1 };
      return { rows: [], rowCount: 0 };
    });
    const app = express();
    app.use((req, _res, next) => { req.principal = principal; next(); });
    app.use("/api", createShiftShelfVisionRouter({ query } as unknown as Database));
    app.use(errorHandler);
    expect((await request(app).post(`/api/shift-reports/${reportId}/analyze`)).status).toBe(502);
    expect(JSON.stringify(log.mock.calls)).not.toContain("test-key");
  });

  it("rejects forged image content and accepts an image of exactly 4 MB", async () => {
    const query = vi.fn(async (sql: string) => {
      if (sql.includes("SELECT id FROM shelf_planograms")) return { rows: [{ id: reportId }], rowCount: 1 };
      if (sql.includes("INSERT INTO shift_shelf_reports")) return { rows: [{ id: reportId }], rowCount: 1 };
      return { rows: [], rowCount: 0 };
    });
    const app = express();
    app.use((req, _res, next) => { req.principal = principal; next(); });
    app.use("/api", createShiftShelfVisionRouter({ query } as unknown as Database));
    app.use(errorHandler);
    const forged = await request(app).post("/api/shift-reports").field("zone_code", "BEVERAGE_BAY_1")
      .attach("image", Buffer.from("not jpeg"), { filename: "image.jpg", contentType: "image/jpeg" });
    expect(forged.status).toBe(400);
    const jpeg = Buffer.alloc(4 * 1024 * 1024);
    jpeg.set([0xff, 0xd8, 0xff]);
    const valid = await request(app).post("/api/shift-reports").field("zone_code", "BEVERAGE_BAY_1")
      .attach("image", jpeg, { filename: "image.jpg", contentType: "image/jpeg" });
    expect(valid.status).toBe(201);
    const tooBig = await request(app).post("/api/shift-reports").field("zone_code", "BEVERAGE_BAY_1")
      .attach("image", Buffer.concat([jpeg, Buffer.from([0])]), { filename: "image.jpg", contentType: "image/jpeg" });
    expect(tooBig.status).toBe(413);
  });

  it("creates an order in a transaction and blocks duplicate orders", async () => {
    const productId = "24b59d2b-12f3-4f4b-9c7c-44ee70b94d1a";
    let orderId: string | null = null;
    const query = vi.fn(async (sql: string) => {
      if (sql.includes("SELECT * FROM shift_shelf_reports")) return { rows: [{ id: reportId, store_id: storeId }], rowCount: 1 };
      return { rows: [], rowCount: 0 };
    });
    const txQuery = vi.fn(async (sql: string) => {
      if (sql.includes("SELECT suggested_order_id")) return { rows: [{
        suggested_order_id: orderId, analysis_status: "ANALYZED",
        analysis_result_json: { items: [{ product_id: productId }] },
      }], rowCount: 1 };
      if (sql.includes("FROM products AS product")) return { rows: [{ id: productId, qty_per_uom: "24", lead_time_days: 4 }], rowCount: 1 };
      if (sql.includes("INSERT INTO warehouse_orders")) return { rows: [{ id: reportId }], rowCount: 1 };
      if (sql.includes("UPDATE shift_shelf_reports")) orderId = reportId;
      return { rows: [], rowCount: 0 };
    });
    const client = { query: txQuery, release: vi.fn() };
    const app = express();
    app.use(express.json());
    app.use((req, _res, next) => { req.principal = principal; next(); });
    app.use("/api", createShiftShelfVisionRouter({ query, connect: async () => client } as unknown as Database));
    app.use(errorHandler);
    const body = { items: [{ product_id: productId, ordered_uom_qty: 2 }] };
    expect((await request(app).post(`/api/shift-reports/${reportId}/create-order`).send(body)).status).toBe(201);
    expect(txQuery.mock.calls.map(([sql]) => sql)).toContain("COMMIT");
    const insert = txQuery.mock.calls.find(([sql]) => sql.includes("INSERT INTO warehouse_order_items"));
    expect(insert).toBeDefined();
    expect((await request(app).post(`/api/shift-reports/${reportId}/create-order`).send(body)).status).toBe(409);
    expect(txQuery.mock.calls.map(([sql]) => sql)).toContain("ROLLBACK");
  });
});
