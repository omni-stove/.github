import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import Database from "better-sqlite3";

export type DB = Database.Database;

const MIGRATIONS_DIR = new URL("./migrations/", import.meta.url).pathname;

/** Opens the SQLite database at `path` and applies the migrations in src/migrations/ that it has not applied yet. */
export function openDatabase(path: string): DB {
	const db = new Database(path);
	db.pragma("journal_mode = WAL");
	db.exec("CREATE TABLE IF NOT EXISTS schema_migrations (version TEXT PRIMARY KEY)");
	const applied = new Set(
		db.prepare("SELECT version FROM schema_migrations").all().map((row) => (row as { version: string }).version),
	);
	for (const file of readdirSync(MIGRATIONS_DIR).filter((f) => f.endsWith(".sql")).sort()) {
		if (applied.has(file)) continue;
		db.transaction(() => {
			db.exec(readFileSync(join(MIGRATIONS_DIR, file), "utf8"));
			db.prepare("INSERT INTO schema_migrations (version) VALUES (?)").run(file);
		})();
	}
	return db;
}
