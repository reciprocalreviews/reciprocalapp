import { expect, test, type Page } from '@playwright/test';
import { login } from '../src/routes/login';
import { SEED, settingsPath, sql } from './test-utils';

// An admin wording the venue's emails (#295, #328). Who may, and which emails take the wording, are the
// database's rules (supabase/tests/rls/venue_email_templates_rls.sql).
const VENUE = SEED.hostingVenue;

const clean = () => sql(`delete from public.venue_email_templates where venueid = '${VENUE.id}'`);

async function settings(page: Page) {
	const admin = sql(
		`select s.email from public.scholars s join public.venues v on s.id = v.admins[1] where v.id = '${VENUE.id}'`
	);
	await login(admin, page, page.context());
	await page.goto(settingsPath('emails', VENUE.path));
	await page.waitForLoadState('networkidle');
}

/** Emails are listed under who receives them and what they're about, closed at first. */
const open = (page: Page, topic: string) =>
	page.getByTestId(`emails-${topic}`).locator('summary').click();

test.describe.serial("wording a venue's emails", () => {
	test.beforeAll(clean);
	test.afterAll(clean);

	test('an admin changes one, sees it as it will arrive, and saves it', async ({ page }) => {
		await settings(page);
		await expect(page.getByTestId('email-edit-ReviewInvited')).toBeHidden();
		await open(page, 'reviewers-reviewing');
		await expect(page.getByTestId('email-changed-ReviewInvited')).toHaveCount(0);
		await page.getByTestId('email-edit-ReviewInvited').click();
		await expect(page.getByTestId('email-save')).toBeDisabled();

		await page.getByTestId('email-subject').fill('Please review {paper}');
		await page.getByTestId('email-body-markdown').check();
		await page
			.getByTestId('email-body')
			.fill('See [our guidelines](https://example.org/guide). Your role: ');
		await page.getByTestId('email-insert-role').click();
		await expect(page.getByTestId('email-body')).toHaveValue(/Your role: \{role\}$/);

		const preview = page.getByTestId('email-preview');
		const message = preview.frameLocator('iframe');
		await expect(preview).toContainText('Please review How People Learn to Review');
		await expect(message.locator('body')).toContainText('our guidelines (example.org)');
		await expect(message.locator('body')).toContainText('Your role: Reviewer');
		// What a venue can't take out.
		await expect(message.locator('body')).toContainText('This invitation is confidential.');
		await expect(message.locator('body')).not.toContainText('decline without an account');
		// Replies go where the database will send them.
		await expect(message.locator('body')).toContainText(
			`Replying to this email goes to ${sql(`select public.venue_reply_to('${VENUE.id}')`)}`
		);
		await page.getByTestId('email-version').selectOption({ index: 1 });
		await expect(message.locator('body')).toContainText('decline without an account');

		await page.getByTestId('email-save').click();
		await expect(page.getByTestId('email-changed-ReviewInvited')).toBeVisible();
		expect(
			sql(
				`select subject || '|' || body from public.venue_email_templates where venueid = '${VENUE.id}'`
			)
		).toBe(
			'Please review {paper}|See [our guidelines](https://example.org/guide). Your role: {role}'
		);
	});

	test("a name we don't know is pointed out, and discarding keeps what was saved", async ({
		page
	}) => {
		await settings(page);
		await open(page, 'reviewers-reviewing');
		await page.getByTestId('email-edit-ReviewInvited').click();
		await expect(page.getByTestId('email-subject')).toHaveValue('Please review {paper}');
		await page.getByTestId('email-subject').fill('Please review {title}');
		await expect(page.getByTestId('email-unknown')).toContainText('{title}');
		await page.getByTestId('email-close').click();
		await page.getByTestId('email-close').click();
		await expect(page.getByTestId('email-subject')).toHaveCount(0);
		await expect(page.getByTestId('email-edit-ReviewInvited')).toBeFocused();
		expect(sql(`select subject from public.venue_email_templates`)).toBe('Please review {paper}');
	});

	test('the value goes where the cursor is in rich text', async ({ page }) => {
		await settings(page);
		await open(page, 'authors-reviewing');
		await page.getByTestId('email-edit-PaperReturned').click();
		await expect(page.getByTestId('email-body-tool-bold')).toBeVisible();
		await page.getByTestId('email-body').press('ControlOrMeta+a');
		await page.keyboard.type('About ');
		await page.getByTestId('email-insert-paper').click();
		await page.keyboard.type(', a letter.');
		await expect(page.getByTestId('email-body')).toHaveText('About {paper}, a letter.');
		await expect(
			page.getByTestId('email-preview').frameLocator('iframe').locator('body')
		).toContainText('About How People Learn to Review, a letter.');
	});

	test("and going back to our wording forgets the venue's", async ({ page }) => {
		await settings(page);
		await open(page, 'reviewers-reviewing');
		await page.getByTestId('email-edit-ReviewInvited').click();
		await page.getByTestId('email-reset').click();
		await page.getByTestId('email-reset').click();
		await expect(page.getByTestId('email-changed-ReviewInvited')).toHaveCount(0);
		expect(sql(`select count(*) from public.venue_email_templates`)).toBe('0');
	});
});

