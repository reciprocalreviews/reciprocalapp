import { test, expect } from '@playwright/test';
import { logout } from '../src/routes/login';
import { loginAndGoto, SEED, sql } from './test-utils';

const PAGE = `/venue/${SEED.venuePath}/submissions`;

test('an editor finds submissions missing from a pasted list and acts on them in bulk', async ({
	page,
	context
}) => {
	const stamp = Date.now();
	const prefix = `BULK-${stamp}`;
	const [open, decided1, decided2] = ['A', 'B', 'C'].map((suffix) => `${prefix}-${suffix}`);
	const type = sql(
		`select id from public.submission_types where venue = '${SEED.venue}' order by id limit 1;`
	);
	for (const id of [open, decided1, decided2])
		sql(
			`insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions, title) values ('${SEED.venue}', '${id}', '${type}', array['${SEED.scholars.author1.id}']::uuid[], array[0], array['00000000-0000-0000-0000-000000000000']::uuid[], 'Paper ${id}');`
		);

	try {
		await loginAndGoto(page, context, SEED.scholars.editor.email, PAGE, 'submissions-filter');
		await page.waitForLoadState('networkidle');
		const row = (id: string) => page.getByRole('row').filter({ hasText: `Paper ${id}` });
		const select = (id: string) =>
			row(id)
				.getByTestId(/^bulk-select-/)
				.check();
		const apply = page.getByTestId('bulk-apply');
		const result = page.getByTestId('bulk-result');

		// Nothing selected yet: one line of instructions, no actions.
		await expect(page.getByTestId('bulk-hint')).toBeVisible();
		await expect(apply).toHaveCount(0);

		// A list pasted into the search box reads as manuscript IDs, and says so.
		await page
			.getByTestId('submissions-filter')
			.fill(`${decided1}, ${decided2}, ${open}, ${prefix}-NOPE`);
		await expect(page.getByTestId('submissions-id-list')).toContainText(
			'list of 4 manuscript IDs, 3 of them here'
		);
		await expect(page.getByTestId('submissions-id-list-unmatched')).toContainText(`${prefix}-NOPE`);
		await expect(page.locator('tr[data-testid^="submission-"]')).toHaveCount(3);

		// "All except these" leaves the rest of the venue's active list.
		await page.getByTestId('submissions-id-list-except').check();
		await expect(row(open)).toHaveCount(0);
		await expect(page.getByText(SEED.submissions.tok001.title).first()).toBeVisible();
		await page.getByTestId('submissions-id-list-only').check();

		// Close two out, paying no one. The button confirms first, and the result names them.
		await select(decided1);
		await select(decided2);
		await expect(page.getByTestId('bulk-selected')).toContainText('2 selected');
		await page.getByTestId('bulk-action').selectOption('closePayNobody');
		await expect(apply).toContainText('Close 2');
		await apply.click();
		await page.getByTestId('bulk-apply-confirm').click();
		await expect(result).toContainText(`Closed ${decided1}, ${decided2} without paying anyone.`);

		expect(
			sql(
				`select string_agg(externalid || ':' || status, ',' order by externalid) from public.submissions where externalid like '${prefix}-%';`
			)
		).toBe(`${open}:reviewing,${decided1}:done,${decided2}:done`);

		// What was acted on leaves the selection. Delete the open one: nothing was charged or
		// paid on it.
		await expect(page.getByTestId('bulk-hint')).toBeVisible();
		await select(open);
		await page.getByTestId('bulk-action').selectOption('delete');
		await apply.click();
		await apply.click();
		await expect(result).toContainText(`Deleted ${open}.`);
		expect(sql(`select count(*) from public.submissions where externalid = '${open}';`)).toBe('0');

		await logout(page);
	} finally {
		sql(`delete from public.submissions where externalid like '${prefix}-%';`);
	}
});

test('someone who neither administers nor edits the venue cannot select submissions', async ({
	page,
	context
}) => {
	await loginAndGoto(page, context, SEED.scholars.author1.email, PAGE, 'submissions-filter');
	await page.waitForLoadState('networkidle');
	await expect(page.getByTestId('bulk-select-all')).toHaveCount(0);
	await logout(page);
});

test('an Associate Editor may only assign in the roles they approve', async ({ page, context }) => {
	await loginAndGoto(page, context, 'ae@uni.edu', PAGE, 'submissions-filter');
	await page.waitForLoadState('networkidle');
	await page
		.getByTestId(/^bulk-select-\d/)
		.first()
		.check();
	await expect(page.getByTestId('bulk-action').locator('option')).toHaveText([
		'Assign someone in a role'
	]);
	// Its reminder that assigning here is only for compensation comes with it.
	await expect(page.getByTestId('compensation-only')).toBeVisible();
	await logout(page);
});
