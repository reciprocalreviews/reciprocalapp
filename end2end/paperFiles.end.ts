import { expect, test, type Page } from '@playwright/test';
import { readFileSync } from 'node:fs';
import { login } from '../src/routes/login';
import { GOOD_PDF, testPDF } from '../src/lib/data/testPDF';
import { PDF, SEED, addManuscript, asScholar, sql, passCheck } from './test-utils';

// Opening a submitted paper's files and adding versions (#292), through the pages, the edge
// function and storage. Who may is the database's rule (supabase/tests/rls/paper_files_rls.sql).
const VENUE = SEED.hostingVenue;
const { author2: AUTHOR, ae: EDITOR, r2: REVIEWER, r4: ELSEWHERE, editor: STEWARD } = SEED.scholars;
const EDITOR_ROLE = '5e8a0c58-bd41-11f1-9b6e-3f0c2a7d4e51';
const REVIEWER_ROLE = '5e8a0c59-bd41-11f1-9b6e-3f0c2a7d4e51';
const TYPE = '5e8a0c5a-bd41-11f1-9b6e-3f0c2a7d4e51';

function clean() {
	sql(`delete from public.submission_drafts where venue = '${VENUE.id}'`);
	sql(`delete from public.submissions where venue = '${VENUE.id}'`);
	sql(`delete from public.volunteers where roleid in ('${EDITOR_ROLE}', '${REVIEWER_ROLE}')`);
	sql(`delete from public.roles where id in ('${REVIEWER_ROLE}', '${EDITOR_ROLE}')`);
	sql(`delete from public.submission_types where id = '${TYPE}'`);
}

/** Submit a free paper with a manuscript, returning its id and manuscript ID. */
function submit(title: string) {
	const people = JSON.stringify([{ scholar: AUTHOR.id, payment: 0 }]);
	const answers = `(select jsonb_object_agg(id, case kind when 'statement' then 'agreed' when 'choice' then options[1] else 'x' end) from public.submission_questions where venueid = '${VENUE.id}')`;
	const draft = sql(
		`with d as (insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people, answers) values ('${VENUE.id}', '${AUTHOR.id}', '${TYPE}', '${title}', 'Abstract.', '${people}', ${answers}) returning id) select id from d`
	);
	addManuscript(draft);
	asScholar(AUTHOR.id, `select public.submit_draft('${draft}', 1)`);
	const [id, manuscript] = sql(
		`select id, externalid from public.submissions where venue = '${VENUE.id}' and title = '${title}'`
	).split('|');
	return { id, manuscript };
}

const assign = (scholar: string, paper: string) => {
	passCheck(paper);
	sql(
		`insert into public.assignments (venue, submission, scholar, role, offer, approved, confirmed_at) values ('${VENUE.id}', '${paper}', '${scholar}', '${REVIEWER_ROLE}', false, true, now())`
	);
};

async function open(page: Page, email: string, path: string) {
	await login(email, page, page.context());
	await page.goto(`/venue/${VENUE.path}${path}`);
	await page.waitForLoadState('networkidle');
}