test.describe.serial('at a venue that reviews elsewhere', () => {
	const paper = SEED.submissions.tok001;
	const offerer = SEED.scholars.r4;
	const theirs = `submission = '${paper.id}' and scholar = '${offerer.id}'`;
	const tidy = () => {
		sql(`delete from public.venue_email_templates where venueid = '${SEED.venue}'`);
		sql(`update public.assignments set approved = false where ${theirs}`);
		sql(
			`delete from public.emails where event = 'AssignmentApproved' and scholar = '${offerer.id}'`
		);
	};
	test.beforeAll(tidy);
	test.afterAll(tidy);

	test('an admin words the email about being assigned', async ({ page, context }) => {
		await login(SEED.scholars.editor.email, page, context);
		await page.goto(settingsPath('emails'));
		await page.waitForLoadState('networkidle');

		// It has no use for the emails about reviewing here, and nothing is changed to filter by.
		await expect(page.getByTestId('emails-reviewers-assignments')).toBeVisible();
		await expect(page.getByTestId('emails-reviewers-reviewing')).toHaveCount(0);
		await expect(page.getByTestId('emails-only-changed')).toHaveCount(0);

		await open(page, 'reviewers-assignments');
		await page.getByTestId('email-edit-AssignmentApproved').click();
		await page.getByTestId('email-subject').fill('{paper} is yours');
		await page.getByTestId('email-body-markdown').check();
		await page.getByTestId('email-body').fill('{assigner} chose you as {role}.');
		const message = page.getByTestId('email-preview').frameLocator('iframe').locator('body');
		// Who assigned them can be written to, and where the manuscript is can't be left out.
		await expect(message.locator('a[href^="mailto:"]').first()).toBeVisible();
		await expect(message).toContainText('reviewing system');
		await page.getByTestId('email-save').click();
		await expect(page.getByTestId('email-changed-AssignmentApproved')).toBeVisible();

		// The filter lists only what this venue changed.
		await page.getByTestId('emails-only-changed').click();
		await expect(page.getByTestId('email-edit-AssignmentApproved')).toBeVisible();
		await expect(page.locator('[data-testid^="email-edit-"]')).toHaveCount(1);
	});

	test('and the next person assigned gets it', async ({ page, context }) => {
		await login(SEED.scholars.ae.email, page, context);
		await page.goto(`/venue/${SEED.venuePath}/submission/${paper.id}`);
		await page.waitForLoadState('networkidle');
		await page
			.getByRole('row')
			.filter({ hasText: offerer.name })
			.getByRole('button', { name: 'Accept this offer for compensation' })
			.click();
		await page
			.getByRole('button', { name: 'I confirm this is assigned in the reviewing system' })
			.click();
		await expect
			.poll(() =>
				sql(
					`select wording->>'subject' || '|' || (wording->>'body') from public.emails where event = 'AssignmentApproved' and scholar = '${offerer.id}'`
				)
			)
			.toBe('{paper} is yours|{assigner} chose you as {role}.');
	});
});
