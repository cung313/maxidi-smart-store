import ExcelJS from "exceljs";
import { describe, expect, it } from "vitest";
import { reportSheet } from "./report-workbook";

describe("report workbook", () => {
  it("writes numeric currency and percentage cells with a frozen header and total", async () => {
    const workbook = new ExcelJS.Workbook();
    reportSheet(workbook, "Ngày", "BÁO CÁO", "20/12/2026 – 21/12/2026", [
      { title: "Ngày", kind: "text" },
      { title: "Doanh thu", kind: "money" },
      { title: "Tỷ lệ", kind: "percent" },
      { title: "Hiệu suất", kind: "productivity" },
    ], [["20/12/2026", 1234567, 0.125, 24691]], ["Tổng cộng", 1234567, 0.125, 24691]);
    const bytes = await workbook.xlsx.writeBuffer();
    const read = new ExcelJS.Workbook();
    await read.xlsx.load(bytes);
    const sheet = read.getWorksheet("Ngày")!;
    expect(sheet.getCell("A1").value).toBe("BÁO CÁO");
    expect(sheet.getCell("A2").value).toMatch(/Xuất: \d{2}\/\d{2}\/\d{4} \d{2}:\d{2}$/);
    expect(sheet.getCell("B4").value).toBe(1234567);
    expect(sheet.getCell("B4").numFmt).toBe('#,##0 "đ"');
    expect(sheet.getCell("C4").value).toBe(0.125);
    expect(sheet.getCell("C4").numFmt).toBe("0.00%");
    expect(sheet.getCell("D4").numFmt).toBe('#,##0 "đ/giờ"');
    expect(sheet.getCell("A5").font.bold).toBe(true);
    expect(sheet.getCell("A5").fill).toMatchObject({ fgColor: { argb: "FFFCE7F3" } });
    expect(sheet.views[0]).toMatchObject({ state: "frozen", ySplit: 3 });
  });
});
