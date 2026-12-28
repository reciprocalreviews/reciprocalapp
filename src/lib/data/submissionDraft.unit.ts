import type { DraftFile } from '#data/types.js';
import { describe, expect, test } from 'vitest';
import {
	correctionProblems,
	AGREED,
	answered,
	draftProblems,
	listChanges,
	listProblems,
	parseListed,
	parseAnswers,
	parseChoices,
	parsePeople,
	sameDraft,
	settledPeople,
	validChoices,
	withinLimits,
	type DraftFields,
	type DraftPerson
} from './submissionDraft';

const fields: DraftFields = {
	title: 'T',
	abstract: 'A',
	expertise: '',
	note: '',
	submissionType: null,
	previous: null,
	answers: { a: '1', b: '2' },
	people: []
};

const person = (scholar: string | null, payment = 0, email = ''): DraftPerson => ({
	scholar,
	name: scholar === null ? 'Someone' : '',
	email,
	affiliation: '',
	payment
});

test('answers are read from JSON, dropping anything that is not text', () => {
	expect(parseAnswers({ a: 'x', b: 3, c: null })).toEqual({ a: 'x' });
	expect(parseAnswers(['x'])).toEqual({});
	expect(parseAnswers(null)).toEqual({});
});

test('two drafts are the same whatever order their answers are in', () => {
	expect(sameDraft(fields, { ...fields, answers: { b: '2', a: '1' } })).toBe(true);
	expect(sameDraft(fields, { ...fields, answers: { a: '1' } })).toBe(false);
	expect(sameDraft(fields, { ...fields, title: 'U' })).toBe(false);
});

test('text past what the database holds is not within limits', () => {
	expect(withinLimits(fields)).toBe(true);
	expect(withinLimits({ ...fields, abstract: 'a'.repeat(10001) })).toBe(false);
	expect(withinLimits({ ...fields, answers: { a: 'a'.repeat(5001) } })).toBe(false);
});

test('choices are one per line, trimmed, without blanks or repeats', () => {
	expect(parseChoices(' A \n\nB\nA\n')).toEqual(['A', 'B']);
	expect(validChoices('A\nB')).toBe(true);
	expect(validChoices('A\nA')).toBe(false);
	expect(validChoices('')).toBe(false);
});

describe('answered', () => {
	test('a written answer needs words', () => {
		expect(answered({ kind: 'text', options: [] }, ' ')).toBe(false);
		expect(answered({ kind: 'text', options: [] }, 'yes')).toBe(true);
	});
	test('a choice must still be offered', () => {
		expect(answered({ kind: 'choice', options: ['A', 'B'] }, 'A')).toBe(true);
		expect(answered({ kind: 'choice', options: ['B', 'C'] }, 'A')).toBe(false);
	});
	test('a statement must be agreed to', () => {
		expect(answered({ kind: 'statement', options: [] }, AGREED)).toBe(true);
		expect(answered({ kind: 'statement', options: [] }, undefined)).toBe(false);
	});
});

test('authors are read from JSON, whatever is missing', () => {
	expect(parsePeople(null)).toEqual([]);
	expect(parsePeople([{ scholar: 'a', payment: 2 }, 'x', { name: 'B', email: 'b@c.de' }])).toEqual([
		{ scholar: 'a', name: '', email: '', affiliation: '', payment: 2 },
		{ scholar: null, name: 'B', email: 'b@c.de', affiliation: '', payment: 0 }
	]);
});

test('the order and shares of authors are part of a draft', () => {
	const a = person('a', 1);
	const b = person('b', 2);
	expect(sameDraft({ ...fields, people: [a, b] }, { ...fields, people: [a, b] })).toBe(true);
	expect(sameDraft({ ...fields, people: [a, b] }, { ...fields, people: [b, a] })).toBe(false);
	expect(sameDraft({ ...fields, people: [a] }, { ...fields, people: [person('a', 3)] })).toBe(
		false
	);
});

describe('settledPeople', () => {
	const shares = (people: DraftPerson[], cost: number) =>
		settledPeople(people, cost).map((p) => p.payment);
	test('the only author with an account pays it all', () => {
		expect(shares([person('a'), person(null)], 5)).toEqual([5, 0]);
	});
	test('authors with accounts pay what they were given', () => {
		expect(shares([person('a', 3), person('b', 2)], 5)).toEqual([3, 2]);
	});
	test('nobody pays for a free paper, or without an account', () => {
		expect(shares([person('a', 3), person('b', 2)], 0)).toEqual([0, 0]);
		expect(shares([person('a', 3), person('b', 2), person(null, 4)], 5)).toEqual([3, 2, 0]);
	});
});

describe('correctionProblems', () => {
	const written = { title: 'T', abstract: 'A', expertise: '', note: '', answers: {} };
	const context = {
		questions: [{ id: 'q', kind: 'text' as const, options: [], required: true }],
		kinds: [{ id: 'k', required: true }],
		files: [{ kind: 'k', alternative: false }]
	};
	test('a complete paper has none', () => {
		expect(correctionProblems({ ...written, answers: { q: 'yes' } }, context)).toEqual([]);
	});
	test('it names each thing that is missing', () => {
		expect(
			correctionProblems(
				{ ...written, title: ' ', abstract: '', note: 'x'.repeat(5001) },
				// An accessible version doesn't stand in for the file itself.
				{ ...context, files: [{ kind: 'k', alternative: true }] }
			)
		).toEqual(['title', 'abstract', 'files', 'questions', 'length']);
	});
});

