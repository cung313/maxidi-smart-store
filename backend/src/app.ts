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

export function createApp(database: Database) {
  const app = express();
  const origins = config.CORS_ORIGIN.split(",").map((origin) => origin.trim()).filter(Boolean);
  app.disable("x-powered-by");
  app.use(helmet());
  app.use(cors({
    origin: origins.includes("*") ? true : origins,
    credentials: true,
  }));
  app.use(express.json({ limit: "4mb" }));

  app.get("/health", async (_request, response) => {
    await database.query("SELECT 1");
    response.json({ status: "ok", database: "ok" });
  });
  app.use("/api/auth", createAuthRouter(database));
  app.use("/api/admin", requireAuth(database), createAdminRouter(database));
  app.use("/api/ms", requireAuth(database), createMSRouter(database));
  app.use("/api/cv", createCVRouter(database));
  app.use(notFoundHandler);
  app.use(errorHandler);
  return app;
}
