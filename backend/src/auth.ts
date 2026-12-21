import { randomInt, randomUUID, createHash } from "node:crypto";
import bcrypt from "bcryptjs";
import jwt, { type JwtPayload, type SignOptions } from "jsonwebtoken";
import type { NextFunction, Request, Response } from "express";
import type { Database } from "./db";
import { config } from "./config";
import { HttpError } from "./errors";

export interface Principal {
  id: string;
  role: "ADMIN" | "MS" | "POS";
  storeId: string | null;
  sessionId: string;
  tokenUse: "access" | "refresh";
}

declare global {
  namespace Express {
    interface Request {
      principal?: Principal;
    }
  }
}

function hashToken(token: string): string {
  return createHash("sha256").update(token).digest("hex");
}

function signToken(principal: Principal, expiresIn: SignOptions["expiresIn"], secret: string): string {
  return jwt.sign(
    {
      role: principal.role,
      store_id: principal.storeId,
      sid: principal.sessionId,
      token_use: principal.tokenUse,
    },
    secret,
    { subject: principal.id, expiresIn },
  );
}

function verifyToken(token: string, secret: string): Principal {
  let payload: JwtPayload;
  try {
    const decoded = jwt.verify(token, secret);
    if (typeof decoded === "string") throw new Error("Invalid token");
    payload = decoded;
  } catch {
    throw new HttpError(401, "Invalid or expired token", "UNAUTHORIZED");
  }
  if (
    typeof payload.sub !== "string"
    || typeof payload.sid !== "string"
    || (payload.role !== "ADMIN" && payload.role !== "MS" && payload.role !== "POS")
    || (payload.token_use !== "access" && payload.token_use !== "refresh")
    || (payload.store_id !== null && typeof payload.store_id !== "string")
  ) {
    throw new HttpError(401, "Invalid token", "UNAUTHORIZED");
  }
  return {
    id: payload.sub,
    role: payload.role,
    storeId: payload.store_id,
    sessionId: payload.sid,
    tokenUse: payload.token_use,
  };
}

export function issueTokenPair(user: { id: string; role: "ADMIN" | "MS" | "POS"; store_id: string | null }, sessionId: string) {
  const principal: Principal = {
    id: user.id,
    role: user.role,
    storeId: user.store_id,
    sessionId,
    tokenUse: "access",
  };
  const refreshPrincipal = { ...principal, tokenUse: "refresh" as const };
  return {
    accessToken: signToken(principal, config.ACCESS_TOKEN_TTL as SignOptions["expiresIn"], config.JWT_SECRET),
    refreshToken: signToken(
      refreshPrincipal,
      `${config.REFRESH_TOKEN_DAYS}d`,
      config.JWT_REFRESH_SECRET,
    ),
  };
}

export function requireAuth(database: Database) {
  return async (request: Request, _response: Response, next: NextFunction) => {
    try {
      const header = request.header("authorization");
      if (!header?.startsWith("Bearer ")) throw new HttpError(401, "Authentication required", "UNAUTHORIZED");
      const principal = verifyToken(header.slice(7), config.JWT_SECRET);
      if (principal.tokenUse !== "access") throw new HttpError(401, "Access token required", "UNAUTHORIZED");
      const session = await database.query(
        `SELECT 1
         FROM user_sessions AS session
         JOIN users AS account ON account.id = session.user_id
         WHERE session.id = $1 AND session.user_id = $2
           AND session.revoked_at IS NULL AND session.expires_at > NOW()
           AND account.is_active = TRUE`,
        [principal.sessionId, principal.id],
      );
      if (!session.rowCount) throw new HttpError(401, "Session expired or revoked", "UNAUTHORIZED");
      request.principal = principal;
      next();
    } catch (error) {
      next(error);
    }
  };
}

export function requireAdmin(request: Request, _response: Response, next: NextFunction) {
  if (request.principal?.role !== "ADMIN") {
    next(new HttpError(403, "Administrator access required", "FORBIDDEN"));
    return;
  }
  next();
}

export function requireMS(request: Request, _response: Response, next: NextFunction) {
  if (request.principal?.role !== "MS" || !request.principal.storeId) {
    next(new HttpError(403, "Store account access required", "FORBIDDEN"));
    return;
  }
  next();
}

export function requireStoreRole(request: Request, _response: Response, next: NextFunction) {
  if ((request.principal?.role !== "MS" && request.principal?.role !== "POS") || !request.principal.storeId) {
    next(new HttpError(403, "Store account access required", "FORBIDDEN"));
    return;
  }
  next();
}

export async function authenticateRefreshToken(database: Database, token: string) {
  const principal = verifyToken(token, config.JWT_REFRESH_SECRET);
  if (principal.tokenUse !== "refresh") {
    throw new HttpError(401, "Refresh token required", "UNAUTHORIZED");
  }
  const result = await database.query<{
    id: string;
    user_id: string;
    role: "ADMIN" | "MS" | "POS";
    store_id: string | null;
    refresh_token_hash: string;
  }>(
    `SELECT session.id, account.id AS user_id, account.role, account.store_id,
            session.refresh_token_hash
     FROM user_sessions AS session
     JOIN users AS account ON account.id = session.user_id
     WHERE session.id = $1 AND account.id = $2
       AND session.revoked_at IS NULL AND session.expires_at > NOW()
       AND account.is_active = TRUE`,
    [principal.sessionId, principal.id],
  );
  const session = result.rows[0];
  if (!session || session.refresh_token_hash !== hashToken(token)) {
    throw new HttpError(401, "Refresh token revoked or expired", "UNAUTHORIZED");
  }
  return {
    id: session.user_id,
    role: session.role,
    store_id: session.store_id,
    sessionId: session.id,
  };
}

export function refreshTokenHash(token: string): string {
  return hashToken(token);
}

export async function createSession(database: Database, user: { id: string; role: "ADMIN" | "MS" | "POS"; store_id: string | null }, deviceInfo: string | null) {
  const sessionId = randomUUID();
  const pair = issueTokenPair(user, sessionId);
  await database.query(
    `INSERT INTO user_sessions (id, user_id, refresh_token_hash, device_info, expires_at)
     VALUES ($1, $2, $3, $4, NOW() + ($5 * INTERVAL '1 day'))`,
    [sessionId, user.id, hashToken(pair.refreshToken), deviceInfo, config.REFRESH_TOKEN_DAYS],
  );
  return { ...pair, sessionId };
}

export function generateOtp(): string {
  return randomInt(0, 1_000_000).toString().padStart(6, "0");
}

export async function hashPassword(password: string): Promise<string> {
  return bcrypt.hash(password, 12);
}

export async function verifyPassword(password: string, passwordHash: string): Promise<boolean> {
  return bcrypt.compare(password, passwordHash);
}
