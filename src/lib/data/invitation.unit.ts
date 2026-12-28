import { describe, expect, test } from 'vitest';
import { dayIn, endOfDay, isPast, showDay, validDueDay } from './invitation';

// Late in the evening UTC, when it's already tomorrow in some places and still today in others.
const now = new Date('2026-12-28T23:30:00Z');

describe('due dates', () => {
	test('count days in UTC', () => {
		expect(dayIn(0, now)).toBe('2026-12-28');
		expect(dayIn(28, now)).toBe('2027-01-25');
	});

	test('last through the day chosen, and show as that day', () => {
		expect(endOfDay('2027-01-25')).toBe('2027-01-25T23:59:59.000Z');
		expect(showDay(endOfDay('2027-01-25'), 'en-US')).toBe('Jan 25, 2027');
	});

	test('pass once their day has ended', () => {
		expect(isPast(endOfDay('2026-12-27'), now)).toBe(true);
		expect(isPast(endOfDay('2026-12-28'), now)).toBe(false);
	});

	test.each([
		['2026-12-28', false],
		['2026-12-29', true],
		['2027-12-28', true],
		['2027-12-29', false],
		['', false],
		['soon', false]
	])('%s can be chosen: %s', (day, expected) => {
		expect(validDueDay(day, now)).toBe(expected);
	});
});
