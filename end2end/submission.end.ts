import { expect, test } from '@playwright/test';
import { login, logout } from '../src/routes/login';
import { SEED, sql } from './test-utils';

const VENUE_PATH = SEED.venuePath;
const AUTHOR1_ORCID = SEED.scholars.author1.orcid;
const AUTHOR2_ORCID = SEED.scholars.author2.orcid;

test('the author form lists the submitter, finds co-authors by name, and flags a repeat', async ({
	page,
	context
}) => {
	test.setTimeout(90_000);
	await login('author1@uni.edu', page, context);
	await page.goto(`/venue/${VENUE_PATH}/submissions/new`);
	await page.waitForLoadState('networkidle');

	// The submitter is listed as the first author, already resolved — they used
	// to face a blank row and have to recall their own ORCID, with nothing on
	// the form saying whether they were meant to be there at all.
	await expect(page.getByTestId('author-orcid-0')).toHaveValue(AUTHOR1_ORCID);
	await expect(page.getByTestId('scholar-found-0')).toBeVisible();

	// A name nobody matches says so. Without this the cell showed the same em
	// dash as an untouched row, so "we looked and found nobody" was
	// indistinguishable from "you haven't typed a name yet".
	await page.getByTestId('add-author').click();
	await page.getByTestId('author-orcid-1').fill('Zzzznobodyhere');
	await expect(page.getByTestId('author-no-matches-1')).toBeVisible();

	// A co-author can be found by name, for the common case where the submitter
	// knows who they wrote the paper with but not their ORCID.
	await page.getByTestId('author-orcid-1').fill(SEED.filters.sharedPrefix);
	await expect(page.getByTestId('author-no-matches-1')).toHaveCount(0);
	// Several seeded scholars match that fragment, deliberately, so pick the intended
	// one by name rather than by position. Which one sorts first is a collation
	// detail, not something this test is about.
	await expect(page.getByTestId('author-match-1-0')).toBeVisible();
	const match = page.getByRole('button', { name: SEED.scholars.author2.name });
	await match.click();
	await expect(page.getByTestId('author-orcid-1')).toHaveValue(AUTHOR2_ORCID);
	// Choosing a match resolves the row outright — no second lookup round trip,
	// and the row-clearing effect must not undo it.
	await expect(page.getByTestId('scholar-found-1')).toBeVisible();

	// Naming someone twice was already refused, but only by a message at the
	// bottom of the form; now the offending row says so itself.
	await page.getByTestId('add-author').click();
	await page.getByTestId('author-orcid-2').fill(AUTHOR2_ORCID);
	await page.getByTestId('author-orcid-2').blur();
	await expect(page.getByText('This author is already listed above')).toBeVisible();
	await expect(page.getByTestId('submit-submission')).toBeDisabled();
});

