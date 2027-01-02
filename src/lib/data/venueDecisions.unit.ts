import type { VenueDecisionRow } from '#data/types.js';
import { describe, expect, it } from 'vitest';
import { choices, parseDueDays, usable, validDecisionName } from './venueDecisions';

const decision = (change: Partial<VenueDecisionRow>): VenueDecisionRow => ({
	id: 'd',
	venueid: 'v',
	outcome: 'accept',
	name: 'Accept',
	letter: '',
	revision_type: null,
	due_days: null,
	rank: 0,
	created_at: '',
	...change
});

describe('choices', () => {
	it('are in order, without rejecting before review', () => {
		const names = choices([
			decision({ name: 'Reject', outcome: 'reject', rank: 2 }),
			decision({ name: 'Rejected without review', outcome: 'desk_reject', rank: null }),
			decision({ name: 'Accept', rank: 0 })
		]).map(({ name }) => name);
		expect(names).toEqual(['Accept', 'Reject']);
	});
});

describe('validDecisionName', () => {
	it('needs 1 to 100 characters', () => {
		expect(validDecisionName(' ', [])).toBe(false);
		expect(validDecisionName('a'.repeat(100), [])).toBe(true);
		expect(validDecisionName('a'.repeat(101), [])).toBe(false);
	});

	it('is different from the others, whatever its case or spacing', () => {
		expect(validDecisionName(' accept ', [decision({})])).toBe(false);
		expect(validDecisionName('Accept with changes', [decision({})])).toBe(true);
	});
});

describe('parseDueDays', () => {
	it('reads whole days, or none', () => {
		expect(parseDueDays(' 30 ')).toBe(30);
		expect(parseDueDays('')).toBeNull();
	});

	it('refuses what a decision could not have', () => {
		for (const text of ['0', '731', '1.5', '-3', 'soon'])
			expect(parseDueDays(text)).toBeUndefined();
	});
});

describe('usable', () => {
	it('is false only of a request to revise that names no type', () => {
		expect(usable(decision({}))).toBe(true);
		expect(usable(decision({ outcome: 'revise' }))).toBe(false);
		expect(usable(decision({ outcome: 'revise', revision_type: 't' }))).toBe(true);
	});
});
