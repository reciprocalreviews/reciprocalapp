import { expect, test } from '@playwright/test';
import { login, logout } from '../src/routes/login';
import { asScholar, SEED, sql } from './test-utils';

/**
 * A currency merger (#35), through the screens: one minter previews and proposes it, the
 * other currency's minter approves, and the retired currency's holders, venue and prices
 * all end up on the surviving one.
 *
 * A merger cannot be undone, so this never merges a seeded currency. It makes a currency
 * and a venue of its own, merges that into the seed's, and afterwards parks the tokens
 * the merger created in that venue's reserve and puts the seed currency's minters back,
 * so nobody the other specs watch ends up holding or minting more than they started with.
 */
const { r1, r2 } = SEED.scholars;
const INTO = SEED.currency;
const OLD = '3c1d5e52-6f0a-4e0e-9f7b-0d1c9a35e001';
const VENUE = '3c1d5e52-6f0a-4e0e-9f7b-0d1c9a35e002';
const TYPE = '3c1d5e52-6f0a-4e0e-9f7b-0d1c9a35e003';
const OLD_NAME = 'Merger Test Credit';

const held = (scholar: string, currency: string) =>
	Number(
		sql(
			`select count(*) from public.tokens where scholar = '${scholar}' and currency = '${currency}';`
		)
	);

test.describe.serial('currency mergers', () => {
	let before = 0;

	test.beforeAll(() => {
		sql(
			`insert into public.currencies (id, name, description, minters) values ('${OLD}', '${OLD_NAME}', '', array['${r2.id}']::uuid[]);`
		);
		sql(
			`insert into public.venues (id, title, description, url, currency, welcome_amount, admins) values ('${VENUE}', 'Merger Test Venue', '', 'https://example.org', '${OLD}', 0, array['${r1.id}']::uuid[]);`
		);
		sql(
			`insert into public.submission_types (id, venue, name, description, submission_cost) values ('${TYPE}', '${VENUE}', 'Paper', '', 10);`
		);
		// 10 minted into the reserve, 7 of them paid to r2: the reserve keeps 3.
		asScholar(r2.id, `select public.mint_tokens('${OLD}', 10, '${VENUE}', 'For the test')`);
		// An admin can't pay themselves, so the venue's admin is not the holder.
		asScholar(
			r1.id,
			`select public.transfer_tokens('${OLD}', '${VENUE}', 'venueid', '${r2.id}', 'scholarid', 7, 'For the test', null)`
		);
		before = held(r2.id, INTO);
	});

	test.afterAll(() => {
		const gained = held(r2.id, INTO) - before;
		if (gained > 0)
			asScholar(
				r2.id,
				`select public.transfer_tokens('${INTO}', '${r2.id}', 'scholarid', '${VENUE}', 'venueid', ${gained}, 'Park test tokens', null)`
			);
		sql(
			`update public.exchanges set status = 'withdrawn', decided_at = now() where status = 'proposed' and currency_from = '${OLD}';`
		);
		sql(`update public.currencies set minters = array['${r1.id}']::uuid[] where id = '${INTO}';`);
	});

	test('a merger is previewed, agreed by both currencies, and moves everything', async ({
		page,
		context
	}) => {
		test.setTimeout(120_000);

		// The retiring currency's minter proposes, and sees what it would do first.
		await login(r2.email, page, context);
		await page.goto(`/currency/${OLD}/exchange`);
		await page.waitForLoadState('networkidle');
		await page.getByTestId('propose-merger-card').click();
		await page.getByTestId('merge-other').selectOption(INTO);
		await page.getByTestId('merge-direction').selectOption('out');
		await page.getByTestId('merge-amount-from').fill('3');
		await page.getByTestId('merge-amount-to').fill('2');
		// 7 and 3 at 3 for 2 are 5 and 2: ten tokens become seven.
		const tokens = page.getByTestId('merger-preview-tokens');
		await expect(tokens).toContainText('10');
		await expect(tokens).toContainText('7');
		const price = page.getByTestId('merger-preview-0-price-0');
		await expect(price).toContainText('10');
		await expect(price).toContainText('7');
		// It can't be undone, so the button asks first.
		await page.getByTestId('merge-submit').click();
		await page.getByTestId('merge-submit').click();
		await expect(page.getByTestId('proposal-0-approvals')).toContainText('1 of 2');
		expect(held(r2.id, OLD)).toBe(7);
		await logout(page);

		// The surviving currency's minter is asked on their own page, in a merger's words.
		await login(r1.email, page, context);
		await page.goto(`/scholar/${r1.id}`);
		await expect(page.getByTestId('exchange-0')).toContainText(OLD_NAME);
		await page.goto(`/currency/${INTO}/exchange`);
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('proposal-0-terms')).toContainText(OLD_NAME);
		await page.getByTestId('proposal-0-approve').click();
		await page.getByTestId('proposal-0-approve').click();

		await expect
			.poll(() => sql(`select merged_into from public.currencies where id = '${OLD}';`), {
				timeout: 30_000
			})
			.toBe(INTO);

		// Tokens, venue and price all moved, each rounded up.
		expect(held(r2.id, OLD)).toBe(0);
		expect(held(r2.id, INTO)).toBe(before + 5);
		expect(sql(`select currency from public.venues where id = '${VENUE}';`)).toBe(INTO);
		expect(sql(`select submission_cost from public.submission_types where id = '${TYPE}';`)).toBe(
			'7'
		);

		// The retired currency says what became of it, and offers nothing to do.
		await page.goto(`/currency/${OLD}`);
		await expect(page.getByTestId('currency-merged')).toContainText(SEED.currencyName);
		await expect(page.getByTestId('currency-bar-state')).toBeVisible();
		await expect(page.getByTestId('add-minter-card')).toHaveCount(0);
		await page.goto(`/currency/${OLD}/exchange`);
		await expect(page.getByTestId('merged-notice')).toBeVisible();
		await expect(page.getByTestId('propose-merger-card')).toHaveCount(0);
		await expect(page.getByTestId('history-0')).toContainText('Merged');
		await logout(page);
	});
});
