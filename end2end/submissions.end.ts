import { test, expect } from '@playwright/test';
import { login, logout } from '../src/routes/login';
import { SEED, sql, answerOffer } from './test-utils';

const VENUE_ID = SEED.venue;
const VENUE_PATH = SEED.venuePath;
// The reviewer-only scholar `filters.uniqueReviewer` picks out: has a Reviewer
// volunteer record and is neither author of nor approved-Reviewer on any seeded
// submission, so they always have takes_offers papers in the submissions list.
const OFFERER_EMAIL = SEED.scholars.r4.email;
const OFFERER_ID = SEED.scholars.r4.id;

test('a reviewer can volunteer for a paper and then see an withdraw button', async ({
	page,
	context
}) => {
	// Reset state: drop any of that volunteer's pending Reviewer offers so the page
	// loads with no withdraw buttons, and the post-click assertion is unambiguous.
	sql(
		`delete from public.assignments where scholar = '${OFFERER_ID}' and venue = '${VENUE_ID}' and offer = true and approved = false;`
	);

	try {
		await login(OFFERER_EMAIL, page, context);
		await page.goto(`/venue/${VENUE_PATH}/submissions`);
		await page.waitForLoadState('networkidle');

		// No offers placed yet → no withdraw buttons.
		await expect(page.getByTestId(/^withdraw-/)).toHaveCount(0);

		// Volunteer for the first paper that has an offer button.
		const firstOfferButton = page.getByTestId(/^offer-/).first();
		await expect(firstOfferButton, 'Expect an offer button to be visible').toBeVisible();
		await firstOfferButton.click();
		await answerOffer(page);

		// After volunteering, an withdraw button should appear.
		await expect(
			page.getByTestId(/^withdraw-/).first(),
			'Expect an withdraw button to appear after volunteering'
		).toBeVisible();

		await logout(page);
	} finally {
		// Cleanup: drop the offer this test created so subsequent runs and other
		// tests aren't perturbed.
		sql(
			`delete from public.assignments where scholar = '${OFFERER_ID}' and venue = '${VENUE_ID}' and offer = true and approved = false;`
		);
	}
});

test('a reviewer at their offer limit withdraws an offer to volunteer elsewhere', async ({
	page,
	context
}) => {
	const ROLE_ID = SEED.roles.reviewer;
	const dropOffers = () =>
		sql(
			`delete from public.assignments where scholar = '${OFFERER_ID}' and venue = '${VENUE_ID}' and offer = true and approved = false;`
		);
	dropOffers();
	// Other tests leave this scholar answered offers, so the limit is sized from what is
	// there: one above the offers that remain.
	const used = Number(
		sql(
			`select count(*) from public.assignments a join public.submissions s on s.id = a.submission where a.scholar = '${OFFERER_ID}' and a.role = '${ROLE_ID}' and a.offer and s.status = 'reviewing';`
		)
	);
	const maxOffers = sql(
		`select coalesce(max_offers::text, 'null') from public.roles where id = '${ROLE_ID}';`
	);
	sql(`update public.roles set max_offers = ${used + 1} where id = '${ROLE_ID}';`);
	const budget = (n: number) => `${n} of ${used + 1}`;

	try {
		await login(OFFERER_EMAIL, page, context);
		await page.goto(`/venue/${VENUE_PATH}/submissions`);
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('budget-Reviewer')).toContainText(budget(used));

		await page
			.getByTestId(/^offer-\d/)
			.first()
			.click();
		await answerOffer(page);
		await expect(page.getByTestId('budget-Reviewer')).toContainText(budget(used + 1));
		await expect(page.getByTestId(/^offer-\d/)).toHaveCount(0);
		await expect(page.getByTestId(/^limit-reached-/).first()).toBeVisible();

		await page
			.getByTestId(/^withdraw-/)
			.first()
			.click();
		await expect(page.getByTestId('budget-Reviewer')).toContainText(budget(used));
		await expect(page.getByTestId(/^limit-reached-/)).toHaveCount(0);
		await expect(page.getByTestId(/^offer-\d/).first()).toBeVisible();

		await logout(page);
	} finally {
		sql(`update public.roles set max_offers = ${maxOffers} where id = '${ROLE_ID}';`);
		dropOffers();
	}
});

