import { test, expect } from '@playwright/test';
import { login, logout } from '../src/routes/login';

test('currency page shows minters', async ({ page }) => {
	await page.goto('currency/c60c9fca-ad37-11f0-a9a1-57b72e1e85ac');

	// Expect there to be at least one minter.
	await expect(page.getByTestId('minter-0')).toBeVisible();

	// Expect there to be at least one venue
	await expect(page.getByTestId('venue-0')).toBeVisible();

	// Expect there to be a certain number of tokens in the table.
	await expect(page.getByTestId('stat-0')).toHaveText(/★[0-9]+ tokens/);
});

test('currency transactions page shows no transactions', async ({ page }) => {
	await page.goto('currency/c60c9fca-ad37-11f0-a9a1-57b72e1e85ac/transactions');

	// Expect there to be a feedback
	await expect(page.getByTestId('no-transactions')).toBeVisible();
});

test('currency transactions page shows minter transactions', async ({ page, context }) => {
	// Log in as minter
	await login('r1@uni.edu', page, context);

	// Visit the currency transactions page.
	await page.goto('currency/c60c9fca-ad37-11f0-a9a1-57b72e1e85ac/transactions');

	// Log out
	await logout(page);
});

const Epistemology = 'currency/c60c9fca-ad37-11f0-a9a1-57b72e1e85ac';

test('a signed-in scholar sees currency health, but not the minters’ tools', async ({
	page,
	context
}) => {
	await login('ae@uni.edu', page, context);
	await page.goto(Epistemology);

	await expect(page.getByTestId('currency-flows')).toBeVisible();
	await expect(page.getByTestId('currency-distribution')).toBeVisible();
	await expect(page.getByTestId('currency-reciprocity')).toBeVisible();
	await expect(page.getByTestId('reserve-knowledge')).toBeVisible();
	// The target is read-only, and the alerts and planner are for minters.
	await expect(page.getByTestId('currency-target')).toContainText('1–3');
	await expect(page.getByTestId('currency-target-min')).toHaveCount(0);
	await expect(page.getByTestId('page-alerts')).toHaveCount(0);
	await expect(page.getByTestId('mint-planner')).toHaveCount(0);
	await expect(page.getByTestId('largest-holders-card')).toHaveCount(0);

	await logout(page);
});

test('a visitor is asked to sign in to see currency health', async ({ page }) => {
	await page.goto(Epistemology);
	await expect(page.getByTestId('currency-flows')).toHaveCount(0);
	await expect(page.getByText('Sign in to see how this currency is doing.')).toBeVisible();
});

test('a minter steers by the target, alerts, and the mint planner', async ({ page, context }) => {
	await login('r1@uni.edu', page, context);
	await page.goto(Epistemology);

	// ToK owes more for work in progress than its reserve holds.
	await expect(page.getByTestId('currency-alert-underfunded')).toBeVisible();

	// The planner suggests covering it, within the target.
	await page.getByTestId('mint-card').click();
	await expect(page.getByTestId('mint-planner-supply')).toBeVisible();
	await page.getByTestId('mint-suggest').click();
	await expect(page.getByTestId('mint-amount')).toHaveValue('20');
	await expect(page.getByTestId('mint-exceeds')).toHaveCount(0);

	// Lowering the high end makes that mint too much. The suggestion still covers what ToK
	// owes, since that work is done, and the planner warns rather than refusing.
	await page.getByTestId('currency-target-max').fill('2');
	await expect(page.getByTestId('mint-exceeds')).toBeVisible();
	await expect(page.getByTestId('mint-amount')).toHaveValue('20');

	// Put it back for the tests that follow.
	await page.getByTestId('currency-target-max').fill('3');
	await expect(page.getByTestId('mint-exceeds')).toHaveCount(0);

	await logout(page);
});

test('a minter asks the largest holder to give tokens back', async ({ page, context }) => {
	await login('r1@uni.edu', page, context);
	await page.goto(Epistemology);

	await page.getByTestId('largest-holders-card').click();
	await expect(page.getByTestId('holder-0')).toBeVisible();
	await page.getByTestId('holder-0-ask').click();
	await page.getByTestId('holder-note').fill('We are short of reviewers this term.');
	await page.getByTestId('holder-send').click();

	// The request is recorded, so the button gives way to when they were asked.
	await expect(page.getByTestId('holder-0-asked')).toHaveText(/Asked today/);
	await expect(page.getByTestId('holder-0-ask')).toHaveCount(0);

	await logout(page);
});

test('a small community sees why its breakdowns are withheld', async ({ page, context }) => {
	// Open Review Credit's venue has no active volunteers, so it is below the privacy floor.
	await login('ae@uni.edu', page, context);
	await page.goto('currency/5e8a0c2e-bd41-11f1-9b6e-3f0c2a7d4e51');
	await expect(page.getByTestId('distribution-floor')).toContainText('10 scholars');
	await logout(page);
});

test('dragging one end of the target past the other moves it along', async ({ page, context }) => {
	await login('r1@uni.edu', page, context);
	await page.goto(Epistemology);
	// Hydration barrier: a fill that lands before the slider's handlers attach is dropped,
	// and hydration then puts the input back to the saved value.
	await expect(page.locator('body')).not.toHaveClass(/hydrating/);

	await page.getByTestId('currency-target-min').fill('5');
	await expect(page.getByTestId('currency-target-min')).toHaveValue('4');
	await expect(page.getByTestId('currency-target-max')).toHaveValue('5');
	await expect(page.getByTestId('currency-target')).toContainText('4–5');

	// Put it back for the tests that follow.
	await page.getByTestId('currency-target-max').fill('3');
	await page.getByTestId('currency-target-min').fill('1');
	await expect(page.getByTestId('currency-target')).toContainText('1–3');

	await logout(page);
});
