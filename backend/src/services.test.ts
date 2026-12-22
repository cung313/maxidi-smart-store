import { describe, expect, it, vi } from "vitest";
import type { Database, DbClient } from "./db";
import { calculateForecast, createSale, receiveWarehouseOrder } from "./services";

function mockDatabase(
  queryHandler: (text: string, values?: readonly unknown[]) => Promise<{ rows?: unknown[]; rowCount?: number }> | { rows?: unknown[]; rowCount?: number },
) {
  const statements: string[] = [];
  const client = {
    query: vi.fn(async (text: string, values?: readonly unknown[]) => {
      statements.push(text);
      if (text.includes("SELECT id FROM stores WHERE id = $1 FOR UPDATE")) {
        return { rows: [{ id: "store-1" }], rowCount: 1, command: "", oid: 0, fields: [] };
      }
      const result = await queryHandler(text, values);
      return {
        rows: result.rows ?? [],
        rowCount: result.rowCount ?? result.rows?.length ?? 0,
        command: "",
        oid: 0,
        fields: [],
      };
    }),
    release: vi.fn(),
  } as unknown as DbClient;
  const database = {
    query: vi.fn(),
    connect: vi.fn(async () => client),
  } as unknown as Database;
  return { database, client, statements };
}

describe("createSale", () => {
  it("locks stock, subtracts it, writes POS records, and commits", async () => {
    const { database, statements } = mockDatabase((text) => {
      if (text.includes("FOR UPDATE OF stock")) {
        return { rows: [{ product_id: "product-1", current_qty: "5", selling_price: "2.50" }] };
      }
      if (text.includes("INSERT INTO sales_orders")) {
        return { rows: [{ id: "order-1", order_code: "POS-1", total_amount: "5.00", created_at: new Date() }] };
      }
      if (text.includes("UPDATE store_shelf_inventory")) return { rows: [{ current_qty: "3" }] };
      return { rowCount: 1 };
    });

    const sale = await createSale(database, {
      storeId: "store-1",
      userId: "user-1",
      paymentMethod: "CASH",
      items: [{ productId: "product-1", qty: 2, scanMode: "PLU" }],
    });

    expect(sale.total_amount).toBe(5);
    expect(statements[0]).toBe("BEGIN");
    expect(statements.some((sql) => sql.includes("FOR UPDATE OF stock"))).toBe(true);
    expect(statements.some((sql) => sql.includes("'SALE_POS'"))).toBe(true);
    expect(statements.at(-1)).toBe("COMMIT");
  });

  it("rolls back without inserting an order when the inventory row is missing", async () => {
    const { database, statements } = mockDatabase((text) => {
      if (text.includes("FOR UPDATE OF stock")) {
        return { rows: [] };
      }
      return {};
    });

    await expect(createSale(database, {
      storeId: "store-1",
      userId: "user-1",
      paymentMethod: "VIETQR",
      items: [{ productId: "product-1", qty: 2, scanMode: "BARCODE" }],
    })).rejects.toMatchObject({ status: 409, code: "INSUFFICIENT_STOCK" });
    expect(statements.at(-1)).toBe("ROLLBACK");
    expect(statements.some((sql) => sql.includes("FOR UPDATE OF stock"))).toBe(true);
    expect(statements.some((sql) => sql.includes("INSERT INTO sales_orders"))).toBe(false);
  });
});

describe("forecast calculation", () => {
  it("uses the lead-time horizon and rounds replenishment up by warehouse UoM", () => {
    const base = { currentQty: 4, inTransitQty: 2, minQty: 5, maxQty: 20, avgDailySales: 2, qtyPerUom: 6 };
    expect(calculateForecast({ ...base, leadTimeDays: 2 })).toEqual({
      projectedQty: 2,
      suggestedUomQty: 3,
    });
    expect(calculateForecast({ ...base, leadTimeDays: 4 })).toEqual({
      projectedQty: -2,
      suggestedUomQty: 4,
    });
    expect(calculateForecast({ ...base, currentQty: 20, leadTimeDays: 2 }).suggestedUomQty).toBe(0);
  });
});

