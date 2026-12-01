import { describe, expect, it } from "vitest";
import { openDatabase } from "../db.js";
import { createApp } from "../index.js";

const app = () => createApp(openDatabase(":memory:"), "test-secret");

describe("tasks API", () => {
	it("creates a task and lists it", async () => {
		const a = app();
		const created = await a.request("/api/tasks", {
			method: "POST",
			headers: { "content-type": "application/json" },
			body: JSON.stringify({ title: "write docs", due_at: "2026-12-10T00:00:00Z" }),
		});
		expect(created.status).toBe(201);
		const list = await (await a.request("/api/tasks")).json();
		expect(list).toHaveLength(1);
		expect(list[0].title).toBe("write docs");
	});

	it("rejects a task without a title", async () => {
		const res = await app().request("/api/tasks", {
			method: "POST",
			headers: { "content-type": "application/json" },
			body: JSON.stringify({}),
		});
		expect(res.status).toBe(400);
	});
});
