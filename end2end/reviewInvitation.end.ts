import { expect, test, type Page } from '@playwright/test';
import { login } from '../src/routes/login';
import { addManuscript, asScholar, SEED, settingsPath, sql } from './test-utils';

// An editor inviting people to review a paper, who answer here (#295). Who may do what is the
// database's rule (supabase/tests/rls/review_invitations_rls.sql).
const VENUE = SEED.hostingVenue;
const { author2: AUTHOR, r3: COAUTHOR, ae: EDITOR, r2: REVIEWER, r1: OUTSIDER } = SEED.scholars;
const { author1: ADMIN } = SEED.scholars;
const EDITOR_ROLE = '5e8a0c61-bd41-11f1-9b6e-3f0c2a7d4e51';
const REVIEWER_ROLE = '5e8a0c62-bd41-11f1-9b6e-3f0c2a7d4e51';
const TYPE = '5e8a0c63-bd41-11f1-9b6e-3f0c2a7d4e51';
const POLICY = 'Tell nobody about it.';

function clean() {
	sql(`delete from public.submission_drafts where venue = '${VENUE.id}'`);
	sql(
		`delete from public.conflicts where submissionid in (select id from public.submissions where venue = '${VENUE.id}')`
	);
	sql(`delete from public.submissions where venue = '${VENUE.id}'`);
	sql(`delete from public.volunteers where roleid in ('${EDITOR_ROLE}', '${REVIEWER_ROLE}')`);
	sql(`delete from public.roles where id in ('${REVIEWER_ROLE}', '${EDITOR_ROLE}')`);
	sql(`delete from public.submission_types where id = '${TYPE}'`);
	sql(`update public.venues set reviewing_policies = '', reply_days = 7 where id = '${VENUE.id}'`);
}

/** Submit a paper, still waiting for its editor's check. */
function submit(title: string): string {
	const people = JSON.stringify([
		{ scholar: AUTHOR.id, payment: 0 },
		{ scholar: COAUTHOR.id, payment: 0 }
	]);
	const answers = `(select jsonb_object_agg(id, case kind when 'statement' then 'agreed' when 'choice' then options[1] else 'x' end) from public.submission_questions where venueid = '${VENUE.id}')`;
	const draft = sql(
		`with d as (insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people, answers) values ('${VENUE.id}', '${AUTHOR.id}', '${TYPE}', '${title}', 'We studied invitations.', '${people}', ${answers}) returning id) select id from d`
	);
	addManuscript(draft);
	asScholar(AUTHOR.id, `select public.submit_draft('${draft}', 1)`);
	return sql(
		`select id from public.submissions where venue = '${VENUE.id}' and title = '${title}'`
	);
}

/** Invite someone as the editor, and return the invitation. */
const invite = (paper: string, scholar: string) =>
	asScholar(
		EDITOR.id,
		`select public.invite_to_review('${paper}', '${REVIEWER_ROLE}', '${scholar}', now() + interval '20 days')`
	);

/** Invite someone by address as the editor, and return the path their email links to. Emails are
 * readable by nobody, so the link is read as the database. */
function inviteByEmail(paper: string, name: string, email: string): string {
	asScholar(
		EDITOR.id,
		`select public.invite_by_email('${paper}', '${REVIEWER_ROLE}', '${name}', '${email}', now() + interval '20 days')`
	);
	return emailedLink(email);
}

const emailedLink = (email: string, event = 'ReviewInvitedByEmail') =>
	new URL(
		sql(
			`select args->>3 from public.emails where event = '${event}' and email = '${email}' order by time_sent desc limit 1`
		)
	).pathname;

const pass = (paper: string) => asScholar(EDITOR.id, `select public.pass_check('${paper}')`);

async function open(page: Page, email: string, path: string) {
	await login(email, page, page.context());
	await page.goto(path);
	await page.waitForLoadState('networkidle');
}

const at = (paper: string) => `/venue/${VENUE.path}/submission/${paper}`;

