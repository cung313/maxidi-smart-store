import ExcelJS from "exceljs";

type ReportKind = "text" | "number" | "money" | "percent" | "productivity";
export type ReportColumn = { title: string; kind: ReportKind };
type ReportValue = string | number | null;
const border: Partial<ExcelJS.Borders> = {
  top: { style: "thin", color: { argb: "FFCBD5E1" } },
  left: { style: "thin", color: { argb: "FFCBD5E1" } },
  bottom: { style: "thin", color: { argb: "FFCBD5E1" } },
  right: { style: "thin", color: { argb: "FFCBD5E1" } },
};

export function reportSheet(
  workbook: ExcelJS.Workbook,
  name: string,
  title: string,
  period: string,
  columns: ReportColumn[],
  rows: ReportValue[][],
  totals?: ReportValue[],
) {
  const sheet = workbook.addWorksheet(name);
  sheet.mergeCells(1, 1, 1, columns.length);
  sheet.getCell(1, 1).value = title;
  sheet.getCell(1, 1).font = { bold: true, size: 16 };
  sheet.mergeCells(2, 1, 2, columns.length);
  const parts = new Intl.DateTimeFormat("vi-VN", {
    timeZone: "Asia/Ho_Chi_Minh", day: "2-digit", month: "2-digit", year: "numeric",
    hour: "2-digit", minute: "2-digit", hour12: false,
  }).formatToParts(new Date());
  const part = (type: Intl.DateTimeFormatPartTypes) => parts.find((value) => value.type === type)?.value;
  const exportedAt = `${part("day")}/${part("month")}/${part("year")} ${part("hour")}:${part("minute")}`;
  sheet.getCell(2, 1).value = `${period} · Xuất: ${exportedAt}`;
  const header = sheet.addRow(columns.map((column) => column.title));
  header.eachCell((cell) => {
    cell.font = { bold: true, color: { argb: "FFFFFFFF" } };
    cell.fill = { type: "pattern", pattern: "solid", fgColor: { argb: "FF0284C7" } };
    cell.alignment = { horizontal: "center", vertical: "middle", wrapText: true };
    cell.border = border;
  });
  const data = totals ? [...rows, totals] : rows;
  for (const [index, values] of data.entries()) {
    const row = sheet.addRow(values);
    for (let column = 1; column <= columns.length; column += 1) {
      const cell = row.getCell(column);
      cell.border = border;
      const kind = columns[column - 1]!.kind;
      if (kind === "money") cell.numFmt = '#,##0 "đ"';
      if (kind === "percent") cell.numFmt = "0.00%";
      if (kind === "productivity") cell.numFmt = '#,##0 "đ/giờ"';
      if (kind === "number") cell.numFmt = "#,##0.##";
      if (totals && index === data.length - 1) {
        cell.font = { bold: true };
        cell.fill = { type: "pattern", pattern: "solid", fgColor: { argb: "FFFCE7F3" } };
      }
    }
  }
  columns.forEach((column, index) => {
    const longest = Math.max(column.title.length, ...rows.map((row) => String(row[index] ?? "").length));
    sheet.getColumn(index + 1).width = Math.min(60, Math.max(
      column.kind === "money" || column.kind === "productivity" ? 22 : 14,
      longest + 4,
    ));
  });
  sheet.views = [{ state: "frozen", ySplit: 3 }];
  return sheet;
}

export function dateVn(date: string) {
  const [year, month, day] = date.split("-");
  return `${day}/${month}/${year}`;
}
