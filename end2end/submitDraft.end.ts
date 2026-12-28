import { expect, test, type Page } from '@playwright/test';
import { login } from '../src/routes/login';
import { PDF, asScholar, SEED, sql, passCheck } from './test-utils';

// Submitting a draft to a venue that reviews papers here (#291), and what each person then sees
// of it. Who may do and read what is the database's rule (supabase/tests/rls/submit_draft_rls.sql);
// this checks that the pages ask for it, say it, and hide the rest.
const VENUE = SEED.hostingVenue;
const { author2: AUTHOR, r3: COAUTHOR, ae: EDITOR, r2: REVIEWER } = SEED.scholars;
const CURRENCY = SEED.otherCurrency;
const TITLE = 'Interviews other people can repeat';
const EDITOR_ROLE = '5e8a0c50-bd41-11f1-9b6e-3f0c2a7d4e51';
const REVIEWER_ROLE = '5e8a0c51-bd41-11f1-9b6e-3f0c2a7d4e51';

const held = () =>
	Number(
		sql(
			`select count(*) from public.tokens where scholar = '${AUTHOR.id}' and currency = '${CURRENCY}'`
		)
	);

function clean() {
	sql(`delete from public.submission_drafts where venue = '${VENUE.id}'`);
	sql(`delete from public.submissions where venue = '${VENUE.id}'`);
	sql(`delete from public.volunteers where roleid in ('${EDITOR_ROLE}', '${REVIEWER_ROLE}')`);
	sql(`delete from public.roles where id in ('${REVIEWER_ROLE}', '${EDITOR_ROLE}')`);
	sql(`update public.venues set review_waits_for_payment = true where id = '${VENUE.id}'`);
}

async function open(page: Page, email: string, path: string) {
	await login(email, page, page.context());
	await page.goto(path);
	await page.waitForLoadState('networkidle');
}

