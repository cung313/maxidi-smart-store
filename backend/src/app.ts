import cors from "cors";
import express from "express";
import helmet from "helmet";
import type { Database } from "./db";
import { errorHandler, notFoundHandler } from "./errors";
import { createAuthRouter } from "./auth-routes";
import { createAdminRouter } from "./admin-routes";
import { createMSRouter } from "./ms-routes";
import { createCVRouter } from "./cv-routes";
import { config } from "./config";
import { requireAuth } from "./auth";
import { createPosRouter } from "./pos-routes";
import { createSalesReportRouter } from "./sales-report-routes";
import { createStoreRouter } from "./store-routes";
import { createTransferRouter } from "./transfer-routes";
import { createGoodsIssueRouter } from "./goods-issue-routes";
import { createInventoryCheckRouter } from "./inventory-check-routes";
import { createCashRegisterRouter } from "./cash-register-routes";
import { createShiftShelfVisionRouter } from "./shift-shelf-vision";

export function createApp(database: Database) {
  const app = express();
  const origins = config.CORS_ORIGIN.split(",").map((origin) => origin.trim()).filter(Boolean);
  app.disable("x-powered-by");
  app.use(helmet());
  app.use(cors({
    origin: origins.includes("*") ? true : origins,
    credentials: true,
    exposedHeaders: ["X-Maxidi-Delivery-Automation"],
  }));
  app.use(express.json({ limit: "4mb" }));

  app.get("/health", async (_request, response) => {
    await database.query("SELECT 1");
    response.json({ status: "ok", database: "ok" });
  });
  app.use("/api/auth", createAuthRouter(database));
  app.use(["/api/planograms", "/api/shift-reports"], requireAuth(database));
  app.use("/api", createShiftShelfVisionRouter(database));
  app.use("/api/admin", requireAuth(database), createAdminRouter(database));
  app.use("/api/pos", requireAuth(database), createPosRouter(database));
  app.use("/api/stores", requireAuth(database), createStoreRouter(database));
  app.use("/api/transfers", requireAuth(database), createTransferRouter(database));
  app.use("/api/store-cash-registers", createCashRegisterRouter(database));
  app.use("/api/goods-issues", requireAuth(database), createGoodsIssueRouter(database));
  app.use("/api/inventory-checks", createInventoryCheckRouter(database));
  app.use("/api/ms/sales-report", createSalesReportRouter(database));
  app.use("/api/ms", requireAuth(database), createMSRouter(database));
  app.use("/api/cv", createCVRouter(database));
  app.use(notFoundHandler);
  app.use(errorHandler);
  return app;
}
