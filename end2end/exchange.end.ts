import { expect, test } from '@playwright/test';
import { login, logout } from '../src/routes/login';
import { asScholar, SEED, sql } from './test-utils';

/**
 * Exchange rates and conversion (#34), through the screens: two minters agree a rate, a
 * scholar converts at it, and the submission form offers a conversion to someone short.
 *
 * The seed has one minter for both currencies, which would make every proposal take
 * effect at once, so this gives the second currency a minter of its own and puts the
 * seed back afterwards. Tokens converted here are converted back at a reverse rate, so
 * every balance ends where it started; what remains is history, which is what a
 * conversion leaves.
 */
const { r1, r2, author1 } = SEED.scholars;
const FROM = SEED.currency;
const TO = SEED.otherCurrency;

const held = (scholar: string, currency: string) =>
	sql(
		`select count(*) from public.tokens where scholar = '${scholar}' and currency = '${currency}';`
	);

test.describe.serial('exchange rates', () => {
	test.beforeAll(() => {
		sql(`update public.currencies set minters = array['${r2.id}']::uuid[] where id = '${TO}';`);
	});

	test.afterAll(() => {
		// Whatever the tests left in the second currency goes back the way it came, at the
		// reverse rate, and then to the scholar it started with.
		const reverse = sql(
			`select id from public.exchanges where status = 'active' and currency_from = '${TO}' and currency_to = '${FROM}';`
		);
		for (const scholar of [author1.id, r1.id]) {
			const bundles = Math.floor(Number(held(scholar, TO)) / 2);
			if (reverse !== '' && bundles > 0)
				asScholar(scholar, `select public.convert_tokens('${reverse}', ${bundles})`);
		}
		const stray = Number(held(r1.id, FROM));
		if (stray > 0)
			asScholar(
				r1.id,
				`select public.transfer_tokens('${FROM}', '${r1.id}', 'scholarid', '${author1.id}', 'scholarid', ${stray}, 'Return test tokens', null)`
			);
		for (const id of sql(
			`select id from public.exchanges where status = 'active' and '${TO}' in (currency_from, currency_to);`
		)
			.split('\n')
			.filter((line) => line !== ''))
			asScholar(r2.id, `select public.end_exchange('${id}', 'End of test')`);
		sql(
			`update public.exchanges set status = 'withdrawn', decided_at = now() where status = 'proposed' and '${TO}' in (currency_from, currency_to);`
		);
		sql(`update public.currencies set minters = array['${r1.id}']::uuid[] where id = '${TO}';`);
	});

	test('a rate takes every minter of both currencies', async ({ page, context }) => {
		test.setTimeout(90_000);

		// One minter proposes. Nothing can be converted yet.
		await login(r1.email, page, context);
		await page.goto(`/currency/${FROM}/exchange`);
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('no-rates')).toBeVisible();
		await expect(page.getByTestId('convert-card')).toHaveCount(0);

		await page.getByTestId('propose-rate-card').click();
		await page.getByTestId('propose-other').selectOption(TO);
		await page.getByTestId('propose-direction').selectOption('out');
		await page.getByTestId('propose-amount-from').fill('3');
		await page.getByTestId('propose-amount-to').fill('2');
		await page.getByTestId('propose-note').fill('A review there is longer.');
		await expect(page.getByTestId('propose-preview')).toContainText(SEED.otherCurrencyName);
		await page.getByTestId('propose-submit').click();

		// It waits on the other currency's minter, and the proposer can only withdraw it.
		await expect(page.getByTestId('proposal-0-approvals')).toContainText('1 of 2');
		await expect(page.getByTestId('proposal-0-withdraw')).toBeVisible();
		await expect(page.getByTestId('proposal-0-approve')).toHaveCount(0);
		await expect(page.getByTestId('no-rates')).toBeVisible();
		await logout(page);

		// The other minter is told on their currency's page, and on their own.
		await login(r2.email, page, context);
		await page.goto(`/scholar/${r2.id}`);
		await expect(page.getByTestId('exchange-0')).toBeVisible();
		await page.goto(`/currency/${TO}`);
		await expect(page.getByTestId('currency-alert-proposals')).toBeVisible();
		await page.goto(`/currency/${TO}/exchange`);
		await page.waitForLoadState('networkidle');

		// Theirs is the last approval, so the button asks first.
		await page.getByTestId('proposal-0-approve').click();
		await page.getByTestId('proposal-0-approve').click();
		await expect(page.getByTestId('rate-0')).toContainText(SEED.currencyName);
		await expect(page.getByTestId('proposal-0')).toHaveCount(0);

		// And the currency's page now lists it for everyone.
		await page.goto(`/currency/${TO}`);
		await expect(page.getByTestId('rate-0')).toContainText('3');
		await expect(page.getByTestId('currency-alert-proposals')).toHaveCount(0);
		await logout(page);
	});

	test('a scholar converts their own tokens in whole bundles', async ({ page, context }) => {
		test.setTimeout(90_000);
		const before = Number(held(author1.id, FROM));

		await login(author1.email, page, context);
		// Their profile points at the conversion from the balance it would spend.
		await page.goto(`/scholar/${author1.id}`);
		await page.locator('[data-testid^="convert-"]').first().click();
		await expect(page).toHaveURL(new RegExp(`/currency/${FROM}/exchange`));
		await page.waitForLoadState('networkidle');

		await page.getByTestId('convert-card').click();
		await page.getByTestId('convert-bundles').fill('2');
		await expect(page.getByTestId('convert-summary')).toContainText('6');
		await expect(page.getByTestId('convert-summary')).toContainText('4');
		// A conversion can't be undone, so the button asks first.
		await page.getByTestId('convert-submit').click();
		await page.getByTestId('convert-submit').click();

		await expect.poll(() => held(author1.id, TO), { timeout: 30_000 }).toBe('4');
		expect(Number(held(author1.id, FROM))).toBe(before - 6);
		await expect(page.getByTestId('convert-balance')).toContainText((before - 6).toString());

		// Both halves are in their history, worded as a conversion.
		await page.goto(`/scholar/${author1.id}/transactions`);
		await expect(page.getByText('Converted 6').first()).toBeVisible();
		await logout(page);
	});

	test('the submission form offers a conversion to a submitter who is short', async ({
		page,
		context
	}) => {
		test.setTimeout(90_000);

		// A rate back the other way, and a scholar holding only the other currency: r1
		// has none of the venue's, and is given what the last test converted.
		asScholar(r1.id, `select public.propose_exchange('${TO}', '${FROM}', 2, 3, 'And back')`);
		const reverse = sql(
			`select id from public.exchanges where status = 'proposed' and currency_from = '${TO}' and currency_to = '${FROM}';`
		);
		asScholar(r2.id, `select public.approve_exchange('${reverse}')`);
		asScholar(
			author1.id,
			`select public.transfer_tokens('${TO}', '${author1.id}', 'scholarid', '${r1.id}', 'scholarid', 4, 'For the test', null)`
		);
		expect(held(r1.id, TO)).toBe('4');
		expect(held(r1.id, FROM)).toBe('0');

		await login(r1.email, page, context);
		await page.goto(`/venue/${SEED.venuePath}/submissions/new`);
		await page.waitForLoadState('networkidle');
		await page
			.getByRole('combobox', { name: 'submission type' })
			.selectOption({ label: 'Research Article' });
		await page.getByTestId('submission-title').fill('Short of tokens');
		await page.getByTestId('submission-manuscript-id').fill(`TOK-XCH-${Date.now()}`);
		await expect(page.getByTestId('scholar-found-0')).toBeVisible();
		await page.getByTestId('check-balances').click();

		// 4 of the other currency is two bundles of 2, worth 6 of this one.
		const offer = page.getByTestId('convert-offer-0');
		await expect(offer).toContainText(SEED.otherCurrencyName);
		await expect(offer).toContainText('4');
		await expect(offer).toContainText('6');
		await expect(offer.getByRole('link')).toHaveAttribute(
			'href',
			new RegExp(`/currency/${TO}/exchange#convert`)
		);
		await logout(page);
	});
});
