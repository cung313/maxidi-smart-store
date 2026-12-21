import { Router } from "express";
import nodemailer from "nodemailer";
import { z } from "zod";
import type { Database } from "./db";
import { inTransaction } from "./db";
import { HttpError } from "./errors";
import {
  authenticateRefreshToken,
  createSession,
  generateOtp,
  hashPassword,
  refreshTokenHash,
  requireAuth,
  verifyPassword,
  issueTokenPair,
} from "./auth";
import { config } from "./config";
import { parse } from "./validation";
import { openDailyRegister } from "./pos-services";

const loginSchema = z.object({
  username: z.string().trim().min(1).max(255),
  password: z.string().min(1).max(128),
});
const refreshSchema = z.object({ refresh_token: z.string().min(1) });
const forgotSchema = z.object({ email: z.string().trim().email().max(255) });
const verifyOtpSchema = z.object({
  email: z.string().trim().email().max(255),
  otp_code: z.string().regex(/^\d{6}$/),
  new_password: z.string().min(8).max(128),
});

export function createAuthRouter(database: Database) {
  const router = Router();

  router.post("/login", async (request, response) => {
    const body = parse(loginSchema, request.body);
    const result = await database.query<{
      id: string;
      username: string;
      email: string;
      full_name: string;
      role: "ADMIN" | "MS" | "POS";
      store_id: string | null;
      store_code: string | null;
      store_name: string | null;
      password_hash: string;
      pos_terminal: string | null;
      default_float_amount: string;
      device_mode: "PHYSICAL_POS" | "MOBILE_SIM";
    }>(
      `SELECT account.id, account.username, account.email, account.full_name,
              account.role, account.store_id, store.store_code, store.store_name,
              account.password_hash, account.pos_terminal,
              account.default_float_amount, account.device_mode
       FROM users AS account
       LEFT JOIN stores AS store ON store.id = account.store_id
       WHERE (account.username = $1 OR account.email = $1) AND account.is_active = TRUE`,
      [body.username],
    );
    const user = result.rows[0];
    if (!user || !(await verifyPassword(body.password, user.password_hash))) {
      throw new HttpError(401, "Invalid username or password", "INVALID_CREDENTIALS");
    }
    const session = await createSession(database, user, request.header("user-agent")?.slice(0, 500) ?? null);
    if ((user.role === "MS" || user.role === "POS") && user.store_id) {
      const isPhysicalPos = user.role === "POS" && user.device_mode === "PHYSICAL_POS";
      await openDailyRegister(
        database,
        user.store_id,
        user.id,
        user.role === "POS" ? user.pos_terminal ?? "POS 1" : "MS",
        isPhysicalPos ? Number(user.default_float_amount) : 0,
      );
    }
    response.status(200).json({
      access_token: session.accessToken,
      refresh_token: session.refreshToken,
      token_type: "Bearer",
      user: {
        id: user.id,
        username: user.username,
        email: user.email,
        full_name: user.full_name,
        role: user.role,
        store_id: user.store_id,
        store_code: user.store_code,
        store_name: user.store_name,
        pos_terminal: user.pos_terminal,
        default_float_amount: user.default_float_amount,
        device_mode: user.device_mode,
      },
    });
  });

  router.post("/refresh", async (request, response) => {
    const body = parse(refreshSchema, request.body);
    const session = await authenticateRefreshToken(database, body.refresh_token);
    const pair = issueTokenPair(session, session.sessionId);
    const updated = await database.query(
      `UPDATE user_sessions
       SET refresh_token_hash = $3,
           expires_at = NOW() + ($4 * INTERVAL '1 day')
       WHERE id = $1 AND user_id = $2
         AND refresh_token_hash = $5 AND revoked_at IS NULL AND expires_at > NOW()`,
      [
        session.sessionId,
        session.id,
        refreshTokenHash(pair.refreshToken),
        config.REFRESH_TOKEN_DAYS,
        refreshTokenHash(body.refresh_token),
      ],
    );
    if (!updated.rowCount) throw new HttpError(401, "Refresh token already rotated", "UNAUTHORIZED");
    response.json({ access_token: pair.accessToken, refresh_token: pair.refreshToken, token_type: "Bearer" });
  });

  router.post("/logout", requireAuth(database), async (request, response) => {
    await database.query(
      "UPDATE user_sessions SET revoked_at = NOW() WHERE id = $1 AND user_id = $2 AND revoked_at IS NULL",
      [request.principal!.sessionId, request.principal!.id],
    );
    response.status(204).end();
  });

  router.get("/me", requireAuth(database), async (request, response) => {
    const result = await database.query(
      `SELECT account.id, account.username, account.email, account.full_name,
              account.role, account.store_id, store.store_code, store.store_name,
              account.is_active, account.created_at, account.pos_terminal,
              account.default_float_amount, account.device_mode
       FROM users AS account
       LEFT JOIN stores AS store ON store.id = account.store_id
       WHERE account.id = $1 AND account.is_active = TRUE`,
      [request.principal!.id],
    );
    if (!result.rows[0]) throw new HttpError(404, "Account not found", "NOT_FOUND");
    response.json(result.rows[0]);
  });

  router.post("/forgot-password", async (request, response) => {
    const { email } = parse(forgotSchema, request.body);
    if (!config.SMTP_HOST || !config.OTP_FROM) {
      throw new HttpError(503, "Password recovery email is not configured", "SERVICE_UNAVAILABLE");
    }
    const user = await database.query<{ id: string }>(
      "SELECT id FROM users WHERE email = $1 AND is_active = TRUE",
      [email],
    );
    if (user.rows[0]) {
      const code = generateOtp();
      const expiresAt = new Date(Date.now() + 10 * 60_000);
      await database.query(
        `INSERT INTO otp_codes (email, otp_code, purpose, expired_at)
         VALUES ($1, $2, 'PASSWORD_RESET', $3)`,
        [email, code, expiresAt],
      );
      const transport = nodemailer.createTransport({
        host: config.SMTP_HOST,
        port: config.SMTP_PORT,
        secure: config.SMTP_PORT === 465,
        auth: config.SMTP_USER ? { user: config.SMTP_USER, pass: config.SMTP_PASSWORD } : undefined,
      });
      await transport.sendMail({
        from: config.OTP_FROM,
        to: email,
        subject: "MAXIDI password reset code",
        text: `Your password reset code is ${code}. It expires in 10 minutes.`,
      });
    }
    response.json({ message: "If the account exists, a verification code has been sent." });
  });

  router.post("/verify-otp", async (request, response) => {
    const body = parse(verifyOtpSchema, request.body);
    const passwordHash = await hashPassword(body.new_password);
    await inTransaction(database, async (client) => {
      const result = await client.query<{ id: string; user_id: string }>(
        `SELECT otp.id, account.id AS user_id
         FROM otp_codes AS otp
         JOIN users AS account ON account.email = otp.email
         WHERE otp.email = $1 AND otp.otp_code = $2
           AND otp.purpose = 'PASSWORD_RESET' AND otp.is_used = FALSE
           AND otp.expired_at > NOW() AND account.is_active = TRUE
         ORDER BY otp.created_at DESC
         LIMIT 1
         FOR UPDATE OF otp`,
        [body.email, body.otp_code],
      );
      const otp = result.rows[0];
      if (!otp) throw new HttpError(400, "Invalid or expired verification code", "INVALID_OTP");
      await client.query("UPDATE otp_codes SET is_used = TRUE WHERE id = $1", [otp.id]);
      await client.query("UPDATE users SET password_hash = $2, updated_at = NOW() WHERE id = $1", [
        otp.user_id,
        passwordHash,
      ]);
      await client.query(
        "UPDATE user_sessions SET revoked_at = NOW() WHERE user_id = $1 AND revoked_at IS NULL",
        [otp.user_id],
      );
    });
    response.json({ message: "Password updated. Please sign in again." });
  });

  return router;
}
