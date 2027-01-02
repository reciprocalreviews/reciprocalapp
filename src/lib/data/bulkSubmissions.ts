/** Reading what the submissions list's bulk actions returned, and choosing what they act on.
 *
 * The three RPCs (public.close_submissions, public.set_submissions_open_to_volunteers,
 * public.delete_submissions) return jsonb, so their rows are narrowed here rather than cast. */

import type { BulkSubmissionRow, BulkSubmissionVerdict } from './CRUD';

const VERDICTS: readonly BulkSubmissionVerdict[] = [
	'missing',
	'recused',
	'unpaid',
	'unchecked',
	'withdrawn',
	'rejected',
	'decided',
	'done',
	'unpriced',
	'unanswered',
	'undecided',
	'closed',
	'updated',
	'charged',
	'paid',
	'deleted',
	'short',
	'refunded'
];

function isVerdict(value: unknown): value is BulkSubmissionVerdict {
	return VERDICTS.some((v) => v === value);
}

/** One row, or null if it is not the shape the RPCs return. */
function parseRow(raw: unknown): BulkSubmissionRow | null {
	if (typeof raw !== 'object' || raw === null) return null;
	const submission: unknown = 'submission' in raw ? raw.submission : undefined;
	const externalid: unknown = 'externalid' in raw ? raw.externalid : null;
	const verdict: unknown = 'verdict' in raw ? raw.verdict : undefined;
	if (typeof submission !== 'string' || !isVerdict(verdict)) return null;
	if (externalid !== null && typeof externalid !== 'string') return null;
	return { submission, externalid, verdict };
}

/** The `rows` of a bulk action's result, or null if any row is malformed. */
export function parseBulkRows(value: unknown): BulkSubmissionRow[] | null {
	if (typeof value !== 'object' || value === null) return null;
	const raw: unknown = 'rows' in value ? value.rows : undefined;
	if (!Array.isArray(raw)) return null;
	const rows: BulkSubmissionRow[] = [];
	for (const item of raw) {
		const row = parseRow(item);
		if (row === null) return null;
		rows.push(row);
	}
	return rows;
}

/** What a bulk action did to each submission it acted on, for verdicts that mean
 * success. Anything else was skipped, and the page lists it with its reason. */
export const SUCCEEDED: ReadonlySet<BulkSubmissionVerdict> = new Set([
	'closed',
	'updated',
	'deleted',
	'refunded'
]);

/** The rows a bulk action skipped, in the order they came back. */
export function skippedRows(rows: BulkSubmissionRow[]): BulkSubmissionRow[] {
	return rows.filter((row) => !SUCCEEDED.has(row.verdict));
}

/** What a bulk action acts on: what is selected AND currently shown, so a filter change
 * after selecting cannot act on rows the editor can no longer see. In the order shown. */
export function actionable(selected: ReadonlySet<string>, shown: { id: string }[]): string[] {
	return shown.filter((submission) => selected.has(submission.id)).map((s) => s.id);
}

/** The manuscript IDs an action touched, for a sentence: in ID order, so a result reads like
 * the list it came from rather than in whatever order the database answered, the first
 * `cap` comma-separated, then `more` with the rest's count. */
export function listIDs(ids: string[], more: (count: number) => string, cap = 10): string {
	const sorted = [...ids].sort((a, b) => a.localeCompare(b, undefined, { numeric: true }));
	const shown = sorted.slice(0, cap).join(', ');
	return ids.length > cap ? `${shown} ${more(ids.length - cap)}` : shown;
}

/** The manuscript ID a row names, or its id when it is not at the venue. */
export function rowID(row: BulkSubmissionRow): string {
	return row.externalid ?? row.submission;
}

/** The rows an action succeeded on. */
export function succeededRows(rows: BulkSubmissionRow[]): BulkSubmissionRow[] {
	return rows.filter((row) => SUCCEEDED.has(row.verdict));
}
