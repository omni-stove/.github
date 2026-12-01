import { serve } from "@hono/node-server";
import { Hono } from "hono";
import { loadConfig } from "./config.js";
import { type DB, openDatabase } from "./db.js";
import { session } from "./middleware/session.js";
import { pages } from "./routes/pages.js";
import { tasks } from "./routes/tasks.js";

export type Env = { Variables: { db: DB; flash: string | null } };

/** Builds the app on `db`. Tests pass an in-memory database. */
export function createApp(db: DB, sessionSecret: string): Hono<Env> {
	const app = new Hono<Env>();
	app.use("*", async (c, next) => {
		c.set("db", db);
		await next();
	});
	app.use("*", session(sessionSecret));
	app.route("/api/tasks", tasks);
	app.route("/", pages);
	return app;
}

if (import.meta.url === `file://${process.argv[1]}`) {
	const config = loadConfig();
	const app = createApp(openDatabase(config.databasePath), config.sessionSecret);
	serve({ fetch: app.fetch, port: config.port });
}
