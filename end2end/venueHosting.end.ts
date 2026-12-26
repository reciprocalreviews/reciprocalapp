import { expect, test } from '@playwright/test';
import { login } from '../src/routes/login';
import { SEED, settingsPath, sql } from './test-utils';

// Whether a venue's papers are reviewed here (#59): a steward enables it, an admin chooses it,
// and it takes two people. The database holds the rules (supabase/tests/rpc/venue_hosting.sql);
// this checks that each person is shown what they can do and why they can't.
//
// Uses the seed's closed venue for turning hosting on, so no other spec's venue changes under it.
// The seeded editor is that venue's only admin, and a steward.
const VENUE = SEED.inactiveVenue;

test.describe('hosting reviewing', () => {
	test.afterEach(() => {
		sql(
			`update public.venues set hosts_reviews = false, hosting_enabled = false, manuscript_id_pattern = null, admins = array['${SEED.scholars.editor.id}']::uuid[] where id = '${VENUE.id}'`
		);
	});

	test('a steward enables it, then an admin with cover and a pattern turns it on', async ({
		page,
		context
	}) => {
		await login(SEED.scholars.editor.email, page, context);

		// Not offered in settings until a steward enables it.
		await page.goto(settingsPath('reviewing', VENUE.path));
		await expect(page.getByTestId('setup-reviewing')).toBeVisible();
		await expect(page.getByTestId('venue-hosts-reviews')).toHaveCount(0);

		await page.goto(`/venue/${VENUE.path}`);
		await page.waitForLoadState('networkidle');
		await page.getByTestId('venue-hosting-card').getByRole('button').first().click();
		await page.getByTestId('venue-hosting-enabled').click();
		await expect
			.poll(() => sql(`select hosting_enabled from public.venues where id = '${VENUE.id}'`))
			.toBe('t');

		// One admin and no pattern: the choice is shown, but can't be made yet.
		await page.goto(settingsPath('reviewing', VENUE.path));
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('venue-cover')).toContainText(SEED.scholars.editor.name);
		await expect(page.getByTestId('venue-hosting-needs-cover')).toBeVisible();
		await expect(page.getByTestId('venue-hosts-reviews')).toBeDisabled();

		sql(
			`update public.venues set admins = admins || '${SEED.scholars.author1.id}'::uuid, manuscript_id_pattern = 'SOR-{number}' where id = '${VENUE.id}'`
		);
		await page.reload();
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('venue-cover')).toContainText(SEED.scholars.author1.name);
		await expect(page.getByTestId('venue-hosting-needs-cover')).toHaveCount(0);
		await page.getByTestId('venue-hosts-reviews').click();
		await expect(page.getByTestId('venue-review-waits')).toBeChecked();
		expect(sql(`select hosts_reviews from public.venues where id = '${VENUE.id}'`)).toBe('t');
	});

	test('an admin who is not a steward is not offered the switch', async ({ page, context }) => {
		await login(SEED.scholars.author1.email, page, context);
		await page.goto(`/venue/${SEED.hostingVenue.path}`);
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('venue-new-submission')).toBeVisible();
		await expect(page.getByTestId('venue-hosting-card')).toHaveCount(0);
	});

	test('a venue that reviews here does not offer the form for papers reviewed elsewhere', async ({
		page,
		context
	}) => {
		await login(SEED.scholars.author1.email, page, context);
		await page.goto(`/venue/${SEED.hostingVenue.path}/submissions/new`);
		await expect(page.getByTestId('start-draft')).toBeVisible();
		await expect(page.getByTestId('submission-manuscript-id')).toHaveCount(0);
	});
});
