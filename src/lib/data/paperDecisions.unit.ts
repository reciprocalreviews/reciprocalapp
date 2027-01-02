import { describe, expect, test } from 'vitest';
import {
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
	const row = { versions: ['v'], reviews: [review], improving: 1, reviewers: 2 };
	expect(
		parseDecisionPreview({ ...row, warnings: { messages: 2, too_few: 1, invited: 0, other: 4 } })
	).toEqual({
		...row,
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
		revision_type: '',
		revision_cost: 0,
		due_at: '',
		decider: '',
		released_at: ''
	};
	expect(parsePaperDecision({ ...row, reviews: null }).reviews).toBeNull();
	expect(parsePaperDecision({ ...row, reviews: [] }).reviews).toEqual([]);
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
