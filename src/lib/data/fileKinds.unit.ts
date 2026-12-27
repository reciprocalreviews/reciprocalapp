import { describe, expect, test } from 'vitest';
import { FILE_FORMATS, parseMegabytes, toggleFormat, validKindName } from './fileKinds';

describe('validKindName', () => {
	const others = [{ name: 'Manuscript' }];
	test.each([
		['Supplement', true],
		['x'.repeat(100), true],
		['x'.repeat(101), false],
		['   ', false],
		[' manuscript ', false]
	])('%s', (name, valid) => expect(validKindName(name, others)).toBe(valid));
});

describe('parseMegabytes', () => {
	test.each([
		['1', 1],
		[' 50 ', 50],
		['0', undefined],
		['51', undefined],
		['2.5', undefined],
		['5 MB', undefined],
		['', undefined]
	])('%s', (text, size) => expect(parseMegabytes(text)).toBe(size));
});

describe('toggleFormat', () => {
	test('adds in the order offered', () =>
		expect(toggleFormat(['zip'], 'pdf', true)).toEqual(['pdf', 'zip']));
	test('removes', () => expect(toggleFormat(['pdf', 'zip'], 'pdf', false)).toEqual(['zip']));
	test('keeps the last', () => expect(toggleFormat(['pdf'], 'pdf', false)).toEqual(['pdf']));
	test('offers nothing twice', () => expect(new Set(FILE_FORMATS).size).toBe(FILE_FORMATS.length));
});
