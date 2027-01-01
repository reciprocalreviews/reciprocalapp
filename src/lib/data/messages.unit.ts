import { describe, expect, test } from 'vitest';
import en from '../../../static/locales/en.json';
import type { LocaleText } from '../locales/Locale';
import { conversationAudience, conversationName, withRevisions } from './messages';

const l: Pick<LocaleText, 'page' | 'view'> = en;
const locale = { ...en, ...l };
const theirs = {
	kind: 'private',
	side: 'editor',
	role_name: 'Reviewer',
	label_set: 'animals',
	label_item: 1,
	named: false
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
		expect(conversationName(locale, { ...theirs, kind: 'reviewers' })).toBe('Among the reviewers');
	});
	test('say who can read them, with nothing left to fill in', () => {
		for (const conversation of [
			theirs,
			{ ...theirs, side: 'reviewer' as const },
			{ ...theirs, kind: 'editors' as const },
			{ ...theirs, kind: 'authors' as const },
			{ ...theirs, kind: 'authors' as const, side: 'author' as const },
			{ ...theirs, kind: 'reviewers' as const },
			{ ...theirs, kind: 'reviewers' as const, side: 'reviewer' as const },
			{ ...theirs, kind: 'reviewers' as const, side: 'reviewer' as const, named: true }
		])
			expect(conversationAudience(locale, conversation)).not.toMatch(/[{}]/);
	});
	test('tell a reviewer in a discussion what the others know them by', () => {
		const discussed = { ...theirs, kind: 'reviewers', side: 'reviewer' } as const;
		const label = `Reviewer ${en.view.betweenReviewers.names.animals[0]}`;
		expect(conversationAudience(locale, discussed)).toContain(`${label}**, not by name`);
		expect(conversationAudience(locale, { ...discussed, named: true })).toContain('see your name');
	});
	test('show revised reviews among the messages, in the order things happened', () => {
		const revision = {
			review: 'r',
			version: 2,
			mine: false,
			writer: null,
			role_name: 'Reviewer',
			label_set: 'animals' as const,
			label_item: 1,
			submitted_at: '2027-01-01T10:00:00.5+00:00'
		};
		const said = ['2027-01-01T10:00:00+00:00', '2027-01-01T10:00:01Z'].map((created_at) => ({
			created_at
		}));
		expect(
			withRevisions(said, [revision]).map(({ message, revision }) =>
				message ? message.created_at : revision.review
			)
		).toEqual([said[0].created_at, 'r', said[1].created_at]);
	});
	test('never tell a reviewer in a private one their own label', () => {
		expect(conversationAudience(locale, { ...theirs, side: 'reviewer' })).not.toContain(
			en.view.betweenReviewers.names.animals[0]
		);
	});
});