test('a reviewer can withdraw a pending offer after volunteering closes', async ({
	page,
	context
}) => {
	// TOK-2025-010, as in the test below: under review and one Reviewer seat short.
	const SUBMISSION_ID = 'f0000002-ad50-11f0-9000-000000000010';
	const TITLE = 'Retraction Notices as a Genre';
	const dropOffer = () =>
		sql(
			`delete from public.assignments where scholar = '${OFFERER_ID}' and submission = '${SUBMISSION_ID}' and offer = true and approved = false;`
		);
	dropOffer();
	sql(
		`insert into public.assignments (venue, submission, scholar, role, offer) values ('${VENUE_ID}', '${SUBMISSION_ID}', '${OFFERER_ID}', '${SEED.roles.reviewer}', true);`
	);
	sql(`update public.submissions set offers_closed = true where id = '${SUBMISSION_ID}';`);

	try {
		await login(OFFERER_EMAIL, page, context);
		await page.goto(`/venue/${VENUE_PATH}/submissions`);
		await page.waitForLoadState('networkidle');
		const row = page.locator('tr', { hasText: TITLE });
		await expect(row.getByTestId(/^not-open-to-volunteers-/)).toBeVisible();
		await row.getByTestId(/^withdraw-/).click();
		await expect
			.poll(() =>
				sql(
					`select count(*) from public.assignments where scholar = '${OFFERER_ID}' and submission = '${SUBMISSION_ID}';`
				)
			)
			.toBe('0');
		await logout(page);
	} finally {
		sql(`update public.submissions set offers_closed = false where id = '${SUBMISSION_ID}';`);
		dropOffer();
	}
});

test('an editor closes volunteering for a submission, and volunteers no longer see it', async ({
	page,
	context
}) => {
	// TOK-2025-010: under review, edited by editor@uni.edu, and one Reviewer seat short, so
	// the volunteer would otherwise see offer buttons on it.
	const SUBMISSION_ID = 'f0000002-ad50-11f0-9000-000000000010';
	const TITLE = 'Retraction Notices as a Genre';
	const reopen = () =>
		sql(`update public.submissions set offers_closed = false where id = '${SUBMISSION_ID}';`);
	reopen();

	try {
		await login('editor@uni.edu', page, context);
		await page.goto(`/venue/${VENUE_PATH}/submission/${SUBMISSION_ID}`);
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('submission-offers-closed-status')).toHaveCount(0);
		const open = page.getByTestId('submission-open-to-volunteers');
		await expect(open).toBeChecked();
		await open.click();
		await expect(open).not.toBeChecked();
		await expect(page.getByTestId('submission-offers-closed-status')).toBeVisible();
		expect(sql(`select offers_closed from public.submissions where id = '${SUBMISSION_ID}';`)).toBe(
			't'
		);
		await logout(page);

		// The volunteer, who holds no assignment on it, no longer sees it in the list...
		await login(OFFERER_EMAIL, page, context);
		await page.goto(`/venue/${VENUE_PATH}/submissions`);
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId(/^offer-/).first()).toBeVisible();
		await expect(page.locator('tr', { hasText: TITLE })).toHaveCount(0);
		// ...nor can they open it.
		await page.goto(`/venue/${VENUE_PATH}/submission/${SUBMISSION_ID}`);
		await page.waitForLoadState('networkidle');
		await expect(page.getByText(TITLE)).toHaveCount(0);
		await logout(page);
	} finally {
		reopen();
	}
});

test("the submission's Associate Editor can open and close it to volunteers; a seated reviewer cannot", async ({
	page,
	context
}) => {
	// TOK-2025-010's Associate Editor approves its Reviewer offers, so may also close it to volunteers.
	const SUBMISSION_ID = 'f0000002-ad50-11f0-9000-000000000010';
	const closed = () =>
		sql(`select offers_closed from public.submissions where id = '${SUBMISSION_ID}';`);
	const reopen = () =>
		sql(`update public.submissions set offers_closed = false where id = '${SUBMISSION_ID}';`);
	reopen();

	try {
		await login('o.access@uni.edu', page, context);
		await page.goto(`/venue/${VENUE_PATH}/submission/${SUBMISSION_ID}`);
		await page.waitForLoadState('networkidle');
		const open = page.getByTestId('submission-open-to-volunteers');
		await expect(open).toBeChecked();
		await open.click();
		await expect(page.getByTestId('submission-offers-closed-status')).toBeVisible();
		await expect.poll(closed).toBe('t');
		await open.click();
		await expect(page.getByTestId('submission-offers-closed-status')).toHaveCount(0);
		await expect.poll(closed).toBe('f');
		await logout(page);

		// r1 reviews TOK-2025-010 but approves nothing on it.
		await login('r1@uni.edu', page, context);
		await page.goto(`/venue/${VENUE_PATH}/submission/${SUBMISSION_ID}`);
		await page.waitForLoadState('networkidle');
		await expect(page.getByText('Retraction Notices as a Genre').first()).toBeVisible();
		await expect(page.getByTestId('submission-open-to-volunteers')).toHaveCount(0);
		await logout(page);
	} finally {
		reopen();
	}
});