test.describe('files of a submitted paper', () => {
	test.beforeAll(() => {
		clean();
		sql(
			`insert into public.roles (id, venueid, name, invited, takes_offers, priority) values ('${EDITOR_ROLE}', '${VENUE.id}', 'Editor', true, false, 0)`
		);
		sql(
			`insert into public.roles (id, venueid, name, invited, takes_offers, priority, approver, anonymous_authors) values ('${REVIEWER_ROLE}', '${VENUE.id}', 'Reviewer', true, true, 1, '${EDITOR_ROLE}', true)`
		);
		sql(
			`insert into public.volunteers (scholarid, roleid, expertise, accepted) values ('${EDITOR.id}', '${EDITOR_ROLE}', '', 'accepted'), ('${ELSEWHERE.id}', '${REVIEWER_ROLE}', '', 'accepted')`
		);
		sql(
			`insert into public.submission_types (id, venue, name, description, submission_cost) values ('${TYPE}', '${VENUE.id}', 'Free', 'Free', 0)`
		);
	});
	test.afterAll(clean);

	test('versions, a neutral name, locking and the download log', async ({ page, browser }) => {
		// Five people's pages, one after another.
		test.slow();
		const paper = submit('Which file is this');
		const other = submit('Another paper');
		const path = `/submission/${paper.id}`;

		// Before anyone reviews it, an author replaces the manuscript.
		await open(page, AUTHOR.email, path);
		await page.getByTestId('paper-file-input-0').setInputFiles(PDF);
		await expect(page.getByTestId('paper-file-0')).toContainText('Version 2');
		await expect(page.getByTestId('paper-file-0')).toContainText(PDF.name);

		// A reviewer opens it, without learning what its author called it.
		assign(REVIEWER.id, paper.id);
		assign(ELSEWHERE.id, other.id);
		const reviewer = await (await browser.newContext()).newPage();
		await open(reviewer, REVIEWER.email, path);
		const name = `${paper.manuscript}-manuscript-v2.pdf`;
		await expect(reviewer.getByTestId('paper-file-version')).toHaveCount(1);
		await expect(reviewer.getByTestId('paper-file-0')).toContainText(name);
		await expect(reviewer.getByText('Ann Author')).toHaveCount(0);
		await expect(reviewer.getByTestId('paper-file-input-0')).toHaveCount(0);
		// A report could name its authors, so only they are offered one.
		await expect(page.getByTestId('paper-file-report-0')).toBeVisible();
		await expect(reviewer.getByTestId('paper-file-check')).toHaveCount(0);
		await expect(reviewer.getByTestId('paper-file-report-0')).toHaveCount(0);
		const waiting = reviewer.waitForEvent('download');
		await reviewer.getByTestId('paper-file-download').click();
		const download = await waiting;
		expect(download.suggestedFilename()).toBe(name);
		expect(readFileSync(await download.path())).toEqual(PDF.buffer);

		// A reviewer of another paper sees none of its files.
		const elsewhere = await (await browser.newContext()).newPage();
		await open(elsewhere, ELSEWHERE.email, path);
		await expect(elsewhere.getByTestId('paper-file-0')).toHaveCount(0);

		// They are locked, until its editor allows one more.
		await page.reload();
		await expect(page.getByTestId('files-status')).toContainText('locked');
		await expect(page.getByTestId('paper-file-input-0')).toHaveCount(0);
		const editor = await (await browser.newContext()).newPage();
		await open(editor, EDITOR.email, path);
		// They make their own check of it, which is logged as opening it.
		await editor.getByTestId('paper-file-check').click();
		await expect(editor.getByTestId('paper-file-report-0-summary')).toContainText('check this PDF');
		await editor.getByTestId('allow-new-files').click();
		await editor.getByRole('button', { name: 'Let the authors change a file' }).click();
		await expect(editor.getByTestId('files-status')).toContainText('can upload one new file');
		await page.reload();
		await page.waitForLoadState('networkidle');
		await page.getByTestId('paper-file-input-0').setInputFiles(PDF);
		await expect(page.getByTestId('paper-file-0')).toContainText('Version 3');
		await expect(page.getByTestId('files-status')).toContainText('locked');

		// The reviewer is told, and keeps the version they started with.
		expect(
			sql(
				`select count(*) from public.emails where event = 'NewFileVersion' and scholar = '${REVIEWER.id}'`
			)
		).toBe('1');
		await reviewer.reload();
		await expect(reviewer.getByTestId('paper-file-0')).toContainText('new since you were assigned');
		await reviewer.getByTestId('paper-file-earlier').locator('summary').click();
		await expect(reviewer.getByTestId('paper-file-earlier')).toContainText(name);

		// A steward can see who opened it.
		const steward = await (await browser.newContext()).newPage();
		await open(steward, STEWARD.email, '');
		await steward.getByTestId('venue-downloads-card').getByRole('button').first().click();
		await steward.getByTestId('downloads-manuscript').fill(paper.manuscript);
		await steward.getByTestId('downloads-find').click();
		await expect(steward.getByTestId('downloads').locator('tbody tr')).toHaveCount(2);
		await expect(steward.getByTestId('downloads')).toContainText(EDITOR.name);
		await expect(steward.getByTestId('downloads')).toContainText(REVIEWER.name);
		await expect(steward.getByTestId('downloads')).toContainText(name);
	});

	test('a reviewer asks for an accessible version, unnamed, and an author adds one', async ({
		page,
		browser
	}) => {
		test.slow();
		const paper = submit('Hard to read');
		const path = `/submission/${paper.id}`;
		const readable = {
			name: 'Ann Author readable.txt',
			mimeType: 'text/plain',
			buffer: Buffer.from('The whole paper, as text.')
		};
		assign(REVIEWER.id, paper.id);

		await open(page, AUTHOR.email, path);
		await expect(page.getByTestId('paper-file-input-0')).toHaveCount(0);
		await expect(page.getByTestId('paper-accessible-0')).toHaveCount(0);
		await expect(page.getByTestId('accessible-ask-0')).toHaveCount(0);

		// The reviewer is told what asking shares before they ask.
		const reviewer = await (await browser.newContext()).newPage();
		await open(reviewer, REVIEWER.email, path);
		await reviewer.getByTestId('accessible-ask-0').locator('summary').click();
		await expect(reviewer.getByTestId('accessible-ask-0')).toContainText('the editor could guess');
		await reviewer.getByTestId('accessible-ask-button-0').click();
		await expect(reviewer.getByTestId('accessible-asked')).toBeVisible();
		await expect(reviewer.getByTestId('accessible-ask-0')).toHaveCount(0);

		// Its editor closes it, which the reviewer can see and ask again.
		const editor = await (await browser.newContext()).newPage();
		await open(editor, EDITOR.email, path);
		await expect(editor.getByTestId('accessible-asked')).toContainText('someone assigned');
		await expect(editor.getByTestId('accessible-asked')).not.toContainText(REVIEWER.name);
		await editor.getByTestId('accessible-close').click();
		await editor.getByRole('button', { name: 'Close this without' }).click();
		await expect(editor.getByTestId('accessible-asked')).toHaveCount(0);
		await reviewer.reload();
		await expect(reviewer.getByTestId('accessible-closed')).toBeVisible();
		await reviewer.waitForLoadState('networkidle');
		await reviewer.getByTestId('accessible-ask-0').locator('summary').click();
		await reviewer.getByTestId('accessible-ask-button-0').click();
		await expect(reviewer.getByTestId('accessible-asked')).toBeVisible();

		// An author can add one, and only that, while the files are locked.
		await page.reload();
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('files-status')).toContainText('locked');
		await expect(page.getByTestId('accessible-asked')).toContainText('someone assigned');
		await expect(page.getByTestId('paper-file-input-0')).toHaveCount(0);
		await page.getByTestId('paper-accessible-input-0').setInputFiles(readable);
		await expect(page.getByTestId('paper-accessible-0')).toContainText(readable.name);
		await expect(page.getByTestId('accessible-asked')).toHaveCount(0);
		await expect(page.getByTestId('paper-accessible-input-0')).toHaveCount(0);

		// The reviewer opens it, under a name that doesn't say whose it is.
		await reviewer.reload();
		await reviewer.waitForLoadState('networkidle');
		await expect(reviewer.getByText('Ann Author')).toHaveCount(0);
		const waiting = reviewer.waitForEvent('download');
		await reviewer.getByTestId('paper-accessible-0').getByTestId('paper-file-download').click();
		const download = await waiting;
		expect(download.suggestedFilename()).toBe(`${paper.manuscript}-manuscript-accessible-v1.txt`);
		expect(readFileSync(await download.path())).toEqual(readable.buffer);
	});

	test('an author adds an accessible version to a draft', async ({ page }) => {
		const draft = sql(
			`with d as (insert into public.submission_drafts (venue, creator, title) values ('${VENUE.id}', '${AUTHOR.id}', 'Two ways to read it') returning id) select id from d`
		);
		await open(page, AUTHOR.email, `/submissions/draft/${draft}`);
		await expect(page.getByTestId('draft-accessible-0')).toHaveCount(0);
		await page.getByTestId('draft-file-input-0').setInputFiles(PDF);
		await expect(page.getByTestId('draft-file-name-0')).toHaveText(PDF.name);
		// It takes documents, and a PDF gets a report of its own.
		await page.getByTestId('draft-accessible-input-0').setInputFiles({
			name: 'a.zip',
			mimeType: 'application/zip',
			buffer: Buffer.from('PK')
		});
		await expect(page.getByTestId('draft-accessible-problem-0')).toBeVisible();
		await page.getByTestId('draft-accessible-input-0').setInputFiles({
			name: 'tagged.pdf',
			mimeType: 'application/pdf',
			buffer: Buffer.from(testPDF(GOOD_PDF))
		});
		await expect(page.getByTestId('draft-accessible-name-0')).toHaveText('tagged.pdf');
		await expect(page.getByTestId('draft-accessible-report-0-summary')).toContainText(
			'No problems detected'
		);
		await expect(page.getByTestId('draft-file-name-0')).toHaveText(PDF.name);
		// It goes with the PDF.
		await page.getByTestId('draft-file-remove-0').click();
		await page.getByRole('button', { name: 'Remove this file?' }).click();
		await expect(page.getByTestId('draft-accessible-0')).toHaveCount(0);
		expect(sql(`select count(*) from public.submission_files where draft = '${draft}'`)).toBe('0');
	});
});
