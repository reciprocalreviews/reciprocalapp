import { describe, expect, test } from 'vitest';
import { allRows, PAGE_SIZE } from './allRows';

/** A table of `count` rows behind a server that, like PostgREST, never returns more than
 * PAGE_SIZE of them at once. */
function table(count: number) {
	const rows = Array.from({ length: count }, (_, id) => ({ id }));
	const requests: [number, number][] = [];
	return {
		rows,
		requests,
		page: async (from: number, to: number) => {
			requests.push([from, to]);
			return { data: rows.slice(from, Math.min(to + 1, from + PAGE_SIZE)), error: null };
		}
	};
}

describe('allRows', () => {
	test('returns every row past the cap, once each and in order', async () => {
		const { rows, requests, page } = table(1094);
		expect(await allRows(page)).toEqual({ data: rows, error: null });
		expect(requests).toEqual([
			[0, 999],
			[1000, 1999]
		]);
	});

	test('returns exactly one full page', async () => {
		const { rows, page } = table(PAGE_SIZE);
		expect(await allRows(page)).toEqual({ data: rows, error: null });
	});

	test('returns an empty list for no rows', async () => {
		const { requests, page } = table(0);
		expect(await allRows(page)).toEqual({ data: [], error: null });
		expect(requests).toHaveLength(1);
	});

	test('a later page failing returns the error and no partial list', async () => {
		const { page } = table(1094);
		const result = await allRows(async (from, to) =>
			from === 0 ? page(from, to) : { data: null, error: 'timeout' }
		);
		expect(result).toEqual({ data: null, error: 'timeout' });
	});
});