test('editor filters submissions by author name, reviewer name, title, and external ID', async ({
	page,
	context
}) => {
	// Query expected counts from the DB rather than hard-coding them, because
	// earlier tests in the full suite may have created additional submissions
	// (e.g. submission.end.ts creates one authored by author1). Reviewer counts
	// are likewise computed live. Active and done alike: a search covers both,
	// whichever mode the list is in.
	const AUTHOR_ID = SEED.scholars.author1.id;
	const BOTH_ID = SEED.scholars.r1.id;
	const REVIEWER_ID = SEED.scholars.r4.id;
	const authoredCount = Number(
		sql(
			`select count(*) from public.submissions where venue = '${VENUE_ID}' and '${AUTHOR_ID}' = any(authors);`
		)
	);
	// Matches submissions where r1 is author OR a visible assignee.
	const bothMatchCount = Number(
		sql(
			`select count(distinct s.id) from public.submissions s left join public.assignments a on a.submission = s.id and a.scholar = '${BOTH_ID}' where s.venue = '${VENUE_ID}' and ('${BOTH_ID}' = any(s.authors) or a.id is not null);`
		)
	);
	const reviewerMatchCount = Number(
		sql(
			`select count(distinct s.id) from public.submissions s left join public.assignments a on a.submission = s.id and a.scholar = '${REVIEWER_ID}' where s.venue = '${VENUE_ID}' and ('${REVIEWER_ID}' = any(s.authors) or a.id is not null);`
		)
	);

	await login('editor@uni.edu', page, context);
	await page.goto(`/venue/${VENUE_PATH}/submissions`);
	await page.waitForLoadState('networkidle');

	const rows = page.locator('tr[data-testid^="submission-"]');
	const filter = page.getByTestId('submissions-filter');

	// Baseline: the seed has 4 submissions; later tests may add more.
	const baseline = await rows.count();
	expect(baseline).toBeGreaterThanOrEqual(4);

	// Filter by an author's name fragment (they author seeded submissions; other
	// tests may add more authored by them).
	await filter.fill(SEED.filters.uniqueAuthor);
	await expect.poll(async () => rows.count()).toBe(authoredCount);

	// Filter by a reviewer-only name fragment — that scholar offers but authors
	// nothing. Proves the reviewer-match branch works.
	await filter.fill(SEED.filters.uniqueReviewer);
	await expect.poll(async () => rows.count()).toBe(reviewerMatchCount);

	// Filter by a scholar who both authors submissions AND reviews others,
	// covering both the author and reviewer match paths at once.
	await filter.fill(SEED.filters.authorAndReviewer);
	await expect.poll(async () => rows.count()).toBe(bothMatchCount);

	// Title-fragment match still works (regression).
	await filter.fill(SEED.filters.uniqueTitleWord);
	await expect.poll(async () => rows.count()).toBe(1);

	// External-ID match still works (regression).
	await filter.fill(SEED.submissions.tok003.externalId);
	await expect.poll(async () => rows.count()).toBe(1);

	// Clearing the filter restores all rows.
	await filter.fill('');
	await expect.poll(async () => rows.count()).toBe(baseline);

	await logout(page);
});

