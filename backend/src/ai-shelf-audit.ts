import { Router } from "express";
import { z } from "zod";
import type { Database } from "./db";
import { HttpError } from "./errors";
import { parse, uuidSchema } from "./validation";

const analyzeSchema = z.object({
  image_base64: z.string().min(32).max(15_000_000).optional(),
  image_data_uri: z.string().min(32).max(15_000_000).optional(),
  mime_type: z.enum(["image/jpeg", "image/png", "image/webp"]).default("image/jpeg"),
  filename: z.string().trim().min(1).max(180).default("shelf_report.jpg"),
  confidence: z.number().finite().min(0.05).max(0.95).default(0.25),
  zone_code: z.string().trim().max(64).nullable().optional(),
  store_id: uuidSchema.optional(),
}).refine(
  (value) => Boolean(value.image_base64 || value.image_data_uri),
  "Vui lòng gửi image_base64 hoặc image_data_uri.",
);

interface CvComparisonItem {
  class_name?: string;
  reference_count?: number;
  current_count?: number;
  missing_count?: number;
  suggested_order_qty?: number;
  status?: string;
  avg_confidence?: number | null;
  max_confidence?: number | null;
}

interface CvPayload {
  model?: string;
  num_classes?: number;
  zone_code?: string | null;
  zone_match_mode?: string;
  available_zones?: string[];
  total_detections?: number;
  counts?: Record<string, number>;
  detected_by_plu?: Record<string, unknown>;
  empty_carton_count?: number;
  empty_carton?: { count?: number; estimated_missing_units?: number };
  shelf_fill_percent?: number | null;
  comparison?: CvComparisonItem[];
  annotated_image_base64?: string;
  annotated_image?: string;
}

interface DbProductRow {
  product_id: string;
  plu: string;
  product_name: string;
  uom: string;
  current_qty: number | string | null;
  min_qty: number | string | null;
  max_qty: number | string | null;
}

interface ComparisonRow {
  class_name: string;
  plu: string | null;
  product_id: string | null;
  product_name: string;
  uom: string;
  reference_count: number;
  current_count: number;
  missing_count: number;
  suggested_uom: number;
  status: "MISSING" | "ENOUGH" | "EXCESS" | "NO_REFERENCE";
  avg_confidence: number | null;
  max_confidence: number | null;
  db_current_qty: number | null;
  db_min_qty: number | null;
  db_max_qty: number | null;
  match_status: "MATCHED" | "UNMATCHED_SKU";
  source: "YOLO_REF" | "YOLO_COUNT" | "LOW_STOCK_DB";
}

function isEmptyCartonLabel(name: string): boolean {
  const norm = name.trim().toLowerCase();
  return norm === "empty_carton" || norm === "empty-carton" || norm.includes("empty_carton") || norm === "thung_rong";
}

function extractPlu(className: string): string | null {
  const match = className.trim().match(/^(\d{4,10})(?:_|$)/);
  return match?.[1] ?? null;
}

function toFiniteNumber(value: unknown, fallback = 0): number {
  const num = typeof value === "number" ? value : Number(value);
  return Number.isFinite(num) ? num : fallback;
}

function decodeImageInput(raw: string, fallbackMime: string): { buffer: Buffer; mime: string } {
  const dataUriMatch = raw.match(/^data:(image\/(?:jpeg|png|webp));base64,(.+)$/s);
  if (dataUriMatch?.[1] && dataUriMatch[2]) {
    return {
      mime: dataUriMatch[1],
      buffer: Buffer.from(dataUriMatch[2], "base64"),
    };
  }
  return {
    mime: fallbackMime,
    buffer: Buffer.from(raw, "base64"),
  };
}

function normalizeLegacyDetected(
  raw: Record<string, unknown> | undefined,
): Map<string, { count: number; avgConf: number | null; maxConf: number | null }> {
  const map = new Map<string, { count: number; avgConf: number | null; maxConf: number | null }>();
  if (!raw) return map;
  for (const [key, value] of Object.entries(raw)) {
    if (isEmptyCartonLabel(key)) continue;
    if (typeof value === "number") {
      map.set(key, { count: Math.max(0, Math.round(value)), avgConf: null, maxConf: null });
    } else if (value && typeof value === "object") {
      const obj = value as Record<string, unknown>;
      const count = Math.max(0, Math.round(toFiniteNumber(obj.count, 0)));
      const avgConf = obj.avg_confidence == null ? null : toFiniteNumber(obj.avg_confidence, 0);
      const maxConf = obj.max_confidence == null ? null : toFiniteNumber(obj.max_confidence, 0);
      map.set(key, { count, avgConf, maxConf });
    }
  }
  return map;
}

