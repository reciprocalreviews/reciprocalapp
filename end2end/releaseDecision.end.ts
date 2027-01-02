import { expect, test, type Page } from '@playwright/test';
import { login } from '../src/routes/login';
import { addManuscript, asScholar, SEED, sql } from './test-utils';

// Recommending a decision, releasing it, and reading it (#298). Who may do and read what is the
// database's rule (supabase/tests/rls/decision_release_rls.sql).
const VENUE = SEED.hostingVenue;
const { author2: AUTHOR, ae: EDITOR, r2: REVIEWER, r1: SECOND, editor: ADMIN } = SEED.scholars;
const EDITOR_ROLE = '7a8a0c71-bd41-11f1-9b6e-3f0c2a7d4e51';
const CHAIR_ROLE = '7a8a0c74-bd41-11f1-9b6e-3f0c2a7d4e51';
const REVIEWER_ROLE = '7a8a0c72-bd41-11f1-9b6e-3f0c2a7d4e51';
const TYPE = '7a8a0c73-bd41-11f1-9b6e-3f0c2a7d4e51';
const SECRET = 'I think this was published before.';
const PRIVATE = 'The second reviewer seems unsure.';

function clean() {
	sql(`delete from public.submission_drafts where venue = '${VENUE.id}'`);
	sql(`delete from public.submissions where venue = '${VENUE.id}'`);
	sql(
		`delete from public.volunteers where roleid in ('${EDITOR_ROLE}', '${CHAIR_ROLE}', '${REVIEWER_ROLE}')`
	);
	sql(
		`delete from public.roles where id in ('${REVIEWER_ROLE}', '${CHAIR_ROLE}', '${EDITOR_ROLE}')`
	);
	sql(
		`update public.venue_decisions set revision_type = null where venueid = '${VENUE.id}' and revision_type = '${TYPE}'`
	);
	sql(`delete from public.submission_types where id = '${TYPE}'`);
}

