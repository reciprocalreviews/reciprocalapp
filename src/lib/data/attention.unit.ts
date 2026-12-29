import { describe, expect, test } from 'vitest';
import en from '../../../static/locales/en.json';
import type { AttentionRow } from '../../data/types';
import type { LocaleText } from '../locales/Locale';
import { describeNeed, NEEDS, needsByPaper } from './attention';

const l: Pick<LocaleText, 'view'> = en;
const row = (submission: string, need: string, count = 1): AttentionRow => ({
	submission,
	title: 'A paper',
	venue: 'v',
	need,
	role: 'r',
	role_name: '$& Reviewer',
	count
});

describe('what papers need', () => {
	test.each(NEEDS)('%s is said in words, with nothing left to fill in', (need) => {
		const said = describeNeed(row('a', need, 2), { ...en, ...l });
		expect(said).not.toBe('');
		expect(said).not.toMatch(/[{}]/);
	});
	test('a role is named as it is written', () => {
		expect(describeNeed(row('a', 'past_due', 2), en)).toBe('$& Reviewer: 2 past due');
	});
	test('something unknown says nothing', () => {
		expect(describeNeed(row('a', 'other'), en)).toBe('');
	});
	test('needs are grouped by paper, in order', () => {
		const papers = needsByPaper([row('a', 'more_time'), row('b', 'check'), row('a', 'past_due')]);
		expect([...papers].map(([id, rows]) => [id, rows.map((r) => r.need)])).toEqual([
			['a', ['more_time', 'past_due']],
			['b', ['check']]
		]);
	});
});
