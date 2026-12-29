import { expect, test, type Page } from '@playwright/test';
import { login } from '../src/routes/login';
import { asScholar, SEED, sql, addManuscript, passCheck } from './test-utils';

// An author changing who wrote a submitted paper, and withdrawing one (#291). The rules are the
// database's (supabase/tests/rls/author_changes_rls.sql and withdraw_submission_rls.sql).
const VENUE = SEED.hostingVenue;
const { author2: AUTHOR, r3: COAUTHOR, ae: EDITOR, r2: REVIEWER } = SEED.scholars;
const EDITOR_ROLE = '5e8a0c55-bd41-11f1-9b6e-3f0c2a7d4e51';
const REVIEWER_ROLE = '5e8a0c56-bd41-11f1-9b6e-3f0c2a7d4e51';
const TYPE = '5e8a0c57-bd41-11f1-9b6e-3f0c2a7d4e51';
const WITHDRAW = /^Withdraw this paper\?/;

function clean() {
	sql(`delete from public.submission_drafts where venue = '${VENUE.id}'`);
	sql(`delete from public.submissions where venue = '${VENUE.id}'`);
	sql(`delete from public.volunteers where roleid in ('${EDITOR_ROLE}', '${REVIEWER_ROLE}')`);
	sql(`delete from public.roles where id in ('${REVIEWER_ROLE}', '${EDITOR_ROLE}')`);
	sql(`delete from public.submission_types where id = '${TYPE}'`);
}

/** Submit a free paper by the author and co-author, and someone without an account. */
function submit(title: string): string {
	const people = JSON.stringify([
		{ scholar: AUTHOR.id, payment: 0 },
		{ scholar: COAUTHOR.id, payment: 0 },
		{ name: 'Rae Viewer', email: 'rae@else.example' }
	]);
	const answers = `(select jsonb_object_agg(id, case kind when 'statement' then 'agreed' when 'choice' then options[1] else 'x' end) from public.submission_questions where venueid = '${VENUE.id}')`;
	const draft = sql(
		`with d as (insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people, answers) values ('${VENUE.id}', '${AUTHOR.id}', '${TYPE}', '${title}', 'Abstract.', '${people}', ${answers}) returning id) select id from d`
	);
	addManuscript(draft);
	asScholar(AUTHOR.id, `select public.submit_draft('${draft}', 1)`);
	return sql(
		`select id from public.submissions where venue = '${VENUE.id}' and title = '${title}'`
	);
}

async function open(page: Page, email: string, paper: string) {
	await login(email, page, page.context());
	await page.goto(`/venue/${VENUE.path}/submission/${paper}`);
	await page.waitForLoadState('networkidle');
}