describe("receiveWarehouseOrder", () => {
  it("posts good units and creates shortage entries for missing and damaged units", async () => {
    let shortageItemInserts = 0;
    const { database, statements } = mockDatabase((text) => {
      if (text.includes("FROM warehouse_orders") && text.includes("FOR UPDATE")) {
        return { rows: [{ id: "order-1", po_code: "PO-1", status: "IN_TRANSIT", store_id: "store-1" }] };
      }
      if (text.includes("FROM warehouse_order_items") && text.includes("FOR UPDATE")) {
        return { rows: [{ id: "line-1", product_id: "product-1", expected_retail_qty: "10", actual_received_retail_qty: "0" }] };
      }
      if (text.includes("UPDATE store_shelf_inventory")) return { rows: [{ current_qty: "6" }] };
      if (text.includes("INSERT INTO shortage_reports")) return { rows: [{ id: "report-1" }] };
      if (text.includes("INSERT INTO shortage_report_items")) shortageItemInserts += 1;
      return { rowCount: 1 };
    });

    const result = await receiveWarehouseOrder(database, {
      orderId: "order-1",
      storeId: "store-1",
      userId: "ms-user-1",
      items: [{ productId: "product-1", receivedQty: 6, damagedQty: 1 }],
    });

    expect(result).toEqual({ orderId: "order-1", status: "RECEIVED_ISSUE", shortageReportId: "report-1" });
    expect(shortageItemInserts).toBe(2);
    expect(statements.some((sql) => sql.includes("'WH_RECEIVE'"))).toBe(true);
    expect(statements.some((sql) => sql.includes("SELECT current_qty FROM store_shelf_inventory") && sql.includes("FOR UPDATE"))).toBe(true);
    expect(statements.at(-1)).toBe("COMMIT");
  });

  it("rejects a repeated receipt before updating stock", async () => {
    const { database, statements } = mockDatabase((text) => {
      if (text.includes("FROM warehouse_orders") && text.includes("FOR UPDATE")) {
        return { rows: [{ id: "order-1", po_code: "PO-1", status: "RECEIVED_OK", store_id: "store-1" }] };
      }
      return {};
    });
    await expect(receiveWarehouseOrder(database, {
      orderId: "order-1",
      storeId: "store-1",
      userId: "ms-user-1",
      items: [{ productId: "product-1", receivedQty: 6, damagedQty: 0 }],
    })).rejects.toMatchObject({ status: 409, code: "INVALID_ORDER_STATE" });
    expect(statements.some((sql) => sql.includes("UPDATE store_shelf_inventory"))).toBe(false);
    expect(statements.at(-1)).toBe("ROLLBACK");
  });

  it.each(["PENDING", "APPROVED"])(
    "rejects receipt in %s without updating stock",
    async (status) => {
      const { database, statements } = mockDatabase((text) => {
        if (text.includes("FROM warehouse_orders") && text.includes("FOR UPDATE")) {
          return { rows: [{ id: "order-1", po_code: "PO-1", status, store_id: "store-1" }] };
        }
        return {};
      });
      await expect(receiveWarehouseOrder(database, {
        orderId: "order-1",
        storeId: "store-1",
        userId: "ms-user-1",
        items: [{ productId: "product-1", receivedQty: 1, damagedQty: 0 }],
      })).rejects.toMatchObject({ status: 409, code: "INVALID_ORDER_STATE" });
      expect(statements.some((sql) => sql.includes("UPDATE store_shelf_inventory"))).toBe(false);
      expect(statements.at(-1)).toBe("ROLLBACK");
    },
  );

  it("continues accepting legacy shipped orders", async () => {
    const { database } = mockDatabase((text) => {
      if (text.includes("FROM warehouse_orders") && text.includes("FOR UPDATE")) {
        return { rows: [{ id: "order-1", po_code: "PO-1", status: "SENT_TO_WH", store_id: "store-1" }] };
      }
      if (text.includes("FROM warehouse_order_items") && text.includes("FOR UPDATE")) {
        return { rows: [{ id: "line-1", product_id: "product-1", expected_retail_qty: "1", actual_received_retail_qty: "0" }] };
      }
      if (text.includes("UPDATE store_shelf_inventory")) return { rows: [{ current_qty: "1" }] };
      return { rowCount: 1 };
    });
    const result = await receiveWarehouseOrder(database, {
      orderId: "order-1", storeId: "store-1", userId: "ms-user-1",
      items: [{ productId: "product-1", receivedQty: 1, damagedQty: 0 }],
    });
    expect(result.status).toBe("RECEIVED_OK");
  });
});
