import { describe, expect, it } from "vitest";
import { calculateCashRegister } from "./cash-register-routes";

describe("store cash register totals", () => {
  it("uses counted ending cash minus starting cash, then adds QR and voucher", () => {
    expect(calculateCashRegister(3_000_000, 24_633_297, 11_893_073, 0)).toEqual({
      netCashReceipt: 21_633_297,
      totalSales: 33_526_370,
    });
    expect(calculateCashRegister(100, 90, 20, 5)).toEqual({
      netCashReceipt: -10,
      totalSales: 15,
    });
  });

  it("keeps totals unknown until cash is counted", () => {
    expect(calculateCashRegister(3_000_000, null, 20, 5)).toEqual({
      netCashReceipt: null,
      totalSales: null,
    });
  });
});