test.describe.serial('changing and withdrawing a submitted paper', () => {
	test.beforeAll(() => {
		clean();
		sql(
			`insert into public.roles (id, venueid, name, invited, takes_offers, priority) values ('${EDITOR_ROLE}', '${VENUE.id}', 'Editor', true, false, 0)`
		);
		sql(
			`insert into public.roles (id, venueid, name, invited, takes_offers, priority, approver) values ('${REVIEWER_ROLE}', '${VENUE.id}', 'Reviewer', true, true, 1, '${EDITOR_ROLE}')`
		);
		sql(
			`insert into public.volunteers (scholarid, roleid, expertise, accepted) values ('${EDITOR.id}', '${EDITOR_ROLE}', '', 'accepted')`
		);
		sql(
			`insert into public.submission_types (id, venue, name, description, submission_cost) values ('${TYPE}', '${VENUE.id}', 'Free', 'Free', 0)`
		);
	});
	test.afterAll(clean);

	test('an author asks for a new list, and an editor approves it', async ({ page, browser }) => {
		const paper = submit('Who wrote this');
		await open(page, AUTHOR.email, paper);
		await page.getByTestId('change-authors').click();
		await expect(page.getByTestId('author-change-send')).toBeDisabled();
		await page.getByTestId('draft-person-up-1').click();
		await page.getByTestId('draft-person-remove-2').click();
		await page.getByTestId('draft-add-without-account').click();
		await page.getByTestId('draft-person-name-2').fill('Newly Added');
		await page.getByTestId('draft-person-email-2').fill('newly@else.example');
		await page.getByTestId('author-change-reason').fill('They ran the study.');
		await page.getByTestId('author-change-send').click();
		await expect(page.getByTestId('author-change')).toContainText('They ran the study.');
		await expect(page.getByTestId('author-without-account')).toContainText('Rae Viewer');

		const editor = await (await browser.newContext()).newPage();
		await open(editor, EDITOR.email, paper);
		await expect(editor.getByTestId('author-change-alert')).toBeVisible();
		await expect(editor.getByTestId('author-change')).toContainText('Newly Added');
		await expect(editor.getByTestId('author-change')).toContainText('No longer listed: Rae Viewer');
		await editor.getByTestId('author-change-response').fill('Agreed.');
		await editor.getByTestId('author-change-approve').click();
		// Everyone it emails: the authors, whoever is removed, and whoever joins.
		for (const email of ['AuthorChangeApproved', 'AuthorRemoved', 'AuthorInvited'])
			await expect(editor.getByTestId(`notice-${email}`)).toBeVisible();
		await editor.getByTestId('notice-AuthorRemoved').locator('summary').click();
		await expect(editor.getByTestId('notice-preview')).toContainText('no longer listed');
		await editor.getByTestId('author-change-approve-confirm').click();
		await expect(editor.getByTestId('author-without-account')).toContainText('Newly Added');
		await expect(editor.getByTestId('author-change-alert')).toHaveCount(0);

		await page.reload();
		await expect(page.getByTestId('author-without-account')).toContainText('invited');
		await page.getByTestId('author-change-past').locator('summary').click();
		await expect(page.getByTestId('author-change-past')).toContainText('Agreed.');
	});

	test('an editor removes someone who says they did not write it', async ({ page }) => {
		const paper = submit('Not mine');
		asScholar(COAUTHOR.id, `select public.disclaim_authorship('${paper}')`);
		await open(page, EDITOR.email, paper);
		await expect(page.getByTestId('author-disowned')).toContainText(COAUTHOR.name);
		await page.getByTestId('remove-disowned').click();
		await page.getByTestId('remove-disowned-confirm').click();
		await expect(page.getByTestId('author-disowned')).toHaveCount(0);
		expect(sql(`select cardinality(authors) from public.submissions where id = '${paper}'`)).toBe(
			'1'
		);
	});

	test('an author withdraws a paper nobody was reviewing', async ({ page }) => {
		const paper = submit('Withdrawn early');
		await open(page, AUTHOR.email, paper);
		await page.getByTestId('withdraw-submission').click();
		await page.getByRole('button', { name: WITHDRAW }).click();
		await expect(page.getByTestId('withdrawn')).toBeVisible();
		await expect(page.getByTestId('submission-withdrawn-status')).toBeVisible();
		await expect(page.getByTestId('withdraw-submission')).toHaveCount(0);
		await expect(page.getByTestId('change-authors')).toHaveCount(0);
		expect(sql(`select status from public.submissions where id = '${paper}'`)).toBe('done');
	});

	test('one being reviewed is left for its editor to close out', async ({ page, browser }) => {
		const paper = submit('Withdrawn late');
		passCheck(paper);
		sql(
			`insert into public.assignments (venue, submission, scholar, role, offer, approved) values ('${VENUE.id}', '${paper}', '${REVIEWER.id}', '${REVIEWER_ROLE}', false, true)`
		);
		await open(page, AUTHOR.email, paper);
		await page.getByTestId('withdraw-submission').click();
		await page.getByRole('button', { name: WITHDRAW }).click();
		await expect(page.getByTestId('withdrawn')).toBeVisible();

		const editor = await (await browser.newContext()).newPage();
		await open(editor, EDITOR.email, paper);
		await expect(editor.getByTestId('withdrawn')).toContainText('close it out');
		await expect(editor.getByTestId('completion-blocked')).toBeVisible();
		await expect(editor.getByTestId('submission-open-to-volunteers')).toHaveCount(0);
	});
});
