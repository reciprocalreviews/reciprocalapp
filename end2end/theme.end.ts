import { expect, test, type Page } from '@playwright/test';

// The theme switch at the end of the nav row: light, dark, then following the device. The
// palette itself is CSS in src/app.html; these pin the switch, that the choice is in force
// before the app hydrates, and that "automatic" really does follow the device.

const DARK_BACKGROUND = 'rgb(20, 22, 24)';
const LIGHT_BACKGROUND = 'rgb(255, 255, 255)';

const themeAttribute = (page: Page) =>
	page.evaluate(() => document.documentElement.dataset.theme ?? null);
const background = (page: Page) =>
	page.evaluate(() => getComputedStyle(document.body).backgroundColor);

async function hydrated(page: Page) {
	await expect(page.locator('body')).not.toHaveClass(/hydrating/);
}

test('the switch cycles light, dark and automatic, and remembers the choice', async ({ page }) => {
	await page.emulateMedia({ colorScheme: 'light' });
	await page.goto('/venues');
	await hydrated(page);
	const theme = page.getByTestId('theme-switch');

	// Following the device to begin with.
	expect(await themeAttribute(page)).toBeNull();
	await expect(theme).toHaveAccessibleName(/Following your device/);

	await theme.click();
	expect(await themeAttribute(page)).toBe('light');
	expect(await background(page)).toBe(LIGHT_BACKGROUND);

	await theme.click();
	expect(await themeAttribute(page)).toBe('dark');
	expect(await background(page)).toBe(DARK_BACKGROUND);
	await expect(theme).toHaveAccessibleName(/Dark theme/);

	// Remembered, and in force before the app hydrates: read as soon as the document is
	// parsed, before Svelte has had a chance to set anything.
	await page.reload({ waitUntil: 'domcontentloaded' });
	expect(await themeAttribute(page)).toBe('dark');
	expect(await background(page)).toBe(DARK_BACKGROUND);
	await hydrated(page);

	// Back to following the device, which is light here.
	await theme.click();
	expect(await themeAttribute(page)).toBeNull();
	expect(await background(page)).toBe(LIGHT_BACKGROUND);
	await page.reload();
	expect(await themeAttribute(page)).toBeNull();
});

test('automatic follows a device set to dark', async ({ page }) => {
	await page.emulateMedia({ colorScheme: 'dark' });
	await page.goto('/venues');
	await hydrated(page);
	expect(await background(page)).toBe(DARK_BACKGROUND);

	// An explicit light choice overrides the device.
	await page.getByTestId('theme-switch').click();
	expect(await themeAttribute(page)).toBe('light');
	expect(await background(page)).toBe(LIGHT_BACKGROUND);
});

test('the switch stays in the row on a phone', async ({ page }) => {
	await page.setViewportSize({ width: 360, height: 740 });
	await page.goto('/venues');
	await hydrated(page);
	await expect(page.getByTestId('theme-switch')).toBeInViewport();
});
