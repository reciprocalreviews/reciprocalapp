import { expect, test } from '@playwright/test';
import { login } from '../src/routes/login';
import { SEED, settingsPath, sql } from './test-utils';

const VENUE = SEED.hostingVenue;

test('an admin says which files authors send', async ({ page, context }) => {
	const names = () =>
		sql(
			`select string_agg(name, '|' order by rank) from public.venue_file_kinds where venueid = '${VENUE.id}'`
		);
	const added = (column: string) =>
		sql(`select ${column} from public.venue_file_kinds where name = 'Supplement'`);
	const before = names();
	const index = before.split('|').length;

	await login(SEED.scholars.editor.email, page, context);
	await page.goto(settingsPath('reviewing', VENUE.path));
	await page.waitForLoadState('networkidle');
	try {
		await expect(page.getByTestId('file-kind-0')).toContainText('Manuscript');
		// Its only format stays.
		await expect(page.getByTestId('file-kind-0-pdf')).toBeDisabled();

		await page.getByTestId('new-file-kind-name').fill('manuscript');
		await expect(page.getByTestId('add-file-kind')).toBeDisabled();
		await page.getByTestId('new-file-kind-name').fill('Supplement');
		await page.getByTestId('add-file-kind').click();
		await expect(page.getByTestId(`file-kind-${index}`)).toContainText('Supplement');

		await page.getByTestId(`file-kind-${index}-zip`).click();
		await expect.poll(() => added('formats')).toBe('{pdf,zip}');
		await page.getByTestId(`file-kind-${index}-pdf`).click();
		await expect.poll(() => added('formats')).toBe('{zip}');
		await page.getByTestId(`file-kind-required-${index}`).click();
		await expect.poll(() => added('required')).toBe('t');
		await page.getByTestId(`file-kind-audience-${index}`).selectOption('assigned');
		await expect.poll(() => added('audience')).toBe('assigned');

		await page.getByTestId(`file-kind-up-${index}`).click();
		await expect.poll(() => names().split('|').at(-2)).toBe('Supplement');
		// Wait for the page to show the new order, since the button is found by position.
		await expect(page.getByTestId(`file-kind-${index - 1}`)).toContainText('Supplement');
		await page.getByTestId(`file-kind-delete-${index - 1}`).click();
		await page.getByRole('button', { name: 'Delete this file?' }).click();
		await expect.poll(names).toBe(before);
	} finally {
		sql(`delete from public.venue_file_kinds where name = 'Supplement'`);
	}
});