/** A paper that these people have agreed to review. */
function assigned(title: string, reviewers: { id: string }[]): string {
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

/** A submitted review, with something in it only for the editors. */
function reviewed(paper: string, writer: string, answer: string) {
	const id = asScholar(
		writer,
		`select public.start_review(id) from public.assignments where submission = '${paper}' and scholar = '${writer}'`
	);
	sql(
		`update public.reviews set draft = jsonb_build_object(form->0->>'id', '${answer}', form->1->>'id', '${SECRET}') where id = '${id}'`
	);
	asScholar(
		writer,
		`select public.submit_review('${id}', ${sql(`select revision from public.reviews where id = '${id}'`)})`
	);
}

const at = (paper: string) => `/venue/${VENUE.path}/submission/${paper}`;

async function open(page: Page, email: string, path: string) {
	await login(email, page, page.context());
	await page.goto(path);
	await page.waitForLoadState('networkidle');
}

/** The rich text area itself, not the plain box that stands in for it while it loads. */
const editor = (page: Page, name: string | RegExp) =>
	page.getByRole('textbox', { name }).and(page.locator('[contenteditable]'));
const saved = (page: Page) =>
	expect(page.getByTestId('decision-status')).toHaveAttribute('data-status', 'saved');
/** How many of an email were sent about a paper, by its id, or its title if that's all it says. */
const sent = (paper: string, event: string) =>
	sql(
		`select count(*) from public.emails where event = '${event}' and args::text like '%${paper}%'`
	);
const stage = (paper: string) => sql(`select stage from public.submissions where id = '${paper}'`);

test.describe.serial('deciding about a paper', () => {
	test.beforeAll(() => {
		clean();
		sql(
			`insert into public.roles (id, venueid, name, invited, priority) values ('${EDITOR_ROLE}', '${VENUE.id}', 'Editor', true, 0)`
		);
		sql(
			`insert into public.roles (id, venueid, name, invited, priority, approver, decision_part) values ('${CHAIR_ROLE}', '${VENUE.id}', 'Associate Editor', true, 1, '${EDITOR_ROLE}', 'recommends')`
		);
		sql(
			`insert into public.roles (id, venueid, name, invited, priority, approver) values ('${REVIEWER_ROLE}', '${VENUE.id}', 'Reviewer', true, 2, '${EDITOR_ROLE}')`
		);
		sql(
			`insert into public.volunteers (scholarid, roleid, expertise, accepted) values ('${EDITOR.id}', '${EDITOR_ROLE}', '', 'accepted'), ('${REVIEWER.id}', '${REVIEWER_ROLE}', '', 'accepted')`
		);
		sql(
			`insert into public.submission_types (id, venue, name, description, submission_cost) values ('${TYPE}', '${VENUE.id}', 'Revised', 'Revised', 0)`
		);
		sql(
			`insert into public.compensation (submission_type, role, amount) values ('${TYPE}', '${REVIEWER_ROLE}', 0), ('${TYPE}', '${CHAIR_ROLE}', 0), ('${TYPE}', '${EDITOR_ROLE}', 0) on conflict (submission_type, role) do update set amount = excluded.amount`
		);
		sql(
			`update public.venue_decisions set revision_type = '${TYPE}' where venueid = '${VENUE.id}' and name = 'Minor revisions'`
		);
		sql(
			`insert into public.review_questions (venueid, roleid, kind, prompt, options, required, word_limit, audience, rank) values ('${VENUE.id}', '${REVIEWER_ROLE}', 'text', 'What does it contribute?', '{}', true, null, 'authors', 0), ('${VENUE.id}', '${REVIEWER_ROLE}', 'text', 'Anything for the editors?', '{}', false, null, 'editors', 1)`
		);
	});
	test.afterAll(clean);

	test('someone recommends, an editor releases, and authors and reviewers read it', async ({
		page,
		browser
	}) => {
		test.slow();
		const paper = assigned('Sent back with changes', [REVIEWER]);
		sql(
			`insert into public.assignments (submission, scholar, role, venue, approved, offer, confirmed_at) values ('${paper}', '${SECOND.id}', '${CHAIR_ROLE}', '${VENUE.id}', true, false, now())`
		);
		reviewed(paper, REVIEWER.id, 'A new idea, told well.');

		// Nothing to an author yet.
		const writing = await browser.newContext();
		const author = await writing.newPage();
		await open(author, AUTHOR.email, at(paper));
		await expect(author.getByTestId('submission-abstract')).toBeVisible();
		await expect(author.getByTestId('write-decision')).toHaveCount(0);
		await author.goto(`${at(paper)}/decision`);
		await expect(author.getByTestId('decision-not-found')).toBeVisible();

		// Recommend, with a note.
		const context = await browser.newContext();
		const desk = await context.newPage();
		await open(desk, SECOND.email, at(paper));
		await desk.getByTestId('write-decision').click();
		await expect(desk).toHaveURL(/\/decision$/);
		await expect(desk.getByTestId('decision-check-open')).toBeDisabled();
		await desk.getByTestId('decision-choice').selectOption({ label: 'Minor revisions' });
		await expect(desk.getByTestId('decision-terms')).toContainText('30 days');
		await editor(desk, /letter to the authors/i).fill('Please shorten the introduction.');
		await editor(desk, /private note/i).fill(PRIVATE);
		await saved(desk);
		// It is still there after leaving.
		await desk.reload();
		await expect(editor(desk, /letter to the authors/i)).toContainText('shorten');
		await desk.waitForLoadState('networkidle');
		await desk.getByTestId('decision-check-open').click();
		await expect(desk.getByTestId('decision-check')).toContainText(PRIVATE);
		await desk.getByTestId('send-decision').click();
		await desk.getByTestId('send-decision-confirm').click();
		await expect(desk).toHaveURL(new RegExp(`${paper}$`));
		await expect(desk.getByTestId('recommendation')).toContainText('Minor revisions');
		expect(sent(paper, 'DecisionRecommended')).toBe('1');
		expect(stage(paper)).toBe('checked');

		// The editor starts from it, and changes it.
		await open(page, EDITOR.email, at(paper));
		await expect(page.getByTestId('recommendation')).toContainText('Associate Editor');
		await page.getByTestId('write-decision').click();
		await expect(page.getByTestId('recommendation-note')).toContainText(PRIVATE);
		await page.waitForLoadState('networkidle');
		await page.getByTestId('use-recommendation').click();
		const letter = editor(page, /letter to the authors/i);
		await expect(letter).toContainText('shorten the introduction');
		await letter.click();
		await page.keyboard.press('ControlOrMeta+End');
		await page.keyboard.type(' Thank you for submitting it.');
		await saved(page);
		await page.getByTestId('decision-check-open').click();
		const check = page.getByTestId('decision-check');
		await expect(check.getByTestId('decision-letter')).toContainText(
			'Thank you for submitting it.'
		);
		await expect(check.getByTestId('decision-review')).toContainText('A new idea, told well.');
		await expect(check.getByTestId('decision-letter')).not.toContainText(SECRET);
		await expect(check).not.toContainText(PRIVATE);
		await expect(page.getByTestId('decision-warning-unanswered')).toContainText('1');
		await expect(page.getByTestId('decision-settled')).toHaveCount(2);
		await page.getByTestId('send-decision').click();
		await expect(page.getByTestId('send-email')).toContainText("can't be undone");
		const shown = (await check.getByTestId('decision-letter').innerText())
			.replace('Minor revisions', '')
			.trim();
		await page.getByTestId('send-decision-confirm').click();
		await expect(page).toHaveURL(new RegExp(`${paper}$`));
		await expect(page.getByTestId('submission-decided-status')).toBeVisible();
		// Releasing it accepted the review and paid for it, and the recommendation.
		await expect(page.getByTestId('review-outcome')).toHaveAttribute('data-outcome', 'accepted');
		await expect(page.getByTestId('accept-review')).toHaveCount(0);
		expect(sent(paper, 'WorkCompensated')).toBe('2');
		// Only its editor is left to pay, which closing it does.
		await expect(page.getByTestId('mark-submission-done')).toBeVisible();
		await expect(page.getByTestId('write-decision')).toContainText('Correct');
		expect(stage(paper)).toBe('decided');
		expect(sent(paper, 'DecisionReleased')).toBe('1');
		expect(sent(paper, 'DecisionToReviewer')).toBe('1');
		// Whoever recommended it can't any more.
		await desk.goto(`${at(paper)}/decision`);
		await expect(desk.getByTestId('decision-closed')).toBeVisible();

		// The author reads exactly what the editor was shown.
		await author.goto(at(paper));
		await expect(author.getByTestId('decision-letter')).toBeVisible();
		expect((await author.getByTestId('decision-letter').innerText()).trim()).toBe(shown);
		await expect(author.getByTestId('decision-released')).toContainText('Minor revisions');
		await expect(author.locator('main')).not.toContainText(SECRET);
		await expect(author.locator('main')).not.toContainText(PRIVATE);
		await expect(author.getByTestId('recommendation')).toHaveCount(0);
		await expect(author.getByTestId('decision-review').getByRole('link')).toHaveCount(0);
		await expect(author.getByTestId('withdraw-submission')).toHaveCount(0);
		await writing.close();

		// So does its reviewer, without what was for the editors.
		const other = await browser.newContext();
		const outside = await other.newPage();
		await open(outside, REVIEWER.email, at(paper));
		await expect(outside.getByTestId('decision-letter')).toContainText('shorten the introduction');
		await expect(outside.locator('main')).not.toContainText(PRIVATE);
		await other.close();
		await context.close();
	});

	test('a rejection can be released with only a keyboard, and ends unfinished reviews', async ({
		page
	}) => {
		const paper = assigned('Turned down', [REVIEWER]);
		await open(page, EDITOR.email, `${at(paper)}/decision`);
		await page.getByTestId('decision-choice').focus();
		await page.keyboard.type('Reject');
		await editor(page, /letter to the authors/i).focus();
		await page.keyboard.press('ControlOrMeta+A');
		await page.keyboard.type('This is outside what we publish.');
		await saved(page);
		await page.getByTestId('decision-check-open').focus();
		await page.keyboard.press('Enter');
		await expect(page.getByTestId('decision-check')).toBeFocused();
		await expect(page.getByTestId('decision-warning-unsubmitted')).toContainText('1');
		await expect(page.getByTestId('decision-no-reviews')).toBeVisible();
		await page.getByTestId('send-decision').focus();
		await page.keyboard.press('Enter');
		await page.getByTestId('send-decision-confirm').focus();
		await page.keyboard.press('Enter');
		await expect(page.getByTestId('submission-decided-status')).toBeVisible();
		expect(
			sql(
				`select count(*) from public.assignments where submission = '${paper}' and role = '${REVIEWER_ROLE}'`
			)
		).toBe('0');
	});

	test('choosing another decision never replaces what someone wrote', async ({ page }) => {
		const paper = assigned('Undecided about', [REVIEWER]);
		await open(page, EDITOR.email, `${at(paper)}/decision`);
		const letter = editor(page, /letter to the authors/i);
		await letter.fill('My own words.');
		await page.getByTestId('decision-choice').selectOption({ label: 'Accept' });
		await expect(letter).toHaveText('My own words.');
		await saved(page);
		await page.getByTestId('decision-choice').selectOption({ label: 'Reject' });
		await expect(letter).toHaveText('My own words.');
		// Nobody is told anything until it is released.
		await saved(page);
		expect(stage(paper)).toBe('checked');
		expect(sent(paper, 'DecisionReleased')).toBe('0');
	});

	/** Write and check a decision, leaving it ready to release. */
	async function write(page: Page, choice: string, words: string) {
		await page.getByTestId('decision-choice').selectOption({ label: choice });
		await editor(page, /letter to the authors/i).fill(words);
		await saved(page);
		await page.getByTestId('decision-check-open').click();
		await expect(page.getByTestId('decision-check')).toBeFocused();
	}

	test('an editor closes the paper in the same step, then corrects the decision', async ({
		page,
		browser
	}) => {
		test.slow();
		const paper = assigned('Decided and closed', [REVIEWER]);
		sql(
			`insert into public.assignments (submission, scholar, role, venue, approved, offer, confirmed_at) values ('${paper}', '${SECOND.id}', '${CHAIR_ROLE}', '${VENUE.id}', true, false, now())`
		);
		reviewed(paper, REVIEWER.id, 'Careful work.');
		await open(page, EDITOR.email, `${at(paper)}/decision`);
		await write(page, 'Accept', 'We will publish it.');
		await expect(page.getByTestId('decision-settled')).toHaveCount(1);
		await page.getByTestId('decision-close-too').click();
		// Nobody is assumed to have done their work, or not to.
		await expect(page.getByTestId('decision-close-undecided')).toBeVisible();
		await expect(page.getByTestId('send-decision')).toBeDisabled();
		await page.getByTestId('decision-close-remove').check();
		await page.getByTestId('send-decision').click();
		await page.getByTestId('send-decision-confirm').click();
		await expect(page).toHaveURL(new RegExp(`${paper}$`));
		await expect(page.getByText('the paper is closed out')).toBeVisible();
		await expect(page.getByTestId('completion-blocked')).toHaveCount(0);
		expect(
			sql(`select stage::text || status::text from public.submissions where id = '${paper}'`)
		).toBe('decideddone');
		expect(sent('Decided and closed', 'AssignmentClosedUnpaid')).toBe('1');
		const paid = () => sent(paper, 'WorkCompensated');
		const before = paid();

		// A correction starts from what was sent, and needs a reason and a change.
		await page.getByTestId('write-decision').click();
		await expect(page).toHaveURL(/\/decision$/);
		await expect(editor(page, /letter to the authors/i)).toHaveText('We will publish it.');
		await expect(page.getByTestId('decision-choice').locator('option:checked')).toHaveText(
			'Accept'
		);
		await expect(page.getByTestId('decision-remaining').getByRole('listitem')).toHaveCount(2);
		await editor(page, /why you're correcting/i).fill('We chose the wrong one.');
		await expect(page.getByTestId('decision-check-open')).toBeDisabled();
		await write(page, 'Reject', 'We will not publish it.');
		const check = page.getByTestId('decision-check');
		await expect(check.getByTestId('decision-reason')).toContainText('the wrong one');
		await expect(check.getByTestId('decision-review')).toContainText('Careful work.');
		await expect(page.getByTestId('decision-close')).toHaveCount(0);
		await page.getByTestId('send-decision').click();
		await page.getByTestId('send-decision-confirm').click();
		await expect(page).toHaveURL(new RegExp(`${paper}$`));
		await expect(page.getByTestId('decision-released')).toHaveCount(2);
		expect(sent(paper, 'DecisionCorrected')).toBe('1');
		expect(sent(paper, 'DecisionChanged')).toBe('1');
		expect(paid()).toBe(before);

		// The author reads both, the latest first.
		const context = await browser.newContext();
		const author = await context.newPage();
		await open(author, AUTHOR.email, at(paper));
		await expect(author.getByTestId('decision-released').first()).toContainText('Reject');
		await expect(author.getByTestId('decision-released').last()).toContainText('Accept');
		await expect(author.getByTestId('decision-reason')).toContainText('the wrong one');
		await author.getByTestId('decision-replaced').locator('summary').click();
		await expect(author.getByTestId('decision-replaced')).toContainText('We will publish it.');
		await context.close();
	});

	test('a decision still goes out when the venue is short of tokens', async ({ page }) => {
		const pay = (amount: number) =>
			sql(
				`update public.compensation set amount = ${amount} where submission_type = '${TYPE}' and role = '${REVIEWER_ROLE}'`
			);
		pay(9000);
		try {
			const paper = assigned('Decided while short', [REVIEWER]);
			reviewed(paper, REVIEWER.id, 'Worth a lot.');
			await open(page, EDITOR.email, `${at(paper)}/decision`);
			await write(page, 'Accept', 'We will publish it.');
			await page.getByTestId('send-decision').click();
			await page.getByTestId('send-decision-confirm').click();
			await expect(page.getByText("doesn't have enough tokens")).toBeVisible();
			expect(stage(paper)).toBe('decided');
			expect(sent(paper, 'DecisionReleased')).toBe('1');
			expect(sent(paper, 'WorkCompensated')).toBe('0');
			// What's owed is paid by closing it, with no choice left to make.
			await expect(page.getByTestId('close-out-released')).toBeVisible();
			await expect(page.getByTestId('close-out-pay')).toHaveCount(0);
			pay(0);
			await page.reload();
			await page.waitForLoadState('networkidle');
			await page.getByTestId('close-out').click();
			await page.getByTestId('close-out-confirm').click();
			await expect(page.getByTestId('completion-blocked')).toHaveCount(0);
			expect(sent(paper, 'WorkCompensated')).toBe('1');
		} finally {
			pay(0);
		}
	});

	test('an admin keeps discussions open after a decision', async ({ page }) => {
		const kept = () =>
			sql(`select discuss_after_decision from public.venues where id = '${VENUE.id}'`);
		await open(page, ADMIN.email, `/venue/${VENUE.path}/settings#between-reviewers`);
		const box = page.getByTestId('venue-discuss-after-decision');
		await box.click();
		await expect.poll(kept).toBe('t');
		await box.click();
		await expect.poll(kept).toBe('f');
	});
});
