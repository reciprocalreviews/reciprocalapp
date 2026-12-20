import { expect, test } from '@playwright/test';
import { login, logout } from '../src/routes/login';
import { answerRole } from './test-utils';

// These navigate by the venue's UUID rather than its web address, deliberately. Every
// other suite uses the address; this one keeps the id form exercised, so the promise that
// links sent before a venue named itself still resolve — and redirect — is tested rather
// than assumed. Don't 'tidy' these into SEED.venuePath.
test('author1 can volunteer for the reviewer role', async ({ page, context }) => {
	await login('author2@uni.edu', page, context);

	await page.goto('/venue/c60d7d0a-ad37-11f0-83e5-efb2eb8bdbd6');
	await page.waitForLoadState('networkidle');

	// Skip if author1 already volunteered from a prior test run; the assertion below still verifies state.
	await expect(page.getByTestId('volunteer-for-role')).toBeEnabled();
	await page.getByTestId('volunteer-for-role').click();
	await answerRole(page);

	// Expect to see a button to stop volunteering, indicating the volunteer action was successful.
	await expect(
		page.getByTestId('volunteered-for-role'),
		'Expect a stop-volunteering button indicating active volunteering'
	).toBeVisible();
});

test('anonymous scholars should see submission types and all roles', async ({ page }) => {
	await page.goto('/venue/c60d7d0a-ad37-11f0-83e5-efb2eb8bdbd6');

	await expect(page.getByTestId('submission-type-0'), 'Expect a submission type').toBeVisible();

	await expect(page.getByTestId('role-Editor'), 'Expect an editor role').toBeVisible();
	await expect(
		page.getByTestId('role-Associate Editor'),
		'Expect an associate editor role'
	).toBeVisible();
	await expect(page.getByTestId('role-Reviewer'), 'Expect a reviewer role').toBeVisible();
});

test('a volunteer should see they have volunteered', async ({ page, context }) => {
	await login('r1@uni.edu', page, context);

	await page.goto('/venue/c60d7d0a-ad37-11f0-83e5-efb2eb8bdbd6');

	await expect(
		page.getByTestId('volunteered-for-role'),
		'Expect an option to stop volunteering for the role'
	).toBeVisible();

	await page.goto('/venue/c60d7d0a-ad37-11f0-83e5-efb2eb8bdbd6/volunteers');

	await expect(page.getByTestId('volunteer-row-0-0'), 'Expect an editor volunteer').toBeVisible();
	await expect(
		page.getByTestId('volunteer-row-1-0'),
		'Expect an associate editor volunteer'
	).toBeVisible();
	await expect(
		page.getByTestId('volunteer-row-2-0'),
		'Expect a first reviewer volunteer'
	).toBeVisible();
	await expect(
		page.getByTestId('volunteer-row-2-1'),
		'Expect a second reviewer volunteer'
	).toBeVisible();
	await expect(
		page.getByTestId('volunteer-row-2-2'),
		'Expect a third reviewer volunteer'
	).toBeVisible();

	await logout(page);
});

test('an editor should see editor specific things', async ({ page, context }) => {
	await login('editor@uni.edu', page, context);

	await page.goto('/venue/c60d7d0a-ad37-11f0-83e5-efb2eb8bdbd6');

	// Expect there to be a single active venue link from seed data.
	await expect(
		page.getByTestId('new-submission-type'),
		'Expect an editor to a new submission type button'
	).toBeVisible();

	// Visit settings
	await page.goto('/venue/c60d7d0a-ad37-11f0-83e5-efb2eb8bdbd6/settings#roles');

	// Expect various controls for editing settings.
	await expect(page.getByTestId('new-role-name'), 'Expect a new role name field').toBeVisible();
	await page.getByTestId('step-activate').click();
	await expect(page.getByTestId('inactive-checkbox'), 'Expect an inactive checkbox').toBeVisible();

	// Visit submissions
	await page.goto('/venue/c60d7d0a-ad37-11f0-83e5-efb2eb8bdbd6/submissions');

	// Expect a submission on the submissions page
	await expect(page.getByTestId('submission-0'), 'Expect a first submission').toBeVisible();

	// Visit the submission page
	await page.goto(
		'/venue/c60d7d0a-ad37-11f0-83e5-efb2eb8bdbd6/submission/c61a1f5a-ad3a-11f0-9805-3f4d2f5e3c12'
	);

	// Expect the form for adding a new assignment
	await expect(page.getByTestId('new-assignment'), 'Expect a new assignment button').toBeVisible();

	// Visit the transactions page
	await page.goto('/venue/c60d7d0a-ad37-11f0-83e5-efb2eb8bdbd6/transactions');

	// Expect at least the six seeded transactions. We assert the first and the
	// sixth row are present (rows are newest-first, so other tests inserting
	// venue transactions earlier in the run only push the index higher — they
	// never remove the seeded six). Asserting exactly-6 here was fragile under
	// that kind of additive mutation.
	await expect(page.getByTestId('venue-transaction-0')).toBeVisible();
	await expect(page.getByTestId('venue-transaction-5')).toBeVisible();

	await logout(page);
});

test('a venue page says its admins, not the stewards, answer questions about it', async ({
	page
}) => {
	// People wrote to the platform's stewards with questions about a venue, because nothing on
	// the venue said who ran it or how to reach them. Shown to everyone, signed in or not.
	await page.goto('/venue/c60d7d0a-ad37-11f0-83e5-efb2eb8bdbd6');

	const contact = page.getByTestId('venue-contact');
	await expect(contact).toContainText('not the Reciprocal Reviews stewards');
	await expect(contact.locator('a[href^="mailto:"]').first()).toBeVisible();
});
