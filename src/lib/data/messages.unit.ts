import { describe, expect, test } from 'vitest';
import en from '../../../static/locales/en.json';
import type { LocaleText } from '../locales/Locale';
import { conversationAudience, conversationName } from './messages';

const l: Pick<LocaleText, 'page' | 'view'> = en;
const locale = { ...en, ...l };
const theirs = {
	kind: 'private',
	side: 'editor',
	role_name: 'Reviewer',
	label_set: 'animals',
	label_item: 1
} as const;

describe('conversations', () => {
	test('are named by whom they are with', () => {
		expect(conversationName(locale, theirs)).toBe(
			`Reviewer ${en.view.betweenReviewers.names.animals[0]}`
		);
		expect(conversationName(locale, { ...theirs, side: 'reviewer' })).toBe('You and the editors');
		expect(
			conversationName(locale, { ...theirs, kind: 'editors', role_name: null, label_set: null })
		).toBe('Among the editors');
		expect(conversationName(locale, { ...theirs, kind: 'authors', side: 'author' })).toBe(
			'You and the editors'
		);
		expect(conversationName(locale, { ...theirs, kind: 'authors' })).toBe('With the authors');
	});
	test('say who can read them, with nothing left to fill in', () => {
		for (const conversation of [
			theirs,
			{ ...theirs, side: 'reviewer' as const },
			{ ...theirs, kind: 'editors' as const },
			{ ...theirs, kind: 'authors' as const },
			{ ...theirs, kind: 'authors' as const, side: 'author' as const }
		])
			expect(conversationAudience(locale, conversation)).not.toMatch(/[{}]/);
	});
	test('never tell a reviewer their own label', () => {
		expect(conversationAudience(locale, { ...theirs, side: 'reviewer' })).not.toContain(
			en.view.betweenReviewers.names.animals[0]
		);
	});
});
