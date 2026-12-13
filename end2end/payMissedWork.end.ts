import { expect, test } from '@playwright/test';
import { login, logout } from '../src/routes/login';
import { asScholar, SEED, sql } from './test-utils';

const VENUE_ID = SEED.venue;
const VENUE_PATH = SEED.venuePath;
const CURRENCY_ID = SEED.currency;
const EDITOR = SEED.scholars.editor;
const AUTHOR = SEED.scholars.author1;
// Paid here and then hands the pay back. r3 holds no tokens in the seed and no spec asserts
// their balance, so the round trip is invisible to the rest of the suite.
const MISSED = SEED.scholars.r3;
const RESEARCH_ARTICLE = '17ca2095-e231-4d5e-a9be-95c7de79a9a5';

/** A done submission of the author's own with the seed's editor seated, so the spec changes
 * nothing other specs read. */
function seedDoneSubmission(): string {
	const id = sql(
		`insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions, title) values ('${VENUE_ID}', 'TOK-MISSED-${Date.now()}', '${RESEARCH_ARTICLE}', array['${AUTHOR.id}']::uuid[], array[0], array['00000000-0000-0000-0000-000000000000']::uuid[], 'Missed work test') returning id;`
	);
	sql(
		`insert into public.assignments (venue, submission, scholar, role, offer, approved) values ('${VENUE_ID}', '${id}', '${EDITOR.id}', '${SEED.roles.editor}', false, true);`
	);
	sql(`update public.submissions set status = 'done', completed_at = now() where id = '${id}';`);
	return id;
}

test('an editor pays someone whose work was missed on a done submission, in one step', async ({
	page,
	context
}) => {
	const id = seedDoneSubmission();
	const before = Number(
		sql(
			`select count(*) from public.tokens where scholar = '${MISSED.id}' and currency = '${CURRENCY_ID}';`
		)
	);
	try {
		await login(EDITOR.email, page, context);
		await page.goto(`/venue/${VENUE_PATH}/submission/${id}`);
		await page.waitForLoadState('networkidle');

		// The done submission says what can still happen, and offers no review-time assigning.
		await expect(page.getByTestId('missed-work')).toBeVisible();
		await expect(page.getByTestId('compensation-only')).toHaveCount(0);
		await expect(page.getByTestId('new-assignment')).toHaveCount(0);
		// Editors are paid by marking the submission done, so their role isn't offered.
		await expect(
			page
				.getByTestId('new-assignment-role')
				.getByRole('option', { name: SEED.roles.editorName, exact: true })
		).toHaveCount(0);

		await page.getByTestId('new-assignment-role').selectOption({ label: SEED.roles.reviewerName });
		await page.getByTestId('new-assignment-scholar').fill(MISSED.email);
		await page.getByTestId('new-assignment-scholar').blur();
		const pay = page.getByTestId('pay-missed-work');
		await expect(pay).toBeEnabled();

		// Paying can't be undone, so the first click only asks.
		await pay.click();
		await expect(pay).toHaveText("Pay them; this can't be undone");
		await pay.click();

		await expect(page.getByTestId('assignment-completed').first()).toBeVisible({
			timeout: 10_000
		});
		expect(
			sql(
				`select approved and completed from public.assignments where submission = '${id}' and scholar = '${MISSED.id}' and role = '${SEED.roles.reviewer}';`
			)
		).toBe('t');

		// They hear they were paid, not that they were assigned.
		await expect
			.poll(() =>
				sql(
					`select string_agg(event, ',' order by event) from public.emails where scholar = '${MISSED.id}' and args ->> 3 = '${id}';`
				)
			)
			.toBe('WorkCompensated');
		await logout(page);
	} finally {
		// Hand back whatever was paid, so the venue's reserve is as other specs expect.
		const paid =
			Number(
				sql(
					`select count(*) from public.tokens where scholar = '${MISSED.id}' and currency = '${CURRENCY_ID}';`
				)
			) - before;
		if (paid > 0)
			asScholar(
				MISSED.id,
				`select public.transfer_tokens('${CURRENCY_ID}', '${MISSED.id}', 'scholarid', '${VENUE_ID}', 'venueid', ${paid}, 'e2e: return missed-work pay', null)`
			);
		sql(`delete from public.emails where scholar = '${MISSED.id}' and args ->> 3 = '${id}';`);
		sql(`delete from public.assignments where submission = '${id}';`);
		sql(`delete from public.submissions where id = '${id}';`);
	}
});

test('a submission under review keeps the usual assignment form', async ({ page, context }) => {
	await login(EDITOR.email, page, context);
	await page.goto(`/venue/${VENUE_PATH}/submission/${SEED.submissions.tok003.id}`);
	await page.waitForLoadState('networkidle');
	await expect(page.getByTestId('new-assignment')).toBeVisible();
	await expect(page.getByTestId('pay-missed-work')).toHaveCount(0);
	await expect(page.getByTestId('missed-work')).toHaveCount(0);
	await logout(page);
});
