import type { AttentionRow } from '#data/types.js';
import type { LocaleText } from '#lib/locales/Locale.js';

/** What a paper reviewed here can be waiting on. See public.papers_needing_attention. */
export const NEEDS = [
	'check',
	'returned',
	'unread',
	'recommended',
	'to_decide',
	'to_answer',
	'more_time',
	'unanswered',
	'past_due',
	'too_few'
] as const;
export type Need = (typeof NEEDS)[number];

const isNeed = (value: string): value is Need => NEEDS.some((need) => need === value);

/** One thing a paper needs, in words. */
export function describeNeed(
	row: Pick<AttentionRow, 'need' | 'role_name' | 'count'>,
	l: LocaleText
): string {
	return isNeed(row.need)
		? l.view.attention[row.need]
				.replace('{role}', () => row.role_name ?? '')
				.replace('{count}', () => String(row.count))
		: '';
}

/** What each paper needs, in the order the database gives them. */
export function needsByPaper(rows: AttentionRow[]): Map<string, AttentionRow[]> {
	const papers = new Map<string, AttentionRow[]>();
	for (const row of rows) papers.set(row.submission, [...(papers.get(row.submission) ?? []), row]);
	return papers;
}
