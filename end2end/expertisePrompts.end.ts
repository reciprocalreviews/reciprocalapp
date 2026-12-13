import { expect, test } from '@playwright/test';
import { login, logout } from '../src/routes/login';
import { SEED, sql, answerRole } from './test-utils';

const VENUE_ID = SEED.venue;
const VENUE_PATH = SEED.venuePath;
// The seed's associate editor is seated on this paper and approves its reviewers.
const PAPER = SEED.submissions.tok002;
const OFFERER = SEED.scholars.r4;

/** Drop only what this spec placed: the offerer's offers on a paper where the seed gives them none. */
const dropOffers = () =>
	sql(
		`delete from public.assignments where scholar = '${OFFERER.id}' and submission = '${PAPER.id}' and offer = true;`
	);

test('an offer to review needs an answer, which the approver then reads', async ({
	page,
	context
}) => {
	const ANSWER = 'Survey design and incentive experiments';
	const QUESTION = 'Which parts of this paper could you judge well?';
	dropOffers();
	sql(`update public.venues set offer_expertise_prompt = '${QUESTION}' where id = '${VENUE_ID}';`);

	try {
		await login(OFFERER.email, page, context);
		await page.goto(`/venue/${VENUE_PATH}/submissions`);
		await page.waitForLoadState('networkidle');
		// Volunteers here don't see manuscript IDs, so the paper is found by its title.
		await page.getByTestId('submissions-filter').fill(PAPER.title);
		await page.waitForURL(/[?&]search/);

		// Volunteering opens the venue's own question rather than placing the offer.
		await page
			.getByTestId(/^offer-\d+-\d+(-\d+)?$/)
			.first()
			.click();
		const form = page.locator('[data-testid^="offer-answer-"]').first();
		await expect(form).toContainText(QUESTION);
		await expect(page.getByTestId(/^withdraw-/)).toHaveCount(0);

		// Nothing is placed until it's answered.
		const submit = form.locator('[data-testid$="-submit"]');
		await expect(submit).toBeDisabled();
		await form.locator('[data-testid$="-expertise"]').fill(ANSWER);
		await submit.click();
		await expect(page.getByTestId(/^withdraw-/).first()).toBeVisible();
		await logout(page);

		// The associate editor seated on the paper approves reviewers, and reads the answer.
		await login(SEED.scholars.ae.email, page, context);
		await page.goto(`/venue/${VENUE_PATH}/submission/${PAPER.id}`);
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('offer-answer').filter({ hasText: ANSWER })).toBeVisible();
		await logout(page);
	} finally {
		sql(`update public.venues set offer_expertise_prompt = null where id = '${VENUE_ID}';`);
		dropOffers();
	}
});

test('joining a role asks the venue question and the most at a time, and needs both', async ({
	page,
	context
}) => {
	const SCHOLAR = SEED.scholars.author1;
	const QUESTION = 'What could you review for us as {role}?';
	const leave = () =>
		sql(
			`delete from public.volunteers where scholarid = '${SCHOLAR.id}' and roleid = '${SEED.roles.reviewer}';`
		);
	leave();
	sql(`update public.venues set role_expertise_prompt = '${QUESTION}' where id = '${VENUE_ID}';`);

	try {
		await login(SCHOLAR.email, page, context);
		await page.goto(`/venue/${VENUE_PATH}`);
		await page.waitForLoadState('networkidle');

		await page.getByTestId('volunteer-for-role').click();
		await expect(page.getByText('What could you review for us as Reviewer?')).toBeVisible();

		// Neither answer alone is enough.
		const submit = page.getByTestId('role-answers-submit');
		await expect(submit).toBeDisabled();
		await page.getByTestId('role-answers-expertise').fill('qualitative methods');
		await expect(submit).toBeDisabled();
		await page.getByTestId('role-answers-papers').fill('0');
		await expect(submit).toBeDisabled();

		await answerRole(page, 'qualitative methods', 2);
		await expect(page.getByTestId('volunteered-for-role')).toBeVisible();
		await expect
			.poll(() =>
				sql(
					`select expertise || ',' || papers from public.volunteers where scholarid = '${SCHOLAR.id}' and roleid = '${SEED.roles.reviewer}';`
				)
			)
			.toBe('qualitative methods,2');
		await logout(page);
	} finally {
		sql(`update public.venues set role_expertise_prompt = null where id = '${VENUE_ID}';`);
		leave();
	}
});

test('a volunteer who never said how many at a time is asked to', async ({ page, context }) => {
	// The seed's associate editor volunteered before the question was required.
	await login(SEED.scholars.ae.email, page, context);
	await page.goto(`/venue/${VENUE_PATH}`);
	await page.waitForLoadState('networkidle');
	await page.getByTestId('role-Associate Editor').click();
	await expect(page.getByTestId('volunteer-answers-missing').first()).toBeVisible();
	await logout(page);
});

test('a profile with no topics or methods asks for them until one is given', async ({
	page,
	context
}) => {
	const SCHOLAR = SEED.scholars.author1;
	const clear = () =>
		sql(`update public.scholars set topics = '', methods = '' where id = '${SCHOLAR.id}';`);
	clear();

	try {
		await login(SCHOLAR.email, page, context);
		await page.goto(`/scholar/${SCHOLAR.id}`);
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('expertise-onboarding')).toBeVisible();

		await page.getByTestId('scholar-topics-toggle').click();
		const topics = page.getByTestId('scholar-topics');
		await expect(topics).toBeEditable();
		await topics.fill('peer review, research incentives');
		await topics.blur();

		await expect
			.poll(() => sql(`select topics from public.scholars where id = '${SCHOLAR.id}';`))
			.toBe('peer review, research incentives');
		await expect(page.getByTestId('expertise-onboarding')).toHaveCount(0);
		await logout(page);
	} finally {
		clear();
	}
});
