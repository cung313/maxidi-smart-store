import { Router, type Request, type Response, type NextFunction } from "express";
import multer from "multer";
import { z } from "zod";
import type { Database } from "./db";
import { HttpError } from "./errors";
import { uuidSchema } from "./validation";

const imageUpload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 10 * 1024 * 1024, files: 1 },
});

const confSchema = z.coerce.number().finite().min(0).max(1).default(0.25);
const adminStoreSchema = uuidSchema;

type Detection = {
  unitCount: number;
  cartonCount: number;
  confidence: number | null;
};

type ShelfProduct = {
  id: string;
  plu: string;
  name: string;
  dispo_code: string;
  qty_per_uom: string;
  current_qty: string | null;
  min_qty: string | null;
  max_qty: string | null;
  in_transit_qty: string | null;
  avg_daily_sales: string;
};

function objectOf(value: unknown): Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? value as Record<string, unknown>
    : {};
}

function numberOf(value: unknown, fallback = 0): number {
  const parsed = typeof value === "number" ? value : Number(value);
  return Number.isFinite(parsed) ? parsed : fallback;
}

function numericField(value: Record<string, unknown>, ...keys: string[]): number {
  for (const key of keys) {
    if (value[key] !== undefined && value[key] !== null) return numberOf(value[key]);
  }
  return 0;
}

function confidenceField(value: Record<string, unknown>): number | null {
  const confidence = value.confidence ?? value.conf ?? value.score;
  return confidence === undefined || confidence === null ? null : numberOf(confidence, -1);
}

function addDetection(target: Map<string, Detection>, plu: string, value: unknown) {
  const current = target.get(plu) ?? { unitCount: 0, cartonCount: 0, confidence: null };
  const entry = objectOf(value);
  if (Array.isArray(value)) {
    for (const detection of value) {
      const item = objectOf(detection);
      const className = String(item.class ?? item.label ?? item.type ?? "").toLowerCase();
      if (className.includes("carton") || className.includes("box")) current.cartonCount += 1;
      else current.unitCount += 1;
      const confidence = confidenceField(item);
      if (confidence !== null) {
        current.confidence = current.confidence === null
          ? confidence
          : Math.min(current.confidence, confidence);
      }
    }
  } else {
    current.unitCount += numericField(entry, "unit_count", "units", "detected_units");
    current.cartonCount += numericField(entry, "carton_count", "cartons", "detected_cartons");
    if (typeof value === "number") current.unitCount += value;
    if (current.unitCount === 0 && current.cartonCount === 0) {
      current.unitCount = numericField(entry, "count", "quantity", "detected_qty");
    }
    const confidence = confidenceField(entry);
    if (confidence !== null) {
      current.confidence = current.confidence === null
        ? confidence
        : Math.min(current.confidence, confidence);
    }
  }
  target.set(plu, current);
}

function parseDetections(value: unknown): Map<string, Detection> {
  const detections = new Map<string, Detection>();
  if (Array.isArray(value)) {
    for (const item of value) {
      const entry = objectOf(item);
      if (typeof entry.plu === "string" && entry.plu.trim()) {
        const includesCounts = [
          "unit_count", "units", "detected_units",
          "carton_count", "cartons", "detected_cartons",
        ].some((key) => entry[key] !== undefined);
        addDetection(detections, entry.plu.trim(), includesCounts ? entry : [entry]);
      }
    }
    return detections;
  }
  for (const [plu, entry] of Object.entries(objectOf(value))) {
    addDetection(detections, plu, entry);
  }
  return detections;
}

function safeFilename(filename: string): string {
  return filename.replace(/[^\w.-]/g, "_").slice(0, 120) || "shelf-image";
}

function requireManagerOrAdmin(request: Request, _response: Response, next: NextFunction) {
  if (request.principal?.role !== "MS" && request.principal?.role !== "ADMIN") {
    next(new HttpError(403, "Tài khoản không có quyền sử dụng chức năng này", "FORBIDDEN"));
    return;
  }
  if (request.principal.role === "MS" && !request.principal.storeId) {
    next(new HttpError(403, "Tài khoản cửa hàng chưa được gán cửa hàng", "FORBIDDEN"));
    return;
  }
  next();
}

