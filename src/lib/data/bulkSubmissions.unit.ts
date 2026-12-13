import { describe, expect, test } from 'vitest';
import type { BulkSubmissionRow } from './CRUD';
import { actionable, listIDs, parseBulkRows, skippedRows, succeededRows } from './bulkSubmissions';

describe('parseBulkRows', () => {
	test('reads the rows an RPC returns', () => {
		expect(
			parseBulkRows({
				status: 'completed',
				rows: [
					{ submission: 's1', externalid: 'A-1', verdict: 'closed', payouts: [] },
					{ submission: 's2', externalid: null, verdict: 'missing' }
				]
			})
		).toEqual([
			{ submission: 's1', externalid: 'A-1', verdict: 'closed' },
			{ submission: 's2', externalid: null, verdict: 'missing' }
		]);
	});

	test('refuses an unknown verdict rather than guessing', () => {
		expect(parseBulkRows({ rows: [{ submission: 's1', externalid: 'A', verdict: 'nope' }] })).toBe(
			null
		);
	});

	test('refuses a result without rows', () => {
		expect(parseBulkRows({ status: 'completed' })).toBe(null);
		expect(parseBulkRows(null)).toBe(null);
	});
});

describe('skippedRows', () => {
	test('keeps only the rows that did not succeed', () => {
		expect(
			skippedRows([
				{ submission: 's1', externalid: 'A', verdict: 'deleted' },
				{ submission: 's2', externalid: 'B', verdict: 'paid' }
			]).map((r) => r.submission)
		).toEqual(['s2']);
	});
});

describe('actionable', () => {
	// A filter change after selecting must not act on rows the editor can no longer see.
	test('acts only on what is selected and shown, in the order shown', () => {
		expect(
			actionable(new Set(['s3', 's1', 'gone']), [{ id: 's1' }, { id: 's2' }, { id: 's3' }])
		).toEqual(['s1', 's3']);
	});
});

describe('listIDs', () => {
	const row = (n: number): BulkSubmissionRow => ({
		submission: `s${n}`,
		externalid: `A-${n}`,
		verdict: 'closed'
	});
	test('names every ID up to the cap', () => {
		expect(listIDs(['A-1', 'A-2'], (n) => `and ${n} more`)).toBe('A-1, A-2');
	});
	test('puts them in ID order, numbers by value', () => {
		expect(listIDs(['A-10', 'A-2', 'A-1'], (n) => `and ${n} more`)).toBe('A-1, A-2, A-10');
	});
	test('counts the rest past the cap', () => {
		expect(listIDs(['A-1', 'A-2', 'A-3'], (n) => `and ${n} more`, 2)).toBe('A-1, A-2 and 1 more');
	});
	test('succeededRows keeps only what was acted on', () => {
		expect(
			succeededRows([row(1), { submission: 's9', externalid: null, verdict: 'missing' }])
		).toHaveLength(1);
	});
});