test.describe('submitting a paper reviewed here', () => {
	test.beforeAll(() => {
		clean();
		sql(
			`insert into public.roles (id, venueid, name, invited, takes_offers, priority) values ('${EDITOR_ROLE}', '${VENUE.id}', 'Editor', true, false, 0)`
		);
		sql(
			`insert into public.roles (id, venueid, name, invited, takes_offers, priority, approver, anonymous_authors) values ('${REVIEWER_ROLE}', '${VENUE.id}', 'Reviewer', true, true, 1, '${EDITOR_ROLE}', true)`
		);
		sql(
			`insert into public.volunteers (scholarid, roleid, expertise, accepted) values ('${EDITOR.id}', '${EDITOR_ROLE}', '', 'accepted'), ('${REVIEWER.id}', '${REVIEWER_ROLE}', '', 'accepted')`
		);
		asScholar(
			SEED.scholars.r1.id,
			`select public.mint_tokens('${CURRENCY}', 5, '${VENUE.id}', 'For the test')`
		);
		asScholar(
			SEED.scholars.editor.id,
			`select public.transfer_tokens('${CURRENCY}', '${VENUE.id}', 'venueid', '${AUTHOR.id}', 'scholarid', 5, 'For the test', null)`
		);
	});

	test.afterAll(() => {
		const left = held();
		if (left > 0)
			asScholar(
				AUTHOR.id,
				`select public.transfer_tokens('${CURRENCY}', '${AUTHOR.id}', 'scholarid', '${VENUE.id}', 'venueid', ${left}, 'Return test tokens', null)`
			);
		clean();
	});

	test('an author submits, and each reader sees their part', async ({ page, browser }) => {
		await open(page, AUTHOR.email, `/venue/${VENUE.path}/submissions/new`);
		await page.getByTestId('start-draft').click();
		await expect(page.getByTestId('draft-title')).toBeVisible();
		await page.waitForLoadState('networkidle');

		// It says what is missing, and won't submit until nothing is.
		await expect(page.getByTestId('draft-problem-abstract')).toBeVisible();
		await expect(page.getByTestId('draft-submit')).toBeDisabled();
		await page.getByTestId('draft-title').fill(TITLE);
		await page.getByTestId('draft-abstract').fill('How to interview.');
		await page.getByTestId('draft-type').selectOption({ label: 'Method' });
		await page.getByTestId('draft-answer-0').selectOption({ index: 1 });
		await page.getByTestId('draft-answer-1').fill('In our archive');
		await page.getByTestId('draft-answer-2').check();
		await expect(page.getByTestId('draft-problem-files')).toBeVisible();
		await page.getByTestId('draft-file-input-0').setInputFiles(PDF);
		await expect(page.getByTestId('draft-problems')).toHaveCount(0);

		// Someone without an account, then someone with one, moved ahead of them.
		await page.getByTestId('draft-add-without-account').click();
		await expect(page.getByTestId('draft-problem-people')).toBeVisible();
		await page.getByTestId('draft-person-name-1').fill('Outside Person');
		await page.getByTestId('draft-person-email-1').fill('outside@else.example');
		await page.getByTestId('draft-add-person').fill(COAUTHOR.orcid);
		await page.getByTestId('draft-add-person').blur();
		await page.getByTestId('draft-add-author').click();
		await page.getByTestId('draft-person-up-2').click();
		await expect(page.getByTestId('draft-person-1')).toContainText(COAUTHOR.name);

		await page.getByTestId('draft-payment-0').fill('3');
		await expect(page.getByTestId('draft-problem-payments')).toBeVisible();
		await page.getByTestId('draft-payment-1').fill('2');
		await expect(page.getByTestId('draft-problems')).toHaveCount(0);

		await page.getByTestId('draft-submit').click();
		await page.getByRole('button', { name: 'Pay 3 tokens and submit?' }).click();
		await page.waitForURL(/\/submission\/[0-9a-f-]{36}$/);
		const path = new URL(page.url()).pathname;

		await expect(page.getByTestId('awaiting-payment')).toBeVisible();
		await expect(page.getByText(/JOM-\d{4}-\d+/).first()).toBeVisible();
		await expect(page.getByTestId('author-without-account')).toContainText('outside@else.example');
		await expect(page.getByTestId('submission-answers')).toContainText('In our archive');
		await expect(page.getByTestId('submission-answers')).toContainText('Agreed');
		await expect(page.getByTestId('submission-externalid')).toHaveCount(0);
		expect(held()).toBe(2);
		expect(
			sql(
				`select f.original_name || f.version from public.submission_files f join public.submissions s on s.id = f.submission where s.venue = '${VENUE.id}'`
			)
		).toBe(`${PDF.name}1`);
		expect(sql(`select count(*) from public.submission_drafts where venue = '${VENUE.id}'`)).toBe(
			'0'
		);
		// The co-author is told about their charge, and the editor that it is theirs.
		await expect
			.poll(() =>
				sql(
					`select string_agg(event || scholar::text, ',' order by event) from public.emails where venue = '${VENUE.id}' and args::text like '%${TITLE}%'`
				)
			)
			.toBe(`AuthorListed${COAUTHOR.id},SubmissionAssignedEditor${EDITOR.id}`);

		// Its editor reads everything, and can't start review yet.
		const editor = await (await browser.newContext()).newPage();
		await open(editor, EDITOR.email, path);
		await expect(editor.getByTestId('awaiting-payment')).toBeVisible();
		await expect(editor.getByTestId('submission-abstract')).toHaveText('How to interview.');
		await expect(editor.getByTestId('submission-answers').locator('dt')).toHaveCount(3);
		await expect(editor.getByTestId('submission-open-to-volunteers')).toBeDisabled();
		await expect(editor.getByTestId('compensation-only')).toHaveCount(0);

		// A reviewer reads the abstract and the answer meant for them, but not who wrote it.
		sql(`update public.venues set review_waits_for_payment = false where id = '${VENUE.id}'`);
		passCheck(path.split('/').at(-1) ?? '');
		sql(
			`insert into public.assignments (venue, submission, scholar, role, offer, approved, confirmed_at) values ('${VENUE.id}', '${path.split('/').at(-1)}', '${REVIEWER.id}', '${REVIEWER_ROLE}', false, true, now())`
		);
		const reviewer = await (await browser.newContext()).newPage();
		await open(reviewer, REVIEWER.email, path);
		await expect(reviewer.getByTestId('submission-abstract')).toBeVisible();
		await expect(reviewer.getByTestId('submission-answers').locator('dt')).toHaveCount(1);
		await expect(reviewer.getByTestId('submission-answers')).toContainText('In our archive');
		await expect(reviewer.getByText('Outside Person')).toHaveCount(0);
		await expect(reviewer.getByText(AUTHOR.name)).toHaveCount(0);
		await expect(reviewer.getByTestId('manuscript-elsewhere')).toHaveCount(0);
		await expect(reviewer.getByTestId('awaiting-payment')).toHaveCount(0);
	});
});
