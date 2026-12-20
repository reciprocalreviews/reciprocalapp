import { expect, test } from '@playwright/test';
import { login } from '../src/routes/login';
import { SEED, settingsPath } from './test-utils';

// The settings page shows one setup step at a time, chosen by the URL's hash. These cover
// moving between steps; what each step's controls do is covered where those features are.

test.beforeEach(async ({ page, context }) => {
	await login(SEED.scholars.editor.email, page, context);
});

test('an admin moves through the setup steps with Next, Previous, tabs and Back', async ({
	page
}) => {
	await page.goto(`/venue/${SEED.venuePath}/settings`);
	await page.waitForLoadState('networkidle');

	// Opens at the first step, with nowhere earlier to go and nothing else showing.
	await expect(page.getByTestId('step-position')).toHaveText('Step 1 of 7');
	await expect(page.getByTestId('setup-name')).toBeVisible();
	await expect(page.getByTestId('setup-plan')).toBeHidden();
	await expect(page.getByTestId('step-previous')).toHaveCount(0);

	await page.getByTestId('step-next').click();
	await expect(page.getByTestId('setup-plan')).toBeVisible();
	await expect(page.getByTestId('setup-name')).toBeHidden();

	// The one at the foot of the step is hidden with it, so focus moves to the new heading.
	await page.getByTestId('step-next-end').click();
	await expect(page.getByTestId('step-position')).toHaveText('Step 3 of 7');
	await expect(page.getByTestId('setup-roles').getByRole('heading', { level: 2 })).toBeFocused();
	await expect(page.getByTestId('step-position')).toBeInViewport();

	await page.getByTestId('step-previous').click();
	await expect(page.getByTestId('setup-plan')).toBeVisible();

	// Any step can be opened from any other, and the last has nothing after it.
	await page.getByTestId('step-activate').click();
	await expect(page.getByTestId('setup-activate')).toBeVisible();
	await expect(page.getByTestId('step-activate')).toHaveAttribute('aria-current', 'step');
	await expect(page.getByTestId('step-next')).toHaveCount(0);
	await expect(page.getByTestId('step-next-end')).toHaveCount(0);

	await page.goBack();
	await expect(page.getByTestId('setup-plan')).toBeVisible();
});

test('a link to a step, or to a heading within one, opens that step', async ({ page }) => {
	await page.goto(settingsPath('activate'));
	await expect(page.getByTestId('inactive-checkbox')).toBeVisible();
	await expect(page.getByTestId('step-position')).toHaveText('Step 7 of 7');

	// Decline reasons were once a step of their own, so links to them are out there. Left
	// first, since changing only the hash would not load the page afresh.
	await page.goto('/');
	await page.goto(`/venue/${SEED.venuePath}/settings#decline-reasons`);
	await expect(page.getByTestId('setup-reviewing')).toBeVisible();
	await expect(page.locator('#decline-reasons')).toBeInViewport();
});

test('an unsaved edit survives a look at another step', async ({ page }) => {
	await page.goto(settingsPath('name'));
	await page.waitForLoadState('networkidle');

	// The address field saves only on its button, so what is typed there is at risk.
	await page.getByTestId('venue-address').fill('half-typed-address');
	await page.getByTestId('step-roles').click();
	await expect(page.getByTestId('new-role-name')).toBeVisible();
	await page.getByTestId('step-name').click();
	await expect(page.getByTestId('venue-address')).toHaveValue('half-typed-address');
});
