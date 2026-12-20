import { describe, expect, test } from 'vitest';
import {
	converted,
	isValidRate,
	maxBundles,
	outstandingApprovers,
	parityRate,
	reduced
} from './exchange';

describe('converted', () => {
	test('multiplies both sides by the bundles', () => {
		expect(converted({ amount_from: 3, amount_to: 2 }, 2)).toEqual({ give: 6, get: 4 });
	});
});

describe('maxBundles', () => {
	test('is limited by the balance, in whole bundles', () => {
		expect(maxBundles({ amount_from: 3, amount_to: 2 }, 8)).toBe(2);
		expect(maxBundles({ amount_from: 3, amount_to: 2 }, 2)).toBe(0);
	});
	test('is limited to 100 tokens given', () => {
		expect(maxBundles({ amount_from: 3, amount_to: 2 }, 1000)).toBe(33);
	});
	test('is limited to 100 tokens received', () => {
		expect(maxBundles({ amount_from: 1, amount_to: 40 }, 1000)).toBe(2);
	});
	test('is never negative', () => {
		expect(maxBundles({ amount_from: 1, amount_to: 1 }, -3)).toBe(0);
	});
});

describe('reduced', () => {
	test('puts a rate in lowest terms', () => {
		expect(reduced({ amount_from: 6, amount_to: 4 })).toEqual({ amount_from: 3, amount_to: 2 });
		expect(reduced({ amount_from: 5, amount_to: 5 })).toEqual({ amount_from: 1, amount_to: 1 });
	});
});

describe('parityRate', () => {
	test('makes one submission cost the same in both', () => {
		expect(parityRate(6, 4)).toEqual({ amount_from: 3, amount_to: 2 });
	});
	test('handles a median that is a half', () => {
		expect(parityRate(2.5, 5)).toEqual({ amount_from: 1, amount_to: 2 });
	});
	test('is null when a currency has no venue that charges', () => {
		expect(parityRate(null, 4)).toBeNull();
		expect(parityRate(4, null)).toBeNull();
	});
	test('is null when it would not fit a rate', () => {
		expect(parityRate(101, 1)).toBeNull();
	});
});

describe('isValidRate', () => {
	test('accepts whole amounts from 1 to 100', () => {
		expect(isValidRate({ amount_from: 1, amount_to: 100 })).toBe(true);
	});
	test('refuses zero, fractions and more than 100', () => {
		expect(isValidRate({ amount_from: 0, amount_to: 1 })).toBe(false);
		expect(isValidRate({ amount_from: 1.5, amount_to: 1 })).toBe(false);
		expect(isValidRate({ amount_from: 1, amount_to: 101 })).toBe(false);
	});
});

describe('outstandingApprovers', () => {
	test('lists current minters who have not approved, once each', () => {
		expect(outstandingApprovers(['a'], ['a', 'b', 'b', 'c'])).toEqual(['b', 'c']);
	});
	test('ignores an approver who no longer mints', () => {
		expect(outstandingApprovers(['a', 'gone'], ['a'])).toEqual([]);
	});
});
