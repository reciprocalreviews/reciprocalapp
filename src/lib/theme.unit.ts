import { describe, expect, test } from 'vitest';
import { nextTheme, parseTheme } from './theme';

describe('nextTheme', () => {
	test('cycles light, dark, automatic, and back', () => {
		expect(nextTheme('light')).toBe('dark');
		expect(nextTheme('dark')).toBe('auto');
		expect(nextTheme('auto')).toBe('light');
	});
});

describe('parseTheme', () => {
	test('keeps an explicit choice', () => {
		expect(parseTheme('light')).toBe('light');
		expect(parseTheme('dark')).toBe('dark');
	});

	test('treats anything else as following the device', () => {
		expect(parseTheme(null)).toBe('auto');
		expect(parseTheme(undefined)).toBe('auto');
		expect(parseTheme('')).toBe('auto');
		expect(parseTheme('auto')).toBe('auto');
		expect(parseTheme('Dark')).toBe('auto');
	});
});
