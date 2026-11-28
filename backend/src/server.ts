import { createApp } from "./app";
import { pool } from "./db";
import { config } from "./config";

const app = createApp(pool);
const server = app.listen(config.PORT, () => {
  console.log(`MAXIDI API listening on port ${config.PORT}`);
});

function shutdown(signal: string) {
  console.log(`${signal} received; closing API`);
  server.close(() => {
    void pool.end().then(() => process.exit(0));
  });
  setTimeout(() => process.exit(1), 10_000).unref();
}

process.on("SIGTERM", () => shutdown("SIGTERM"));
process.on("SIGINT", () => shutdown("SIGINT"));
