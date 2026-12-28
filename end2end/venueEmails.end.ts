import { expect, test, type Page } from '@playwright/test';
import { login } from '../src/routes/login';
import { SEED, settingsPath, sql } from './test-utils';

// An admin wording the venue's emails (#295). Who may, and which emails take the wording, are the
// database's rules (supabase/tests/rls/venue_email_templates_rls.sql).
const VENUE = SEED.hostingVenue;

const clean = () => sql(`delete from public.venue_email_templates where venueid = '${VENUE.id}'`);

async function settings(page: Page) {
	const admin = sql(
		`select s.email from public.scholars s join public.venues v on s.id = v.admins[1] where v.id = '${VENUE.id}'`
	);
	await login(admin, page, page.context());
	await page.goto(settingsPath('reviewing', VENUE.path));
	await page.waitForLoadState('networkidle');
}

test.describe.serial("wording a venue's emails", () => {
	test.beforeAll(clean);
	test.afterAll(clean);

	test('an admin changes one, sees it as it will arrive, and saves it', async ({ page }) => {
		await settings(page);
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
		await page.getByTestId('email-edit-ReviewInvited').click();
		await page.getByTestId('email-reset').click();
		await page.getByTestId('email-reset').click();
		await expect(page.getByTestId('email-changed-ReviewInvited')).toHaveCount(0);
		expect(sql(`select count(*) from public.venue_email_templates`)).toBe('0');
	});
});
