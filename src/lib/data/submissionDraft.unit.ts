import { describe, expect, test } from 'vitest';
import {
	AGREED,
	answered,
	parseAnswers,
	parseChoices,
	sameDraft,
	validChoices,
	withinLimits,
	type DraftFields
} from './submissionDraft';

const fields: DraftFields = {
	title: 'T',
	abstract: 'A',
	expertise: '',
	note: '',
	submissionType: null,
	previous: null,
	answers: { a: '1', b: '2' }
};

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
