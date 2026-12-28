import { expect, test, type Page } from '@playwright/test';
import { login } from '../src/routes/login';
import { asScholar, SEED, sql, addManuscript, passCheck } from './test-utils';

// Co-authors answering the link they were emailed (#291), and what the paper's page then shows.
// What a link may do is the database's rule (supabase/tests/rls/author_invitations_rls.sql).
const VENUE = SEED.hostingVenue;
const { author2: AUTHOR, r3: COAUTHOR, ae: EDITOR, r2: REVIEWER, editor: ADMIN } = SEED.scholars;
const TITLE = 'Asking people whether they wrote it';
const EDITOR_ROLE = '5e8a0c52-bd41-11f1-9b6e-3f0c2a7d4e51';
const REVIEWER_ROLE = '5e8a0c53-bd41-11f1-9b6e-3f0c2a7d4e51';
const TYPE = '5e8a0c54-bd41-11f1-9b6e-3f0c2a7d4e51';
let paper = '';

function clean() {
	sql(`delete from public.submission_drafts where venue = '${VENUE.id}'`);
	sql(
		`delete from public.conflicts where submissionid in (select id from public.submissions where venue = '${VENUE.id}')`
	);
	sql(`delete from public.submissions where venue = '${VENUE.id}'`);
	sql(`delete from public.volunteers where roleid in ('${EDITOR_ROLE}', '${REVIEWER_ROLE}')`);
	sql(`delete from public.roles where id in ('${REVIEWER_ROLE}', '${EDITOR_ROLE}')`);
	sql(`delete from public.submission_types where id = '${TYPE}'`);
}

/** The page the latest link emailed to this address opens. */
const link = (email: string) =>
	sql(
		`select regexp_replace(e.args ->> 0, '^.*/authorship/', '/authorship/') from public.emails e join public.author_invitations i on i.email_id = e.id where e.email = '${email}' order by i.created_at desc limit 1`
	);

async function visit(page: Page, path: string) {
	await page.goto(path);
	await page.waitForLoadState('networkidle');
}

