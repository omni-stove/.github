import { Hono } from "hono";
import type { Env } from "../index.js";

export type Task = {
	id: number;
	title: string;
	notes: string;
	due_at: string | null;
	done: number;
	assignee_name: string | null;
	assignee_email: string | null;
	created_at: string;
	updated_at: string;
};

/** JSON API for tasks: list, create, update and delete. Anyone who can reach the app can use it. */
export const tasks = new Hono<Env>();

tasks.get("/", (c) => {
	const rows = c.get("db").prepare("SELECT * FROM tasks ORDER BY done, due_at IS NULL, due_at, id").all() as Task[];
	return c.json(rows);
});

tasks.post("/", async (c) => {
	const body = await c.req.json<Partial<Task>>();
	if (!body.title) return c.json({ error: "title is required" }, 400);
	const result = c
		.get("db")
		.prepare("INSERT INTO tasks (title, notes, due_at, assignee_name, assignee_email) VALUES (?, ?, ?, ?, ?)")
		.run(body.title, body.notes ?? "", body.due_at ?? null, body.assignee_name ?? null, body.assignee_email ?? null);
	return c.json({ id: Number(result.lastInsertRowid) }, 201);
});

tasks.patch("/:id", async (c) => {
	const body = await c.req.json<Partial<Task>>();
	const fields = ["title", "notes", "due_at", "done", "assignee_name", "assignee_email"] as const;
	const set = fields.filter((f) => f in body);
	if (set.length === 0) return c.json({ error: "nothing to update" }, 400);
	c.get("db")
		.prepare(
			`UPDATE tasks SET ${set.map((f) => `${f} = ?`).join(", ")}, updated_at = strftime('%Y-%m-%dT%H:%M:%SZ', 'now') WHERE id = ?`,
		)
		.run(...set.map((f) => body[f] ?? null), Number(c.req.param("id")));
	return c.body(null, 204);
});

tasks.delete("/:id", (c) => {
	c.get("db").prepare("DELETE FROM tasks WHERE id = ?").run(Number(c.req.param("id")));
	return c.body(null, 204);
});