test('author can create a two-author submission splitting the cost', async ({ page, context }) => {
	// Submission creation does several sequential DB round-trips (verify
	// balances, find scholars, fetch venue, create proposed transactions,
	// approve the creator's transaction, insert the submission, then load the
	// new submission page). The default 30s test budget is enough locally but
	// flaky on CI runners.
	test.setTimeout(120_000);

	await login('author1@uni.edu', page, context);

	const externalID = `TOK-2026-TEST-${Date.now()}`;

	await page.goto(`/venue/${VENUE_PATH}/submissions/new`);
	// Keep networkidle here: the submission form's bound <select>/inputs must be
	// hydrated before we selectOption/fill, or Svelte drops the change. (Most
	// other pages replaced this with an explicit content wait.)
	await page.waitForLoadState('networkidle');

	// The paper was already submitted to the venue's own system; this pays for its review.
	await expect(page.getByRole('heading', { name: 'Pay for a submission' })).toBeVisible();

	// Submit as a "Research Article" (cost 10, split 5+5 below).
	await page
		.getByRole('combobox', { name: 'submission type' })
		.selectOption({ label: 'Research Article' });

	// Fill in the required submission details. The external ID is unique per
	// run because the venue+externalid pair is enforced unique in the DB. It is
	// entered with the stray whitespace a paste brings along; the exact-match
	// count below proves it was stored trimmed, which Check payments relies on.
	await page.getByTestId('submission-title').fill('A Study of Reciprocal Review Incentives');
	await page.getByTestId('submission-manuscript-id').fill(` ${externalID} `);

	// In case there's a failure, scroll down so we have a screenshot.
	await page.getByTestId('add-author').scrollIntoViewIfNeeded();

	// A sole author pays the whole cost, so there is no slider to drag.
	await expect(page.getByTestId('payment-fixed-0')).toHaveText('10 tokens');
	await expect(page.getByTestId('payment-slider-0')).toHaveCount(0);

	// Enter author1's ORCID and Tab out to trigger the blur-based lookup.
	await page.getByTestId('author-orcid-0').fill(AUTHOR1_ORCID);
	await page.getByTestId('author-orcid-0').blur();
	await expect(page.getByTestId('scholar-found-0')).toBeVisible();

	// Add a second author row.
	await page.getByTestId('add-author').click();

	// Enter author2's ORCID and wait for the lookup the same way.
	await page.getByTestId('author-orcid-1').fill(AUTHOR2_ORCID);
	await page.getByTestId('author-orcid-1').blur();
	await page.getByTestId('author-orcid-1').scrollIntoViewIfNeeded();
	await expect(page.getByTestId('scholar-found-1')).toBeVisible();

	// With a co-author the split appears, the first author still paying it all.
	await expect(page.getByTestId('payment-fixed-0')).toHaveCount(0);
	await expect(page.getByTestId('payment-slider-0')).toHaveValue('10');
	await expect(page.getByTestId('payment-slider-1')).toHaveValue('0');

	// Set each author's payment to 5 tokens (total = 10 = submission cost).
	await page.getByTestId('payment-slider-0').fill('5');
	await page.getByTestId('payment-slider-1').fill('5');

	// Author1 can pay their own share. Nothing is said about whether author2 can.
	await page.getByTestId('check-payments').click();
	await expect(page.locator('text=You have enough tokens for your share.')).toBeVisible();

	// Submit and verify redirect to the new submission page. We need a more
	// generous URL-wait timeout than the action default because the underlying
	// createSubmission does several sequential DB round-trips before goto().
	//
	// NewSubmission.svelte runs a $effect that resets the affordable state
	// (and therefore disables the submit button) whenever any charge field
	// touches. Under CI's slower JS scheduler the button can briefly flicker
	// disabled between Playwright's auto-wait and the click, so we explicitly
	// wait for it to be enabled and let reactive state settle before clicking.
	const submitButton = page.getByTestId('submit-submission');
	await expect(submitButton).toBeEnabled({ timeout: 5_000 });
	await page.waitForTimeout(200);
	await submitButton.click();

	// Confirm the submission landed server-side (generous poll) before waiting on
	// the redirect, so a slow createSubmission round-trip surfaces as a clear
	// failure instead of an opaque navigation timeout.
	await expect
		.poll(
			() => sql(`select count(*) from public.submissions where externalid = '${externalID}';`),
			{ timeout: 90_000 }
		)
		.toBe('1');
	await page.waitForURL(/\/venue\/.+\/submission\/.+/, { timeout: 30_000 });

	await logout(page);
});

test('a submitter is not told whether a co-author can pay', async ({ page, context }) => {
	// Holds none of this currency in the seed, and nothing in the suite pays them any.
	const BROKE = { email: 'o.access@uni.edu', orcid: '0000-0001-2346-0006' };
	expect(
		sql(
			`select count(*) from public.tokens t join public.scholars s on s.id = t.scholar where s.email = '${BROKE.email}' and t.currency = '${SEED.currency}';`
		)
	).toBe('0');
	const externalID = `TOK-SHORT-${Date.now()}`;

	await login('author1@uni.edu', page, context);
	await page.goto(`/venue/${VENUE_PATH}/submissions/new`);
	await page.waitForLoadState('networkidle');
	await page
		.getByRole('combobox', { name: 'submission type' })
		.selectOption({ label: 'Research Article' });
	await page.getByTestId('submission-title').fill('A co-author without tokens');
	await page.getByTestId('submission-manuscript-id').fill(externalID);
	await expect(page.getByTestId('scholar-found-0')).toBeVisible();
	await page.getByTestId('add-author').click();
	await page.getByTestId('author-orcid-1').fill(BROKE.orcid);
	await page.getByTestId('author-orcid-1').blur();
	await expect(page.getByTestId('scholar-found-1')).toBeVisible();

	// The warning is about any co-author who pays, so it appears before any check.
	const warning = page.getByText("If a co-author doesn't have enough tokens");
	await expect(warning).toHaveCount(0);
	await page.getByTestId('payment-slider-0').fill('9');
	await page.getByTestId('payment-slider-1').fill('1');
	await expect(warning).toBeVisible();

	await page.getByTestId('check-payments').click();
	await expect(page.getByText('You have enough tokens for your share.')).toBeVisible();
	const submit = page.getByTestId('submit-submission');
	await expect(submit).toBeEnabled();
	await page.waitForTimeout(200);
	await submit.click();
	await page.waitForURL(/\/venue\/.+\/submission\/.+/, { timeout: 30_000 });

	// The submitter has paid, and the co-author's charge waits for them.
	expect(
		sql(
			`select string_agg(t.status::text, ',' order by t.status::text) from public.transactions t join public.submissions s on s.id = t.submission where s.externalid = '${externalID}';`
		)
	).toBe('approved,proposed');
	await logout(page);
});

