import type { MiddlewareHandler } from "hono";
import { getSignedCookie, setSignedCookie } from "hono/cookie";

const COOKIE = "todo_session";

export type SessionData = { flash?: string; csrf?: string };

/**
 * Keeps a small signed-cookie session for each browser: the flash message shown once on the next page, and the
 * CSRF token the forms in src/routes/pages.ts post back. Read it with `readSession(c)`, change it with `writeSession(c, data)`.
 */
export function session(secret: string): MiddlewareHandler {
	return async (c, next) => {
		const raw = await getSignedCookie(c, secret, COOKIE);
		c.set("session" as never, (raw ? JSON.parse(raw) : {}) as never);
		c.set("sessionSecret" as never, secret as never);
		await next();
	};
}

export function readSession(c: Parameters<MiddlewareHandler>[0]): SessionData {
	return (c.get("session" as never) as SessionData | undefined) ?? {};
}

export async function writeSession(c: Parameters<MiddlewareHandler>[0], data: SessionData): Promise<void> {
	const secret = c.get("sessionSecret" as never) as string;
	await setSignedCookie(c, COOKIE, JSON.stringify(data), secret, {
		httpOnly: true,
		sameSite: "Lax",
		secure: true,
		path: "/",
		maxAge: 60 * 60 * 24 * 30,
	});
}
