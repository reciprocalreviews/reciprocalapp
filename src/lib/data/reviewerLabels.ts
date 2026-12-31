import type { ReviewerLabelSet } from '#data/types.js';
import type LocaleText from '#lib/locales/Locale.js';

/** Where the labels that stand in for reviewers' names can come from. */
export const REVIEWER_LABEL_SETS = [
	'numbers',
	'letters',
	'animals',
	'fruits'
] as const satisfies ReviewerLabelSet[];

/** How many of each the database draws from before using any twice (public._label_reviewer). */
export const LABELS_PER_SET = 26;

/** A reviewer's label, which the database keeps as a place in the locale's list so that it can be
 * translated. Past the end, the list starts again with a number: "Otter 2". */
export function reviewerLabel(
	locale: LocaleText,
	set: ReviewerLabelSet | null,
	item: number | null
): string | undefined {
	if (set === null || item === null) return undefined;
	if (set === 'numbers') return item.toString();
	const word = locale.view.betweenReviewers.names[set][(item - 1) % LABELS_PER_SET];
	const round = Math.floor((item - 1) / LABELS_PER_SET) + 1;
	return round === 1 ? word : `${word} ${round}`;
}

/** What to call a reviewer: "Reviewer Otter", or just their role if they have no label. */
export const reviewerName = (
	locale: LocaleText,
	{
		role_name,
		label_set,
		label_item
	}: { role_name: string; label_set: ReviewerLabelSet | null; label_item: number | null }
): string => [role_name, reviewerLabel(locale, label_set, label_item)].filter(Boolean).join(' ');