test.describe.serial('inviting reviewers', () => {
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
		sql(
			`insert into public.submission_types (id, venue, name, description, submission_cost) values ('${TYPE}', '${VENUE.id}', 'Free', 'Free', 0)`
		);
	});
	test.afterAll(clean);

	test('an admin says how long people have and what is asked of them', async ({ page }) => {
		await open(page, ADMIN.email, settingsPath('reviewing', VENUE.path));
		await page.getByTestId('venue-reply-days').fill('10');
		await expect
			.poll(() => sql(`select reply_days from public.venues where id = '${VENUE.id}'`))
			.toBe('10');
		await page.getByTestId('venue-reviewing-policies-edit').click();
		await page.keyboard.type(POLICY);
		await page.getByTestId('venue-reviewing-policies-save').click();
		await expect
			.poll(() => sql(`select reviewing_policies from public.venues where id = '${VENUE.id}'`))
			.toBe(POLICY);
	});

	test('an editor returns a paper, then invites a reviewer, who sees its files only after accepting', async ({
		page,
		browser
	}) => {
		test.slow();
		const paper = submit('To be reviewed');
		// Returned, and sent back as it was.
		asScholar(EDITOR.id, `select public.return_submission('${paper}', 'Please check it.')`);
		asScholar(AUTHOR.id, `select public.send_back('${paper}', 1)`);

		await open(page, EDITOR.email, at(paper));
		await page.getByTestId('new-assignment-role').selectOption({ label: 'Reviewer' });
		await page.getByTestId('new-assignment-scholar').fill(REVIEWER.email);
		await page.getByTestId('new-assignment-scholar').blur();
		await expect(page.getByTestId('new-assignment-load')).toBeVisible();
		// Nobody is invited before the check.
		await expect(page.getByTestId('invite-reviewer')).toBeDisabled();
		await page.getByTestId('pass-check').click();
		await expect(page.getByTestId('check-passed')).toBeVisible();
		await expect(page.getByTestId('invite-reviewer')).toBeEnabled();
		await expect(page.getByTestId('new-assignment')).toHaveCount(0);

		// The day chosen outlasts a live update.
		const due = new Date(Date.now() + 40 * 24 * 60 * 60 * 1000).toISOString().slice(0, 10);
		await page.getByTestId('invite-due').fill('2020-01-01');
		await expect(page.getByTestId('invite-reviewer')).toBeDisabled();
		await page.getByTestId('invite-due').fill(due);
		sql(`update public.submissions set note = 'changed' where id = '${paper}'`);
		await expect(page.getByText('changed', { exact: true })).toBeVisible();
		await expect(page.getByTestId('invite-due')).toHaveValue(due);
		await page.getByTestId('invite-reviewer').click();
		const invitee = page.getByTestId('invitee');
		await expect(invitee).toHaveAttribute('data-status', 'invited');
		await expect(invitee).toContainText(REVIEWER.name);

		// The reviewer: an email, a task, and a page with the abstract but not the files or authors.
		const key = sql(`select id from public.review_invitations where submission = '${paper}'`);
		expect(
			sql(
				`select count(*) from public.emails where event = 'ReviewInvited' and scholar = '${REVIEWER.id}' and args->>3 = '${key}'`
			)
		).toBe('1');
		const reviewer = await (await browser.newContext()).newPage();
		await open(reviewer, REVIEWER.email, at(paper));
		await expect(reviewer.getByTestId('paper-file-0')).toHaveCount(0);
		await reviewer.goto(`/scholar/${REVIEWER.id}`);
		await reviewer.getByTestId('review-invitation').getByRole('link').click();
		await expect(reviewer).toHaveURL(new RegExp(`/invitation/${key}$`));
		await expect(reviewer.getByTestId('invitation-abstract')).toHaveText('We studied invitations.');
		await expect(reviewer.getByTestId('invitation-policies')).toHaveText(POLICY);
		await expect(reviewer.getByTestId('invitation-authors')).toHaveCount(0);
		await expect(reviewer.getByText(AUTHOR.name)).toHaveCount(0);
		await reviewer.waitForLoadState('networkidle');
		// Opening it answers nothing.
		expect(sql(`select status from public.review_invitations where id = '${key}'`)).toBe('invited');
		await reviewer.getByTestId('invitation-accept').click();
		await expect(reviewer.getByTestId('invitation-accepted')).toBeVisible();
		await reviewer.getByRole('link', { name: 'Open the paper' }).click();
		await expect(reviewer.getByTestId('paper-file-0')).toBeVisible();
		await expect(reviewer.getByTestId('confirm-assignment')).toHaveCount(0);

		// The editor sees them assigned, due on the day chosen, and can take them off.
		await page.reload();
		await expect(page.getByTestId('invitee')).toHaveCount(0);
		await expect(page.getByTestId('assignment-due')).toContainText(`${Number(due.slice(8))}`);
		await expect(page.getByTestId('return-paper')).toHaveCount(0);
		await page.getByTestId('remove-from-paper').click();
		await page.getByTestId('remove-from-paper-confirm').click();
		await expect(page.getByTestId('assignment-due')).toHaveCount(0);
		await reviewer.reload();
		await expect(reviewer.getByTestId('paper-file-0')).toHaveCount(0);
	});

	test('someone declines, someone has a conflict, and neither reaches the authors', async ({
		page,
		browser
	}) => {
		test.slow();
		const paper = submit('Nobody is free');
		pass(paper);
		const first = invite(paper, REVIEWER.id);
		await open(page, REVIEWER.email, `/invitation/${first}`);
		await page.getByTestId('invitation-note').fill('On leave until March.');
		await page.getByTestId('invitation-decline').click();
		await page.getByRole('button', { name: 'Decline this invitation?' }).click();
		await expect(page.getByTestId('invitation-declined')).toBeVisible();

		const second = invite(paper, OUTSIDER.id);
		// Someone else's invitation says nothing.
		await page.goto(`/invitation/${second}`);
		await expect(page.getByTestId('invitation-missing')).toBeVisible();

		// Following the emailed link signed out says nothing about the paper, and comes back to it.
		const outsider = await (await browser.newContext()).newPage();
		await outsider.goto(`/invitation/${second}`);
		await outsider.waitForLoadState('networkidle');
		await expect(outsider.getByText('Nobody is free')).toHaveCount(0);
		await outsider.getByTestId('invitation-sign-in').click();
		await expect(outsider).toHaveURL(new RegExp(`next=.*${second}`));
		await open(outsider, OUTSIDER.email, `/invitation/${second}`);
		await outsider.getByTestId('invitation-conflict').click();
		await outsider
			.getByRole('button', { name: 'Say you have a conflict with this paper?' })
			.click();
		await expect(outsider.getByTestId('invitation-conflicted')).toBeVisible();

		const editor = await (await browser.newContext()).newPage();
		await open(editor, EDITOR.email, at(paper));
		await expect(editor.getByTestId('invitee')).toHaveCount(2);
		await expect(editor.locator('[data-status=declined]')).toContainText(REVIEWER.name);
		await expect(editor.locator('[data-status=conflicted]')).toContainText(OUTSIDER.name);
		await expect(editor.getByTestId('invitee-note')).toHaveText('On leave until March.');

		const author = await (await browser.newContext()).newPage();
		await open(author, AUTHOR.email, at(paper));
		await expect(author.getByTestId('submission-abstract')).toBeVisible();
		await expect(author.getByTestId('invitee')).toHaveCount(0);
		await expect(author.getByText(REVIEWER.name)).toHaveCount(0);
	});

	test('an editor cancels an invitation, and rejecting the paper cancels the rest', async ({
		page
	}) => {
		const paper = submit('Changed our minds');
		pass(paper);
		const first = invite(paper, REVIEWER.id);
		await open(page, EDITOR.email, at(paper));
		await page.getByTestId('cancel-invitation').click();
		await page.getByTestId('cancel-invitation-confirm').click();
		await expect(page.getByTestId('invitee')).toHaveCount(0);

		const second = invite(paper, REVIEWER.id);
		await page.reload();
		await page.waitForLoadState('networkidle');
		await page.getByTestId('return-paper').click();
		await expect(page.getByTestId('check-cancels')).toContainText('(1)');
		await page.keyboard.type('Please correct it.');
		await page.getByTestId('return-send').click();
		await page.getByRole('button', { name: 'Return this paper to its authors?' }).click();
		await expect(page.getByTestId('invitee')).toHaveCount(0);
		for (const key of [first, second])
			expect(sql(`select status from public.review_invitations where id = '${key}'`)).toBe(
				'cancelled'
			);
	});

	test('an editor sees who is late, and a late answer still counts', async ({ page, browser }) => {
		const paper = submit('Running late');
		pass(paper);
		const key = invite(paper, REVIEWER.id);
		await open(page, EDITOR.email, at(paper));
		await expect(page.getByTestId('invitee')).toHaveCount(1);
		await expect(page.getByTestId('no-answer')).toHaveCount(0);
		sql(
			`update public.review_invitations set reply_by = now() - interval '2 days' where id = '${key}'`
		);
		await page.reload();
		await expect(page.getByTestId('no-answer')).toBeVisible();

		const reviewer = await (await browser.newContext()).newPage();
		await open(reviewer, REVIEWER.email, `/invitation/${key}`);
		await reviewer.getByTestId('invitation-accept').click();
		await expect(reviewer.getByTestId('invitation-accepted')).toBeVisible();
		await page.reload();
		await expect(page.getByTestId('assignment-due')).toBeVisible();
		await expect(page.getByTestId('past-due')).toHaveCount(0);

		sql(
			`update public.assignments set due_at = now() - interval '2 days' where submission = '${paper}' and scholar = '${REVIEWER.id}'`
		);
		await page.reload();
		await expect(page.getByTestId('past-due')).toBeVisible();
		await reviewer.goto(at(paper));
		await expect(reviewer.getByTestId('past-due')).toBeVisible();
		// Being late closes nothing.
		await expect(reviewer.getByTestId('paper-file-0')).toBeVisible();
	});

	test('someone without an account is invited by name, and declines without one', async ({
		page,
		browser
	}) => {
		test.slow();
		const paper = submit('Asked by email');
		pass(paper);
		await open(page, EDITOR.email, at(paper));
		await page.getByTestId('new-assignment-role').selectOption({ label: 'Reviewer' });
		await page.getByTestId('new-assignment-scholar').fill('una@else.example');
		await page.getByTestId('new-assignment-scholar').blur();
		await expect(page.getByTestId('invite-by-email')).toContainText('una@else.example');
		await expect(page.getByTestId('invite-reviewer')).toBeDisabled();
		await page.getByTestId('invite-name').fill('Una Known');
		await page.getByTestId('invite-reviewer').click();
		const invitee = page.getByTestId('invitee');
		await expect(invitee).toContainText('Una Known');
		await expect(invitee).toContainText('una@else.example');
		await expect(invitee).toContainText('no account');
		await expect(page.getByTestId('invite-name')).toHaveCount(0);

		// A second link a while later, and both work.
		const first = emailedLink('una@else.example');
		sql(`update public.review_invitation_links set created_at = now() - interval '1 hour'`);
		await page.getByTestId('invite-again').click();
		await page.getByTestId('invite-again-confirm').click();
		await expect.poll(() => emailedLink('una@else.example')).not.toBe(first);

		const una = await (await browser.newContext()).newPage();
		await una.goto(first);
		await una.waitForLoadState('networkidle');
		await expect(una.getByTestId('invitation-abstract')).toHaveText('We studied invitations.');
		await expect(una.getByTestId('invitation-policies')).toHaveText(POLICY);
		await expect(una.getByTestId('invitation-authors')).toHaveCount(0);
		await expect(una.getByTestId('invitation-accept')).toHaveCount(0);
		await una.getByTestId('invitation-sign-in').click();
		await expect(una).toHaveURL(new RegExp(`next=.*${first.split('/').at(-1)}`));
		await una.goto(emailedLink('una@else.example'));
		await una.waitForLoadState('networkidle');
		await una.getByTestId('invitation-note').fill('Ask my colleague.');
		await una.getByTestId('invitation-decline').click();
		await una.getByRole('button', { name: 'Decline this invitation?' }).click();
		await expect(una.getByTestId('invitation-declined')).toBeVisible();
		await una.goto(first);
		await expect(una.getByTestId('invitation-declined')).toBeVisible();

		await page.reload();
		await expect(invitee).toHaveAttribute('data-status', 'declined');
		await expect(page.getByTestId('invitee-note')).toHaveText('Ask my colleague.');
	});

	test('someone accepts an emailed link with their account, and an author who has one cannot', async ({
		page,
		browser
	}) => {
		test.slow();
		const paper = submit('Forwarded');
		pass(paper);
		const mine = inviteByEmail(paper, 'Rev Iewer', 'rev@else.example');
		await open(page, REVIEWER.email, mine);
		// Whose account it will be is said first, since the link may have been forwarded.
		await expect(page.getByTestId('invitation-account')).toContainText('Rev Iewer');
		await expect(page.getByTestId('invitation-account')).toContainText(REVIEWER.name);
		await page.getByTestId('invitation-accept').click();
		await expect(page.getByTestId('invitation-accepted')).toBeVisible();
		await page.getByRole('link', { name: 'Open the paper' }).click();
		await expect(page.getByTestId('paper-file-0')).toBeVisible();

		const theirs = inviteByEmail(paper, 'For Warded', 'for@else.example');
		const coauthor = await (await browser.newContext()).newPage();
		await open(coauthor, COAUTHOR.email, theirs);
		await coauthor.getByTestId('invitation-accept').click();
		await expect(coauthor.getByTestId('invitation-conflicted')).toBeVisible();

		const editor = await (await browser.newContext()).newPage();
		await open(editor, EDITOR.email, at(paper));
		await expect(editor.getByTestId('invited-as')).toHaveText('invited as Rev Iewer');
		await expect(editor.locator('[data-status=conflicted]')).toContainText('For Warded');
		await expect(editor.locator('[data-status=conflicted]')).not.toContainText(COAUTHOR.name);

		// Someone else with the used link is told only that it was used.
		const other = await (await browser.newContext()).newPage();
		await other.goto(mine);
		await expect(other.getByTestId('invitation-taken')).toBeVisible();
		await other.goto(`/invitation/${'0'.repeat(64)}`);
		await expect(other.getByTestId('invitation-invalid')).toBeVisible();
	});

	test('people are reminded once, and the editor sees when', async ({ page }) => {
		const paper = submit('Remind me');
		pass(paper);
		invite(paper, REVIEWER.id);
		inviteByEmail(paper, 'Una Known', 'una@else.example');
		sql(
			`update public.review_invitations set created_at = now() - interval '9 days', reply_by = now() + interval '1 day' where submission = '${paper}'`
		);
		sql(`select private.remind_invitees()`);
		sql(`select private.remind_invitees()`);
		expect(
			sql(
				`select count(*) from public.emails where event like 'ReviewReminder%' and args->>0 = 'Remind me'`
			)
		).toBe('2');
		await open(page, EDITOR.email, at(paper));
		await expect(page.getByTestId('reminded')).toHaveCount(2);
		await page.context().clearCookies();
		await page.goto(emailedLink('una@else.example', 'ReviewReminderByEmail'));
		await expect(page.getByTestId('invitation-abstract')).toBeVisible();
	});

	test('an editor changes one invitation, and the next is as usual', async ({ page }) => {
		test.slow();
		const paper = submit('One of a kind');
		pass(paper);
		const wording = (email: string) =>
			sql(
				`select coalesce(wording->>'subject', 'ours') from public.emails where event = 'ReviewInvited' and email = '${email}' and args->>0 = 'One of a kind'`
			);
		await open(page, EDITOR.email, at(paper));
		await page.getByTestId('new-assignment-role').selectOption({ label: 'Reviewer' });
		await page.getByTestId('new-assignment-scholar').fill(REVIEWER.email);
		await page.getByTestId('new-assignment-scholar').blur();
		// What they will get, filled in.
		await expect(page.getByTestId('notice-preview')).toContainText('One of a kind');
		await page.getByTestId('notice-edit').click();
		await page.getByTestId('email-subject').fill('');
		await expect(page.getByTestId('invite-reviewer')).toBeDisabled();
		await page.getByTestId('email-subject').fill('A favor: {paper}');
		await expect(page.getByTestId('email-preview')).toContainText('A favor: One of a kind');
		await page.getByTestId('notice-done').click();
		await expect(page.getByTestId('notice-changed')).toBeVisible();
		await page.getByTestId('invite-reviewer').click();
		await expect(page.getByTestId('invitee')).toHaveCount(1);
		expect(wording(REVIEWER.email)).toBe('A favor: {paper}');

		await page.getByTestId('new-assignment-scholar').fill(OUTSIDER.email);
		await page.getByTestId('new-assignment-scholar').blur();
		await expect(page.getByTestId('notice-preview')).toContainText('Can you review');
		await expect(page.getByTestId('notice-changed')).toHaveCount(0);
		await page.getByTestId('invite-reviewer').click();
		await expect(page.getByTestId('invitee')).toHaveCount(2);
		expect(wording(OUTSIDER.email)).toBe('ours');
	});

	test('an editor changes one reminder and turns another off', async ({ page }) => {
		test.slow();
		const paper = submit('Gentle nudges');
		pass(paper);
		invite(paper, REVIEWER.id);
		invite(paper, OUTSIDER.id);
		await open(page, EDITOR.email, at(paper));
		const reviewer = page.getByTestId('invitee').filter({ hasText: REVIEWER.name });
		const outsider = page.getByTestId('invitee').filter({ hasText: OUTSIDER.name });
		await expect(reviewer.getByTestId('reminder')).toContainText('reminder goes out');
		await reviewer.getByTestId('edit-reminder').click();
		await page.getByTestId('notice-edit').click();
		await page.getByTestId('email-subject').fill('Still hoping, {paper}');
		await page.getByTestId('save-reminder-confirm').click();
		await expect(reviewer.getByTestId('reminder')).toContainText('reworded');
		await outsider.getByTestId('toggle-reminder').click();
		await expect(outsider.getByTestId('reminder')).toContainText('no reminder');
		// Opening it again starts from what was saved.
		await reviewer.getByTestId('edit-reminder').click();
		await expect(page.getByTestId('notice-preview')).toContainText('Still hoping, Gentle nudges');
		await page.getByTestId('send-email-close').click();
		await expect(reviewer.getByTestId('edit-reminder')).toBeFocused();

		sql(
			`update public.review_invitations set created_at = now() - interval '9 days', reply_by = now() + interval '1 day' where submission = '${paper}'`
		);
		sql(`select private.remind_invitees()`);
		expect(
			sql(
				`select string_agg(email || ' ' || (wording->>'subject'), ',') from public.emails where event = 'ReviewReminder' and args->>0 = 'Gentle nudges'`
			)
		).toBe(`${REVIEWER.email} Still hoping, {paper}`);
	});

	test('a volunteer whose offer is accepted confirms before opening files', async ({
		page,
		browser
	}) => {
		test.slow();
		const paper = submit('Offered to review');
		pass(paper);
		sql(
			`insert into public.assignments (venue, submission, scholar, role, offer, approved) values ('${VENUE.id}', '${paper}', '${REVIEWER.id}', '${REVIEWER_ROLE}', true, false)`
		);
		await open(page, EDITOR.email, at(paper));
		await page.getByTestId('accept-offer').click();
		await expect(page.getByTestId('notice-preview')).toContainText('Offered to review');
		await page.getByTestId('accept-offer-confirm').click();
		await expect(page.getByTestId('unconfirmed')).toBeVisible();
		expect(
			sql(
				`select count(*) from public.emails where event = 'ReviewOfferAccepted' and scholar = '${REVIEWER.id}' and args->>3 = '${paper}'`
			)
		).toBe('1');

		const reviewer = await (await browser.newContext()).newPage();
		await open(reviewer, REVIEWER.email, at(paper));
		await expect(reviewer.getByTestId('confirm-assignment')).toContainText(POLICY);
		await expect(reviewer.getByTestId('paper-file-0')).toHaveCount(0);
		await reviewer.getByTestId('confirm-agree').click();
		await expect(reviewer.getByTestId('confirm-assignment')).toHaveCount(0);
		await expect(reviewer.getByTestId('paper-file-0')).toBeVisible();
		await page.reload();
		await expect(page.getByTestId('assignment-due')).toBeVisible();
		await expect(page.getByTestId('unconfirmed')).toHaveCount(0);
	});

	test('a reviewer asks for more time, and an editor declines, then agrees', async ({
		page,
		browser
	}) => {
		test.slow();
		const paper = submit('A longer study');
		pass(paper);
		const invitation = invite(paper, REVIEWER.id);
		asScholar(REVIEWER.id, `select public.answer_invitation('${invitation}', 'accepted', '')`);
		const due = () =>
			sql(
				`select (due_at at time zone 'UTC')::date from public.assignments where submission = '${paper}' and scholar = '${REVIEWER.id}'`
			);
		const day = (days: number) =>
			new Date(Date.now() + days * 24 * 60 * 60 * 1000).toISOString().slice(0, 10);
		const first = due();

		await open(page, REVIEWER.email, at(paper));
		await page.getByTestId('ask-for-time').click();
		await page.getByTestId('ask-due').fill(day(5));
		await expect(page.getByTestId('ask-for-time-send')).toBeDisabled();
		await page.getByTestId('ask-due').fill(day(40));
		await page.getByTestId('ask-reason').fill('My data arrived late.');
		await page.getByTestId('ask-for-time-send').click();
		await expect(page.getByTestId('extension-request')).toContainText('Asked for more time');
		await expect(page.getByTestId('change-due')).toHaveCount(0);
		expect(due()).toBe(first);

		// The editor hears of it from their tasks and the venue's list.
		const editor = await (await browser.newContext()).newPage();
		await open(editor, EDITOR.email, `/scholar/${EDITOR.id}`);
		const task = editor.getByTestId('attention').filter({ hasText: 'A longer study' });
		await expect(task).toContainText('Reviewer: 1 asked for more time');
		await task.getByRole('link').click();
		await expect(editor.getByTestId('extension-request')).toContainText('My data arrived late.');
		await editor.getByTestId('decline-extension').click();
		await expect(editor.getByTestId('notice-preview')).toContainText('stays the same');
		await editor.getByTestId('decline-extension-confirm').click();
		await expect(editor.getByTestId('extension-request')).toContainText('More time declined');
		expect(due()).toBe(first);

		// Asking again, the editor gives them part of what they want.
		await page.reload();
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('extension-request')).toContainText('More time declined');
		await page.getByTestId('ask-for-time').click();
		await page.getByTestId('ask-due').fill(day(50));
		await page.getByTestId('ask-for-time-send').click();
		await expect(page.getByTestId('extension-request')).toContainText('Asked for more time');
		await editor.reload();
		await editor.waitForLoadState('networkidle');
		await editor.getByTestId('change-due').click();
		await expect(editor.getByTestId('change-due-day')).toHaveValue(day(50));
		await editor.getByTestId('change-due-day').fill('');
		await expect(editor.getByTestId('change-due-confirm')).toBeDisabled();
		await editor.getByTestId('change-due-day').fill(day(30));
		await expect(editor.getByTestId('notice-preview')).toContainText('New due date');
		await editor.getByTestId('change-due-confirm').click();
		await expect(editor.getByTestId('extension-request')).toHaveCount(0);
		await expect.poll(due).toBe(day(30));
		expect(
			sql(
				`select string_agg(event, ',' order by event) from public.emails where args->>0 = 'A longer study' and event in ('ExtensionRequested', 'ExtensionDeclined', 'DueDateChanged')`
			)
		).toBe('DueDateChanged,ExtensionDeclined,ExtensionRequested,ExtensionRequested');
	});

	test('the list says which papers need something', async ({ page }) => {
		test.slow();
		const late = submit('Overdue review');
		pass(late);
		asScholar(
			REVIEWER.id,
			`select public.answer_invitation('${invite(late, REVIEWER.id)}', 'accepted', '')`
		);
		invite(late, OUTSIDER.id);
		sql(
			`update public.assignments set due_at = now() - interval '1 day' where submission = '${late}' and scholar = '${REVIEWER.id}'`
		);
		sql(
			`update public.review_invitations set reply_by = now() - interval '1 day' where submission = '${late}' and status = 'invited'`
		);
		const fine = submit('All is well');
		pass(fine);
		invite(fine, REVIEWER.id);
		pass(submit('Nobody asked'));
		submit('Not checked yet');
		await open(page, EDITOR.email, `/venue/${VENUE.path}/submissions`);
		const row = (title: string) => page.getByRole('row').filter({ hasText: title });
		await expect(row('Overdue review').getByTestId('need-past_due')).toContainText('1 past due');
		await expect(row('Overdue review').getByTestId('need-unanswered')).toBeVisible();
		await expect(row('Nobody asked').getByTestId('need-too_few')).toContainText('1 more needed');
		await expect(row('All is well')).toBeVisible();
		await page.getByTestId('submissions-attention-filter').click();
		await expect(row('All is well')).toHaveCount(0);
		await expect(row('Nobody asked')).toBeVisible();
		await expect(row('Not checked yet')).toBeVisible();

		// Whoever is reviewing one is told none of it.
		await page.context().clearCookies();
		await open(page, REVIEWER.email, `/venue/${VENUE.path}/submissions`);
		await expect(row('Overdue review')).toBeVisible();
		await expect(page.getByTestId('submissions-attention-filter')).toHaveCount(0);
		await expect(page.locator('[data-testid^="need-"]')).toHaveCount(0);
	});
});
