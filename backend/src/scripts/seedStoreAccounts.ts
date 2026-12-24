import { Pool } from "pg";
import { config } from "../config";
import { hashPassword } from "../auth";

const password = process.env.SEED_DEMO_PASSWORD ?? "";
if (!password || password.length < 8) {
  throw new Error("SEED_DEMO_PASSWORD must contain at least 8 characters.");
}

const pool = new Pool({ connectionString: config.DATABASE_URL });

async function seedStoreAccounts() {
  const passwordHash = await hashPassword(password);
  const client = await pool.connect();
  try {
    await client.query("BEGIN");
    const stores = await client.query<{
      id: string;
      store_code: string;
      store_name: string;
    }>(
      `SELECT id, store_code, store_name
       FROM stores
       WHERE is_warehouse = FALSE
         AND store_code ~ '^[0-9]{4}$'
         AND store_code::INTEGER BETWEEN 2000 AND 2200
       ORDER BY store_code
       FOR UPDATE`,
    );
    if (stores.rowCount !== 18) {
      throw new Error(`Expected 18 retail stores with numeric codes; found ${stores.rowCount}.`);
    }

    for (const store of stores.rows) {
      const accounts = [
        {
          username: `ms_${store.store_code}`,
          email: `ms_${store.store_code}@maxidi.store`,
          fullName: `${store.store_name} · MS`,
          role: "MS",
          posTerminal: null,
        },
        ...[1, 2].map((terminalNumber) => ({
          username: `pos_${store.store_code}_${String(terminalNumber).padStart(2, "0")}`,
          email: `pos_${store.store_code}_${String(terminalNumber).padStart(2, "0")}@maxidi.store`,
          fullName: `${store.store_name} · POS ${terminalNumber}`,
          role: "POS",
          posTerminal: `POS ${terminalNumber}`,
        })),
      ];

      for (const account of accounts) {
        const result = await client.query(
          `INSERT INTO users
             (store_id, username, email, password_hash, full_name, role,
              pos_terminal, default_float_amount, device_mode, is_active)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, TRUE)
           ON CONFLICT (username) DO UPDATE SET
             store_id = EXCLUDED.store_id,
             email = EXCLUDED.email,
             full_name = EXCLUDED.full_name,
             role = EXCLUDED.role,
             pos_terminal = EXCLUDED.pos_terminal,
             default_float_amount = EXCLUDED.default_float_amount,
             device_mode = EXCLUDED.device_mode,
             is_active = TRUE,
             updated_at = NOW()
           WHERE users.store_id = EXCLUDED.store_id AND users.role = EXCLUDED.role
           RETURNING id`,
          [
            store.id,
            account.username,
            account.email,
            passwordHash,
            account.fullName,
            account.role,
            account.posTerminal,
            account.posTerminal ? 1500000 : 0,
            account.posTerminal ? "PHYSICAL_POS" : "MOBILE_SIM",
          ],
        );
        if (result.rowCount !== 1) {
          throw new Error(`Account ${account.username} belongs to another store or role.`);
        }
      }
    }

    await client.query("COMMIT");
    console.log(`Seeded ${stores.rowCount * 3} store accounts across ${stores.rowCount} retail stores.`);
  } catch (error) {
    await client.query("ROLLBACK");
    throw error;
  } finally {
    client.release();
  }
}

seedStoreAccounts()
  .catch((error: unknown) => {
    console.error("Store account seed failed.", error);
    process.exitCode = 1;
  })
  .finally(async () => {
    await pool.end();
  });
