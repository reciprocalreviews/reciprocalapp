import { expect, test, type Page } from '@playwright/test';
import { login } from '../src/routes/login';
import { addManuscript, asScholar, SEED, sql } from './test-utils';

// A reviewer writing and submitting a review, and an editor reading it (#296). Who may read what
// is the database's rule (supabase/tests/rls/reviews_rls.sql).
const VENUE = SEED.hostingVenue;
const { author2: AUTHOR, ae: EDITOR, r2: REVIEWER } = SEED.scholars;
const EDITOR_ROLE = '5e8a0c71-bd41-11f1-9b6e-3f0c2a7d4e51';
const REVIEWER_ROLE = '5e8a0c72-bd41-11f1-9b6e-3f0c2a7d4e51';
const TYPE = '5e8a0c73-bd41-11f1-9b6e-3f0c2a7d4e51';
const SECRET = 'I think this was published before.';

function clean() {
	sql(`delete from public.submission_drafts where venue = '${VENUE.id}'`);
	sql(`delete from public.submissions where venue = '${VENUE.id}'`);
	sql(`delete from public.volunteers where roleid in ('${EDITOR_ROLE}', '${REVIEWER_ROLE}')`);
	sql(`delete from public.roles where id in ('${REVIEWER_ROLE}', '${EDITOR_ROLE}')`);
	sql(`delete from public.submission_types where id = '${TYPE}'`);
}

/** A paper that REVIEWER has agreed to review. */
function assigned(title: string): string {
	const people = JSON.stringify([{ scholar: AUTHOR.id, payment: 0 }]);
	const answers = `(select jsonb_object_agg(id, case kind when 'statement' then 'agreed' when 'choice' then options[1] else 'x' end) from public.submission_questions where venueid = '${VENUE.id}')`;
	const draft = sql(
		`with d as (insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people, answers) values ('${VENUE.id}', '${AUTHOR.id}', '${TYPE}', '${title}', 'We studied reviews.', '${people}', ${answers}) returning id) select id from d`
	);
	addManuscript(draft);
	asScholar(AUTHOR.id, `select public.submit_draft('${draft}', 1)`);
	const paper = sql(
		`select id from public.submissions where venue = '${VENUE.id}' and title = '${title}'`
	);
	asScholar(EDITOR.id, `select public.pass_check('${paper}')`);
	const invitation = asScholar(
		EDITOR.id,
		`select public.invite_to_review('${paper}', '${REVIEWER_ROLE}', '${REVIEWER.id}', now() + interval '20 days')`
	);
	asScholar(REVIEWER.id, `select public.answer_invitation('${invitation}', 'accepted', '')`);
	return paper;
}

const at = (paper: string) => `/venue/${VENUE.path}/submission/${paper}`;

async function open(page: Page, email: string, path: string) {
	await login(email, page, page.context());
	await page.goto(path);
	await page.waitForLoadState('networkidle');
}

/** The rich text area itself, not the plain box that stands in for it while it loads. */
const editor = (page: Page, name: string) =>
	page.getByRole('textbox', { name }).and(page.locator('[contenteditable]'));
const saved = (page: Page) =>
	expect(page.getByTestId('review-status')).toHaveAttribute('data-status', 'saved');
const sent = (paper: string, event: string) =>
	sql(
		`select count(*) from public.emails where event = '${event}' and args::text like '%${paper}%'`
	);

