import type { ReviewAudience, ReviewQuestionKind, ReviewQuestionRow } from '#data/types.js';
import type { LocaleText } from '#lib/locales/Locale.js';

/** The rules for what a venue asks its reviewers. They live here, rather than in a component, so a
 * unit test can reach them; supabase/schemas/review_questions.sql enforces the same. */

export const REVIEW_KINDS = ['text', 'choice', 'scale'] as const satisfies ReviewQuestionKind[];

/** From the fewest readers to the most. */
export const REVIEW_AUDIENCES = [
	'editors',
	'reviewers',
	'authors'
] as const satisfies ReviewAudience[];

export const REVIEW_LIMITS = { prompt: 1000, help: 2000, options: 5000, words: 20000 };

export type NewReviewQuestion = Pick<
	ReviewQuestionRow,
	'kind' | 'prompt' | 'help' | 'options' | 'required' | 'audience'
>;

export const hasOptions = (kind: ReviewQuestionKind) => kind === 'scale' || kind === 'choice';

/** Whether to show every option at once rather than in a menu: always for a scale, whose order
 * matters, and for a choice short enough to read at a glance. */
export const asButtons = (question: Pick<ReviewQuestionRow, 'kind' | 'options'>) =>
	question.kind === 'scale' || (question.kind === 'choice' && question.options.length <= 5);

export const validPrompt = (text: string) => {
	const length = text.trim().length;
	return length > 0 && length <= REVIEW_LIMITS.prompt;
};

/** Read choices, or a scale's labels, from a field with one per line, keeping their order. Unlike
 * an author question's choices, repeats are kept, so that a rank isn't dropped without a word. */
export const parseOptions = (text: string): string[] =>
	text
		.split('\n')
		.map((line) => line.trim())
		.filter((line) => line !== '');

/** Whether a question of this kind could be saved with these. */
export function validOptions(kind: ReviewQuestionKind, text: string): boolean {
	const options = parseOptions(text);
	return (
		options.length >= 2 &&
		options.length <= (kind === 'scale' ? 10 : 50) &&
		options.join('').length <= REVIEW_LIMITS.options &&
		new Set(options.map((option) => option.toLowerCase())).size === options.length
	);
}

/** A word limit from what someone typed: null for none, or undefined if it can't be one. */
export function parseWordLimit(text: string): number | null | undefined {
	const typed = text.trim();
	if (typed === '') return null;
	if (!/^\d+$/.test(typed)) return undefined;
	const limit = parseInt(typed, 10);
	return limit >= 1 && limit <= REVIEW_LIMITS.words ? limit : undefined;
}

/** How many words are in some writing. Marks alone, such as a list's dash, aren't words. */
export const countWords = (text: string): number =>
	text.split(/\s+/).filter((word) => /[\p{L}\p{N}]/u.test(word)).length;

/** Whether a question is asked about papers of this type. */
export const asksAbout = (
	question: Pick<ReviewQuestionRow, 'submission_types'>,
	type: string
): boolean => question.submission_types.length === 0 || question.submission_types.includes(type);

/** The form for papers of one type, in order. */
export const formFor = (questions: ReviewQuestionRow[], type: string): ReviewQuestionRow[] =>
	questions.filter((question) => asksAbout(question, type)).sort((a, b) => a.rank - b.rank);

/** The types to save after one is ticked or unticked: none for all of them, so that a type added
 * later is included. Undefined if it would leave the question asked about nothing. */
export function toggleType(chosen: string[], type: string, all: string[]): string[] | undefined {
	const current = chosen.length === 0 ? all : chosen;
	const next = current.includes(type)
		? current.filter((id) => id !== type)
		: [...current, type].filter((id) => all.includes(id));
	if (next.length === 0) return undefined;
	return all.every((id) => next.includes(id)) ? [] : next;
}

/** A short form to start from: written questions only, and one of them just for editors. */
export function starterForm(l: LocaleText): NewReviewQuestion[] {
	const { summary, strengths, improvements, editors } = l.view.reviewForms.starter;
	const ask = (question: { prompt: string; help: string }) => ({
		...question,
		kind: 'text' as const,
		options: []
	});
	return [
		{ ...ask(summary), audience: 'authors', required: true },
		{ ...ask(strengths), audience: 'authors', required: true },
		{ ...ask(improvements), audience: 'authors', required: true },
		{ ...ask(editors), audience: 'editors', required: false }
	];
}
