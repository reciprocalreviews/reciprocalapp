import { expect, test, type Page } from '@playwright/test';
import { login } from '../src/routes/login';
import { addManuscript, asScholar, SEED, sql } from './test-utils';

// A reviewer writing and submitting a review, and an editor reading it (#296). Who may read what
// is the database's rule (supabase/tests/rls/reviews_rls.sql).
const VENUE = SEED.hostingVenue;
const { author2: AUTHOR, ae: EDITOR, r2: REVIEWER, r1: SECOND } = SEED.scholars;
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

/** A paper that REVIEWER, or others, have agreed to review. */
function assigned(title: string, reviewers: { id: string }[] = [REVIEWER]): string {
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
	for (const { id } of reviewers) {
		const invitation = asScholar(
			EDITOR.id,
			`select public.invite_to_review('${paper}', '${REVIEWER_ROLE}', '${id}', now() + interval '20 days')`
		);
		asScholar(id, `select public.answer_invitation('${invitation}', 'accepted', '')`);
	}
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
			`insert into public.compensation (submission_type, role, amount) values ('${TYPE}', '${REVIEWER_ROLE}', 5), ('${TYPE}', '${EDITOR_ROLE}', 0) on conflict (submission_type, role) do update set amount = excluded.amount`
		);
		sql(
			`insert into public.tokens (venue, currency) select '${VENUE.id}', '${SEED.otherCurrency}' from generate_series(1, 5)`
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

	/** Submit someone's review of a paper, saying one thing, and another to the editors. */
	function review(paper: string, said: string, writer: string = REVIEWER.id, secret = ''): string {
		const id = asScholar(
			writer,
			`select public.start_review(id) from public.assignments where submission = '${paper}' and scholar = '${writer}'`
		);
		sql(
			`update public.reviews set draft = (select jsonb_build_object(form->0->>'id', '${said}', form->1->>'id', 'Sound', form->2->>'id', '${secret}')) where id = '${id}'`
		);
		asScholar(
			writer,
			`select public.submit_review('${id}', ${sql(`select revision from public.reviews where id = '${id}'`)})`
		);
		return id;
	}

	test('an editor asks for improvements, then accepts the review, which pays for it', async ({
		page,
		browser
	}) => {
		test.slow();
		const paper = assigned('To be improved');
		review(paper, 'It is good.');
		await open(page, EDITOR.email, at(paper));
		await expect(page.getByTestId('review-waiting')).toBeVisible();
		// Nobody is paid around their review, or taken off the paper, or closed over.
		await expect(page.getByTestId('answer-review')).toBeVisible();
		await expect(page.getByTestId('remove-from-paper')).toHaveCount(0);
		await expect(page.getByTestId('completion-blocked')).toHaveCount(0);

		await page.getByTestId('return-review').click();
		await expect(page.getByTestId('return-review-confirm')).toBeDisabled();
		await editor(page, 'what to improve').click();
		await page.keyboard.type('Say what is good.');
		await page.getByTestId('return-review-confirm').click();
		await expect(page.getByTestId('review-outcome')).toHaveAttribute('data-outcome', 'returned');
		await expect(page.getByTestId('review-returned')).toBeVisible();
		await expect(page.getByTestId('assignment-due')).toBeVisible();
		expect(sent(paper, 'ReviewReturned')).toBe('1');
		// The email never quotes the message.
		expect(
			sql(
				`select count(*) from public.emails where args::text || coalesce(message, '') like '%Say what is good%'`
			)
		).toBe('0');

		const context = await browser.newContext();
		const writer = await context.newPage();
		await open(writer, REVIEWER.email, at(paper));
		await expect(writer.getByTestId('review-to-improve')).toBeVisible();
		await expect(writer.getByTestId('accept-review')).toHaveCount(0);
		await writer.getByTestId('improve-review').click();
		await expect(writer.getByTestId('review-outcome')).toContainText('Say what is good.');
		await expect(writer.getByTestId('review-due')).toBeVisible();
		await editor(writer, 'What does it contribute?').fill('A good method.');
		await writer.getByTestId('review-check-open').click();
		await writer.getByTestId('review-submit').click();
		await expect(writer.getByTestId('paper-review')).toContainText('A good method.');
		await expect(writer.getByTestId('review-to-improve')).toHaveCount(0);

		await page.reload();
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('review-waiting')).toBeVisible();
		await page.getByTestId('review-history-open').click();
		await expect(page.getByTestId('review-history')).toContainText('It is good.');
		await expect(page.getByTestId('review-history')).toContainText('Say what is good.');
		await page.getByTestId('review-history-close').click();
		await page.getByTestId('accept-review').click();
		await page.getByTestId('accept-review-confirm').click();
		await expect(page.getByTestId('review-outcome')).toHaveAttribute('data-outcome', 'accepted');
		await expect(page.getByTestId('review-outcome')).toContainText('was paid');
		// Accepting one doesn't end the review.
		await expect(page.getByTestId('completion-blocked')).toHaveCount(0);
		await expect(page.getByTestId('mark-submission-done')).toHaveCount(0);
		expect(sent(paper, 'WorkCompensated')).toBe('1');
		await writer.reload();
		await expect(writer.getByTestId('review-outcome')).toContainText('You were paid');
		await context.close();
	});

	test('someone who submitted no review is removed on closing, never paid', async ({ page }) => {
		const paper = assigned('Never reviewed');
		await open(page, EDITOR.email, at(paper));
		await expect(page.getByTestId('completion-blocked')).toHaveCount(0);
		const row = page.locator('tr', { has: page.getByTestId('remove-from-paper') });
		await expect(row).toHaveCount(1);
		await expect(row.getByTestId('complete-assignment')).toHaveCount(0);
		// It can be closed once its authors withdraw it.
		asScholar(AUTHOR.id, `select public.withdraw_submission('${paper}')`);
		await page.reload();
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('close-out-no-review')).toBeVisible();
		await expect(page.getByTestId('close-out-pay')).toHaveCount(0);
		await page.getByTestId('close-out').click();
		await page.getByTestId('close-out-confirm').click();
		await expect(page.getByTestId('completion-blocked')).toHaveCount(0);
		expect(sql(`select status from public.submissions where id = '${paper}'`)).toBe('done');
		expect(sent(paper, 'WorkCompensated')).toBe('0');
		expect(
			sql(
				`select count(*) from public.assignments where submission = '${paper}' and scholar = '${REVIEWER.id}'`
			)
		).toBe('0');
	});

	test('an editor withholds a review without paying, and its writer reads why', async ({
		page,
		browser
	}) => {
		const paper = assigned('To be withheld');
		const id = review(paper, 'It is rubbish.');
		await open(page, EDITOR.email, at(paper));
		await page.getByTestId('withhold-review').click();
		await editor(page, 'reason').click();
		await page.keyboard.type('It is unkind.');
		// Whether to pay is asked, never assumed.
		await expect(page.getByTestId('withhold-review-confirm')).toBeDisabled();
		await page.getByRole('radio', { name: 'No', exact: true }).check();
		await expect(
			page.getByTestId('send-email').locator('iframe').contentFrame().locator('body')
		).toContainText("isn't paying for it");
		await page.getByTestId('withhold-review-confirm').click();
		await expect(page.getByTestId('review-outcome')).toHaveAttribute('data-outcome', 'withheld');
		await expect(page.getByTestId('assignment-withheld')).toBeVisible();
		await expect(page.getByTestId('approve-assignment')).toHaveCount(0);
		expect(sent(paper, 'ReviewWithheld')).toBe('1');
		expect(sent(paper, 'WorkCompensated')).toBe('0');

		const context = await browser.newContext();
		const writer = await context.newPage();
		await open(writer, REVIEWER.email, `${at(paper)}/review/${id}`);
		await expect(writer.getByTestId('review-outcome')).toContainText('It is unkind.');
		await expect(writer.getByTestId('review-outcome')).toContainText("weren't paid");
		await expect(writer.getByTestId('review-answers')).toContainText('It is rubbish.');
		await expect(writer.getByTestId('review-answers')).not.toContainText('authors will see');
		await expect(writer.getByTestId('review-check-open')).toHaveCount(0);
		await context.close();
	});

	test('reviewers read each other’s reviews once they submit, under labels', async ({
		page,
		browser
	}) => {
		test.slow();
		// The admin chooses what reviewers are called.
		await open(page, SEED.scholars.editor.email, `/venue/${VENUE.path}/settings#between-reviewers`);
		await expect(page.getByTestId('venue-reviewers-named')).not.toBeChecked();
		await expect(page.getByTestId('venue-reviews-separate')).not.toBeChecked();
		await page.getByTestId('venue-reviewer-labels').selectOption('animals');
		await expect
			.poll(() => sql(`select reviewer_label_set from public.venues where id = '${VENUE.id}'`))
			.toBe('animals');

		const paper = assigned('Read by two', [REVIEWER, SECOND]);
		review(paper, 'It is new.', SECOND.id, SECRET);
		const context = await browser.newContext();
		const reader = await context.newPage();
		await open(reader, REVIEWER.email, at(paper));
		await expect(reader.getByTestId('review-owed')).toBeVisible();
		await expect(reader.getByTestId('paper-review')).toHaveCount(0);
		await reader.getByTestId('write-review').click();
		await expect(reader.getByTestId('review-seen-as')).toContainText(/Reviewer [A-Z][a-z]+, not/);
		await editor(reader, 'What does it contribute?').fill('It is old.');
		await reader.getByRole('radio', { name: 'Sound', exact: true }).check();
		await reader.getByTestId('review-check-open').click();
		await reader.getByTestId('review-submit').click();

		const other = reader.getByTestId('paper-review').filter({ hasText: 'It is new.' });
		await expect(reader.getByTestId('paper-review')).toHaveCount(2);
		await expect(other.getByRole('heading')).toHaveText(/^\s*Reviewer [A-Z][a-z]+\s*$/);
		await expect(other).toContainText('only the editors can see');
		await expect(reader.getByTestId('review-waiting')).toHaveCount(0);
		// Nowhere on the page, nor in anything it was sent.
		await expect(reader.locator('body')).not.toContainText(SECRET);
		await expect(reader.locator('body')).not.toContainText(SECOND.name);
		const label = ((await other.getByRole('heading').textContent()) ?? '').trim();
		await context.close();

		// The editor sees both.
		const desk = await (await browser.newContext()).newPage();
		await open(desk, EDITOR.email, at(paper));
		const heading = desk.getByTestId('paper-review').filter({ hasText: 'It is new.' });
		await expect(heading.getByRole('heading')).toContainText(`${label}:`);
		await expect(heading.getByRole('heading')).toContainText(SECOND.name);
		await desk.context().close();
		sql(`update public.venues set reviewer_label_set = 'numbers' where id = '${VENUE.id}'`);
	});

	test('a late reviewer is reminded, and the editor is told what is late and what is ready', async ({
		page
	}) => {
		test.slow();
		const paper = assigned('Slow to come', [REVIEWER, SECOND]);
		const row = (id: string) =>
			sql(`select id from public.assignments where submission = '${paper}' and scholar = '${id}'`);
		await open(page, EDITOR.email, at(paper));
		const reviewer = page.locator('tr').filter({ hasText: REVIEWER.name }).first();
		const second = page.locator('tr').filter({ hasText: SECOND.name }).first();

		// One reminder is mentioned at a time, unless the first is turned off.
		const soon = reviewer.getByTestId('review-reminder-due_soon');
		const overdue = reviewer.getByTestId('review-reminder-overdue');
		await expect(soon).toContainText('reminder goes out');
		await expect(overdue).toHaveCount(0);
		await reviewer.getByTestId('toggle-reminder-due_soon').click();
		await expect(soon).toContainText('no reminder before');
		await expect(overdue).toContainText('if it');
		await reviewer.getByTestId('edit-reminder-overdue').click();
		await page.getByTestId('notice-edit').click();
		await page.getByTestId('email-subject').fill('Any news on {paper}?');
		await page.getByTestId('save-reminder-confirm').click();
		await expect(overdue).toContainText('reworded');
		await expect(second.getByTestId('review-reminder-due_soon')).toContainText('goes out');

		// Both a day late, and the job runs twice.
		sql(
			`update public.assignments set due_at = now() - interval '25 hours' where id in ('${row(REVIEWER.id)}', '${row(SECOND.id)}')`
		);
		sql(`select private.remind_reviewers()`);
		sql(`select private.remind_reviewers()`);
		expect(sent(paper, 'ReviewDueSoon')).toBe('0');
		expect(sent(paper, 'ReviewOverdue')).toBe('2');
		expect(sent(paper, 'ReviewOverdueToEditors')).toBe('1');
		expect(
			sql(
				`select wording->>'subject' from public.emails where event = 'ReviewOverdue' and email = '${REVIEWER.email}' and args::text like '%${paper}%'`
			)
		).toBe('Any news on {paper}?');
		await page.reload();
		await expect(reviewer.getByTestId('past-due')).toBeVisible();
		await expect(reviewer.getByTestId('review-reminded')).toContainText('reminded');
		await expect(overdue).toHaveCount(0);

		// One submits, which is something to do, once, and no longer late.
		review(paper, 'Sorry it is late.');
		await page.reload();
		await expect(reviewer.getByTestId('past-due')).toHaveCount(0);
		await expect(reviewer.getByTestId('review-reminded')).toHaveCount(0);
		await page.goto(`/scholar/${EDITOR.id}`);
		const task = page.getByTestId('attention').filter({ hasText: 'Slow to come' });
		await expect(task).toContainText('1 submitted and ready to answer');
		await expect(task).toContainText('1 past due');
		await expect(page.locator('tr').filter({ hasText: 'Slow to come' })).toHaveCount(1);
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