test.describe.serial('writing a review', () => {
	test.beforeAll(() => {
		clean();
		sql(
			`insert into public.roles (id, venueid, name, invited, priority) values ('${EDITOR_ROLE}', '${VENUE.id}', 'Editor', true, 0)`
		);
		sql(
			`insert into public.roles (id, venueid, name, invited, priority, approver) values ('${REVIEWER_ROLE}', '${VENUE.id}', 'Reviewer', true, 1, '${EDITOR_ROLE}')`
		);
		sql(
			`insert into public.volunteers (scholarid, roleid, expertise, accepted) values ('${EDITOR.id}', '${EDITOR_ROLE}', '', 'accepted'), ('${REVIEWER.id}', '${REVIEWER_ROLE}', '', 'accepted')`
		);
		sql(
			`insert into public.submission_types (id, venue, name, description, submission_cost) values ('${TYPE}', '${VENUE.id}', 'Free', 'Free', 0)`
		);
		sql(
			`insert into public.review_questions (venueid, roleid, kind, prompt, options, required, word_limit, audience, rank) values ('${VENUE.id}', '${REVIEWER_ROLE}', 'text', 'What does it contribute?', '{}', true, 5, 'authors', 0), ('${VENUE.id}', '${REVIEWER_ROLE}', 'scale', 'How sound is it?', '{Unsound,Sound}', true, null, 'reviewers', 1), ('${VENUE.id}', '${REVIEWER_ROLE}', 'text', 'Anything for the editors?', '{}', false, null, 'editors', 2)`
		);
	});
	test.afterAll(clean);

	test('a reviewer writes, comes back, submits and revises, and the editor reads it', async ({
		page,
		browser
	}) => {
		test.slow();
		const paper = assigned('To be read closely');
		await open(page, REVIEWER.email, at(paper));
		await expect(page.getByTestId('review-owed')).toContainText('Reviewer');
		await page.getByTestId('write-review').click();
		await expect(page).toHaveURL(/\/review\//);
		await expect(page.getByTestId('review-due')).toBeVisible();
		await expect(page.getByTestId('review-check-open')).toBeDisabled();

		// Too long, which still saves, but can't be submitted.
		await editor(page, 'What does it contribute?').click();
		await page.keyboard.type('It is far longer than it may be.');
		await saved(page);
		await page.getByRole('radio', { name: 'Unsound' }).check();
		await expect(page.getByTestId('review-problems')).toContainText('Shorten');
		await editor(page, 'Anything for the editors?').click();
		await page.keyboard.type(SECRET);
		await saved(page);

		// The editor isn't told that anything was started.
		const context = await browser.newContext();
		const desk = await context.newPage();
		await open(desk, EDITOR.email, at(paper));
		await expect(desk.getByTestId('assignment-due')).toBeVisible();
		await expect(desk.getByTestId('paper-review')).toHaveCount(0);

		// Back later, from the paper.
		await page.goto(at(paper));
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('review-owed')).toContainText("haven't submitted");
		await page.getByTestId('write-review').click();
		await expect(editor(page, 'Anything for the editors?')).toHaveText(SECRET);
		await expect(page.getByRole('radio', { name: 'Unsound' })).toBeChecked();
		await editor(page, 'What does it contribute?').fill('A new method.');
		await page.getByTestId('review-check-open').click();
		const check = page.getByTestId('review-check-answers');
		await expect(check).toContainText('Unsound');
		await expect(check).toContainText(SECRET);
		await page.getByTestId('review-back').click();
		await page.getByRole('radio', { name: 'Sound', exact: true }).check();
		await page.getByTestId('review-check-open').click();
		await expect(check.getByText('Unsound')).toHaveCount(0);
		await page.getByTestId('review-submit').click();

		// On the paper's page, where it can be revised, and there is nothing left to have time for.
		await expect(page.getByTestId('paper-review')).toContainText('A new method.');
		await expect(page.getByTestId('review-owed')).toHaveCount(0);
		await expect(page.getByTestId('ask-for-time')).toHaveCount(0);
		expect(sent(paper, 'ReviewSubmitted')).toBe('1');

		await desk.reload();
		await expect(desk.getByTestId('paper-review')).toContainText(SECRET);
		await expect(desk.getByTestId('compensation-requested')).toHaveText('Review submitted');
		await expect(desk.getByTestId('assignment-due')).toHaveCount(0);
		await expect(desk.getByTestId('revise-review')).toHaveCount(0);

		// Changes are the reviewer's own until they are submitted.
		await page.getByTestId('revise-review').click();
		await expect(page.getByTestId('review-submitted')).toContainText('You submitted');
		await expect(page.getByTestId('review-check-open')).toBeDisabled();
		await page.getByRole('radio', { name: 'Unsound' }).check();
		await expect(page.getByTestId('review-submitted')).toContainText('Nobody else sees');
		await saved(page);
		await desk.reload();
		await expect(desk.getByTestId('paper-review')).not.toContainText('Unsound');
		await page.getByTestId('review-check-open').click();
		await page.getByTestId('review-submit').click();
		await expect(page.getByTestId('paper-review')).toContainText('Unsound');
		await desk.reload();
		await expect(desk.getByTestId('paper-review')).toContainText('Unsound');
		expect(sent(paper, 'ReviewRevised')).toBe('1');
		await context.close();

		// Its author sees none of it, or that there is any.
		const theirs = await browser.newContext();
		const author = await theirs.newPage();
		await open(author, AUTHOR.email, at(paper));
		await expect(author.getByTestId('submission-abstract')).toBeVisible();
		await expect(author.getByTestId('paper-review')).toHaveCount(0);
		await theirs.close();
	});

	test('a review can be written with only a keyboard, and survives losing the connection', async ({
		page,
		context
	}) => {
		const paper = assigned('Written by keyboard');
		await open(page, REVIEWER.email, at(paper));
		await page.getByTestId('write-review').focus();
		await page.keyboard.press('Enter');
		await expect(page).toHaveURL(/\/review\//);
		const { keyboard } = page;

		await editor(page, 'What does it contribute?').focus();
		await context.setOffline(true);
		await keyboard.type('A method.');
		await expect(page.getByTestId('review-status')).toHaveAttribute('data-status', 'failed');
		await context.setOffline(false);
		await page.getByTestId('review-retry').focus();
		await keyboard.press('Enter');
		await saved(page);

		await page.getByRole('radio', { name: 'Unsound' }).focus();
		await keyboard.press('Space');
		await keyboard.press('ArrowRight');
		await expect(page.getByRole('radio', { name: 'Sound', exact: true })).toBeChecked();
		await expect(page.getByTestId('review-check-open')).toBeEnabled();
		await page.getByTestId('review-check-open').focus();
		await keyboard.press('Enter');
		await expect(page.getByTestId('review-check')).toBeFocused();
		await keyboard.press('Tab');
		await keyboard.press('Enter');
		await expect(page.getByTestId('paper-review')).toContainText('A method.');
	});

	test('a paper that leaves review takes no more reviews, and keeps what was written', async ({
		page
	}) => {
		const paper = assigned('Withdrawn midway');
		const review = asScholar(
			REVIEWER.id,
			`select public.start_review(id) from public.assignments where submission = '${paper}' and scholar = '${REVIEWER.id}'`
		);
		sql(
			`update public.reviews set draft = (select jsonb_build_object(form->0->>'id', 'Half a thought')) where id = '${review}'`
		);
		asScholar(AUTHOR.id, `select public.withdraw_submission('${paper}')`);
		await open(page, REVIEWER.email, `${at(paper)}/review/${review}`);
		await expect(page.getByTestId('review-closed')).toBeVisible();
		await expect(page.getByTestId('review-answers')).toContainText('Half a thought');
		await expect(page.getByTestId('review-check-open')).toHaveCount(0);

		// Somebody else's review is one that doesn't exist.
		const context = await page.context().browser()!.newContext();
		const other = await context.newPage();
		await open(other, EDITOR.email, `${at(paper)}/review/${review}`);
		await expect(other.getByTestId('review-not-found')).toBeVisible();
		await context.close();
	});
});
