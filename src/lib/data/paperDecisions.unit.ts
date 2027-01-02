import { describe, expect, test } from 'vitest';
import {
	closingChoices,
	goodLetter,
	letterFor,
	parseAuthorReviews,
	parseDecisionPreview,
	parsePaperDecision
} from './paperDecisions';

const answer = { question: 'q', kind: 'text', prompt: 'Why?', audience: 'authors', answer: 'So' };
const review = {
	label_set: 'animals',
	label_item: 3,
	role_name: 'Reviewer',
	hidden: true,
	scholar: null,
	answers: [answer]
};

describe('reviews as authors read them', () => {
	test('are read as the database gives them', () => {
		expect(parseAuthorReviews([review])).toEqual([review]);
		expect(parseAuthorReviews([{ ...review, hidden: false, scholar: 'them' }])).toEqual([
			{ ...review, hidden: false, scholar: 'them' }
		]);
	});
	test('are hidden unless the database clearly says otherwise', () => {
		const { hidden: _, ...unsaid } = review;
		expect(parseAuthorReviews([unsaid])[0].hidden).toBe(true);
		expect(parseAuthorReviews([{ ...review, hidden: 'no' }])[0].hidden).toBe(true);
	});
	test('leave out anything else', () => {
		expect(parseAuthorReviews(null)).toEqual([]);
		expect(parseAuthorReviews(['x', null, {}, { role_name: 1, answers: [] }])).toEqual([]);
		expect(parseAuthorReviews([{ ...review, label_set: 'planets', label_item: 'x' }])).toEqual([
			{ ...review, label_set: null, label_item: null }
		]);
	});
});

test('a preview mentions only what is unusual, in order', () => {
	const shown = { versions: ['v'], reviews: [review], improving: 1, reviewers: 2 };
	const row = { ...shown, work: [], editor_pay: 3 };
	expect(
		parseDecisionPreview({ ...row, warnings: { messages: 2, too_few: 1, invited: 0, other: 4 } })
	).toEqual({
		...shown,
		work: [],
		editorPay: 3,
		warnings: [
			{ warning: 'too_few', count: 1 },
			{ warning: 'messages', count: 2 }
		]
	});
	expect(parseDecisionPreview({ ...row, warnings: null }).warnings).toEqual([]);
});

test('a decision without reviews differs from one with none', () => {
	const row = {
		id: 1,
		outcome: 'accept' as const,
		name: 'Accept',
		letter: 'Yes',
		reason: '',
		revision_type: '',
		revision_cost: 0,
		due_at: '',
		decider: '',
		released_at: ''
	};
	expect(parsePaperDecision({ ...row, reviews: null }).reviews).toBeNull();
	expect(parsePaperDecision({ ...row, reviews: [] }).reviews).toEqual([]);
});

const waiting = {
	assignment: 'a',
	scholar: 's',
	role_name: 'Reviewer',
	work: 'review' as const,
	amount: 5
};
const other = { ...waiting, assignment: 'b', work: null, amount: null };

test('work in a preview is read as the database gives it, and anything else is left out', () => {
	const row = {
		versions: [],
		reviews: [],
		improving: 0,
		reviewers: 0,
		warnings: {},
		editor_pay: 0
	};
	expect(
		parseDecisionPreview({ ...row, work: [waiting, other, null, { assignment: 1 }] }).work
	).toEqual([waiting, other]);
	expect(
		parseDecisionPreview({ ...row, work: [{ ...waiting, work: 'x', amount: '5' }] }).work
	).toEqual([{ ...waiting, work: null, amount: null }]);
	expect(parseDecisionPreview({ ...row, work: null }).work).toEqual([]);
});

test('closing out pays for what a decision accepts, and asks about the rest', () => {
	const work = [waiting, other];
	expect(closingChoices(work, {})).toEqual({ pay: [waiting], remove: [], undecided: [other] });
	expect(closingChoices(work, { b: 'pay' })).toEqual({ pay: work, remove: [], undecided: [] });
	// What was accepted can't be taken off the paper.
	expect(closingChoices(work, { a: 'remove', b: 'remove' })).toEqual({
		pay: [waiting],
		remove: [other],
		undecided: []
	});
});

test('a letter needs words, and has a limit', () => {
	expect(goodLetter(' \n ')).toBe(false);
	expect(goodLetter('Dear authors')).toBe(true);
	expect(goodLetter('x'.repeat(20001))).toBe(false);
});

test("choosing a decision starts its letter, and never replaces someone's own words", () => {
	const all = [{ letter: 'Yes' }, { letter: 'No' }, { letter: '' }];
	expect(letterFor('', all[0], all)).toBe('Yes');
	expect(letterFor('Yes', all[1], all)).toBe('No');
	expect(letterFor('Yes, but', all[1], all)).toBe('Yes, but');
	expect(letterFor('Yes', undefined, all)).toBe('Yes');
});
