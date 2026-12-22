import { describe, expect, it } from "vitest";
import { calculatePosAmounts, calculateRefundPayment, calculateRevenue, splitDiscount } from "./pos-services";

describe("calculateRevenue", () => {
  it("deducts write-off without deducting an already applied discount twice", () => {
    expect(calculateRevenue(900, 100, 25, 50)).toEqual({
      grossSales: 1025,
      netRevenue: 875,
    });
  });
});

describe("calculateRefundPayment", () => {
  it.each([
    [10_000, 10_499],
    [11_000, 10_500],
  ])("returns exactly the cash paid across partial refunds of %s", (paid, base) => {
    const first = calculateRefundPayment(paid, base, 0, 1000);
    const last = calculateRefundPayment(paid, base, 1000, base - 1000);
    expect(first + last).toBe(paid);
    expect(first).toBeGreaterThanOrEqual(0);
  });

  it("does not refund more than a zero-rounded payment", () => {
    expect(calculateRefundPayment(0, 499, 0, 499)).toBe(0);
  });
});

describe("calculatePosAmounts", () => {
  it("extracts included VAT from the discounted price", () => {
    expect(calculatePosAmounts(108, 8, false)).toMatchObject({
      subtotal: 108,
      discountAmount: 8,
      vatRate: 8,
      vatAmount: 7,
      totalAmount: 100,
      roundingDiff: 0,
    });
  });

  it("rounds cash down below 500 đồng and up from 500 đồng", () => {
    expect(calculatePosAmounts(10_499, 0, true)).toMatchObject({
      totalAmount: 10_000,
      roundingDiff: -499,
    });
    expect(calculatePosAmounts(10_500, 0, true)).toMatchObject({
      totalAmount: 11_000,
      roundingDiff: 500,
    });
  });

  it("rejects discounts greater than the subtotal", () => {
    expect(() => calculatePosAmounts(100, 100.01, false)).toThrow(
      "Discount must be between zero and the subtotal",
    );
  });
});

describe("splitDiscount", () => {
  it("allocates discount cents across lines without losing the total", () => {
    const discounts = splitDiscount([{ gross: 10 }, { gross: 20 }, { gross: 30 }], 1);
    expect(discounts).toEqual([0.17, 0.33, 0.5]);
    expect(discounts.reduce((sum, amount) => sum + amount, 0)).toBe(1);
  });

  it("never allocates a negative discount when many small lines round up", () => {
    const discounts = splitDiscount(Array.from({ length: 100 }, () => ({ gross: 0.01 })), 0.51);
    expect(discounts.every((amount) => amount >= 0 && amount <= 0.01)).toBe(true);
    expect(Math.round(discounts.reduce((sum, amount) => sum + amount, 0) * 100)).toBe(51);
  });
});
