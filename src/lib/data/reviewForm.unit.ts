import type { ReviewQuestionRow } from '#data/types.js';
import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import {
	asButtons,
	countWords,
	formFor,
	parseOptions,
	parseWordLimit,
	REVIEW_LIMITS,
	starterForm,
	toggleType,
	validOptions,
	validPrompt
} from './reviewForm';

const question = (change: Partial<ReviewQuestionRow>): ReviewQuestionRow => ({
	id: 'q',
	venueid: 'v',
	roleid: 'r',
	kind: 'text',
	prompt: 'Why?',
	help: '',
	options: [],
	required: true,
	word_limit: null,
	audience: 'editors',
	submission_types: [],
	rank: 0,
	created_at: '2026-12-30T00:00:00Z',
	...change
});

describe('how a question is shown', () => {
	const options = (count: number) => Array.from({ length: count }, (_, i) => `${i}`);
	it('shows a scale and a short choice as buttons, and a longer choice as a menu', () => {
		expect(asButtons({ kind: 'choice', options: ['Yes', 'No'] })).toBe(true);
		expect(asButtons({ kind: 'choice', options: options(5) })).toBe(true);
		expect(asButtons({ kind: 'choice', options: options(6) })).toBe(false);
		expect(asButtons({ kind: 'scale', options: options(10) })).toBe(true);
	});
});

describe('validOptions', () => {
	it('takes labels in the order they were given', () => {
		expect(parseOptions(' Major concerns \n\nMinor concerns\nNone')).toEqual([
			'Major concerns',
			'Minor concerns',
			'None'
		]);
	});

	it('needs at least two', () => {
		expect(validOptions('scale', 'Only one')).toBe(false);
		expect(validOptions('scale', 'Weak\nStrong')).toBe(true);
	});

	it('allows a scale ten ranks and a choice fifty', () => {
		const list = (n: number) => Array.from({ length: n }, (_, i) => `Rank ${i}`).join('\n');
		expect(validOptions('scale', list(10))).toBe(true);
		expect(validOptions('scale', list(11))).toBe(false);
		expect(validOptions('choice', list(50))).toBe(true);
		expect(validOptions('choice', list(51))).toBe(false);
	});

	it('refuses a repeated label rather than dropping a rank', () => {
		expect(validOptions('scale', 'Weak\nStrong\nweak')).toBe(false);
	});
});

describe('validPrompt', () => {
	it('needs something, but not too much', () => {
		expect(validPrompt('  ')).toBe(false);
		expect(validPrompt('Why?')).toBe(true);
		expect(validPrompt('a'.repeat(REVIEW_LIMITS.prompt + 1))).toBe(false);
	});
});

describe('parseWordLimit', () => {
	it('reads none, a number, or nonsense', () => {
		expect(parseWordLimit(' ')).toBeNull();
		expect(parseWordLimit(' 300 ')).toBe(300);
		for (const text of ['0', '-5', '1.5', 'many', '20001']) {
			expect(parseWordLimit(text)).toBeUndefined();
		}
	});
});

describe('countWords', () => {
	it('counts words, not marks', () => {
		expect(countWords('')).toBe(0);
		expect(countWords('- one\n- *two*\n\n---\n> three-four')).toBe(3);
		expect(countWords('Größe 42 é')).toBe(3);
	});
});

describe('formFor', () => {
	it('leaves out questions about other types, in order', () => {
		const questions = [
			question({ id: 'c', rank: 2, submission_types: ['paper', 'note'] }),
			question({ id: 'b', rank: 1, submission_types: ['revision'] }),
			question({ id: 'a', rank: 0 })
		];
		expect(formFor(questions, 'paper').map(({ id }) => id)).toEqual(['a', 'c']);
		expect(formFor(questions, 'revision').map(({ id }) => id)).toEqual(['a', 'b']);
	});
});

describe('toggleType', () => {
	const all = ['paper', 'revision', 'note'];

	it('starts from every type when none are named', () => {
		expect(toggleType([], 'note', all)).toEqual(['paper', 'revision']);
	});

	it('goes back to naming none once they are all ticked', () => {
		expect(toggleType(['paper', 'revision'], 'note', all)).toEqual([]);
	});

	it('never leaves a question asked about nothing', () => {
		expect(toggleType(['paper'], 'paper', all)).toBeUndefined();
	});
});

describe('starterForm', () => {
	it('could be saved as it is, and has no scale', () => {
		const form = starterForm(JSON.parse(readFileSync('static/locales/en.json', 'utf8')));
		expect(form.map(({ audience }) => audience)).toEqual([
			'authors',
			'authors',
			'authors',
			'editors'
		]);
		for (const { kind, prompt, help } of form) {
			expect(kind).toBe('text');
			expect(validPrompt(prompt)).toBe(true);
			expect(help.length).toBeLessThanOrEqual(REVIEW_LIMITS.help);
		}
	});
});
