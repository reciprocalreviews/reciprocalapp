import { expect, test } from '@playwright/test';
import { loginAndGoto, SEED, sql } from './test-utils';

// A co-author's share of a submission charge is a transaction from their own tokens to the
// venue, and approve_transaction lets nobody but them approve it. These pin what the
// transactions table tells everyone else: who it is waiting for, a way for the venue's admins
// to chase it, and no Approve button that the database would only refuse.

const PAYER = SEED.scholars.author2;
const SUBMITTER = SEED.scholars.author1;
// The seed venue's admin, who is not a minter of its currency.
const ADMIN = SEED.scholars.editor;
// The currency's minter, who is not an admin of the venue.
const MINTER = SEED.scholars.r1;

function proposeCharge(purpose: string): string {
	return sql(
		`insert into public.transactions (creator, from_scholar, to_venue, tokens, currency, purpose, status) values ('${SUBMITTER.id}', '${PAYER.id}', '${SEED.venue}', array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[3]), '${SEED.currency}', '${purpose}', 'proposed') returning id;`
	);
}

const nudges = (purpose: string) =>
	sql(
		`select count(*) from public.emails where event = 'SubmissionChargeNudge' and scholar = '${PAYER.id}' and sender = '${ADMIN.id}' and venue = '${SEED.venue}' and args ->> 0 = '${purpose}';`
	);

test('a venue admin reminds a co-author of a charge only they can approve', async ({
	page,
	context
}) => {
	const purpose = `Payment for submission REMIND-${Date.now()}`;
	const charge = proposeCharge(purpose);
	try {
		await loginAndGoto(
			page,
			context,
			ADMIN.email,
			`/venue/${SEED.venuePath}/transactions`,
			'venue-transaction-0'
		);
		const row = page.getByTestId(/^venue-transaction-\d+$/).filter({ hasText: purpose });
		await expect(row).toContainText('Waiting for the payer to approve.');
		await expect(row.getByTestId(/-approve$/)).toHaveCount(0);

		// Wait for Svelte to attach its handlers, so the click is not dropped.
		await expect(page.locator('body')).not.toHaveClass(/hydrating/);
		await row.getByTestId(/-remind$/).click();
		// It shows the email first, naming the charge and its amount.
		await expect(page.getByTestId('notice-preview')).toBeVisible();
		await page.getByTestId(/-remind-confirm$/).click();
		await expect(row.getByTestId(/-reminded$/)).toBeVisible();
		await expect(row.getByTestId(/-remind$/)).toHaveCount(0);
		await expect.poll(() => nudges(purpose)).toBe('1');
	} finally {
		sql(`delete from public.emails where args ->> 0 = '${purpose}';`);
		sql(`delete from public.transactions where id = '${charge}';`);
	}
});

test('a minter is not offered Approve on a scholar’s own charge', async ({ page, context }) => {
	const purpose = `Payment for submission MINTER-${Date.now()}`;
	const charge = proposeCharge(purpose);
	try {
		await loginAndGoto(
			page,
			context,
			MINTER.email,
			`/currency/${SEED.currency}/transactions`,
			'currency-transaction-0'
		);
		const row = page.getByTestId(/^currency-transaction-\d+$/).filter({ hasText: purpose });
		await expect(row).toContainText('Waiting for the payer to approve.');
		await expect(row.getByTestId(/-approve$/)).toHaveCount(0);
		// Not an admin of the venue being paid, so not theirs to chase either.
		await expect(row.getByTestId(/-remind$/)).toHaveCount(0);
	} finally {
		sql(`delete from public.transactions where id = '${charge}';`);
	}
});

test('the payer is offered Approve, not a reminder', async ({ page, context }) => {
	const purpose = `Payment for submission PAYER-${Date.now()}`;
	const charge = proposeCharge(purpose);
	try {
		await loginAndGoto(
			page,
			context,
			PAYER.email,
			`/scholar/${PAYER.id}/transactions`,
			'scholar-transaction-0'
		);
		const row = page.getByTestId(/^scholar-transaction-\d+$/).filter({ hasText: purpose });
		await expect(row.getByTestId(/-approve$/)).toBeVisible();
		await expect(row.getByTestId(/-remind$/)).toHaveCount(0);
	} finally {
		sql(`delete from public.transactions where id = '${charge}';`);
	}
});
