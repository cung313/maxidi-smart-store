import type { Request } from "express";
import { z } from "zod";
import { HttpError } from "./errors";

export function parse<T>(schema: z.ZodType<T>, input: unknown): T {
  const result = schema.safeParse(input);
  if (!result.success) {
    throw new HttpError(400, "Invalid request", "VALIDATION_ERROR");
  }
  return result.data;
}

export function queryString(request: Request, key: string): string | undefined {
  const value = request.query[key];
  return typeof value === "string" ? value : undefined;
}

export const uuidSchema = z.string().uuid();
export const dateSchema = z.string().date();
export const positiveQty = z.number().finite().positive();
