/**
 * Paging past PostgREST's `max_rows`. Shared by the application's list reads (through
 * src/lib/data/allRows.ts) and the `remind` function, whose reminders count rows. Pure: no
 * imports, so Deno and Vite can both load it.
 */

/** PostgREST's `max_rows` (see supabase/config.toml), past which it silently truncates. */
export const PAGE_SIZE = 1000;

/** Run a list read in pages, gathering every row. `page` must apply a total ORDER BY before
 * its range, because paging without one has no defined boundary and can both repeat and skip
 * rows. A failed page returns the error rather than the rows gathered so far: a partial list
 * is the bug this exists to prevent. */
export async function allRows<Row, Failure>(
	page: (from: number, to: number) => PromiseLike<{ data: Row[] | null; error: Failure | null }>
): Promise<{ data: Row[]; error: null } | { data: null; error: Failure }> {
	const all: Row[] = [];
	for (let from = 0; ; from += PAGE_SIZE) {
		const { data, error } = await page(from, from + PAGE_SIZE - 1);
		if (error) return { data: null, error };
		if (data === null) break;
		all.push(...data);
		// A short page is the last one.
		if (data.length < PAGE_SIZE) break;
	}
	return { data: all, error: null };
}