export function createAiShelfAuditRouter(database: Database) {
  const router = Router();

  router.post("/ai-shelf-audit/analyze", async (request, response) => {
    const principal = request.principal;
    if (!principal || !["MS", "ADMIN"].includes(principal.role)) {
      throw new HttpError(403, "Bạn không có quyền sử dụng phân tích kệ AI.", "FORBIDDEN");
    }

    const body = parse(analyzeSchema, request.body);
    const storeId = principal.role === "ADMIN" ? body.store_id : principal.storeId;
    if (!storeId) {
      throw new HttpError(400, "Thiếu mã cửa hàng (store_id).", "VALIDATION_ERROR");
    }

    const cvServiceUrl = (process.env.CV_SERVICE_URL ?? "").trim().replace(/\/+$/, "");
    if (!cvServiceUrl) {
      throw new HttpError(503, "Chưa cấu hình CV_SERVICE_URL trên máy chủ Backend.", "CV_NOT_CONFIGURED");
    }

    const rawImage = body.image_data_uri ?? body.image_base64 ?? "";
    const { buffer, mime } = decodeImageInput(rawImage, body.mime_type);
    if (buffer.length === 0 || buffer.length > 10 * 1024 * 1024) {
      throw new HttpError(400, "Ảnh không hợp lệ hoặc vượt quá 10 MB.", "VALIDATION_ERROR");
    }

    const form = new FormData();
    const blob = new Blob([new Uint8Array(buffer)], { type: mime });
    form.append("image", blob, body.filename);
    form.append("confidence", String(body.confidence));
    if (body.zone_code && body.zone_code.trim() && body.zone_code.trim().toUpperCase() !== "AUTO") {
      form.append("zone_code", body.zone_code.trim().toUpperCase());
    }

    let cvResponse: Response;
    try {
      cvResponse = await fetch(`${cvServiceUrl}/analyze`, {
        method: "POST",
        headers: {
          "ngrok-skip-browser-warning": "1",
        },
        body: form,
        signal: AbortSignal.timeout(90_000),
      });
    } catch (error) {
      const msg = error instanceof Error && error.name === "TimeoutError"
        ? "Dịch vụ YOLO phản hồi quá 90 giây. Hãy kiểm tra Colab còn kết nối."
        : "Không kết nối được tới dịch vụ YOLO (CV_SERVICE_URL). Hãy kiểm tra Colab hoặc tunnel.";
      throw new HttpError(502, msg, "CV_UNREACHABLE");
    }

    if (!cvResponse.ok) {
      const detail = await cvResponse.text().catch(() => "");
      const isTunnelDown =
        detail.includes("This tunnel isn't connected") ||
        detail.toLowerCase().includes("<!doctype html");
      throw new HttpError(
        502,
        isTunnelDown
          ? "Tunnel Colab (CV_SERVICE_URL) đang ngắt kết nối. Hãy chạy lại cell tunnel trên Colab và cập nhật CV_SERVICE_URL trên Render."
          : `Dịch vụ YOLO trả lỗi HTTP ${cvResponse.status}${detail ? `: ${detail.slice(0, 200)}` : ""}`,
        "CV_ERROR",
      );
    }

    const cvData = (await cvResponse.json()) as CvPayload;

    const rawComparison: CvComparisonItem[] = [];
    if (Array.isArray(cvData.comparison) && cvData.comparison.length > 0) {
      for (const item of cvData.comparison) {
        if (item.class_name && !isEmptyCartonLabel(item.class_name)) {
          rawComparison.push(item);
        }
      }
    } else {
      const fallbackCounts = new Map<string, { count: number; avgConf: number | null; maxConf: number | null }>();
      if (cvData.counts && typeof cvData.counts === "object") {
        for (const [key, val] of Object.entries(cvData.counts)) {
          if (!isEmptyCartonLabel(key)) {
            fallbackCounts.set(key, { count: Math.max(0, Math.round(toFiniteNumber(val, 0))), avgConf: null, maxConf: null });
          }
        }
      } else {
        for (const [key, val] of normalizeLegacyDetected(cvData.detected_by_plu).entries()) {
          fallbackCounts.set(key, val);
        }
      }
      for (const [clsName, meta] of fallbackCounts.entries()) {
        rawComparison.push({
          class_name: clsName,
          reference_count: 0,
          current_count: meta.count,
          missing_count: 0,
          suggested_order_qty: 0,
          status: "NO_REFERENCE",
          avg_confidence: meta.avgConf,
          max_confidence: meta.maxConf,
        });
      }
    }
const referenceTargetSchema = z.object({
  product_name: z.string().trim().max(300).optional(),
  plu: z.string().trim().max(32).nullable().optional(),
  target_layers: z.number().finite().nonnegative().max(10000),
  uom: z.string().trim().max(64).optional(),
});

const analyzeSchema = z.object({
  image_base64: z.string().min(32).max(15_000_000).optional(),
  image_data_uri: z.string().min(32).max(15_000_000).optional(),
  mime_type: z.enum(["image/jpeg", "image/png", "image/webp"]).default("image/jpeg"),
  filename: z.string().trim().min(1).max(180).default("shelf_report.jpg"),
  confidence: z.number().finite().min(0.05).max(0.95).default(0.35),
  zone_code: z.string().trim().max(64).nullable().optional(),
  store_id: uuidSchema.optional(),
  reference_targets: z.array(referenceTargetSchema).max(200).optional(),
}).refine(
  (value) => Boolean(value.image_base64 || value.image_data_uri),
  "Vui lòng gửi image_base64 hoặc image_data_uri.",
);
    // Gom định mức từ Quản lý ảnh mẫu kệ đầy (ưu tiên theo PLU)
    const targetByPlu = new Map<string, { target: number; name: string; uom: string }>();
    for (const t of body.reference_targets ?? []) {
      const plu = t.plu?.trim();
      const target = Math.max(0, Math.round(t.target_layers));
      if (plu && target > 0) {
        targetByPlu.set(plu, {
          target,
          name: (t.product_name ?? plu).trim(),
          uom: (t.uom ?? "thùng").trim() || "thùng",
        });
      }
    }

    // Hợp nhất PLU từ kết quả YOLO + định mức của khu kệ
    const detectedPlus = rawComparison
      .map((item) => extractPlu(item.class_name ?? ""))
      .filter((value): value is string => Boolean(value));
    const plus = Array.from(new Set([...detectedPlus, ...targetByPlu.keys()]));

    const productByPlu = new Map<string, DbProductRow>();
    if (plus.length > 0) {
      const productResult = await database.query<DbProductRow>(
        `SELECT product.id AS product_id,
                product.plu,
                product.name AS product_name,
                COALESCE(NULLIF(product.uom, ''), 'thùng') AS uom,
                stock.current_qty,
                stock.min_qty,
                stock.max_qty
         FROM products AS product
         LEFT JOIN store_shelf_inventory AS stock
           ON stock.product_id = product.id AND stock.store_id = $1
         WHERE product.is_active = TRUE
           AND product.plu = ANY($2::TEXT[])`,
        [storeId, plus],
      );
      for (const row of productResult.rows) {
        productByPlu.set(row.plu, row);
      }
    }

    let totalRef = 0;
    let totalCapped = 0;
    const seenTargetPlus = new Set<string>();

    const comparison: ComparisonRow[] = rawComparison.map((item) => {
      const className = String(item.class_name ?? "").trim();
      const plu = extractPlu(className);
      const dbRow = plu ? productByPlu.get(plu) : undefined;
      const planTarget = plu ? targetByPlu.get(plu) : undefined;
      if (plu && planTarget) seenTargetPlus.add(plu);

      const cvRef = Math.max(0, Math.round(toFiniteNumber(item.reference_count, 0)));
      const referenceCount = planTarget ? planTarget.target : cvRef;
      const currentCount = Math.max(0, Math.round(toFiniteNumber(item.current_count, 0)));

      let missingCount = 0;
      let status: ComparisonRow["status"] = "NO_REFERENCE";
      if (referenceCount > 0) {
        totalRef += referenceCount;
        totalCapped += Math.min(currentCount, referenceCount);
        missingCount = Math.max(0, referenceCount - currentCount);
        status = missingCount > 0 ? "MISSING" : currentCount > referenceCount ? "EXCESS" : "ENOUGH";
      }

      return {
        class_name: className,
        plu: dbRow?.plu ?? plu,
        product_id: dbRow?.product_id ?? null,
        product_name: dbRow?.product_name ?? planTarget?.name ?? className,
        uom: dbRow?.uom ?? planTarget?.uom ?? "thùng",
        reference_count: referenceCount,
        current_count: currentCount,
        missing_count: missingCount,
        suggested_uom: missingCount,
        status,
        avg_confidence: item.avg_confidence == null ? null : toFiniteNumber(item.avg_confidence, 0),
        max_confidence: item.max_confidence == null ? null : toFiniteNumber(item.max_confidence, 0),
        db_current_qty: dbRow?.current_qty == null ? null : toFiniteNumber(dbRow.current_qty, 0),
        db_min_qty: dbRow?.min_qty == null ? null : toFiniteNumber(dbRow.min_qty, 0),
        db_max_qty: dbRow?.max_qty == null ? null : toFiniteNumber(dbRow.max_qty, 0),
        match_status: dbRow ? "MATCHED" : "UNMATCHED_SKU",
        source: referenceCount > 0 ? "YOLO_REF" : "YOLO_COUNT",
      };
    });

    // Thêm các SKU có trong định mức kệ nhưng YOLO không thấy (hiện tại = 0 -> thiếu đủ định mức)
    for (const [plu, planTarget] of targetByPlu.entries()) {
      if (seenTargetPlus.has(plu)) continue;
      const dbRow = productByPlu.get(plu);
      totalRef += planTarget.target;
      comparison.push({
        class_name: `${plu}_not_detected`,
        plu,
        product_id: dbRow?.product_id ?? null,
        product_name: dbRow?.product_name ?? planTarget.name,
        uom: dbRow?.uom ?? planTarget.uom,
        reference_count: planTarget.target,
        current_count: 0,
        missing_count: planTarget.target,
        suggested_uom: planTarget.target,
        status: "MISSING",
        avg_confidence: null,
        max_confidence: null,
        db_current_qty: dbRow?.current_qty == null ? null : toFiniteNumber(dbRow.current_qty, 0),
        db_min_qty: dbRow?.min_qty == null ? null : toFiniteNumber(dbRow.min_qty, 0),
        db_max_qty: dbRow?.max_qty == null ? null : toFiniteNumber(dbRow.max_qty, 0),
        match_status: dbRow ? "MATCHED" : "UNMATCHED_SKU",
        source: "YOLO_REF",
      });
    }

    const sortRank: Record<ComparisonRow["status"], number> = {
      MISSING: 0,
      ENOUGH: 1,
      EXCESS: 2,
      NO_REFERENCE: 3,
    };
    comparison.sort((a, b) => sortRank[a.status] - sortRank[b.status] || a.product_name.localeCompare(b.product_name, "vi"));

    const emptyCount = Math.max(
      0,
      Math.round(toFiniteNumber(cvData.empty_carton?.count ?? cvData.empty_carton_count, 0)),
    );
    const emptyCarton = {
      count: emptyCount,
      estimated_missing_units: Math.max(
        0,
        Math.round(toFiniteNumber(cvData.empty_carton?.estimated_missing_units, emptyCount)),
      ),
    };

    const totalDetections = Math.max(
      0,
      Math.round(toFiniteNumber(cvData.total_detections, comparison.reduce((acc, row) => acc + row.current_count, 0) + emptyCount)),
    );

    const shelfFillPercent = totalRef > 0
      ? Math.round((totalCapped / totalRef) * 100)
      : (cvData.shelf_fill_percent == null ? null : Math.round(toFiniteNumber(cvData.shelf_fill_percent, 0)));

    // Chỉ cảnh báo khi YOLO thực sự không nhận diện được box nào (KHÔNG trộn tồn kho thấp toàn cửa hàng vào kệ mì)
    const lowConfidenceWarning = totalDetections === 0;
    const orderSuggestions: ComparisonRow[] = comparison.filter(
      (row) => row.product_id !== null && row.suggested_uom > 0,
    );

    const annotatedRaw = cvData.annotated_image_base64 ?? cvData.annotated_image ?? null;
    const annotatedImageBase64 = annotatedRaw
      ? (annotatedRaw.startsWith("data:image/") ? annotatedRaw : `data:image/jpeg;base64,${annotatedRaw}`)
      : null;

    response.json({
      model_name: cvData.model ?? "best.pt",
      num_classes: cvData.num_classes ?? null,
      zone_code: cvData.zone_code ?? (body.zone_code && body.zone_code !== "AUTO" ? body.zone_code.toUpperCase() : null),
      zone_match_mode: cvData.zone_match_mode ?? (targetByPlu.size > 0 ? "planogram" : "none"),
      available_zones: cvData.available_zones ?? [],
      confidence_threshold: body.confidence,
      total_detections: totalDetections,
      empty_carton: emptyCarton,
      shelf_fill_percent: shelfFillPercent,
      total_missing_count: comparison.reduce((acc, row) => acc + row.missing_count, 0),
      low_confidence_warning: lowConfidenceWarning,
      annotated_image_base64: annotatedImageBase64,
      comparison,
      order_suggestions: orderSuggestions,
    });
  });

  return router;
}
