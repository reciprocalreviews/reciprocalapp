import { describe, expect, test } from 'vitest';
import {
	FILE_FORMATS,
	parseMegabytes,
	toggleFormat,
	validKindName,
	fileEndings,
	accessibleLimits,
	fileProblem,
	filesComplete,
	fileSize,
	formatOf
} from './fileKinds';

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

const kind = { id: 'k', required: true, formats: ['pdf' as const, 'jpg' as const], max_mb: 1 };

describe('files authors choose', () => {
	test('reads the format from the end of the name', () => {
		expect(formatOf('Paper.v2.PDF')).toBe('pdf');
		expect(formatOf('photo.jpeg')).toBe('jpg');
		expect(formatOf('paper.pdf.html')).toBeUndefined();
		expect(formatOf('pdf')).toBeUndefined();
		expect(fileEndings(kind.formats)).toBe('.pdf,.jpg,.jpeg');
	});
	test('says why a kind does not take one', () => {
		expect(fileProblem(kind, { name: 'a.pdf', size: 1048576 })).toBeUndefined();
		expect(fileProblem(kind, { name: 'a.pdf', size: 1048577 })).toBe('large');
		expect(fileProblem(kind, { name: 'a.pdf', size: 0 })).toBe('empty');
		expect(fileProblem(kind, { name: 'a.docx', size: 1 })).toBe('format');
	});
	test('wants every required file, and none the venue stopped taking', () => {
		const file = { kind: 'k', alternative: false, format: 'pdf' as const, size: 10 };
		expect(filesComplete([kind], [file])).toBe(true);
		expect(filesComplete([kind], [])).toBe(false);
		expect(filesComplete([{ ...kind, required: false }], [])).toBe(true);
		expect(filesComplete([{ ...kind, required: false, formats: ['zip'] }], [file])).toBe(false);
	});
	test('takes an accessible version in formats of its own, beside the file it needs', () => {
		const file = { kind: 'k', alternative: false, format: 'pdf' as const, size: 10 };
		const accessible = { ...file, alternative: true, format: 'docx' as const };
		expect(filesComplete([kind], [accessible, file])).toBe(true);
		expect(filesComplete([kind], [accessible])).toBe(false);
		expect(filesComplete([kind], [file, { ...accessible, format: 'zip' }])).toBe(false);
		expect(filesComplete([kind], [file, { ...accessible, size: 1048577 }])).toBe(false);
		expect(accessibleLimits(undefined).max_mb).toBe(50);
	});
	test('gives sizes in the units limits have', () => {
		expect(fileSize(10)).toBe('1 KB');
		expect(fileSize(2048)).toBe('2 KB');
		expect(fileSize(1.5 * 1048576)).toBe('1.5 MB');
	});
});
