import type { Database } from '#data/database.js';
import type { DecisionPart, ReviewerLabelSet } from '#data/types.js';
import { parseReviewAnswers, type ReviewAnswer } from './review.js';
import { LONGEST_LETTER } from './venueDecisions.js';

type Functions = Database['public']['Functions'];

/** What the viewer can do about a decision, and what they have written. */
export type WrittenDecision = Omit<
	Functions['my_decision']['Returns'][number],
	'part' | 'decision' | 'updated_at'
> & {
	part: Exclude<DecisionPart, 'none'>;
	/** Which of the venue's, once chosen */
	decision: string | null;
	/** Null before the first save, when `revision` is 0 */
	updated_at: string | null;
};

/** What of it is saved. */
export type DecisionText = { decision: string | null; letter: string; note: string };

/** What someone recommended to a paper's editors. */
export type Recommendation = Omit<
	Functions['paper_recommendations']['Returns'][number],
	'writer' | 'decision'
> & {
	/** Null once they erased their account */
	writer: string | null;
	/** Null once the venue removed it */
	decision: string | null;
};

/** A review as a paper's authors read it. */
export type AuthorReview = {
	label_set: ReviewerLabelSet | null;
	label_item: number | null;
	role_name: string;
	/** Whether they aren't told whose it is */
	hidden: boolean;
	scholar: string | null;
	answers: ReviewAnswer[];
};

/** Anything unusual about releasing a decision now, in the order to mention it. None stops it. See
 * public.decision_preview. */
export const DECISION_WARNINGS = [
	'unrecommended',
	'too_few',
	'unsubmitted',
	'invited',
	'messages',
	'conflicted',
	'nothing',
	'author_changes'
] as const;
export type DecisionWarning = (typeof DECISION_WARNINGS)[number];

/** Someone's unfinished work on a paper, when a decision about it is released. */
export type DecisionWork = {
	assignment: string;
	scholar: string;
	role_name: string;
	/** What releasing the decision accepts of it, if anything */
	work: 'review' | 'recommendation' | null;
	/** What it pays, or null if the venue hasn't said */
	amount: number | null;
};

/** What became of the payments when a decision was released. None stops the release. */
export type ReleaseOutcome = 'released' | 'closed' | 'short' | 'unpriced';

/** What releasing a decision now would send a paper's authors. */
export type DecisionPreview = {
	/** The version of each review, which releasing it has to name */
	versions: string[];
	reviews: AuthorReview[];
	/** How many reviews are still being improved, which has to be settled first */
	improving: number;
	/** How many reviewers would be told the outcome */
	reviewers: number;
	warnings: { warning: DecisionWarning; count: number }[];
	/** Everyone's unfinished work that the viewer may approve, once whoever owes a review leaves */
	work: DecisionWork[];
	/** What closing the paper out would pay its editors, or null if the viewer can't */
	editorPay: number | null;
};

/** A decision that was released, as much of it as the viewer may read. */
export type PaperDecision = Omit<
	Functions['paper_decisions']['Returns'][number],
	'letter' | 'reason' | 'revision_type' | 'revision_cost' | 'due_at' | 'decider' | 'reviews'
> & {
	letter: string | null;
	/** Why it replaced the one before it, if it did */
	reason: string | null;
	revision_type: string | null;
	revision_cost: number | null;
	due_at: string | null;
	/** Who released it, for its editors */
	decider: string | null;
	/** As its authors read them, for them and its editors */
	reviews: AuthorReview[] | null;
};

const LABEL_SETS: ReviewerLabelSet[] = ['numbers', 'letters', 'animals', 'fruits'];

