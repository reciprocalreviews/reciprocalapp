import { describe, expect, test } from 'vitest';
import { shareOf, type Holder } from './compensationShare';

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
