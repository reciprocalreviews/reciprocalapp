import { expect, test, type Page } from '@playwright/test';
import { readFileSync } from 'node:fs';
import { login } from '../src/routes/login';
import { PDF, SEED, settingsPath, sql } from './test-utils';

// Writing up a paper for a venue that reviews papers here (#291). Who may read a draft is the
// database's rule (supabase/tests/rls/submission_drafts_rls.sql); this checks that the form
// saves itself, comes back as it was left, and never loses words without saying so.
const VENUE = SEED.hostingVenue;
const AUTHOR = SEED.scholars.author2;

const clean = () => sql(`delete from public.submission_drafts where venue = '${VENUE.id}'`);
const stored = (column: string) =>
	sql(`select ${column} from public.submission_drafts where venue = '${VENUE.id}'`);

async function startDraft(page: Page) {
	await page.goto(`/venue/${VENUE.path}/submissions/new`);
	await page.waitForLoadState('networkidle');
	await page.getByTestId('start-draft').click();
	await expect(page.getByTestId('draft-title')).toBeVisible();
	await page.waitForLoadState('networkidle');
}

const saved = (page: Page) =>
	expect(page.getByTestId('draft-status')).toHaveAttribute('data-status', 'saved');

test.describe('submission drafts', () => {
	test.beforeEach(clean);
	test.afterEach(clean);

	test('an author writes, leaves, and picks up where they left off', async ({ page, context }) => {
		await login(AUTHOR.email, page, context);
		await startDraft(page);

		await page.getByTestId('draft-title').fill('Reusable interviews');
		await page.getByTestId('draft-abstract').fill('How to interview.\n\nTwice.');
		await page.getByTestId('draft-type').selectOption({ label: 'Method' });
		await page.getByTestId('draft-answer-0').selectOption({ index: 1 });
		await page.getByTestId('draft-answer-1').fill('In our archive');
		await page.getByTestId('draft-answer-2').check();
		// Leave straight away, without waiting for it to say it saved.
		await page.getByRole('link', { name: 'Submissions', exact: true }).first().click();
		await page.waitForURL(/\/submissions$/);
		await expect
			.poll(() => stored(`answers ->> '5e8a0c45-bd41-11f1-9b6e-3f0c2a7d4e51'`))
			.toBe('agreed');

		// It is on their profile, and opens as it was.
		await page.goto(`/scholar/${AUTHOR.id}`);
		await page
			.getByTestId('submission-drafts')
			.getByRole('link', { name: 'Reusable interviews' })
			.click();
		await expect(page.getByTestId('draft-title')).toHaveValue('Reusable interviews');
		await expect(page.getByTestId('draft-abstract')).toHaveValue('How to interview.\n\nTwice.');
		await expect(page.getByTestId('draft-type').locator('option:checked')).toHaveText('Method');
		await expect(page.getByTestId('draft-answer-0')).toHaveValue('Yes, and it was approved');
		await expect(page.getByTestId('draft-answer-1')).toHaveValue('In our archive');
		await expect(page.getByTestId('draft-answer-2')).toBeChecked();

		// Deleting it returns to a page that no longer lists it.
		await page.getByTestId('draft-delete').click();
		await page.getByRole('button', { name: 'Delete this draft for good?' }).click();
		await expect(page.getByTestId('start-draft')).toBeVisible();
		await expect(page.getByTestId('submission-drafts')).toHaveCount(0);
		expect(stored('count(*)')).toBe('0');
	});

	test("the venue's admin, a steward, cannot open an author's draft", async ({ page, context }) => {
		const id = sql(
			`insert into public.submission_drafts (venue, creator, title) values ('${VENUE.id}', '${AUTHOR.id}', 'Private') returning id`
		);
		await login(SEED.scholars.editor.email, page, context);
		await page.goto(`/venue/${VENUE.path}/submissions/draft/${id}`);
		await expect(page.getByTestId('draft-not-found')).toBeVisible();
		await expect(page.getByText('Private')).toHaveCount(0);
	});

	test('a second tab cannot overwrite the first', async ({ page, context }) => {
		await login(AUTHOR.email, page, context);
		await startDraft(page);
		const other = await context.newPage();
		await other.goto(page.url());
		await other.waitForLoadState('networkidle');

		await page.getByTestId('draft-title').fill('From the first tab');
		await expect.poll(() => stored('title')).toBe('From the first tab');
		await other.getByTestId('draft-title').fill('From the second tab');
		await expect(other.getByTestId('draft-status')).toHaveAttribute('data-status', 'stale');
		expect(stored('title')).toBe('From the first tab');

		await other.getByTestId('draft-reload').click();
		await expect(other.getByTestId('draft-title')).toHaveValue('From the first tab');
		await saved(other);
	});

	test('losing the connection says so, and saving resumes', async ({ page, context }) => {
		await login(AUTHOR.email, page, context);
		await startDraft(page);
		await context.setOffline(true);
		await page.getByTestId('draft-title').fill('Written on a train');
		await expect(page.getByTestId('draft-status')).toHaveAttribute('data-status', 'failed');
		expect(stored('title')).toBe('');
		await context.setOffline(false);
		await page.getByTestId('draft-retry').click();
		await saved(page);
		expect(stored('title')).toBe('Written on a train');
	});

	test('an author uploads, opens, replaces and removes a file', async ({ page, context }) => {
		await login(AUTHOR.email, page, context);
		await startDraft(page);
		const input = page.getByTestId('draft-file-input-0');
		const name = page.getByTestId('draft-file-name-0');

		// Refused here, before anything is sent, and by the server, which reads what arrives.
		await input.setInputFiles({ ...PDF, name: 'paper.html' });
		await expect(page.getByTestId('draft-file-problem-0')).toBeVisible();
		await input.setInputFiles({ ...PDF, name: 'page.pdf', buffer: Buffer.from('<script>') });
		await expect(page.getByText("contents don't match its name")).toBeVisible();
		await expect(name).toHaveCount(0);

		await input.setInputFiles(PDF);
		await expect(name).toHaveText(PDF.name);
		await expect(page.getByTestId('draft-file-problem-0')).toHaveCount(0);
		await expect(page.getByTestId('draft-problem-files')).toHaveCount(0);

		const waiting = page.waitForEvent('download');
		await page.getByTestId('draft-file-download-0').click();
		const download = await waiting;
		expect(download.suggestedFilename()).toBe(PDF.name);
		expect(readFileSync(await download.path())).toEqual(PDF.buffer);
		expect(sql(`select count(*) from public.file_downloads where scholar = '${AUTHOR.id}'`)).toBe(
			'1'
		);

		await input.setInputFiles({ ...PDF, name: 'Second.pdf' });
		await expect(name).toHaveText('Second.pdf');
		await page.getByTestId('draft-file-remove-0').click();
		await page.getByRole('button', { name: 'Remove this file?' }).click();
		await expect(name).toHaveCount(0);
		await expect(page.getByTestId('draft-problem-files')).toBeVisible();
	});

	test('losing the connection during an upload says so', async ({ page, context }) => {
		await login(AUTHOR.email, page, context);
		await startDraft(page);
		await page.route('**/object/upload/sign/**', (route) => route.abort());
		await page.getByTestId('draft-file-input-0').setInputFiles(PDF);
		await expect(page.getByText('Unable to upload the file')).toBeVisible();
		await page.unroute('**/object/upload/sign/**');
		await page.getByTestId('draft-file-input-0').setInputFiles(PDF);
		await expect(page.getByTestId('draft-file-name-0')).toHaveText(PDF.name);
	});

	test('an admin adds, orders and removes a question', async ({ page, context }) => {
		const prompts = () =>
			sql(
				`select string_agg(prompt, '|' order by rank) from public.submission_questions where venueid = '${VENUE.id}'`
			).split('|');
		const before = prompts();
		await login(SEED.scholars.editor.email, page, context);
		await page.goto(settingsPath('reviewing', VENUE.path));
		await page.waitForLoadState('networkidle');
		try {
			await page.getByTestId('new-submission-question-kind').selectOption('choice');
			await page.getByTestId('new-submission-question-prompt').fill('Which section?');
			await expect(page.getByTestId('add-submission-question')).toBeDisabled();
			await page.getByTestId('new-submission-question-choices').fill('Theory\nPractice');
			await page.getByTestId('add-submission-question').click();
			const added = page.getByTestId(`submission-question-${before.length}`);
			await expect(added).toContainText('Which section?');
			await page
				.getByTestId(`submission-question-audience-${before.length}`)
				.selectOption('assigned');
			await expect
				.poll(() =>
					sql(
						`select options || audience::text from public.submission_questions where prompt = 'Which section?'`
					)
				)
				.toBe('{Theory,Practice,assigned}');

			await page.getByTestId(`submission-question-up-${before.length}`).click();
			await expect.poll(() => prompts().at(-2)).toBe('Which section?');
			// Wait for the page to show the new order, since the button is found by position.
			await expect(page.getByTestId(`submission-question-${before.length - 1}`)).toContainText(
				'Which section?'
			);
			await page.getByTestId(`submission-question-delete-${before.length - 1}`).click();
			await page.getByRole('button', { name: 'Delete this question?' }).click();
			await expect.poll(prompts).toEqual(before);
		} finally {
			sql(`delete from public.submission_questions where prompt = 'Which section?'`);
		}
	});
});
