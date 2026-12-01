import { Hono } from "hono";
import { html } from "hono/html";
import type { Env } from "../index.js";
import { readSession, writeSession } from "../middleware/session.js";
import type { Task } from "./tasks.js";

/** Server-rendered pages: the task list with a form to add a task, and toggling a task done. */
export const pages = new Hono<Env>();

pages.get("/", async (c) => {
	const s = readSession(c);
	const csrf = s.csrf ?? crypto.randomUUID();
	await writeSession(c, { csrf });
	const rows = c.get("db").prepare("SELECT * FROM tasks ORDER BY done, due_at IS NULL, due_at, id").all() as Task[];
	return c.html(html`<!doctype html>
		<title>Tasks</title>
		${s.flash ? html`<p class="flash">${s.flash}</p>` : ""}
		<form method="post" action="/tasks">
			<input type="hidden" name="csrf" value="${csrf}" />
			<input name="title" required /> <input name="due_at" type="date" />
			<input name="assignee_name" placeholder="担当" /> <input name="assignee_email" type="email" placeholder="メール" />
			<button>追加</button>
		</form>
		<ul>
			${rows.map(
				(t) => html`<li>
					<form method="post" action="/tasks/${t.id}/toggle">
						<input type="hidden" name="csrf" value="${csrf}" />
						<button>${t.done ? "☑" : "☐"}</button> ${t.title} ${t.due_at ?? ""} ${t.assignee_name ?? ""}
					</form>
				</li>`,
			)}
		</ul>`);
});

pages.post("/tasks", async (c) => {
	const form = await c.req.parseBody();
	if (form.csrf !== readSession(c).csrf) return c.text("bad csrf", 403);
	c.get("db")
		.prepare("INSERT INTO tasks (title, due_at, assignee_name, assignee_email) VALUES (?, ?, ?, ?)")
		.run(String(form.title), form.due_at ? String(form.due_at) : null, form.assignee_name || null, form.assignee_email || null);
	await writeSession(c, { ...readSession(c), flash: "追加した" });
	return c.redirect("/");
});

pages.post("/tasks/:id/toggle", async (c) => {
	const form = await c.req.parseBody();
	if (form.csrf !== readSession(c).csrf) return c.text("bad csrf", 403);
	c.get("db").prepare("UPDATE tasks SET done = 1 - done WHERE id = ?").run(Number(c.req.param("id")));
	return c.redirect("/");
});
