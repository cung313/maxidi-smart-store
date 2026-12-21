import { describe, expect, it } from "vitest";
import { calculatePosAmounts, splitDiscount } from "./pos-services";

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
});