describe('draftProblems', () => {
	const complete: DraftFields = {
		...fields,
		submissionType: 't',
		people: [person('me', 3), person('you', 2), person(null, 0, 'x@y.zz')]
	};
	const context = {
		questions: [],
		kinds: [],
		files: [],
		reportsRead: false,
		cost: 5,
		submitter: 'me',
		balance: 3
	};
	test('a complete draft has none', () => {
		expect(draftProblems(complete, context)).toEqual([]);
	});
	test('it names each thing that is missing', () => {
		expect(
			draftProblems(
				{
					...complete,
					title: ' ',
					abstract: '',
					submissionType: null,
					people: [person('me', 4), person(null, 0, 'nobody')]
				},
				{
					...context,
					balance: 4,
					kinds: [{ id: 'k', required: true, formats: ['pdf'], max_mb: 1 }],
					questions: [{ id: 'q', kind: 'text', options: [], required: true }]
				}
			)
		).toEqual(['type', 'title', 'abstract', 'people', 'files', 'questions', 'tokens']);
	});
	test('reports on PDFs have to be read only where a venue asks', () => {
		const file: Pick<DraftFile, 'kind' | 'alternative' | 'format' | 'size' | 'acknowledged'> = {
			kind: 'k',
			alternative: false,
			format: 'pdf',
			size: 9,
			acknowledged: false
		};
		const data = { ...file, kind: 'z', format: 'zip' as const };
		const asks = { ...context, reportsRead: true };
		expect(draftProblems(complete, { ...context, files: [file, data] })).toEqual([]);
		expect(draftProblems(complete, { ...asks, files: [file, data] })).toEqual(['reports']);
		const read = { ...file, acknowledged: true };
		expect(draftProblems(complete, { ...asks, files: [read, data] })).toEqual([]);
	});
	test('the same person twice, by account or by address', () => {
		const twice = [person('me', 5), person('me')];
		expect(draftProblems({ ...complete, people: twice }, { ...context, balance: 9 })).toEqual([
			'duplicates'
		]);
		const addresses = [person('me'), person(null, 0, 'x@y.zz'), person(null, 0, 'X@y.zz ')];
		expect(draftProblems({ ...complete, people: addresses }, { ...context, balance: 9 })).toEqual([
			'duplicates'
		]);
	});
	test('shares must add up, and the submitter must have theirs', () => {
		const people = [person('me', 4), person('you', 2)];
		expect(draftProblems({ ...complete, people }, context)).toEqual(['payments', 'tokens']);
	});
	test('there is a most it can list', () => {
		const crowd = Array.from({ length: 98 }, (_, i) => person(null, 0, `${i}@y.zz`));
		const people = [person('me', 3), person('you', 2), ...crowd];
		expect(draftProblems({ ...complete, people }, context)).toEqual([]);
		const more = [...people, person(null, 0, 'x@y.zz')];
		expect(draftProblems({ ...complete, people: more }, context)).toEqual(['tooMany']);
	});
	test('an optional question may be left', () => {
		const questions = [{ id: 'q', kind: 'text' as const, options: [], required: false }];
		expect(draftProblems(complete, { ...context, questions })).toEqual([]);
	});
});

describe('changing the authors of a submitted paper', () => {
	const listed = parseListed([
		{ id: 'p1', scholar: 'ana', name: '', email: null, affiliation: '' },
		{ id: 'p2', scholar: null, name: 'Ben', email: 'ben@else.example', affiliation: 'Lab' },
		{ id: 'p3', scholar: null, name: '', email: null, affiliation: '' }
	]);
	const [ana, ben, erased] = listed;
	const added = { id: null, scholar: null, name: 'Cy', email: 'cy@else.example', affiliation: '' };

	test('reads a recorded list', () => {
		expect(ben).toEqual({
			id: 'p2',
			scholar: null,
			name: 'Ben',
			email: 'ben@else.example',
			affiliation: 'Lab'
		});
		expect(parseListed('nonsense')).toEqual([]);
	});
	test('needs a change and a reason', () => {
		expect(listProblems(listed, listed, '')).toEqual(['unchanged', 'reason']);
		expect(listProblems(listed, [ben, ana, erased], 'Order of work')).toEqual([]);
	});
	test('lets an erased author stay, but not a new one without details', () => {
		expect(listProblems(listed, [ana, erased], 'x')).toEqual([]);
		expect(listProblems(listed, [...listed, { ...added, name: '' }], 'x')).toEqual(['people']);
	});
	test('finds the same address twice', () => {
		expect(listProblems(listed, [...listed, { ...added, email: 'BEN@else.example' }], 'x')).toEqual(
			['duplicates']
		);
	});
	test('says who is added and removed, however they are known', () => {
		expect(listChanges(listed, [added, ana])).toEqual({ added: [added], removed: [ben, erased] });
		// Ben joined with an account while the request waited.
		const joined = { ...ben, scholar: 'ben', name: '', email: '' };
		expect(listChanges(listed, [ana, joined, erased])).toEqual({ added: [], removed: [] });
	});
});
