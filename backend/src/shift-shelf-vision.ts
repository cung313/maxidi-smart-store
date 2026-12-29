import { Router, type Request, type RequestHandler } from "express";
import multer from "multer";
import { z } from "zod";
import type { Database } from "./db";
import { inTransaction } from "./db";
import { HttpError } from "./errors";
import { uuidSchema } from "./validation";
import { insertWarehouseOrder } from "./warehouse-order";

const targetSchema = z.object({
  product_name: z.string().trim().min(1).max(200),
  plu: z.string().trim().min(1).max(20).nullable().optional(),
  target_layers: z.number().int().min(0).max(1000),
  uom: z.string().trim().min(1).max(30),
});
type Target = z.infer<typeof targetSchema>;
const targetsSchema = z.array(targetSchema).min(1).max(100);

const aiPluSchema = z
  .union([z.string(), z.number()])
  .transform((value) => String(value).trim())
  .transform((value) => (value.length > 0 ? value : null))
  .nullable()
  .optional();

const aiSchema = z.object({
  summary: z.string().max(4000).default(""),
  shelf_fill_percent: z.coerce.number().finite().min(0).max(100).default(0),
  items: z.array(z.object({
    product_name: z.string().default(""),
    plu: aiPluSchema,
    current_layers: z.coerce.number().finite().min(0).max(1000),
    confidence: z.coerce.number().finite().min(0).max(1).default(0.5),
    note: z.string().max(2000).default(""),
  })).max(100),
});

function extractJsonObject(text: string): string {
  const cleaned = text.trim().replace(/^```(?:json)?\s*/i, "").replace(/\s*```$/i, "").trim();
  if (cleaned.startsWith("{") && cleaned.endsWith("}")) return cleaned;
  const start = cleaned.indexOf("{");
  const end = cleaned.lastIndexOf("}");
  if (start >= 0 && end > start) return cleaned.slice(start, end + 1);
  return cleaned;
}

function sanitizeErrorMessage(error: unknown, apiKey?: string): string {
  const redact = (value: string) => {
    let text = value.replace(/\s+/g, " ").trim();
    if (apiKey) text = text.split(apiKey).join("[REDACTED]");
    return text.slice(0, 220);
  };
  if (error instanceof z.ZodError) {
    return "Cấu trúc JSON Gemini trả về không đúng định dạng";
  }
  if (error instanceof SyntaxError) {
    return "Phản hồi từ Gemini không phải JSON hợp lệ";
  }
  if (error instanceof Error) {
    if (error.name === "TimeoutError" || error.name === "AbortError") {
      return "Hết thời gian chờ phản hồi từ Gemini (60s)";
    }
    return redact(error.message || "Lỗi không xác định từ Gemini");
  }
  return "Không thể phân tích ảnh bằng Gemini";
}

export function parseGeminiResult(text: string, targets: Target[]) {
  const jsonText = extractJsonObject(text);
  const result = aiSchema.parse(JSON.parse(jsonText));
  const normalized = (name: string) => name.trim().toLocaleLowerCase("vi").replace(/\s+/g, " ");
  const used = new Set<number>();
  const items = targets.map((target) => {
    const targetPlu = target.plu?.trim() || null;
    const byPlu = targetPlu
      ? result.items
          .map((item, index) => ({ item, index }))
          .filter(({ item, index }) => !used.has(index) && item.plu === targetPlu)
      : [];
    const byName = result.items
      .map((item, index) => ({ item, index }))
      .filter(({ item, index }) => !used.has(index) && normalized(item.product_name) === normalized(target.product_name));
    const matches = byPlu.length > 0 ? byPlu : byName;
    if (matches.length !== 1) {
      throw new Error(`Gemini không trả kết quả duy nhất cho: ${target.product_name}`);
    }
    const chosen = matches[0]!;
    used.add(chosen.index);
    const currentLayers = Math.max(0, Math.min(1000, chosen.item.current_layers));
    const missing = Math.max(0, target.target_layers - currentLayers);
    return {
      product_name: target.product_name,
      plu: targetPlu,
      reference_layers: target.target_layers,
      current_layers: currentLayers,
      missing_layers: missing,
      suggested_order_qty: Math.ceil(missing),
      uom: target.uom,
      confidence: chosen.item.confidence,
      note: chosen.item.note,
    };
  });
const totalTarget = items.reduce((sum, item) => sum + item.reference_layers, 0);
  const totalCapped = items.reduce(
    (sum, item) => sum + Math.min(item.current_layers, item.reference_layers),
    0,
  );
  const deterministicFillPercent = totalTarget > 0
    ? Math.round((totalCapped / totalTarget) * 100)
    : 0;
  return { summary: result.summary, shelf_fill_percent: deterministicFillPercent, items };
}
export async function cleanupExpiredShiftReports(database: Pick<Database, "query">) {
  await database.query("SELECT cleanup_expired_shift_shelf_reports()");
}

