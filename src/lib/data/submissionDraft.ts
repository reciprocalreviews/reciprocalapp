import type { Database } from '#data/database.js';
import type {
	DraftFile,
	FileKindRow,
	ScholarID,
	SubmissionID,
	SubmissionQuestionRow,
	SubmissionTypeID
} from '#data/types.js';
import { validEmail } from '../validation';
import type { ListedAuthor } from './CRUD';
import { filesComplete } from './fileKinds';

type DraftRow = Database['public']['Tables']['submission_drafts']['Row'];

/** One of a paper's authors, in a draft. Someone without an account has no `scholar`, is named
 * by the rest, and pays nothing. */
export type DraftPerson = {
	scholar: ScholarID | null;
	name: string;
	email: string;
	affiliation: string;
	payment: number;
};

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
	/** Who wrote the paper, in order. */
	people: DraftPerson[];
};

/** The answer recorded when an author makes a statement. */
export const AGREED = 'agreed';

/** The most characters each field holds, as public.submission_drafts checks them. */
export const DRAFT_LIMITS = {
	title: 1000,
	abstract: 10000,
	expertise: 1000,
	note: 5000,
	answer: 5000,
	name: 200,
	email: 320,
	affiliation: 300
};

/** The most authors a paper lists, as submit_draft checks. */
export const MOST_AUTHORS = 100;

/** Read a draft's answers, which the database types only as JSON. */
export function parseAnswers(answers: unknown): Record<string, string> {
	if (typeof answers !== 'object' || answers === null || Array.isArray(answers)) return {};
	const read: Record<string, string> = {};
	for (const [question, answer] of Object.entries(answers))
		if (typeof answer === 'string') read[question] = answer;
	return read;
}

/** Read a draft's authors, which the database types only as JSON. */
export function parsePeople(people: unknown): DraftPerson[] {
	if (!Array.isArray(people)) return [];
	const text = (value: unknown) => (typeof value === 'string' ? value : '');
	return people.flatMap((person: unknown) => {
		if (typeof person !== 'object' || person === null) return [];
		const scholar = 'scholar' in person ? text(person.scholar) : '';
		const payment = 'payment' in person ? person.payment : 0;
		return [
			{
				scholar: scholar === '' ? null : scholar,
				name: 'name' in person ? text(person.name) : '',
				email: 'email' in person ? text(person.email) : '',
				affiliation: 'affiliation' in person ? text(person.affiliation) : '',
				payment: typeof payment === 'number' ? payment : 0
			}
		];
	});
}

/** Read an author list a change to a paper's authors recorded, typed only as JSON. */
export function parseListed(people: unknown): ListedAuthor[] {
	if (!Array.isArray(people)) return [];
	return people.flatMap((person: unknown) => {
		const id =
			typeof person === 'object' &&
			person !== null &&
			'id' in person &&
			typeof person.id === 'string'
				? person.id
				: null;
		return parsePeople([person]).map(({ payment: _, ...rest }) => ({ ...rest, id }));
	});
}

/** Who a change adds and removes, by their entries on the paper. */
export function listChanges(previous: ListedAuthor[], people: ListedAuthor[]) {
	const has = (list: ListedAuthor[], person: ListedAuthor) =>
		list.some(
			(other) =>
				(person.id !== null && other.id === person.id) ||
				(person.scholar !== null && other.scholar === person.scholar)
		);
	return {
		added: people.filter((person) => !has(previous, person)),
		removed: previous.filter((person) => !has(people, person))
	};
}

/** What stops a new author list being proposed. `propose_author_change` decides; this says so
 * first. */
export type ListProblem = 'people' | 'duplicates' | 'tooMany' | 'unchanged' | 'reason';

export function listProblems(
	previous: ListedAuthor[],
	people: ListedAuthor[],
	reason: string
): ListProblem[] {
	const keys = people
		.map((person) => person.scholar ?? person.email.trim().toLowerCase())
		.filter((key) => key !== '');
	const as = (list: ListedAuthor[]) =>
		JSON.stringify(
			list.map((p) => [
				p.id,
				p.scholar,
				p.name.trim(),
				p.email.trim().toLowerCase(),
				p.affiliation.trim()
			])
		);
	const problems: [ListProblem, boolean][] = [
		[
			'people',
			people.some(
				(person) =>
					person.scholar === null &&
					// Someone whose details were erased stays as they are.
					!previous.some(
						(p) => p.id !== null && p.id === person.id && p.name === '' && person.name === ''
					) &&
					(person.name.trim() === '' || !validEmail(person.email))
			)
		],
		['duplicates', new Set(keys).size !== keys.length],
		['tooMany', people.length > MOST_AUTHORS],
		['unchanged', as(previous) === as(people)],
		['reason', reason.trim() === '' || reason.trim().length > 2000]
	];
	return problems.filter(([, is]) => is).map(([problem]) => problem);
}

/** Someone listed by their account. */
export function linkedPerson(scholar: ScholarID): DraftPerson {
	return { scholar, name: '', email: '', affiliation: '', payment: 0 };
}

