import type {
	DecisionOutcome,
	DecisionPart,
	DecisionSharing,
	VenueDecisionRow
} from '#data/types.js';

/** What a decision an admin adds can do. Rejecting without review is always there, and only once. */
export const DECISION_OUTCOMES = [
	'accept',
	'revise',
	'reject'
] as const satisfies DecisionOutcome[];

/** What people in a role other than the editors' can do about a decision. */
export const DECISION_PARTS = ['none', 'recommends', 'decides'] as const satisfies DecisionPart[];

/** What reviewers can read after one, from the most to the least. */
export const DECISION_SHARING = [
	'reviews',
	'letter',
	'outcome'
] as const satisfies DecisionSharing[];

/** The longest a venue can give authors to revise: venue_decisions_due_days_check. */
export const MOST_DUE_DAYS = 730;

/** The longest letter: venue_decisions_letter_check. */
export const LONGEST_LETTER = 20000;

/** The decisions an editor chooses among after review, in order. */
export const choices = (decisions: VenueDecisionRow[]): VenueDecisionRow[] =>
	decisions
		.filter((decision) => decision.outcome !== 'desk_reject')
		.sort((a, b) => (a.rank ?? 0) - (b.rank ?? 0));

/** Whether a decision could have this name: venue_decisions_name_check, and the index that keeps a
 * venue's names different. */
export function validDecisionName(name: string, others: Pick<VenueDecisionRow, 'name'>[]): boolean {
	const key = (text: string) => text.trim().toLowerCase();
	return (
		name.trim().length > 0 &&
		name.trim().length <= 100 &&
		!others.some((other) => key(other.name) === key(name))
	);
}

/** Read how many days authors have to revise, as typed: null for no due date, or undefined when a
 * decision could not have it. */
export function parseDueDays(text: string): number | null | undefined {
	if (text.trim() === '') return null;
	if (!/^\d+$/.test(text.trim())) return undefined;
	const days = parseInt(text.trim(), 10);
	return days >= 1 && days <= MOST_DUE_DAYS ? days : undefined;
}

/** Whether an editor could use it: a request to revise has to say what type of submission that is. */
export const usable = (decision: Pick<VenueDecisionRow, 'outcome' | 'revision_type'>): boolean =>
	decision.outcome !== 'revise' || decision.revision_type !== null;
