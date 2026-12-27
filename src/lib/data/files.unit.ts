import { describe, expect, it } from 'vitest';
import { FileEnds, looksLike, type StoredFormat } from '../../../supabase/functions/_shared/files';

/** A file of these characters, one byte each, arriving in pieces. */
function ends(text: string, piece = 1000) {
	const bytes = Uint8Array.from(text, (c) => c.charCodeAt(0));
	const file = new FileEnds();
	for (let i = 0; i < bytes.length; i += piece) file.add(bytes.subarray(i, i + piece));
	return file;
}
const FORMATS = [
	'pdf',
	'docx',
	'xlsx',
	'odt',
	'csv',
	'txt',
	'png',
	'jpg',
	'zip'
] as const satisfies StoredFormat[];
const zip = (...names: string[]) => `PK\x03\x04 stuff ${names.join(' PK\x01\x02 ')}`;

describe('looksLike', () => {
	const real: Record<StoredFormat, string> = {
		pdf: '%PDF-1.7 \x00\x01',
		docx: zip('[Content_Types].xml', 'word/document.xml'),
		xlsx: zip('[Content_Types].xml', 'xl/workbook.xml'),
		odt: 'PK\x03\x04 mimetypeapplication/vnd.oasis.opendocument.text',
		csv: 'a,b\n1,2',
		txt: 'caf\xc3\xa9',
		png: '\x89PNG\r\n\x1a\n\x00',
		jpg: '\xff\xd8\xff\xe0\x00',
		zip: zip('data.bin')
	};
	const formats = FORMATS.map((format) => [format, real[format]] as const);

	it.each(formats)('accepts a real %s', (format, text) => {
		expect(looksLike(format, ends(text))).toBe(true);
	});

	it('refuses a web page under any name but a text one', () => {
		const page = ends('<!doctype html><script>alert(1)</script>');
		for (const format of ['pdf', 'docx', 'xlsx', 'odt', 'png', 'jpg', 'zip'] as const)
			expect(looksLike(format, page)).toBe(false);
	});

	it('tells the formats that are ZIPs apart', () => {
		expect(looksLike('docx', ends(real.zip))).toBe(false);
		expect(looksLike('docx', ends(real.xlsx))).toBe(false);
		expect(looksLike('odt', ends(real.docx))).toBe(false);
	});

	it('refuses Office files with macros', () => {
		expect(looksLike('docx', ends(zip('word/document.xml', 'word/vbaProject.bin')))).toBe(false);
	});

	it('refuses programs named as text, but not UTF-16', () => {
		expect(looksLike('txt', ends('MZ\x00\x01'))).toBe(false);
		expect(looksLike('csv', ends('\xff\xfea\x00,\x00'))).toBe(true);
	});

	it('accepts a PDF that starts late, but not one that never does', () => {
		expect(looksLike('pdf', ends('\n'.repeat(500) + '%PDF-1.4'))).toBe(true);
		expect(looksLike('pdf', ends(' '.repeat(2000) + '%PDF-1.4'))).toBe(false);
	});
});

describe('FileEnds', () => {
	it('keeps both ends of a large file, and little else', () => {
		const file = ends('PK\x03\x04' + 'x'.repeat(5_000_000) + 'word/document.xml', 65_536);
		expect(file.size).toBe(5_000_021);
		expect(looksLike('docx', file)).toBe(true);
		expect(file.head.length + file.tail.length).toBeLessThan(2_200_000);
	});
});