/** The authors with what each will pay: all of it when only one has an account, and nothing
 * when the paper is free or they have no account. */
export function settledPeople(people: DraftPerson[], cost: number): DraftPerson[] {
	const payers = people.filter((person) => person.scholar !== null);
	return people.map((person) => ({
		...person,
		payment: cost === 0 || person.scholar === null ? 0 : payers.length === 1 ? cost : person.payment
	}));
}

/** What stops a draft being submitted, in the order the form asks. `submit_draft` decides; this
 * says so first. */
export type DraftProblem =
	| 'type'
	| 'title'
	| 'abstract'
	| 'people'
	| 'duplicates'
	| 'tooMany'
	| 'files'
	| 'reports'
	| 'questions'
	| 'payments'
	| 'tokens'
	| 'length';

export function draftProblems(
	fields: DraftFields,
	context: {
		questions: Pick<SubmissionQuestionRow, 'id' | 'kind' | 'options' | 'required'>[];
		kinds: Pick<FileKindRow, 'id' | 'required' | 'formats' | 'max_mb'>[];
		files: Pick<DraftFile, 'kind' | 'alternative' | 'format' | 'size' | 'acknowledged'>[];
		/** Whether the venue needs the reports on its PDFs to have been read. */
		reportsRead: boolean;
		cost: number;
		submitter: ScholarID;
		/** How many of the venue's tokens the submitter has. */
		balance: number;
	}
): DraftProblem[] {
	const people = settledPeople(fields.people, context.cost);
	const keys = people.map((person) => person.scholar ?? person.email.trim().toLowerCase());
	const named = keys.filter((key) => key !== '');
	const own = people.find((person) => person.scholar === context.submitter)?.payment ?? 0;
	const problems: [DraftProblem, boolean][] = [
		['type', fields.submissionType === null],
		['title', fields.title.trim() === ''],
		['abstract', fields.abstract.trim() === ''],
		[
			'people',
			people.some(
				(person) =>
					person.scholar === null && (person.name.trim() === '' || !validEmail(person.email))
			)
		],
		['duplicates', new Set(named).size !== named.length],
		['tooMany', people.length > MOST_AUTHORS],
		['files', !filesComplete(context.kinds, context.files)],
		[
			'reports',
			context.reportsRead &&
				context.files.some((file) => file.format === 'pdf' && !file.acknowledged)
		],
		[
			'questions',
			context.questions.some(
				(question) => question.required && !answered(question, fields.answers[question.id])
			)
		],
		['payments', people.reduce((sum, person) => sum + person.payment, 0) !== context.cost],
		['tokens', own > context.balance],
		['length', !withinLimits(fields)]
	];
	return problems.filter(([, wrong]) => wrong).map(([problem]) => problem);
}

/** What an author can change in a paper its editor returned. */
export type Corrections = Pick<
	DraftFields,
	'title' | 'abstract' | 'expertise' | 'note' | 'answers'
>;

/** What stops a returned paper being saved, or sent back. The database decides: `save_corrections`
 * and `send_back`. */
export type CorrectionProblem = Extract<
	DraftProblem,
	'title' | 'abstract' | 'files' | 'questions' | 'length'
>;

export function correctionProblems(
	fields: Corrections,
	context: {
		questions: Pick<SubmissionQuestionRow, 'id' | 'kind' | 'options' | 'required'>[];
		kinds: Pick<FileKindRow, 'id' | 'required'>[];
		files: { kind: string; alternative: boolean }[];
	}
): CorrectionProblem[] {
	const problems: [CorrectionProblem, boolean][] = [
		['title', fields.title.trim() === ''],
		['abstract', fields.abstract.trim() === ''],
		[
			'files',
			context.kinds.some(
				(kind) =>
					kind.required && !context.files.some((file) => file.kind === kind.id && !file.alternative)
			)
		],
		[
			'questions',
			context.questions.some(
				(question) => question.required && !answered(question, fields.answers[question.id])
			)
		],
		['length', !withinLimits({ ...fields, submissionType: null, previous: null, people: [] })]
	];
	return problems.filter(([, wrong]) => wrong).map(([problem]) => problem);
}

export function draftFields(draft: DraftRow): DraftFields {
	return {
		title: draft.title,
		abstract: draft.abstract,
		expertise: draft.expertise,
		note: draft.note,
		submissionType: draft.submission_type,
		previous: draft.previous,
		answers: parseAnswers(draft.answers),
		people: parsePeople(draft.people)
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
			Object.entries(answers).sort(([x], [y]) => (x < y ? -1 : 1)),
			rest.people.map((p) => [p.scholar, p.name, p.email, p.affiliation, p.payment])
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
		Object.values(fields.answers).every((answer) => answer.length <= DRAFT_LIMITS.answer) &&
		fields.people.every(
			(person) =>
				person.name.length <= DRAFT_LIMITS.name &&
				person.email.length <= DRAFT_LIMITS.email &&
				person.affiliation.length <= DRAFT_LIMITS.affiliation
		)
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
