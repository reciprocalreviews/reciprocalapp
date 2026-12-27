import { expect, test } from '@playwright/test';
import { GOOD_PDF, testPDF, type TestPDF } from '../src/lib/data/testPDF';
import { login } from '../src/routes/login';
import { SEED, sql } from './test-utils';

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
