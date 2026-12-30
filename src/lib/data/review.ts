import type { Database } from '#data/database.js';
import type { ReviewQuestionRow } from '#data/types.js';
import { countWords, hasOptions, REVIEW_AUDIENCES, REVIEW_KINDS } from './reviewForm.js';
import { parseAnswers } from './submissionDraft.js';

type Functions = Database['public']['Functions'];

/** A question as it was when a reviewer started, which later changes to the form leave alone. */
export type FormQuestion = Pick<
	ReviewQuestionRow,
	'id' | 'kind' | 'prompt' | 'help' | 'options' | 'required' | 'word_limit' | 'audience'
>;

/** Something a reviewer answered, with the wording and audience they were shown. */
export type ReviewAnswer = Pick<FormQuestion, 'kind' | 'prompt' | 'audience'> & {
	question: string;
	answer: string;
};

/** The viewer's own review of a paper, with what they have written, submitted or not. */
export type MyReview = Omit<
	Functions['my_reviews']['Returns'][number],
	'assignment' | 'form' | 'draft' | 'submitted_at'
> & {
	assignment: string | null;
	form: FormQuestion[];
	draft: Record<string, string>;
	/** When it was last submitted. */
	submitted_at: string | null;
};

/** A submitted review the viewer may read, as last submitted. */
export type SubmittedReview = Omit<
	Functions['paper_reviews']['Returns'][number],
	'assignment' | 'scholar' | 'role' | 'answers'
> & {
	assignment: string | null;
	/** Null once they erased their account. */
	scholar: string | null;
	role: string | null;
	answers: ReviewAnswer[];
};

/** What a stored question says, or undefined if it isn't one. */
function parseAsked(value: unknown) {
	if (typeof value !== 'object' || value === null) return undefined;
	if (!('kind' in value && 'prompt' in value && 'audience' in value)) return undefined;
	const { prompt } = value;
	const kind = REVIEW_KINDS.find((kind) => kind === value.kind);
	const audience = REVIEW_AUDIENCES.find((audience) => audience === value.audience);
	if (kind === undefined || audience === undefined || typeof prompt !== 'string') return undefined;
	return { kind, prompt, audience };
}

/** Read the form a review was started with, which the database types only as JSON. */
export function parseForm(form: unknown): FormQuestion[] {
	if (!Array.isArray(form)) return [];
	return form.flatMap((question: unknown) => {
		const asked = parseAsked(question);
		if (asked === undefined || typeof question !== 'object' || question === null) return [];
		if (!('id' in question) || typeof question.id !== 'string') return [];
		const options = 'options' in question ? question.options : [];
		const limit = 'word_limit' in question ? question.word_limit : null;
		return [
			{
				...asked,
				id: question.id,
				help: 'help' in question && typeof question.help === 'string' ? question.help : '',
				options: Array.isArray(options)
					? options.filter((option: unknown) => typeof option === 'string')
					: [],
				required: 'required' in question && question.required === true,
				word_limit: typeof limit === 'number' ? limit : null
			}
		];
	});
}

/** Read a submitted review's answers, likewise. */
export function parseReviewAnswers(answers: unknown): ReviewAnswer[] {
	if (!Array.isArray(answers)) return [];
	return answers.flatMap((answer: unknown) => {
		const asked = parseAsked(answer);
		if (asked === undefined || typeof answer !== 'object' || answer === null) return [];
		if (!('question' in answer && 'answer' in answer)) return [];
		if (typeof answer.question !== 'string' || typeof answer.answer !== 'string') return [];
		return [{ ...asked, question: answer.question, answer: answer.answer }];
	});
}

export const parseMyReview = (row: Functions['my_reviews']['Returns'][number]): MyReview => ({
	...row,
	form: parseForm(row.form),
	draft: parseAnswers(row.draft)
});

export const parseSubmittedReview = (
	row: Functions['paper_reviews']['Returns'][number]
): SubmittedReview => ({ ...row, answers: parseReviewAnswers(row.answers) });

/** What submitting would send: the questions with an answer, in order. */
export const answersGiven = (
	form: FormQuestion[],
	answers: Record<string, string>
): ReviewAnswer[] =>
	form.flatMap(({ id, kind, prompt, audience }) => {
		const answer = (answers[id] ?? '').trim();
		return answer === '' ? [] : [{ question: id, kind, prompt, audience, answer }];
	});

/** Whether two sets of answers say the same, so that there is nothing new to submit. */
export const sameAnswers = (a: ReviewAnswer[], b: ReviewAnswer[]): boolean =>
	a.length === b.length &&
	a.every(({ question, answer }, index) => {
		const other = b[index];
		return other !== undefined && other.question === question && other.answer === answer;
	});

export type ReviewProblem = 'unanswered' | 'tooLong' | 'notAChoice';

/** What stops a review being submitted, by question. submit_review decides; this says so first. */
export function reviewProblems(
	form: FormQuestion[],
	answers: Record<string, string>
): { question: FormQuestion; problem: ReviewProblem }[] {
	return form.flatMap((question) => {
		const answer = (answers[question.id] ?? '').trim();
		const problem: ReviewProblem | undefined =
			answer === ''
				? question.required
					? 'unanswered'
					: undefined
				: hasOptions(question.kind)
					? question.options.includes(answer)
						? undefined
						: 'notAChoice'
					: question.word_limit !== null && countWords(answer) > question.word_limit
						? 'tooLong'
						: undefined;
		return problem === undefined ? [] : [{ question, problem }];
	});
}
