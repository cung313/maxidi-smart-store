import express from "express";
import request from "supertest";
import { describe, expect, it, vi } from "vitest";
import type { Database } from "./db";
import { errorHandler } from "./errors";
import { createTransferRouter } from "./transfer-routes";

const storeId = "ef8f6a8a-99e4-4b6f-8f3a-6cf4bba37710";
const otherId = "d16a2a3e-6383-4f4a-a2b9-e9b1f26ac818";

function setup() {
  const query = vi.fn(async () => ({ rows: [], rowCount: 0 }));
  const database = { query } as unknown as Database;
  const app = express();
  app.use((req, _res, next) => {
    req.principal = {
      id: otherId, storeId, role: "MS", sessionId: otherId, tokenUse: "access",
    };
    next();
  });
  app.use("/transfers", createTransferRouter(database));
  app.use(errorHandler);
  return { app, query };
}

describe("transfer list filters", () => {
  it("binds escaped search and filters while retaining the store scope", async () => {
    const { app, query } = setup();
    const response = await request(app).get("/transfers").query({
      q: "10%_\\", from_date: "2026-12-24", to_date: "2026-12-24",
      status: "DRAFT", from_store_id: storeId, to_store_id: otherId, page: 2, limit: 10,
    });
    expect(response.status).toBe(200);
    const [sql, values] = query.mock.calls[0] as unknown as [string, unknown[]];
    expect(sql).toContain("AT TIME ZONE 'Asia/Ho_Chi_Minh'");
    expect(values).toEqual([
      storeId, false, "%10\\%\\_\\\\%", "2026-12-24", "2026-12-24",
      "DRAFT", storeId, otherId, 10, 10,
    ]);
  });

  it("rejects invalid filters and requests outside the account's store", async () => {
    const { app, query } = setup();
    for (const filters of [
      { from_date: "2026-12-25", to_date: "2026-12-24" },
      { status: "unknown" }, { page: "0" }, { store_id: otherId },
    ]) {
      const response = await request(app).get("/transfers").query(filters);
      expect([400, 403]).toContain(response.status);
    }
    expect(query).not.toHaveBeenCalled();
  });
});