test('author can link a resubmission to a prior submission and is charged the resubmission cost', async ({
	page,
	context
}) => {
	// Two full submission flows back to back, each with several sequential DB
	// round-trips, so we extend the budget the same way the single-submission
	// test above does.
	test.setTimeout(150_000);

	await login('author1@uni.edu', page, context);

	const originalTitle = 'Resubmission Test Original';
	const originalID = `TOK-ORIG-${Date.now()}`;

	// 1. Create the original submission as the sole author, paying the venue's
	// regular submission cost of 10 tokens.
	await page.goto(`/venue/${VENUE_PATH}/submissions/new`);
	// Keep networkidle here: the submission form's bound <select>/inputs must be
	// hydrated before we selectOption/fill, or Svelte drops the change. (Most
	// other pages replaced this with an explicit content wait.)
	await page.waitForLoadState('networkidle');

	// Submit as a "Research Article" (cost 10).
	await page
		.getByRole('combobox', { name: 'submission type' })
		.selectOption({ label: 'Research Article' });
	await page.getByTestId('submission-title').fill(originalTitle);
	await page.getByTestId('submission-manuscript-id').fill(originalID);
	await page.getByTestId('author-orcid-0').fill(AUTHOR1_ORCID);
	await page.getByTestId('author-orcid-0').blur();
	await expect(page.getByTestId('scholar-found-0')).toBeVisible();

	await page.getByTestId('check-payments').click();
	await expect(page.locator('text=You have enough tokens for this submission.')).toBeVisible();

	const submitOriginal = page.getByTestId('submit-submission');
	await expect(submitOriginal).toBeEnabled({ timeout: 5_000 });
	await page.waitForTimeout(200);
	await submitOriginal.click();
	await expect
		.poll(
			() => sql(`select count(*) from public.submissions where externalid = '${originalID}';`),
			{
				timeout: 90_000
			}
		)
		.toBe('1');
	await page.waitForURL(/\/venue\/.+\/submission\/.+/, { timeout: 30_000 });

	// 2. Create a resubmission linking the original. Start from the plain
	// "Research Article" type (cost 10), then let the predecessor pick the type.
	await page.goto(`/venue/${VENUE_PATH}/submissions/new`);
	// Keep networkidle here: the submission form's bound <select>/inputs must be
	// hydrated before we selectOption/fill, or Svelte drops the change. (Most
	// other pages replaced this with an explicit content wait.)
	await page.waitForLoadState('networkidle');

	const typePicker = page.getByRole('combobox', { name: 'submission type' });
	await typePicker.selectOption({ label: 'Research Article' });
	await expect(page.getByTestId('payment-fixed-0')).toHaveText('10 tokens');

	// The picker lists the author's prior submissions to this venue. Select the
	// one we just created (labeled "<external id> — <title>").
	const picker = page.getByRole('combobox', { name: 'previous submission' });
	await expect(picker).toBeVisible();
	await picker.selectOption({ label: `${originalID} — ${originalTitle}` });

	// Linking a predecessor mirrors its external ID into the (now locked)
	// previous-manuscript-ID field, auto-selects the matching revision type, and
	// so switches the cost to that type's cost (4).
	const previousIDField = page.getByTestId('submission-previous-id');
	await expect(previousIDField).toHaveValue(originalID);
	await expect(previousIDField).toBeDisabled();
	await expect(typePicker.locator('option:checked')).toHaveText('Research Article - Revision');
	await expect(page.getByTestId('payment-fixed-0')).toHaveText('4 tokens');

	const resubmissionID = `TOK-RESUB-${Date.now()}`;
	await page.getByTestId('submission-title').fill('Resubmission Test Revised');
	await page.getByTestId('submission-manuscript-id').fill(resubmissionID);
	await page.getByTestId('author-orcid-0').fill(AUTHOR1_ORCID);
	await page.getByTestId('author-orcid-0').blur();
	await expect(page.getByTestId('scholar-found-0')).toBeVisible();

	await page.getByTestId('check-payments').click();
	await expect(page.locator('text=You have enough tokens for this submission.')).toBeVisible();

	const submitResubmission = page.getByTestId('submit-submission');
	await expect(submitResubmission).toBeEnabled({ timeout: 5_000 });
	await page.waitForTimeout(200);
	await submitResubmission.click();
	await expect
		.poll(
			() => sql(`select count(*) from public.submissions where externalid = '${resubmissionID}';`),
			{ timeout: 90_000 }
		)
		.toBe('1');
	await page.waitForURL(/\/venue\/.+\/submission\/.+/, { timeout: 30_000 });

	// 3. The resubmission detail page links back to its predecessor by external ID.
	await expect(page.getByRole('link', { name: originalID })).toBeVisible();

	await logout(page);
});
