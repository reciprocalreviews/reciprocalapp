import { describe, expect, test } from 'vitest';
import {
	answersGiven,
	awaitsAnswer,
	goodReviewMessage,
	parseForm,
	parseReviewAnswers,
	parseReviewVersion,
	reviewProblems,
	sameAnswers,
	type FormQuestion
} from './review';

const ask = (id: string, more: Partial<FormQuestion> = {}): FormQuestion => ({
	id,
	kind: 'text',
	prompt: `Question ${id}`,
	help: '',
	options: [],
	required: true,
	word_limit: null,
	audience: 'editors',
	...more
});

describe('parseForm', () => {
	test('reads the questions a review was started with', () => {
		const form = [
			ask('a', { word_limit: 5 }),
			ask('b', { kind: 'scale', options: ['Low', 'High'], required: false, audience: 'authors' })
		];
		expect(parseForm(JSON.parse(JSON.stringify(form)))).toEqual(form);
	});
	test('drops what is not a question', () => {
		expect(parseForm(null)).toEqual([]);
		expect(parseForm({ a: 1 })).toEqual([]);
		expect(
			parseForm([
				null,
				'x',
				{ id: 'a' },
				{ ...ask('b'), kind: 'number' },
				{ ...ask('c'), audience: 'everyone' },
				{ ...ask('d'), id: 4 }
			])
		).toEqual([]);
	});
});

test('parseReviewAnswers reads answers and drops anything malformed', () => {
	const answer = {
		question: 'a',
		kind: 'text',
		prompt: 'Why?',
		audience: 'authors',
		answer: 'So.'
	};
	expect(
		parseReviewAnswers([answer, { ...answer, answer: 3 }, { ...answer, audience: 'all' }, null])
	).toEqual([answer]);
	expect(parseReviewAnswers(null)).toEqual([]);
});

test('a review waits for an answer until it is accepted or withheld', () => {
	expect(
		([null, 'returned', 'accepted', 'withheld'] as const).map((outcome) =>
			awaitsAnswer({ outcome })
		)
	).toEqual([true, true, false, false]);
});

test('a message to a reviewer says something, within reason', () => {
	expect(goodReviewMessage(' \n')).toBe(false);
	expect(goodReviewMessage('More detail, please.')).toBe(true);
	expect(goodReviewMessage('a'.repeat(20001))).toBe(false);
});

test('parseReviewVersion reads how a version was answered and drops anything malformed', () => {
	const decision = {
		outcome: 'withheld',
		message: 'No.',
		paid: false,
		decider: null,
		decided_at: '2027-01-02'
	};
	const row = { version: 2, submitted_at: '2027-01-01', answers: [] };
	expect(
		parseReviewVersion({
			...row,
			decisions: [decision, { ...decision, outcome: 'lost' }, { ...decision, message: 1 }, null]
		})
	).toEqual({ ...row, decisions: [decision] });
	expect(parseReviewVersion({ ...row, decisions: null }).decisions).toEqual([]);
});

test('answersGiven sends only what was answered, trimmed, in the order asked', () => {
	const form = [ask('a'), ask('b'), ask('c')];
	expect(
		answersGiven(form, { c: ' last ', a: 'first', b: ' \n ', gone: 'x' }).map((a) => a.answer)
	).toEqual(['first', 'last']);
});

test('sameAnswers notices an answer changed, added or taken back', () => {
	const form = [ask('a'), ask('b')];
	const given = answersGiven(form, { a: '1', b: '2' });
	expect(sameAnswers(given, answersGiven(form, { a: '1 ', b: '2' }))).toBe(true);
	expect(sameAnswers(given, answersGiven(form, { a: '1', b: '3' }))).toBe(false);
	expect(sameAnswers(given, answersGiven(form, { a: '1' }))).toBe(false);
	expect(sameAnswers(answersGiven(form, { a: '1' }), answersGiven(form, { b: '1' }))).toBe(false);
});

describe('reviewProblems', () => {
	const problems = (question: FormQuestion, answer?: string) =>
		reviewProblems([question], answer === undefined ? {} : { a: answer }).map((p) => p.problem);
	test('a required question needs an answer, and an optional one does not', () => {
		expect(problems(ask('a'))).toEqual(['unanswered']);
		expect(problems(ask('a'), '  ')).toEqual(['unanswered']);
		expect(problems(ask('a', { required: false }))).toEqual([]);
		expect(problems(ask('a'), 'Yes.')).toEqual([]);
	});
	test('a word limit counts words, not marks', () => {
		const limited = ask('a', { word_limit: 2 });
		expect(problems(limited, '- two words')).toEqual([]);
		expect(problems(limited, 'now three words')).toEqual(['tooLong']);
	});
	test('a choice has to be one of them', () => {
		const choice = ask('a', { kind: 'choice', options: ['Yes', 'No'] });
		expect(problems(choice, 'No')).toEqual([]);
		expect(problems(choice, 'Maybe')).toEqual(['notAChoice']);
	});
});
