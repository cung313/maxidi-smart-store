import request from "supertest";
import { beforeEach, describe, expect, it, vi } from "vitest";
import bcrypt from "bcryptjs";
import type { Database } from "./db";
import { createApp } from "./app";

const admin = {
  id: "b2e9c04d-7b77-4a2d-b1ef-2a8b9b5531dd",
  username: "admin",
  email: "admin@maxidi.example",
  full_name: "MAXIDI Admin",
  role: "ADMIN" as const,
  store_id: null,
};
const ms = {
  id: "d16a2a3e-6383-4f4a-a2b9-e9b1f26ac818",
  username: "ms001",
  email: "ms001@maxidi.example",
  full_name: "Store Operator",
  role: "MS" as const,
  store_id: "ef8f6a8a-99e4-4b6f-8f3a-6cf4bba37710",
};

describe("authentication and role boundaries", () => {
  let app: ReturnType<typeof createApp>;
  const adminHash = bcrypt.hashSync("correct-password", 4);

  beforeEach(() => {
    const database = {
      query: vi.fn(async (text: string, values?: unknown[]) => {
        if (text.includes("FROM users") && text.includes("password_hash")) {
          const user = values?.[0] === "admin" ? admin : values?.[0] === "ms001" ? ms : null;
          return {
            rows: user ? [{ ...user, password_hash: adminHash }] : [],
            rowCount: user ? 1 : 0,
          };
        }
        if (text.includes("FROM user_sessions AS session") && text.includes("SELECT 1")) {
          return { rows: [{ "?column?": 1 }], rowCount: 1 };
        }
        if (text.includes("INSERT INTO user_sessions")) return { rows: [], rowCount: 1 };
        if (text.includes("FROM users WHERE id")) return { rows: [{ ...admin }], rowCount: 1 };
        if (text.includes("FROM users AS account")) return { rows: [{ ...ms }], rowCount: 1 };
        return { rows: [], rowCount: 0 };
      }),
      connect: vi.fn(),
    } as unknown as Database;
    app = createApp(database);
  });

  it("allows ADMIN users to access admin endpoints", async () => {
    const login = await request(app).post("/api/auth/login").send({
      username: "admin",
      password: "correct-password",
    });
    expect(login.status).toBe(200);
    expect(login.body.user.role).toBe("ADMIN");
    const response = await request(app)
      .get("/api/admin/users")
      .set("Authorization", `Bearer ${login.body.access_token}`);
    expect(response.status).toBe(200);
    expect(response.body).toHaveLength(1);
  });

  it("blocks MS users from admin routes while allowing their own MS API", async () => {
    const login = await request(app).post("/api/auth/login").send({
      username: "ms001",
      password: "correct-password",
    });
    expect(login.status).toBe(200);
    expect(login.body.user.role).toBe("MS");
    const token = login.body.access_token as string;
    const adminResponse = await request(app)
      .get("/api/admin/users")
      .set("Authorization", `Bearer ${token}`);
    expect(adminResponse.status).toBe(403);

    const msResponse = await request(app)
      .get("/api/ms/products")
      .set("Authorization", `Bearer ${token}`);
    expect(msResponse.status).toBe(200);
  });
});
