import { expect, test } from '@playwright/test';
import { SEED } from './test-utils';

test('every currency is listed, with its venues, for a visitor', async ({ page }) => {
	await page.goto('/currencies');

	// Found by name rather than by index: other specs create and merge currencies.
	const row = page.locator('[data-testid^="currency-"]', { hasText: SEED.currencyName });
	await expect(row).toHaveCount(1);
	await expect(row.getByRole('link', { name: SEED.venueTitle })).toBeVisible();
	await expect(
		page.locator('[data-testid^="currency-"]', { hasText: SEED.otherCurrencyName })
	).toHaveCount(1);

	// A currency's page is one click away, and its bar leads back.
	await row.getByRole('link', { name: SEED.currencyName }).click();
	await expect(page).toHaveURL(new RegExp(`/currency/${SEED.currency}$`));
	await page.getByTestId('context-bar').getByRole('link', { name: 'All currencies' }).click();
	await expect(page).toHaveURL(/\/currencies$/);
});

test('the help index lists the two articles on exchange', async ({ page }) => {
	await page.goto('/help');
	await page.getByRole('link', { name: 'Converting tokens between currencies' }).click();
	await expect(page.getByRole('heading', { level: 1 })).toContainText('Converting tokens');
	await page.goto('/help/exchange-rates-and-mergers');
	await expect(page.getByRole('heading', { level: 1 })).toContainText('Exchange rates and mergers');
});
