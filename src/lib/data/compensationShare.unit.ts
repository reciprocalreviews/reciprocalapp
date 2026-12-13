import { describe, expect, test } from 'vitest';
import { newShare, shareOf, type Holder } from './compensationShare';

function holder(id: string, minute: number, approved = true, role = 'guest'): Holder {
	return { id, created_at: `2026-12-01T00:0${minute}:00Z`, approved, role };
}

describe('shareOf', () => {
	const two = [holder('b', 2), holder('a', 1)];

	test('5 between two pays 3 to the holder the coin toss (the lower id) favors, and 2 to the other', () => {
		expect(shareOf(5, true, two, 'a')).toBe(3);
		expect(shareOf(5, true, two, 'b')).toBe(2);
	});

	test('4 between two pays 2 each', () => {
		expect(shareOf(4, true, two, 'a')).toBe(2);
		expect(shareOf(4, true, two, 'b')).toBe(2);
	});

	test('1 among three pays the first 1 and the others nothing', () => {
		const three = [holder('a', 1), holder('b', 2), holder('c', 3)];
		expect(three.map((h) => shareOf(1, true, three, h.id))).toEqual([1, 0, 0]);
	});

	test('a role that does not share pays everyone in full', () => {
		expect(shareOf(5, false, two, 'a')).toBe(5);
		expect(shareOf(5, false, two, 'b')).toBe(5);
	});

	test('an unapproved offer and other roles do not count as sharers', () => {
		const mixed = [holder('a', 1), holder('o', 2, false), holder('r', 3, true, 'reviewer')];
		expect(shareOf(5, true, mixed, 'a')).toBe(5);
	});

	test('the assignment asked about counts even before it is approved', () => {
		const pending = [holder('a', 1), holder('p', 2, false)];
		expect(shareOf(5, true, pending, 'p')).toBe(2);
	});

	test('seating order does not decide who gets the leftover token; the id does', () => {
		const seatedFirst = [holder('b', 1), holder('a', 2)];
		expect(shareOf(5, true, seatedFirst, 'a')).toBe(3);
		expect(shareOf(5, true, seatedFirst, 'b')).toBe(2);
	});
});

describe('newShare', () => {
	const seat = (id: string, scholar: string, completed = false) => ({
		id,
		scholar,
		completed,
		approved: true,
		role: 'guest',
		created_at: '2026-01-01'
	});

	test('pays a role that does not share in full', () => {
		expect(newShare(5, false, [seat('a', 's1')], 'guest', 's2')).toEqual({ min: 5, max: 5 });
	});

	test('gives a range when a newcomer may or may not win the leftover token', () => {
		expect(newShare(5, true, [seat('a', 's1')], 'guest', 's2')).toEqual({ min: 2, max: 3 });
	});

	test('is exact when the amount divides evenly', () => {
		expect(newShare(4, true, [seat('a', 's1')], 'guest', 's2')).toEqual({ min: 2, max: 2 });
	});

	test('uses the seat they already hold, which is paid rather than duplicated', () => {
		const holders = [seat('a', 's1'), seat('b', 's2')];
		// 'a' ranks first by id and takes the leftover token; 'b' gets 2.
		expect(newShare(5, true, holders, 'guest', 's2')).toEqual({ min: 2, max: 2 });
	});

	test('does not reuse a seat that was already paid', () => {
		expect(newShare(5, true, [seat('a', 's1', true)], 'guest', 's1')).toEqual({ min: 2, max: 3 });
	});
});