export function createAiShelfAuditRouter(database: Database) {
  const router = Router();

  router.post(
    "/shelf-audit/analyze",
    requireManagerOrAdmin,
    (request, _response, next) => {
      if (!request.is("multipart/form-data")) {
        next("router");
        return;
      }
      imageUpload.single("image")(request, _response, (error: unknown) => {
        if (!error) {
          next();
          return;
        }
        if (error instanceof multer.MulterError && error.code === "LIMIT_FILE_SIZE") {
          next(new HttpError(413, "Ảnh vượt quá dung lượng tối đa 10 MB", "FILE_TOO_LARGE"));
          return;
        }
        if (error instanceof multer.MulterError) {
          next(new HttpError(400, "Dữ liệu ảnh không hợp lệ", "INVALID_UPLOAD"));
          return;
        }
        next(error);
      });
    },
    async (request, response) => {
      const file = request.file;
      if (!file) throw new HttpError(400, "Vui lòng chọn ảnh kệ hàng", "IMAGE_REQUIRED");
      if (!["image/jpeg", "image/png", "image/webp"].includes(file.mimetype)) {
        throw new HttpError(400, "Ảnh phải có định dạng JPEG, PNG hoặc WebP", "INVALID_IMAGE_TYPE");
      }

      const cvServiceUrl = process.env.CV_SERVICE_URL?.trim().replace(/\/+$/, "");
      if (!cvServiceUrl) {
        throw new HttpError(503, "Dịch vụ phân tích ảnh chưa được cấu hình", "CV_SERVICE_UNAVAILABLE");
      }
      const conf = confSchema.parse(request.body?.conf ?? "0.25");
      const principal = request.principal!;
      let storeId = principal.storeId;
      if (principal.role === "ADMIN") {
        const parsedStoreId = adminStoreSchema.safeParse(request.body?.store_id);
        if (!parsedStoreId.success) {
          throw new HttpError(400, "Quản trị viên cần chọn cửa hàng để phân tích", "STORE_REQUIRED");
        }
        storeId = parsedStoreId.data;
      }
      if (!storeId) throw new HttpError(400, "Không xác định được cửa hàng", "STORE_REQUIRED");

      const form = new FormData();
      form.append("file", new Blob([new Uint8Array(file.buffer)], { type: file.mimetype }), safeFilename(file.originalname));
      form.append("conf", String(conf));
      const controller = new AbortController();
      const timeout = setTimeout(() => controller.abort(), 90_000);
      let cvResponse: globalThis.Response;
      try {
        cvResponse = await fetch(`${cvServiceUrl}/analyze`, {
          method: "POST",
          body: form,
          signal: controller.signal,
        });
      } catch (error) {
        if (controller.signal.aborted) {
          throw new HttpError(503, "Dịch vụ phân tích ảnh hết thời gian chờ", "CV_SERVICE_TIMEOUT");
        }
        throw new HttpError(503, "Không thể kết nối đến dịch vụ phân tích ảnh", "CV_SERVICE_UNAVAILABLE");
      } finally {
        clearTimeout(timeout);
      }
      if (!cvResponse.ok) {
        throw new HttpError(502, "Dịch vụ phân tích ảnh trả về lỗi", "CV_SERVICE_ERROR");
      }
      let cvData: Record<string, unknown>;
      try {
        cvData = objectOf(await cvResponse.json());
      } catch {
        throw new HttpError(502, "Dữ liệu trả về từ dịch vụ phân tích ảnh không hợp lệ", "CV_INVALID_RESPONSE");
      }

      const detectedByPlu = parseDetections(cvData.detected_by_plu);
      const detectedPlus = [...detectedByPlu.keys()];
      const productResult = await database.query<ShelfProduct>(
        `WITH sales AS (
           SELECT item.product_id, SUM(item.qty_sold) / 30.0 AS avg_daily_sales
           FROM sales_order_items AS item
           JOIN sales_orders AS order_row ON order_row.id = item.order_id
           WHERE order_row.store_id = $1 AND order_row.created_at >= NOW() - INTERVAL '30 days'
           GROUP BY item.product_id
         )
         SELECT product.id, product.plu, product.name, product.dispo_code,
                product.qty_per_uom, stock.current_qty, stock.min_qty, stock.max_qty,
                status.in_transit_qty,
                COALESCE(sales.avg_daily_sales, 0)::NUMERIC(10, 2) AS avg_daily_sales
         FROM products AS product
         LEFT JOIN store_shelf_inventory AS stock
           ON stock.product_id = product.id AND stock.store_id = $1
         LEFT JOIN v_store_shelf_status AS status
           ON status.product_id = product.id AND status.store_id = $1
         LEFT JOIN sales ON sales.product_id = product.id
         WHERE product.is_active = TRUE AND product.plu = ANY($2::TEXT[])`,
        [storeId, detectedPlus],
      );
      const products = productResult.rows;
      const productByPlu = new Map(products.map((product) => [product.plu, product]));
      const emptyCarton = objectOf(cvData.empty_carton);
      const estimatedMissing = Math.max(0, numericField(emptyCarton, "estimated_missing_units"));
      const effectiveByPlu = new Map<string, number>();
      for (const [plu, detection] of detectedByPlu) {
        const product = productByPlu.get(plu);
        if (!product) continue;
        effectiveByPlu.set(
          plu,
          detection.unitCount + detection.cartonCount * numberOf(product.qty_per_uom),
        );
      }
      const totalEffective = [...effectiveByPlu.values()].reduce((sum, qty) => sum + qty, 0);
      const emptyCartonPlu = typeof emptyCarton.plu === "string" ? emptyCarton.plu : null;
      const distributedMissing = new Map<string, number>();
      if (estimatedMissing > 0 && totalEffective > 0) {
        for (const [plu, detectedQty] of effectiveByPlu) {
          distributedMissing.set(plu, estimatedMissing * detectedQty / totalEffective);
        }
      } else if (estimatedMissing > 0 && emptyCartonPlu && productByPlu.has(emptyCartonPlu)) {
        distributedMissing.set(emptyCartonPlu, estimatedMissing);
      }

      const detectionConfidenceLow = [...detectedByPlu.values()].some(
        (detection) => detection.confidence !== null && detection.confidence < 0.5,
      );
      const rawTotalDetections = numberOf(cvData.total_detections, Number.NaN);
      const totalDetections = Number.isFinite(rawTotalDetections)
        ? rawTotalDetections
        : [...detectedByPlu.values()].reduce(
            (sum, detection) => sum + detection.unitCount + detection.cartonCount,
            0,
          );
      const lowConfidenceWarning = totalDetections < 3 || detectionConfidenceLow;

      function suggestion(
        product: ShelfProduct,
        detectedQty: number,
        missingQty: number,
        source: string,
        projectedBaseQty = detectedQty,
      ) {
        const inTransitQty = numberOf(product.in_transit_qty);
        const stockQty = numberOf(product.current_qty);
        const maxQty = numberOf(product.max_qty);
        const qtyPerUom = Math.max(numberOf(product.qty_per_uom), 0.01);
        const leadTimeDays = product.dispo_code === "19" ? 4 : 2;
        const projectedQty = projectedBaseQty + inTransitQty
          - numberOf(product.avg_daily_sales) * leadTimeDays;
        const targetQty = Math.max(maxQty, detectedQty + missingQty);
        const suggestedUom = Math.ceil(Math.max(0, targetQty - projectedQty) / qtyPerUom);
        return {
          product_id: product.id,
          plu: product.plu,
          product_name: product.name,
          dispo_code: product.dispo_code,
          qty_per_uom: qtyPerUom,
          detected_qty: detectedQty,
          in_transit_qty: inTransitQty,
          stock_qty: stockQty,
          max_qty: maxQty,
          lead_time_days: leadTimeDays,
          suggested_uom: suggestedUom,
          reason: source === "LOW_STOCK_DB"
            ? `Tồn kệ ${stockQty} thấp hơn mức tối thiểu ${numberOf(product.min_qty)}; dự báo theo lead time ${leadTimeDays} ngày.`
            : `Dựa trên ${detectedQty} sản phẩm phát hiện, ${missingQty} sản phẩm thiếu ước tính và nhu cầu ${leadTimeDays} ngày.`,
          source,
        };
      }

      const suggestions = products.flatMap((product) => {
        const detectedQty = effectiveByPlu.get(product.plu);
        return detectedQty === undefined
          ? []
          : [suggestion(product, detectedQty, distributedMissing.get(product.plu) ?? 0, "AI_DETECTED")];
      });

      if (lowConfidenceWarning) {
        const lowStockResult = await database.query<ShelfProduct>(
          `WITH sales AS (
             SELECT item.product_id, SUM(item.qty_sold) / 30.0 AS avg_daily_sales
             FROM sales_order_items AS item
             JOIN sales_orders AS order_row ON order_row.id = item.order_id
             WHERE order_row.store_id = $1
               AND order_row.created_at >= NOW() - INTERVAL '30 days'
             GROUP BY item.product_id
           )
           SELECT product.id, product.plu, product.name, product.dispo_code,
                  product.qty_per_uom, status.current_qty, status.min_qty, status.max_qty,
                  status.in_transit_qty,
                  COALESCE(sales.avg_daily_sales, 0)::NUMERIC(10, 2) AS avg_daily_sales
           FROM v_store_shelf_status AS status
           JOIN products AS product ON product.id = status.product_id
           LEFT JOIN sales ON sales.product_id = product.id
           WHERE status.store_id = $1 AND status.current_qty < status.min_qty
             AND product.is_active = TRUE
           ORDER BY status.current_qty / NULLIF(status.min_qty, 0), product.name
           LIMIT 10`,
          [storeId],
        );
        const existingPlus = new Set(suggestions.map((item) => item.plu));
        for (const product of lowStockResult.rows) {
          if (!existingPlus.has(product.plu)) {
            suggestions.push(
              suggestion(product, 0, 0, "LOW_STOCK_DB", numberOf(product.current_qty)),
            );
          }
        }
      }

      const modelClasses = cvData.model_classes;
      const rawClassCount = numberOf(cvData.model_classes_count, Number.NaN);
      const modelClassesCount = Number.isFinite(rawClassCount)
        ? rawClassCount
        : Array.isArray(modelClasses)
        ? modelClasses.length
        : detectedByPlu.size;
      response.json({
        annotated_image_base64: typeof cvData.annotated_image_base64 === "string"
          ? cvData.annotated_image_base64
          : null,
        empty_carton: cvData.empty_carton ?? null,
        total_detections: totalDetections,
        model_classes_count: modelClassesCount,
        low_confidence_warning: lowConfidenceWarning,
        order_suggestions: suggestions,
      });
    },
  );
  return router;
}
