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
};

/** A decision that was released, as much of it as the viewer may read. */
export type PaperDecision = Omit<
	Functions['paper_decisions']['Returns'][number],
	'letter' | 'revision_type' | 'revision_cost' | 'due_at' | 'decider' | 'reviews'
> & {
	letter: string | null;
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