function manager(request: Request) {
  if (request.principal?.role !== "MS" && request.principal?.role !== "ADMIN") {
    throw new HttpError(403, "Chỉ quản lý hoặc quản trị viên được thực hiện", "FORBIDDEN");
  }
}

function storeFor(request: Request, requested: unknown): string {
  const principal = request.principal!;
  if (principal.role === "ADMIN") {
    const parsed = uuidSchema.safeParse(requested);
    if (!parsed.success) throw new HttpError(400, "Vui lòng chọn cửa hàng", "STORE_REQUIRED");
    return parsed.data;
  }
  if (!principal.storeId) throw new HttpError(403, "Tài khoản chưa được gán cửa hàng", "FORBIDDEN");
  if (requested != null && requested !== principal.storeId) {
    throw new HttpError(403, "Không được truy cập cửa hàng khác", "FORBIDDEN");
  }
  return principal.storeId;
}

const maxImageBytes = 4 * 1024 * 1024;
const upload = multer({ storage: multer.memoryStorage(), limits: { fileSize: maxImageBytes + 1, files: 1 } });
const imageUpload: RequestHandler = (req, res, next) => {
  upload.single("image")(req, res, (error: unknown) => {
    if (error instanceof multer.MulterError) {
      next(new HttpError(error.code === "LIMIT_FILE_SIZE" ? 413 : 400, "Ảnh không hợp lệ hoặc vượt quá 4 MB", "INVALID_UPLOAD"));
    } else next(error);
  });
};
function image(request: Request) {
  const file = request.file;
  if (file && file.size > maxImageBytes) {
    throw new HttpError(413, "Ảnh vượt quá dung lượng tối đa 4 MB", "FILE_TOO_LARGE");
  }
  if (!file || !["image/jpeg", "image/png", "image/webp"].includes(file.mimetype) || !file.size) {
    throw new HttpError(400, "Vui lòng chọn ảnh JPEG, PNG hoặc WebP không quá 4 MB", "INVALID_IMAGE");
  }
  const bytes = file.buffer;
  const valid = file.mimetype === "image/jpeg"
    ? bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff
    : file.mimetype === "image/png"
      ? bytes.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))
      : bytes.length >= 12 && bytes.toString("ascii", 0, 4) === "RIFF" && bytes.toString("ascii", 8, 12) === "WEBP";
  if (!valid) throw new HttpError(400, "Nội dung ảnh không đúng định dạng", "INVALID_IMAGE");
  return file;
}

async function reportFor(database: Database, request: Request) {
  const id = uuidSchema.parse(request.params.id);
  const result = await database.query(
    "SELECT * FROM shift_shelf_reports WHERE id = $1 AND expires_at > NOW()", [id],
  );
  const row = result.rows[0];
  if (!row) throw new HttpError(404, "Không tìm thấy báo cáo hoặc báo cáo đã hết hạn", "NOT_FOUND");
  if (request.principal!.role !== "ADMIN" && row.store_id !== request.principal!.storeId) {
    throw new HttpError(403, "Không được truy cập cửa hàng khác", "FORBIDDEN");
  }
  if (request.principal!.role === "POS" && row.uploaded_by !== request.principal!.id) {
    throw new HttpError(403, "Không được xem báo cáo của người khác", "FORBIDDEN");
  }
  return row;
}

