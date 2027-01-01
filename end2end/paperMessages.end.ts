import { expect, test, type Page } from '@playwright/test';
import { login } from '../src/routes/login';
import { addManuscript, asScholar, SEED, sql } from './test-utils';

// Editors writing to a paper's reviewers, and its authors (#297). Who is in which conversation is
// the database's rule (supabase/tests/rls/paper_messages_rls.sql and author_messages_rls.sql), as is when reviewers can discuss a paper (reviewer_discussions_rls.sql).
const VENUE = SEED.hostingVenue;
const { author2: AUTHOR, ae: EDITOR, r2: REVIEWER, r1: SECOND } = SEED.scholars;
const EDITOR_ROLE = '6f8a0c71-bd41-11f1-9b6e-3f0c2a7d4e51';
const REVIEWER_ROLE = '6f8a0c72-bd41-11f1-9b6e-3f0c2a7d4e51';
const TYPE = '6f8a0c73-bd41-11f1-9b6e-3f0c2a7d4e51';
const SECRET = 'I once shared an office with someone cited here.';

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

/** REVIEWER or another's review, submitted. */
function reviewed(paper: string, writer: string, answer = 'A new idea.'): string {
	const id = asScholar(
		writer,
		`select public.start_review(id) from public.assignments where submission = '${paper}' and scholar = '${writer}'`
	);
	sql(
		`update public.reviews set draft = jsonb_build_object(form->0->>'id', '${answer}', form->1->>'id', 'Sound') where id = '${id}'`
	);
	asScholar(
		writer,
		`select public.submit_review('${id}', ${sql(`select revision from public.reviews where id = '${id}'`)})`
	);
	return id;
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
test.describe.serial('writing messages', () => {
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

	test('an editor and a reviewer write to each other, and nobody else can tell', async ({
		page,
		browser
	}) => {
		test.slow();
		const paper = assigned('To be talked about', [REVIEWER, SECOND]);
		await open(page, EDITOR.email, at(paper));
		// One among the editors, one with the authors, and one with each reviewer.
		await expect(page.getByTestId('conversation')).toHaveCount(4);
		const theirs = sql(
			`select id from public.paper_conversations where submission = '${paper}' and reviewer = '${REVIEWER.id}'`
		);
		await page.locator(`a[href$="${theirs}"]`).click();
		await expect(page).toHaveURL(/\/messages\//);
		await expect(page.getByTestId('message-send')).toBeDisabled();
		await editor(page, 'Your message').click();
		await page.keyboard.type('Could you look at the metods?');
		await page.getByTestId('message-send').click();
		await expect(page.getByTestId('message-body')).toHaveText('Could you look at the metods?');
		await expect(editor(page, 'Your message')).toHaveText('');

		// Fixed while it still can be.
		await page.getByTestId('message-edit').click();
		await expect(page.getByTestId('message-save')).toBeDisabled();
		await editor(page, 'Edit your message').fill('Could you look at the methods?');
		await page.getByTestId('message-save').click();
		await expect(page.getByTestId('message-body')).toHaveText('Could you look at the methods?');
		await expect(page.getByTestId('message-edited')).toBeVisible();

		// The reviewer finds it, from an editor with no name, and answers.
		const context = await browser.newContext();
		const desk = await context.newPage();
		await open(desk, REVIEWER.email, `/scholar/${REVIEWER.id}`);
		await expect(desk.getByTestId('unread-messages')).toContainText('1');
		await desk.goto(at(paper));
		await expect(desk.getByTestId('conversation')).toHaveCount(1);
		await expect(desk.getByTestId('conversation-unread')).toHaveText('1 unread');
		await desk.getByTestId('conversation-link').click();
		const message = desk.getByTestId('message');
		await expect(message).toContainText('Editor');
		await expect(message.getByRole('link')).toHaveCount(0);
		await expect(message.getByTestId('message-withdraw')).toHaveCount(0);
		await desk.waitForLoadState('networkidle');
		await editor(desk, 'Your message').click();
		await desk.keyboard.type(SECRET);
		await desk.getByTestId('message-send').click();
		await expect(desk.getByTestId('message')).toHaveCount(2);
		// Read, so no longer waiting.
		await desk.goto(at(paper));
		await expect(desk.getByTestId('conversation')).toHaveCount(1);
		await expect(desk.getByTestId('conversation-unread')).toHaveCount(0);

		// The editor sees whose it is, by coming back to the page.
		await page.reload();
		await expect(page.getByTestId('message').last()).toContainText(SECRET);
		await expect(page.getByTestId('message').last().getByRole('link')).toHaveCount(1);

		// Withdrawn, it is gone for the reviewer and not for its writer.
		const withdraw = page.getByTestId('message-withdraw');
		await withdraw.click();
		await withdraw.click();
		await expect(page.getByTestId('message-withdrawn')).toBeVisible();
		await expect(page.getByTestId('message-body').first()).toContainText('methods');
		await desk.goto(`${at(paper)}/messages/${theirs}`);
		await expect(desk.getByTestId('message-withdrawn')).toBeVisible();
		await expect(desk.getByTestId('messages')).not.toContainText('methods');
		await context.close();

		// Another reviewer, and an author, are told only that there is no such conversation.
		for (const { email } of [SECOND, AUTHOR]) {
			const other = await browser.newContext();
			const outside = await other.newPage();
			await open(outside, email, `${at(paper)}/messages/${theirs}`);
			await expect(outside.getByTestId('messages-not-found')).toBeVisible();
			await expect(outside.locator('main')).not.toContainText(SECRET);
			await other.close();
		}
		const other = await browser.newContext();
		const author = await other.newPage();
		await open(author, AUTHOR.email, at(paper));
		await expect(author.getByTestId('submission-abstract')).toBeVisible();
		await expect(author.getByTestId('conversation')).toHaveCount(1);
		await other.close();
	});

	test('a message can be sent with only a keyboard, and is not lost by leaving', async ({
		page
	}) => {
		const paper = assigned('Written by keyboard alone');
		await open(page, REVIEWER.email, at(paper));
		await page.getByTestId('conversation-link').focus();
		await page.keyboard.press('Enter');
		await expect(page).toHaveURL(/\/messages\//);
		await editor(page, 'Your message').focus();
		await page.keyboard.type('A question.');

		// Asked before leaving with something unsent.
		page.once('dialog', (dialog) => dialog.dismiss());
		await page.locator('main').getByRole('link', { name: 'Written by keyboard alone' }).focus();
		await page.keyboard.press('Enter');
		await expect(page).toHaveURL(/\/messages\//);
		await expect(editor(page, 'Your message')).toHaveText('A question.');

		await page.getByTestId('message-send').focus();
		await page.keyboard.press('Enter');
		await expect(page.getByTestId('message-body')).toHaveText('A question.');

		// Once the paper leaves review, what was said stays and nothing is added.
		sql(`update public.submissions set stage = 'rejected' where id = '${paper}'`);
		await page.reload();
		await expect(page.getByTestId('messages-closed')).toBeVisible();
		await expect(page.getByTestId('message-body')).toHaveText('A question.');
		await expect(page.getByTestId('message-send')).toHaveCount(0);
	});

	test('an author asks, an editor answers by role, and a reviewer cannot tell', async ({
		page,
		browser
	}) => {
		test.slow();
		const question = 'Could we have two more weeks?';
		const paper = assigned('Asked about by its author');
		const theirs = sql(
			`select id from public.paper_conversations where submission = '${paper}' and kind = 'authors'`
		);
		// The author writes first.
		await open(page, AUTHOR.email, at(paper));
		await page.getByTestId('conversation-link').click();
		await expect(page).toHaveURL(/\/messages\//);
		await expect(page.locator('main')).toContainText("Reviewers can't");
		await page.waitForLoadState('networkidle');
		await editor(page, 'Your message').click();
		await page.keyboard.type(question);
		await page.getByTestId('message-send').click();
		await expect(page.getByTestId('message-body')).toHaveText(question);

		// The editor is told who asked.
		const context = await browser.newContext();
		const desk = await context.newPage();
		await open(desk, EDITOR.email, `${at(paper)}/messages/${theirs}`);
		await expect(desk.getByTestId('message')).toContainText('Author');
		await expect(desk.getByTestId('message').getByRole('link')).toHaveCount(1);
		await editor(desk, 'Your message').click();
		await desk.keyboard.type('Two weeks is fine.');
		await desk.getByTestId('message-send').click();
		await expect(desk.getByTestId('message')).toHaveCount(2);
		await context.close();

		// The author finds the answer, from an editor with no name.
		await page.goto(`/scholar/${AUTHOR.id}`);
		await expect(page.getByTestId('unread-messages').first()).toContainText('1');
		await page.goto(`${at(paper)}/messages/${theirs}`);
		const answer = page.getByTestId('message').last();
		await expect(answer).toContainText('Two weeks is fine.');
		await expect(answer).toContainText('Editor');
		await expect(answer.getByRole('link')).toHaveCount(0);

		// The paper's reviewer has only their own conversation, and is told this one doesn't exist.
		const other = await browser.newContext();
		const outside = await other.newPage();
		await open(outside, REVIEWER.email, at(paper));
		await expect(outside.getByTestId('conversation')).toHaveCount(1);
		await outside.goto(`${at(paper)}/messages/${theirs}`);
		await expect(outside.getByTestId('messages-not-found')).toBeVisible();
		await expect(outside.locator('main')).not.toContainText(question);
		await other.close();

		// A rejection doesn't end it, and withdrawing does.
		sql(`update public.submissions set stage = 'rejected' where id = '${paper}'`);
		await page.reload();
		await expect(page.getByTestId('message-send')).toBeVisible();
		sql(`update public.submissions set stage = 'withdrawn' where id = '${paper}'`);
		await page.reload();
		await expect(page.getByTestId('messages-closed')).toContainText('withdrawn');
		await expect(page.getByTestId('message-send')).toHaveCount(0);
		await expect(page.getByTestId('message')).toHaveCount(2);
	});

	test('reviewers discuss a paper under their labels, and an editor hides a message', async ({
		page,
		browser
	}) => {
		test.slow();
		sql(`update public.venues set discussion_opens = 'editor' where id = '${VENUE.id}'`);
		const paper = assigned('Discussed by its reviewers', [REVIEWER, SECOND]);
		reviewed(paper, REVIEWER.id);

		// The editor opens it, which the reviewer couldn't tell was possible.
		const context = await browser.newContext();
		const desk = await context.newPage();
		await open(desk, REVIEWER.email, at(paper));
		await expect(desk.getByTestId('conversation')).toHaveCount(1);
		await expect(desk.getByTestId('discussion-state')).toHaveCount(0);
		await open(page, EDITOR.email, at(paper));
		await page.getByTestId('open-discussion').click();
		await expect(page.getByTestId('discussion-state')).toHaveCount(0);
		await expect(page.getByTestId('conversation')).toHaveCount(5);
		const discussion = sql(
			`select id from public.paper_conversations where submission = '${paper}' and kind = 'reviewers'`
		);

		// The reviewer writes, told what the others call them.
		await desk.reload();
		await expect(desk.getByTestId('conversation')).toHaveCount(2);
		await desk.locator(`a[href$="${discussion}"]`).click();
		await expect(desk).toHaveURL(/\/messages\//);
		await expect(desk.locator('main')).toContainText(/know you as Reviewer \d+, not by name/);
		await desk.waitForLoadState('networkidle');
		await editor(desk, 'Your message').click();
		await desk.keyboard.type(SECRET);
		await desk.getByTestId('message-send').click();
		await expect(desk.getByTestId('message-body')).toHaveText(SECRET);

		// Someone who hasn't submitted is told there is no such conversation.
		const other = await browser.newContext();
		const second = await other.newPage();
		await open(second, SECOND.email, `${at(paper)}/messages/${discussion}`);
		await expect(second.getByTestId('messages-not-found')).toBeVisible();
		reviewed(paper, SECOND.id, 'Nothing new.');
		await second.reload();
		await expect(second.getByTestId('message-body')).toHaveText(SECRET);
		await expect(second.getByTestId('message')).toContainText(/Reviewer \d+/);
		await expect(second.getByTestId('message').getByRole('link')).toHaveCount(0);
		await expect(second.getByTestId('message-hide')).toHaveCount(0);

		// The reviews are there to read, and a revised one is said to be.
		await second.getByTestId('discussed-reviews').locator('summary').click();
		await expect(second.getByTestId('paper-review')).toHaveCount(2);
		reviewed(paper, REVIEWER.id, 'An older idea.');
		await second.reload();
		const revised = second.getByTestId('review-revised');
		await expect(revised).toContainText(/Reviewer \d+ revised their review/);
		await second.waitForLoadState('networkidle');
		await editor(second, 'Your message').click();
		await second.keyboard.type('Not sent yet');
		await revised.getByRole('button').click();
		await expect(second.getByTestId('discussed-reviews')).toContainText('An older idea.');
		await expect(editor(second, 'Your message')).toHaveText('Not sent yet');

		// An editor knows who wrote it, and hides it from the others.
		await page.goto(`${at(paper)}/messages/${discussion}`);
		await expect(page.getByTestId('message').getByRole('link')).toHaveCount(1);
		await page.getByTestId('message-hide').click();
		await expect(page.getByTestId('message-hidden')).toContainText(
			'hidden from the other reviewers'
		);
		await expect(page.getByTestId('message-body')).toHaveText(SECRET);
		second.once('dialog', (dialog) => dialog.accept());
		await second.reload();
		await expect(second.getByTestId('message-hidden')).toBeVisible();
		await expect(second.locator('main')).not.toContainText(SECRET);
		await desk.reload();
		await expect(desk.getByTestId('message-hidden')).toContainText('from the other reviewers');
		await expect(desk.getByTestId('message-body')).toHaveText(SECRET);
		await context.close();
		await other.close();
		sql(`update public.venues set discussion_opens = default where id = '${VENUE.id}'`);
	});

	test('an admin chooses when reviewers can discuss a paper', async ({ page }) => {
		const chosen = () => sql(`select discussion_opens from public.venues where id = '${VENUE.id}'`);
		await open(page, SEED.scholars.editor.email, `/venue/${VENUE.path}/settings#between-reviewers`);
		const choice = page.getByTestId('venue-discussion-opens');
		await expect(choice).toBeVisible();
		await choice.selectOption('complete');
		await expect.poll(chosen).toBe('complete');
		await choice.selectOption('submitted');
		await expect.poll(chosen).toBe('submitted');
	});
});