test.describe.serial('answering an invitation to join a paper', () => {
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
		const people = JSON.stringify([
			{ scholar: AUTHOR.id, payment: 0 },
			{ name: 'Rae Viewer', email: 'rae@else.example', affiliation: 'Elsewhere' },
			{ name: 'Not Them', email: 'not@else.example' },
			{ scholar: COAUTHOR.id, payment: 0 }
		]);
		const answers = `(select jsonb_object_agg(id, case kind when 'statement' then 'agreed' when 'choice' then options[1] else 'x' end) from public.submission_questions where venueid = '${VENUE.id}')`;
		const draft = sql(
			`with d as (insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people, answers) values ('${VENUE.id}', '${AUTHOR.id}', '${TYPE}', '${TITLE}', 'Private abstract.', '${people}', ${answers}) returning id) select id from d`
		);
		addManuscript(draft);
		asScholar(AUTHOR.id, `select public.submit_draft('${draft}', 1)`);
		paper = sql(`select id from public.submissions where venue = '${VENUE.id}'`);
		passCheck(paper);
		sql(
			`insert into public.assignments (venue, submission, scholar, role, offer, approved) values ('${VENUE.id}', '${paper}', '${REVIEWER.id}', '${REVIEWER_ROLE}', false, true)`
		);
	});
	test.afterAll(clean);

	test('someone without an account says they did not write it', async ({ page }) => {
		const path = link('not@else.example');
		await visit(page, path);
		await expect(page.getByText(TITLE)).toBeVisible();
		await expect(page.getByText('Not Them')).toBeVisible();
		await expect(page.getByText('Private abstract.')).toHaveCount(0);
		await page.getByTestId('authorship-decline').click();
		await page.getByRole('button', { name: "Tell the editor you didn't write this?" }).click();
		await expect(page.getByTestId('authorship-declined')).toBeVisible();

		await visit(page, path);
		await expect(page.getByTestId('authorship-closed')).toBeVisible();
		await expect(page.getByText(TITLE)).toHaveCount(0);
	});

	test('someone signs in from the link and joins the paper they were reviewing', async ({
		page
	}) => {
		const path = link('rae@else.example');
		await visit(page, path);
		await page.getByTestId('authorship-sign-in').click();
		await page.waitForURL(/\/login\?next=/);
		expect(new URL(page.url()).searchParams.get('next')).toBe(path);

		await login(REVIEWER.email, page, page.context());
		await visit(page, path);
		await expect(page.getByText(`You're signed in as`)).toContainText(REVIEWER.name);
		await page.getByTestId('authorship-accept').click();
		await expect(page.getByTestId('authorship-accepted')).toBeVisible();
		await page.getByRole('link', { name: 'Open the paper' }).click();
		await page.waitForURL(new RegExp(`/submission/${paper}$`));
		await expect(page.getByTestId('author-without-account')).toContainText('Not Them');
	});

	test('its authors and editor see what happened', async ({ page, browser }) => {
		await login(AUTHOR.email, page, page.context());
		await visit(page, `/venue/${VENUE.path}/submission/${paper}`);
		await expect(page.getByTestId('author-without-account')).toContainText(
			"says they didn't write this"
		);
		// Nobody can press someone who has answered, and whoever submitted it did write it.
		await expect(page.getByTestId('invite-author')).toHaveCount(0);
		await expect(page.getByTestId('disclaim-authorship')).toHaveCount(0);

		const coauthor = await (await browser.newContext()).newPage();
		await login(COAUTHOR.email, coauthor, coauthor.context());
		await visit(coauthor, `/venue/${VENUE.path}/submission/${paper}`);
		await coauthor.getByTestId('disclaim-authorship').click();
		await coauthor.getByRole('button', { name: "Tell the editor you didn't write this?" }).click();
		await expect(coauthor.getByTestId('you-disowned')).toBeVisible();

		const editor = await (await browser.newContext()).newPage();
		await login(EDITOR.email, editor, editor.context());
		await visit(editor, `/venue/${VENUE.path}/submission/${paper}`);
		await expect(editor.getByTestId('author-disowned')).toContainText('Not Them');
		await expect(editor.getByTestId('author-disowned')).toContainText(COAUTHOR.name);
		await expect(editor.getByTestId('author-assigned')).toContainText(REVIEWER.name);

		// An admin with a conflict is told nothing about invitations, rather than something false.
		sql(
			`insert into public.conflicts (scholarid, submissionid, reason) values ('${ADMIN.id}', '${paper}', '')`
		);
		const admin = await (await browser.newContext()).newPage();
		await login(ADMIN.email, admin, admin.context());
		await visit(admin, `/venue/${VENUE.path}/submission/${paper}`);
		await expect(admin.getByTestId('author-without-account')).toContainText('no account');
		await expect(admin.getByTestId('author-without-account')).not.toContainText('invited');
		await expect(admin.getByTestId('author-disowned')).toHaveCount(0);
	});

	test('an author emails someone again', async ({ page }) => {
		sql(
			`update public.submission_people set disowned_at = null where submission = '${paper}' and email = 'not@else.example'`
		);
		sql(
			`update public.author_invitations set created_at = now() - interval '31 days', expires_at = now() - interval '1 day'`
		);
		await login(AUTHOR.email, page, page.context());
		await visit(page, `/venue/${VENUE.path}/submission/${paper}`);
		await expect(page.getByTestId('author-without-account')).toContainText('expired');
		await page.getByTestId('invite-author').click();
		await expect(page.getByTestId('author-without-account')).toContainText('invited');
		await expect(page.getByTestId('author-without-account')).not.toContainText('expired');
		await page.getByTestId('invite-author').click();
		await expect(page.getByText('They were emailed less than a minute ago')).toBeVisible();
	});
});