export function createShiftShelfVisionRouter(database: Database) {
  const router = Router();
  const cleanup: RequestHandler = async (_req, _res, next) => {
    try { await cleanupExpiredShiftReports(database); next(); } catch (error) { next(error); }
  };

  router.get("/planograms", async (req, res) => {
    const store = storeFor(req, req.query.store_id);
    const fields = req.principal!.role === "POS"
      ? "zone_code, zone_name"
      : "id, store_id, zone_code, zone_name, target_config_json, updated_at, (image_data IS NOT NULL) AS has_image";
    const result = await database.query(`SELECT ${fields} FROM shelf_planograms WHERE store_id = $1 ORDER BY zone_code`, [store]);
    res.json(result.rows);
  });
router.get("/planograms/product-options", async (req, res) => {
    manager(req);
    const search = typeof req.query.search === "string" ? req.query.search.trim().slice(0, 120) : "";
    const result = await database.query(
      `SELECT id, plu, name, dispo_code, uom, qty_per_uom
       FROM products
       WHERE is_active = TRUE
         AND ($1::text IS NULL
              OR plu ILIKE '%' || $1 || '%'
              OR unaccent(LOWER(name)) LIKE unaccent(LOWER('%' || $1 || '%')))
       ORDER BY name
       LIMIT 50`,
      [search || null],
    );
    res.json(result.rows);
  });
  router.put("/planograms", imageUpload, async (req, res) => {
    manager(req);
    const input = req.body ?? {};
    const store = storeFor(req, input.store_id);
    const body = z.object({ zone_code: z.string().trim().regex(/^[A-Z0-9_]{1,80}$/), zone_name: z.string().trim().min(1).max(200) }).parse(input);
    let raw: unknown = input.target_config_json;
    if (typeof raw === "string") {
      try { raw = JSON.parse(raw); } catch { throw new HttpError(400, "Định mức không phải JSON hợp lệ", "INVALID_CONFIG"); }
    }
    const targets = targetsSchema.parse(raw);
    if (new Set(targets.map((target) => target.product_name.toLocaleLowerCase("vi"))).size !== targets.length ||
        new Set(targets.flatMap((target) => target.plu ? [target.plu] : [])).size !== targets.filter((target) => target.plu).length) {
      throw new HttpError(400, "Tên sản phẩm hoặc PLU trong định mức bị trùng", "INVALID_CONFIG");
    }
    const file = req.file ? image(req) : null;
    const result = await database.query(
      `INSERT INTO shelf_planograms (store_id, zone_code, zone_name, image_data, mime_type, target_config_json, updated_by)
       VALUES ($1,$2,$3,$4,$5,$6,$7)
       ON CONFLICT (store_id, zone_code) DO UPDATE SET zone_name = EXCLUDED.zone_name,
         image_data = COALESCE(EXCLUDED.image_data, shelf_planograms.image_data),
         mime_type = COALESCE(EXCLUDED.mime_type, shelf_planograms.mime_type),
         target_config_json = EXCLUDED.target_config_json, updated_by = EXCLUDED.updated_by, updated_at = NOW()
       RETURNING id, store_id, zone_code, zone_name, target_config_json, updated_at, (image_data IS NOT NULL) AS has_image`,
      [store, body.zone_code, body.zone_name, file?.buffer ?? null, file?.mimetype ?? null, JSON.stringify(targets), req.principal!.id],
    );
    res.json(result.rows[0]);
  });

  router.get("/planograms/:id/image", async (req, res) => {
    manager(req);
    const result = await database.query("SELECT store_id, image_data, mime_type FROM shelf_planograms WHERE id = $1", [uuidSchema.parse(req.params.id)]);
    const row = result.rows[0];
    if (!row) throw new HttpError(404, "Không tìm thấy khu kệ", "NOT_FOUND");
    if (req.principal!.role !== "ADMIN" && row.store_id !== req.principal!.storeId) throw new HttpError(403, "Không được truy cập cửa hàng khác", "FORBIDDEN");
    if (!row.image_data) throw new HttpError(404, "Chưa có ảnh mẫu", "NOT_FOUND");
    res.set("Cache-Control", "private, no-store").type(row.mime_type).send(row.image_data);
  });
  router.delete("/planograms/:id", async (req, res) => {
    manager(req);
    const result = await database.query("SELECT store_id FROM shelf_planograms WHERE id = $1", [uuidSchema.parse(req.params.id)]);
    const row = result.rows[0];
    if (!row) throw new HttpError(404, "Không tìm thấy khu kệ", "NOT_FOUND");
    if (req.principal!.role !== "ADMIN" && row.store_id !== req.principal!.storeId) throw new HttpError(403, "Không được truy cập cửa hàng khác", "FORBIDDEN");
    await database.query("DELETE FROM shelf_planograms WHERE id = $1 AND store_id = $2", [req.params.id, row.store_id]);
    res.status(204).end();
  });

  router.post("/shift-reports", cleanup, imageUpload, async (req, res) => {
    const input = req.body ?? {};
    const store = storeFor(req, input.store_id);
    const zone = z.string().trim().regex(/^[A-Z0-9_]{1,80}$/).parse(input.zone_code);
    const file = image(req);
    const plan = await database.query("SELECT id FROM shelf_planograms WHERE store_id = $1 AND zone_code = $2", [store, zone]);
    if (!plan.rows[0]) throw new HttpError(400, "Khu kệ không tồn tại", "INVALID_ZONE");
    const result = await database.query(
      `INSERT INTO shift_shelf_reports (store_id, zone_code, planogram_id, image_data, mime_type, uploaded_by)
       VALUES ($1,$2,$3,$4,$5,$6)
       RETURNING id, store_id, zone_code, planogram_id, uploaded_by, shift_date, created_at, expires_at, analysis_status`,
      [store, zone, plan.rows[0].id, file.buffer, file.mimetype, req.principal!.id],
    );
    res.status(201).json(result.rows[0]);
  });

  router.get("/shift-reports", cleanup, async (req, res) => {
    const store = storeFor(req, req.query.store_id);
    const filters = z.object({
      shift_date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional(),
      zone_code: z.string().regex(/^[A-Z0-9_]{1,80}$/).optional(),
      analysis_status: z.enum(["PENDING", "ANALYZED", "FAILED"]).optional(),
    }).parse(req.query);
    const result = await database.query(
      `SELECT id, store_id, zone_code, planogram_id, uploaded_by, shift_date, created_at, expires_at,
              analysis_status, analysis_result_json, suggested_order_id, error_message, analyzed_at
       FROM shift_shelf_reports WHERE store_id = $1 AND expires_at > NOW()
         AND ($2::uuid IS NULL OR uploaded_by = $2)
         AND ($3::text IS NULL OR shift_date::text = $3)
         AND ($4::text IS NULL OR zone_code = $4)
         AND ($5::text IS NULL OR analysis_status = $5)
       ORDER BY created_at DESC`,
      [store, req.principal!.role === "POS" ? req.principal!.id : null, filters.shift_date ?? null, filters.zone_code ?? null, filters.analysis_status ?? null],
    );
    res.json(result.rows);
  });
  router.get("/shift-reports/:id/image", cleanup, async (req, res) => {
    const row = await reportFor(database, req);
    res.set("Cache-Control", "private, no-store").type(row.mime_type).send(row.image_data);
  });

  router.post("/shift-reports/:id/analyze", cleanup, async (req, res) => {
    manager(req);
    const report = await reportFor(database, req);
    const key = process.env.GEMINI_API_KEY?.trim();
    if (!key) throw new HttpError(503, "Chưa cấu hình GEMINI_API_KEY trên máy chủ", "GEMINI_UNAVAILABLE");
    const plans = await database.query("SELECT * FROM shelf_planograms WHERE id = $1 AND store_id = $2 AND zone_code = $3", [report.planogram_id, report.store_id, report.zone_code]);
    const plan = plans.rows[0];
    if (!plan?.image_data) throw new HttpError(400, "Chưa có ảnh mẫu đầy kệ; vui lòng yêu cầu MS tải ảnh mẫu trước", "PLANOGRAM_IMAGE_REQUIRED");
    const targets = targetsSchema.parse(plan.target_config_json);
    const model = process.env.GEMINI_MODEL?.trim() || "gemini-3.5-flash";
    if (!/^[a-zA-Z0-9._-]+$/.test(model)) throw new HttpError(503, "Tên mô hình Gemini không hợp lệ", "GEMINI_UNAVAILABLE");
    try {
      const api = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`, {
        method: "POST",
        headers: { "content-type": "application/json", "x-goog-api-key": key },
        signal: AbortSignal.timeout(60_000),
        body: JSON.stringify({
          contents: [{ parts: [
            {
              text:
                "Bạn là chuyên gia kiểm kê kệ siêu thị Việt Nam. Hãy so sánh Ảnh 1 (mẫu đầy kệ) với Ảnh 2 (báo cáo cuối ca). " +
                "Quy tắc đếm: (1) Định vị từng sản phẩm đúng ô/khu vực tương ứng trên Ảnh 1 rồi mới đếm ở Ảnh 2; " +
                "(2) Đếm TỪNG lớp thùng/khay/lốc xếp chồng theo chiều dọc kể cả khay màu sáng/màu khác nằm sát góc trên cùng; " +
                "(3) KHÔNG đếm vài lon/chai/gói lẻ rời nhô lên trên thành 1 tầng riêng; " +
                "(4) confidence phản ánh đúng mức độ rõ nét (0.4-0.7 nếu ảnh xa, bị lóa, che khuất hoặc nằm sát góc mép; chỉ >= 0.85 khi nhìn rất rõ từng lớp; KHÔNG gán cứng 0.95 cho tất cả). " +
                "Trả về duy nhất 1 object JSON hợp lệ gồm: summary (tiếng Việt ngắn gọn), shelf_fill_percent (0-100), items (mảng chứa ĐÚNG 1 phần tử cho MỖI sản phẩm trong định mức, giữ nguyên chính xác plu và product_name, kèm current_layers là số nguyên tầng đang có ở Ảnh 2, confidence 0-1, note ngắn tiếng Việt giải thích nếu mờ/khuất). " +
                `Định mức: ${JSON.stringify(targets)}`,
            },
            { inline_data: { mime_type: plan.mime_type, data: (plan.image_data as Buffer).toString("base64") } },
            { inline_data: { mime_type: report.mime_type, data: (report.image_data as Buffer).toString("base64") } },
          ] }],
          generationConfig: { responseMimeType: "application/json", temperature: 0 },
        }),
      });
      if (!api.ok) {
        const rawErr = await api.text().catch(() => "");
        let statusText = "";
        let detailText = "";
        try {
          const parsedErr = JSON.parse(rawErr) as { error?: { status?: string; message?: string } };
          if (parsedErr.error?.status) statusText = ` (${parsedErr.error.status})`;
          if (parsedErr.error?.message) detailText = `: ${parsedErr.error.message}`;
        } catch {
          if (rawErr) detailText = `: ${rawErr}`;
        }
        throw new Error(`Gemini HTTP ${api.status}${statusText}${detailText}`);
      }
      const payload = await api.json() as {
        candidates?: Array<{ content?: { parts?: Array<{ text?: string; thought?: boolean }> } }>;
      };
      const text = payload.candidates?.[0]?.content?.parts
        ?.filter((part) => !part.thought && typeof part.text === "string")
        .map((part) => part.text ?? "")
        .join("") ?? "";
      if (!text.trim()) throw new Error("Gemini không trả nội dung văn bản");
      const analysis = parseGeminiResult(text, targets);
      const plus = targets.map((t) => t.plu).filter((plu): plu is string => typeof plu === "string" && plu.length > 0);
      const names = targets.map((t) => t.product_name.toLocaleLowerCase("vi"));
      const products = await database.query<{ id: string; plu: string; name: string; cost_price: string }>(
        "SELECT id, plu, name, cost_price FROM products WHERE is_active = TRUE AND (plu = ANY($1::text[]) OR lower(name) = ANY($2::text[]))",
        [plus, names],
      );
      const matched = new Set<string>();
      const items = analysis.items.map((item) => {
        const itemPlu = item.plu?.trim() || null;
        const matches = products.rows.filter((product) =>
          itemPlu
            ? product.plu.trim() === itemPlu
            : product.name.trim().toLocaleLowerCase("vi") === item.product_name.trim().toLocaleLowerCase("vi"),
        );
        const product = matches.length === 1 && !matched.has(matches[0]!.id) ? matches[0] : undefined;
        if (product) matched.add(product.id);
        return { ...item, plu: product?.plu ?? item.plu, product_id: product?.id ?? null, unit_price: product?.cost_price ?? null };
      });
      const result = { ...analysis, items };
      const saved = await database.query(
        "UPDATE shift_shelf_reports SET analysis_status = 'ANALYZED', analysis_result_json = $2, error_message = NULL, analyzed_at = NOW() WHERE id = $1 AND expires_at > NOW() RETURNING id",
        [report.id, JSON.stringify(result)],
      );
      if (!saved.rowCount) throw new HttpError(404, "Báo cáo đã hết hạn", "NOT_FOUND");
      res.json(result);
    } catch (error) {
      if (error instanceof HttpError) throw error;
      const safeMessage = sanitizeErrorMessage(error, key);
      console.error("Shift shelf analysis failed:", safeMessage);
      await database.query(
        "UPDATE shift_shelf_reports SET analysis_status = 'FAILED', analysis_result_json = NULL, error_message = $2, analyzed_at = NOW() WHERE id = $1",
        [report.id, safeMessage],
      );
      throw new HttpError(502, safeMessage, "GEMINI_ERROR");
    }
  });

  router.post("/shift-reports/:id/create-order", cleanup, async (req, res) => {
    manager(req);
    const report = await reportFor(database, req);
    const body = z.object({ items: z.array(z.object({ product_id: uuidSchema, ordered_uom_qty: z.number().int().positive().max(1_000_000) })).min(1).max(100) }).parse(req.body);
    const ids = body.items.map((item) => item.product_id);
    if (new Set(ids).size !== ids.length) throw new HttpError(400, "Sản phẩm bị trùng", "INVALID_ORDER");
    const order = await inTransaction(database, async (client) => {
      const locked = await client.query("SELECT suggested_order_id, analysis_status, analysis_result_json FROM shift_shelf_reports WHERE id = $1 AND expires_at > NOW() FOR UPDATE", [report.id]);
      const row = locked.rows[0];
      if (!row || row.analysis_status !== "ANALYZED") throw new HttpError(400, "Báo cáo chưa được phân tích hoặc đã hết hạn", "INVALID_REPORT");
      if (row.suggested_order_id) throw new HttpError(409, "Báo cáo đã tạo đơn hàng", "ORDER_EXISTS");
      const allowed = new Set((row.analysis_result_json.items as Array<{ product_id: string | null }>).map((item) => item.product_id));
      if (ids.some((id) => !allowed.has(id))) throw new HttpError(400, "Sản phẩm không có trong kết quả phân tích", "INVALID_ORDER");
      const order = await insertWarehouseOrder(client, report.store_id, req.principal!.id, body.items, "Đơn tạo từ báo cáo kệ cuối ca");
      await client.query("UPDATE shift_shelf_reports SET suggested_order_id = $2 WHERE id = $1", [report.id, order.id]);
      return order;
    });
    res.status(201).json(order);
  });
  return router;
}
