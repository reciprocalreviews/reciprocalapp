import * as pdfjs from 'pdfjs-dist/legacy/build/pdf.mjs';
import { describe, expect, it } from 'vitest';
import { mentions, pageList, pdfReport } from './pdfReport';
import { readPDF } from './readPDF';
import { GOOD_PDF, testPDF, type TestPDF } from './testPDF';

const AUTHORS = ['Ann Lee', 'José García Márquez'];

async function facts(wants: TestPDF) {
	const read = await readPDF(pdfjs, testPDF(wants));
	if (typeof read === 'string') throw new Error(read);
	return read;
}
const report = async (wants: TestPDF) => pdfReport(await facts(wants), AUTHORS);
const reading = async (wants: TestPDF) => (await report(wants)).reading.map((r) => r.problem);

describe('reading a PDF', () => {
	it('finds nothing wrong with a good one', async () => {
		expect(await report(GOOD_PDF)).toEqual({ reading: [], names: [] });
	});

	it('finds an untagged one, and says nothing about what only tags can tell', async () => {
		expect(await reading({ ...GOOD_PDF, tagged: false, figure: 'undescribed' })).toEqual([
			'untagged'
		]);
	});

	it('finds a scan', async () => {
		expect((await report({ scanned: true, pages: 2 })).reading).toEqual([
			{ problem: 'scanned', pages: [1, 2] },
			{ problem: 'untagged' },
			{ problem: 'title' },
			{ problem: 'language' }
		]);
	});

	it.each([
		['title', { title: undefined }],
		['language', { language: undefined }],
		['figures', { figure: 'undescribed' }],
		['headings', { headings: [1, 3] }],
		['headings', { headings: [2] }],
		['tables', { table: 'headless' }]
	] as const satisfies [string, TestPDF][])(
		'finds a problem with its %s',
		async (problem, wants) => {
			expect(await reading({ ...GOOD_PDF, ...wants })).toEqual([problem]);
		}
	);

	it('gives up on one that is locked or damaged', async () => {
		expect(await readPDF(pdfjs, testPDF({ locked: true }))).toBe('locked');
		expect(
			await readPDF(
				pdfjs,
				Uint8Array.from('%PDF-1.7 nonsense', (c) => c.charCodeAt(0))
			)
		).toBe('unreadable');
	});

	it('says how far it got when it runs out of time', async () => {
		const read = await readPDF(pdfjs, testPDF({ pages: 400 }), 20);
		if (typeof read === 'string') expect(read).toBe('unreadable');
		else expect(read.read).toBeLessThan(400);
	});
});

describe('names in a PDF', () => {
	const names = async (wants: TestPDF) => (await report({ ...GOOD_PDF, ...wants })).names;

	it('finds any author in its hidden details, listed or not', async () => {
		expect(await names({ author: 'Bo Ray' })).toEqual([{ problem: 'author', names: ['Bo Ray'] }]);
		expect(await names({ author: 'Anonymous Author(s)' })).toEqual([]);
	});

	it('says nothing about names in a file only editors can open', async () => {
		const titlePage = await facts({ ...GOOD_PDF, author: 'Ann Lee', text: 'Ann Lee' });
		expect(pdfReport(titlePage, null).names).toEqual([]);
	});

	it('can report on names alone', async () => {
		const read = await facts({ author: 'Bo Ray' });
		expect(pdfReport(read, AUTHORS, 'names')).toEqual({
			reading: [],
			names: [{ problem: 'author', names: ['Bo Ray'] }]
		});
	});

	it('finds who a comment is by', async () => {
		expect(await names({ comment: 'Bo Ray' })).toEqual([
			{ problem: 'comments', names: ['Bo Ray'] }
		]);
	});

	it('finds a listed author in the title and on the first page', async () => {
		expect(await names({ title: 'Ann Lee draft 3' })).toEqual([
			{ problem: 'details', names: ['Ann Lee'] }
		]);
		expect(await names({ text: 'By Jose Marquez and Bo Ray' })).toEqual([
			{ problem: 'firstPage', names: ['José García Márquez'] }
		]);
	});
});

describe('mentions', () => {
	it.each([
		['ANN LEE, University', 'Ann Lee', true],
		['Lee, Ann', 'Ann Lee', true],
		['Ann B. Lee', 'Ann Lee', true],
		['Ann Lee', 'Ann B. Lee', true],
		['Joann Leeds', 'Ann Lee', false],
		['Ann wrote it. It was long. Lee read it', 'Ann Lee', false],
		['作者：王 伟', '王伟', true],
		['anything', '', false],
		['a (b', '( b', true]
	])('%s has %s: %s', (text, name, expected) => {
		expect(mentions(text, name)).toBe(expected);
	});
});

it('lists pages', () => {
	expect(pageList([1, 3, 4, 5, 9])).toBe('1, 3–5, 9');
	expect(pageList([1, 3, 5, 7], 2)).toBe('1, 3…');
});
