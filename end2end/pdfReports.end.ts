import { expect, test } from '@playwright/test';
import { GOOD_PDF, testPDF, type TestPDF } from '../src/lib/data/testPDF';
import { login } from '../src/routes/login';
import { SEED, settingsPath, sql } from './test-utils';

// What an author is told about a PDF they add to a draft (#293). What each kind of PDF gets is in
// src/lib/data/pdfReport.unit.ts; this is the check running in a real browser.
const VENUE = SEED.hostingVenue;
const { author2: AUTHOR } = SEED.scholars;

const file = (wants: TestPDF, name: string) => ({
	name,
	mimeType: 'application/pdf',
	buffer: Buffer.from(testPDF(wants))
});

test('an author is told what is wrong with a PDF, and it can still be used', async ({
	page,
	context
}) => {
	const draft = sql(
		`with d as (insert into public.submission_drafts (venue, creator, title) values ('${VENUE.id}', '${AUTHOR.id}', 'Reported on') returning id) select id from d`
	);
	const library: string[] = [];
	page.on('request', (request) => {
		if (/pdf(\.worker)?[.-].*\.m?js/.test(request.url())) library.push(request.url());
	});
	const report = page.getByTestId('draft-file-report-0');
	const summary = page.getByTestId('draft-file-report-0-summary');
	const choose = (wants: TestPDF, name = 'paper.pdf') =>
		page.getByTestId('draft-file-input-0').setInputFiles(file(wants, name));
	try {
		await login(AUTHOR.email, page, context);
		await page.goto(`/venue/${VENUE.path}/submissions/draft/${draft}`);
		await page.waitForLoadState('networkidle');
		await expect(report).toHaveCount(0);
		// It is large, so it waits for a PDF.
		expect(library).toEqual([]);

		await choose(GOOD_PDF);
		await expect(summary).toContainText('No problems detected');
		expect(library.length).toBeGreaterThan(0);
		await expect(page.getByTestId('draft-file-name-0')).toHaveText('paper.pdf');

		await choose({ ...GOOD_PDF, tagged: false });
		await expect(summary).toContainText('1 problem');
		await expect(page.getByTestId('draft-file-report-0-untagged')).toBeVisible();

		await choose({ scanned: true });
		await expect(page.getByTestId('draft-file-report-0-scanned')).toBeVisible();

		await choose({ ...GOOD_PDF, author: 'Somebody Else', text: `By ${AUTHOR.name}` });
		await expect(page.getByTestId('draft-file-report-0-author')).toContainText('Somebody Else');
		await expect(page.getByTestId('draft-file-report-0-firstPage')).toContainText(AUTHOR.name);

		await choose({ locked: true });
		await expect(summary).toContainText('needs a password');
		await expect(page.getByTestId('draft-file-remove-0')).toBeVisible();

		// The report isn't kept, but can be made again from the file.
		await choose({ scanned: true }, 'scan.pdf');
		await expect(page.getByTestId('draft-file-report-0-scanned')).toBeVisible();
		// The report can come first.
		await expect(page.getByTestId('draft-file-name-0')).toHaveText('scan.pdf');
		await page.reload();
		await page.waitForLoadState('networkidle');
		await expect(report).toHaveCount(0);
		await page.getByTestId('draft-file-check-0').click();
		await expect(page.getByTestId('draft-file-report-0-scanned')).toBeVisible();
	} finally {
		sql(`delete from public.submission_drafts where id = '${draft}'`);
	}
});

test('a venue asks for reports to be read, and its editors make their own', async ({
	page,
	browser
}) => {
	const EDITOR = SEED.scholars.editor;
	const setting = () => sql(`select pdf_reports from public.venues where id = '${VENUE.id}'`);
	const draft = sql(
		`with d as (insert into public.submission_drafts (venue, creator, title) values ('${VENUE.id}', '${AUTHOR.id}', 'To be read') returning id) select id from d`
	);
	const editor = await (await browser.newContext()).newPage();
	const choose = async (label: string, value: string) => {
		await editor.getByTestId('venue-pdf-reports').selectOption({ label });
		await expect.poll(setting).toBe(value);
	};
	try {
		await login(EDITOR.email, editor, editor.context());
		await editor.goto(settingsPath('reviewing', VENUE.path));
		await editor.waitForLoadState('networkidle');
		await choose('Both, and authors must say they read it', 'acknowledge');

		await login(AUTHOR.email, page, page.context());
		await page.goto(`/venue/${VENUE.path}/submissions/draft/${draft}`);
		await page.waitForLoadState('networkidle');
		const read = page.getByTestId('draft-file-read-0');
		const missing = page.getByTestId('draft-problem-reports');
		await expect(read).toHaveCount(0);
		await page
			.getByTestId('draft-file-input-0')
			.setInputFiles(file({ scanned: true, author: 'Bo Ray' }, 'paper.pdf'));
		await expect(missing).toBeVisible();
		await read.check();
		await expect(missing).toHaveCount(0);

		// A new file has a new report to read, even one that can't be checked.
		await page.getByTestId('draft-file-input-0').setInputFiles(file({ locked: true }, 'new.pdf'));
		await expect(page.getByTestId('draft-file-name-0')).toHaveText('new.pdf');
		await expect(read).not.toBeChecked();
		await expect(missing).toBeVisible();

		// Off leaves only names.
		await choose('Names only', 'off');
		await page.reload();
		await page.waitForLoadState('networkidle');
		await expect(read).toHaveCount(0);
		await expect(missing).toHaveCount(0);
		await page
			.getByTestId('draft-file-input-0')
			.setInputFiles(file({ scanned: true, author: 'Bo Ray' }, 'paper.pdf'));
		await expect(page.getByTestId('draft-file-report-0-author')).toBeVisible();
		await expect(page.getByTestId('draft-file-report-0-scanned')).toHaveCount(0);
	} finally {
		sql(`update public.venues set pdf_reports = 'advice' where id = '${VENUE.id}'`);
		sql(`delete from public.submission_drafts where id = '${draft}'`);
	}
});