/** Read reviews as authors read them, which the database types only as JSON. */
export function parseAuthorReviews(reviews: unknown): AuthorReview[] {
	if (!Array.isArray(reviews)) return [];
	return reviews.flatMap((review: unknown) => {
		if (typeof review !== 'object' || review === null) return [];
		if (!('role_name' in review && 'answers' in review)) return [];
		if (typeof review.role_name !== 'string') return [];
		const set = 'label_set' in review ? review.label_set : null;
		const item = 'label_item' in review ? review.label_item : null;
		const scholar = 'scholar' in review ? review.scholar : null;
		return [
			{
				label_set: LABEL_SETS.find((known) => known === set) ?? null,
				label_item: typeof item === 'number' ? item : null,
				role_name: review.role_name,
				// Anything but a clear no: never say that someone is named when they might not be.
				hidden: !('hidden' in review && review.hidden === false),
				scholar: typeof scholar === 'string' ? scholar : null,
				answers: parseReviewAnswers(review.answers)
			}
		];
	});
}

function parseWork(work: unknown): DecisionWork[] {
	if (!Array.isArray(work)) return [];
	return work.flatMap((item: unknown) => {
		if (typeof item !== 'object' || item === null) return [];
		if (!('assignment' in item && 'scholar' in item && 'role_name' in item)) return [];
		const { assignment, scholar, role_name } = item;
		if (
			typeof assignment !== 'string' ||
			typeof scholar !== 'string' ||
			typeof role_name !== 'string'
		)
			return [];
		const kind = 'work' in item ? item.work : null;
		const amount = 'amount' in item ? item.amount : null;
		return [
			{
				assignment,
				scholar,
				role_name,
				work: kind === 'review' || kind === 'recommendation' ? kind : null,
				amount: typeof amount === 'number' ? amount : null
			}
		];
	});
}

export function parseDecisionPreview(
	row: Functions['decision_preview']['Returns'][number]
): DecisionPreview {
	const counts = new Map<string, unknown>(
		typeof row.warnings === 'object' && row.warnings !== null ? Object.entries(row.warnings) : []
	);
	return {
		versions: row.versions,
		reviews: parseAuthorReviews(row.reviews),
		improving: row.improving,
		reviewers: row.reviewers,
		work: parseWork(row.work),
		editorPay: row.editor_pay,
		warnings: DECISION_WARNINGS.flatMap((warning) => {
			const count = counts.get(warning);
			return typeof count === 'number' && count > 0 ? [{ warning, count }] : [];
		})
	};
}

export const parsePaperDecision = (
	row: Functions['paper_decisions']['Returns'][number]
): PaperDecision => ({
	...row,
	reviews: row.reviews === null ? null : parseAuthorReviews(row.reviews)
});

/** The day something was decided or recommended, where its reader is. Due dates are in UTC instead;
 * see showDay. */
export const decidedOn = (date: string): string =>
	new Date(date).toLocaleDateString(undefined, { dateStyle: 'medium' });

/** Whether a letter to authors can be sent: released_decisions_letter_check. */
export const goodLetter = (letter: string): boolean =>
	letter.trim() !== '' && letter.trim().length <= LONGEST_LETTER;

/** What closing a paper out with its decision would do about each person's work: what releasing
 * accepts is paid for, and the editor says whether the rest was done. */
export function closingChoices(
	work: DecisionWork[],
	choices: Record<string, string>
): { pay: DecisionWork[]; remove: DecisionWork[]; undecided: DecisionWork[] } {
	const paid = (item: DecisionWork) => item.work !== null || choices[item.assignment] === 'pay';
	const removed = (item: DecisionWork) =>
		item.work === null && choices[item.assignment] === 'remove';
	return {
		pay: work.filter(paid),
		remove: work.filter(removed),
		undecided: work.filter((item) => !paid(item) && !removed(item))
	};
}

/** What the letter becomes when a decision is chosen: what the venue starts that one from, unless
 * someone has written something of their own. */
export function letterFor(
	letter: string,
	chosen: { letter: string } | undefined,
	all: { letter: string }[]
): string {
	const untouched = letter.trim() === '' || all.some((decision) => decision.letter === letter);
	return untouched && chosen !== undefined ? chosen.letter : letter;
}
