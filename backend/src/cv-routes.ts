import { Router } from "express";
import { z } from "zod";
import type { Database } from "./db";
import { requireAdmin, requireAuth } from "./auth";
import { HttpError } from "./errors";
import { parse, uuidSchema } from "./validation";

const modelSchema = z.object({
  model_name: z.string().trim().min(1).max(80),
  version: z.string().trim().min(1).max(30),
  architecture: z.string().trim().max(40).default("YOLOv8n-INT8"),
  tflite_url: z.string().url().nullable().optional(),
  labels_json: z.record(z.string(), z.unknown()).nullable().optional(),
  map50: z.number().finite().min(0).max(1).nullable().optional(),
  is_active: z.boolean().default(false),
});

const sampleSchema = z.object({
  product_id: uuidSchema,
  image_url: z.string().url().max(4000),
  annotations_json: z.record(z.string(), z.unknown()),
  split: z.enum(["TRAIN", "VAL", "TEST"]),
});

export function createCVRouter(database: Database) {
  const router = Router();
  router.use(requireAuth(database));

  router.get("/models", async (_request, response) => {
    const result = await database.query("SELECT * FROM cv_models ORDER BY trained_at DESC");
    response.json(result.rows);
  });

  router.post("/models", requireAdmin, async (request, response) => {
    const body = parse(modelSchema, request.body);
    const model = await database.query(
      `INSERT INTO cv_models
         (model_name, version, architecture, tflite_url, labels_json, map50, is_active)
       VALUES ($1, $2, $3, $4, $5, $6, $7)
       RETURNING *`,
      [
        body.model_name,
        body.version,
        body.architecture,
        body.tflite_url ?? null,
        body.labels_json === undefined ? null : JSON.stringify(body.labels_json),
        body.map50 ?? null,
        body.is_active,
      ],
    );
    if (body.is_active) {
      await database.query("UPDATE cv_models SET is_active = FALSE WHERE id <> $1 AND is_active = TRUE", [model.rows[0]!.id]);
    }
    response.status(201).json(model.rows[0]);
  });

  router.get("/samples", requireAdmin, async (_request, response) => {
    const result = await database.query(
      `SELECT sample.*, product.plu, product.name AS product_name,
              account.username AS verified_by_username
       FROM cv_training_samples AS sample
       JOIN products AS product ON product.id = sample.product_id
       JOIN users AS account ON account.id = sample.verified_by
       ORDER BY sample.created_at DESC LIMIT 500`,
    );
    response.json(result.rows);
  });

  router.post("/samples", requireAdmin, async (request, response) => {
    const body = parse(sampleSchema, request.body);
    const product = await database.query("SELECT id FROM products WHERE id = $1 AND is_active = TRUE", [body.product_id]);
    if (!product.rowCount) throw new HttpError(404, "Product not found", "NOT_FOUND");
    const result = await database.query(
      `INSERT INTO cv_training_samples
         (product_id, image_url, annotations_json, split, verified_by)
       VALUES ($1, $2, $3, $4, $5) RETURNING *`,
      [
        body.product_id,
        body.image_url,
        JSON.stringify(body.annotations_json),
        body.split,
        request.principal!.id,
      ],
    );
    response.status(201).json(result.rows[0]);
  });

  return router;
}