// The submissions list is where a volunteer decides what to volunteer for, and at a venue
// whose roles are anonymized it must not hand back the author identities it is
// withholding. The seeded Reviewer role takes offers with anonymous_authors set,
// and the volunteer above is neither an author of nor an approved Reviewer on any
// seeded submission, so every row is anonymized from their seat.
test('a volunteer at an anonymized venue sees locks, not authors or manuscript IDs', async ({
	page,
	context
}) => {
	const LOCK = '\u{1F512}\uFE0E';
	const EM_DASH = '\u2014';
	// The one submission whose title carries `uniqueTitleWord`, so the row can be
	// picked out by title while its manuscript ID is withheld.
	const ANON_SUBMISSION = SEED.submissions.tok002;
	const TITLE_WORD = SEED.filters.uniqueTitleWord;
	// Blank one submission's expertise so the "none provided" cell has a subject.
	// The seed fills every submission's expertise, and the detail page writes
	// null back for empty input, so null is the state to reproduce.
	const priorExpertise = sql(
		`select coalesce(expertise, '') from public.submissions where externalid = '${ANON_SUBMISSION.externalId}';`
	);
	sql(
		`update public.submissions set expertise = null where externalid = '${ANON_SUBMISSION.externalId}';`
	);

	try {
		await login(OFFERER_EMAIL, page, context);
		await page.goto(`/venue/${VENUE_PATH}/submissions`);
		await page.waitForLoadState('networkidle');

		const rows = page.locator('tr[data-testid^="submission-"]');
		const baseline = await rows.count();
		expect(baseline).toBeGreaterThanOrEqual(4);

		// Authors and manuscript ID are both withheld, and say so with a lock.
		const firstRow = rows.first();
		await expect(firstRow.getByTitle('anonymized')).toHaveCount(2);
		await expect(firstRow.getByTitle('anonymized').first()).toHaveText(LOCK);

		// No manuscript ID leaks into any row.
		await expect(page.getByText(SEED.submissionIdPrefix, { exact: false })).toHaveCount(0);

		// The title stays visible: it is what a volunteer judges interest by, and
		// what they recognize a conflict from.
		await expect(page.getByText(TITLE_WORD, { exact: false }).first()).toBeVisible();

		// Expertise nobody supplied reads as none provided, not as a blank cell.
		const anonRow = rows.filter({ hasText: TITLE_WORD });
		await expect(anonRow.getByText(EM_DASH, { exact: true })).toHaveCount(1);

		// The search box must not become the side channel the ID column closed:
		// a guessed manuscript ID confirms nothing.
		const filter = page.getByTestId('submissions-filter');
		await filter.fill(ANON_SUBMISSION.externalId);
		await expect.poll(async () => rows.count()).toBe(0);

		// A title fragment still filters, so search is gated rather than broken.
		await filter.fill(TITLE_WORD);
		await expect.poll(async () => rows.count()).toBe(1);

		await logout(page);
	} finally {
		sql(
			`update public.submissions set expertise = ${priorExpertise === '' ? 'null' : `'${priorExpertise}'`} where externalid = '${ANON_SUBMISSION.externalId}';`
		);
	}
});

test('the list shows active submissions by default and done ones in Done mode', async ({
	page,
	context
}) => {
	// A seeded done submission, and a seeded one still under review.
	const DONE_TITLE = 'Citation Cartels and the Small Worlds That Sustain Them';
	const activeTitle = sql(
		`select title from public.submissions where venue = '${VENUE_ID}' and status = 'reviewing' order by externalid limit 1;`
	);

	await login('editor@uni.edu', page, context);
	await page.goto(`/venue/${VENUE_PATH}/submissions`);
	await page.waitForLoadState('networkidle');

	const rows = page.locator('tr[data-testid^="submission-"]');
	await expect(rows.filter({ hasText: activeTitle }).first()).toBeVisible();
	await expect(rows.filter({ hasText: DONE_TITLE })).toHaveCount(0);

	await page.getByTestId('submissions-mode-done').check();
	await page.waitForURL(/[?&]done/);
	await expect(rows.filter({ hasText: DONE_TITLE })).toHaveCount(1);
	await expect(rows.filter({ hasText: activeTitle })).toHaveCount(0);
	// Nothing done needs an editor or takes an assignment.
	await expect(page.getByTestId('submissions-needs-editor-filter')).toHaveCount(0);
	await expect(page.getByTestId('batch-assign-scholar')).toHaveCount(0);

	await page.getByTestId('submissions-mode-active').check();
	await expect(rows.filter({ hasText: DONE_TITLE })).toHaveCount(0);
	await expect(page).not.toHaveURL(/[?&]done/);

	// A search covers both states, from the default list: a done submission searched for
	// there was simply absent. The mode choice steps aside while the box has text.
	const filter = page.getByTestId('submissions-filter');
	await filter.fill('Citation Cartels');
	await page.waitForURL(/[?&]search/);
	await expect(rows.filter({ hasText: DONE_TITLE })).toHaveCount(1);
	await expect(page.getByTestId('submissions-searches-all')).toBeVisible();
	await expect(page.getByTestId('submissions-mode-done')).toBeDisabled();

	// Clearing the search returns to the active list alone.
	await filter.fill('');
	await expect(page).not.toHaveURL(/[?&]search/);
	await expect(rows.filter({ hasText: activeTitle }).first()).toBeVisible();
	await expect(rows.filter({ hasText: DONE_TITLE })).toHaveCount(0);
	await expect(page.getByTestId('submissions-mode-done')).toBeEnabled();

	await logout(page);
});
