export type Config = {
	port: number;
	databasePath: string;
	sessionSecret: string;
};

/** Reads the app's settings from the environment. Throws when a required one is missing. */
export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
	const sessionSecret = env.SESSION_SECRET;
	if (!sessionSecret) {
		throw new Error("SESSION_SECRET is required");
	}
	return {
		port: Number(env.PORT ?? 3000),
		databasePath: env.DATABASE_PATH ?? "./data/todo.db",
		sessionSecret,
	};
}
