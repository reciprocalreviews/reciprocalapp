import type { Database } from '#data/database.js';
import type { SubmissionID, SubmissionQuestionRow, SubmissionTypeID } from '#data/types.js';

type DraftRow = Database['public']['Tables']['submission_drafts']['Row'];

/** What an author writes in a draft, as the form holds it. */
export type DraftFields = {
	title: string;
	abstract: string;
	expertise: string;
	note: string;
	submissionType: SubmissionTypeID | null;
	previous: SubmissionID | null;
	/** Answers to the venue's questions, by question id. A statement agreed to is `AGREED`. */
	answers: Record<string, string>;
};

/** The answer recorded when an author makes a statement. */
export const AGREED = 'agreed';

/** The most characters each field holds, as public.submission_drafts checks them. */
export const DRAFT_LIMITS = {
	title: 1000,
	abstract: 10000,
	expertise: 1000,
	note: 5000,
	answer: 5000
};

/** Read a draft's answers, which the database types only as JSON. */
export function parseAnswers(answers: unknown): Record<string, string> {
	if (typeof answers !== 'object' || answers === null || Array.isArray(answers)) return {};
	const read: Record<string, string> = {};
	for (const [question, answer] of Object.entries(answers))
		if (typeof answer === 'string') read[question] = answer;
	return read;
}

export function draftFields(draft: DraftRow): DraftFields {
	return {
		title: draft.title,
		abstract: draft.abstract,
		expertise: draft.expertise,
		note: draft.note,
		submissionType: draft.submission_type,
		previous: draft.previous,
		answers: parseAnswers(draft.answers)
	};
}

/** Whether two sets of fields say the same thing, whatever order the answers are in. */
export function sameDraft(a: DraftFields, b: DraftFields): boolean {
	const text = ({ answers, ...rest }: DraftFields) =>
		JSON.stringify([
			rest.title,
			rest.abstract,
			rest.expertise,
			rest.note,
			rest.submissionType,
			rest.previous,
			Object.entries(answers).sort(([x], [y]) => (x < y ? -1 : 1))
		]);
	return text(a) === text(b);
}

/** Whether the database would accept these fields. */
export function withinLimits(fields: DraftFields): boolean {
	return (
		fields.title.length <= DRAFT_LIMITS.title &&
		fields.abstract.length <= DRAFT_LIMITS.abstract &&
		fields.expertise.length <= DRAFT_LIMITS.expertise &&
		fields.note.length <= DRAFT_LIMITS.note &&
		Object.values(fields.answers).every((answer) => answer.length <= DRAFT_LIMITS.answer)
	);
}

/** Read a choice's answers from a field with one per line. */
export function parseChoices(text: string): string[] {
	return [
		...new Set(
			text
				.split('\n')
				.map((line) => line.trim())
				.filter((line) => line !== '')
		)
	];
}

/** Whether a choice could be saved with these answers: submission_questions_options_check. */
export function validChoices(text: string): boolean {
	const choices = parseChoices(text);
	return choices.length >= 2 && choices.length <= 50 && choices.join('').length <= 5000;
}

/** Whether this answer to a question would do: one of the choices, an agreed statement, or
 * something written. A choice whose options changed since it was answered needs answering again. */
export function answered(
	question: Pick<SubmissionQuestionRow, 'kind' | 'options'>,
	answer: string | undefined
): boolean {
	if (answer === undefined) return false;
	if (question.kind === 'statement') return answer === AGREED;
	if (question.kind === 'choice') return question.options.includes(answer);
	return answer.trim() !== '';
}
