import { expect, test } from '@playwright/test';
import { login, logout } from '../src/routes/login';
import { SEED, sql } from './test-utils';

/**
 * Someone assigned here has to learn that the manuscript is in the venue's own reviewing
 * system: from the email, and from the page it leads to.
 */

const SYSTEM = 'https://mc.example.org/tok';
const SUBMISSION = SEED.submissions.tok001;
const REVIEWER = SEED.scholars.r1; // an approved Reviewer on it
const OFFERER = SEED.scholars.r4; // a pending offer on it
const PAGE = `/venue/${SEED.venuePath}/submission/${SUBMISSION.id}`;
const mine = `submission = '${SUBMISSION.id}' and scholar = '${REVIEWER.id}'`;
const theirs = `submission = '${SUBMISSION.id}' and scholar = '${OFFERER.id}'`;

test.afterEach(() => {
	sql(`update public.venues set review_system_url = null where id = '${SEED.venue}';`);
	sql(`update public.assignments set completed = false where ${mine};`);
	sql(`update public.assignments set approved = false where ${theirs};`);
	sql(
		`delete from public.emails where event = 'AssignmentApproved' and scholar = '${OFFERER.id}';`
	);
});

test('an assignee is told where the manuscript is until they are paid', async ({
	page,
	context
}) => {
	const note = page.getByTestId('manuscript-elsewhere');
	await login(REVIEWER.email, page, context);
	await page.goto(PAGE);
	await expect(note).toContainText("The manuscript isn't in Reciprocal Reviews");
	await expect(note.getByRole('link')).toHaveCount(0);

	sql(`update public.venues set review_system_url = '${SYSTEM}' where id = '${SEED.venue}';`);
	await page.reload();
	await expect(note.getByRole('link')).toHaveAttribute('href', SYSTEM);

	sql(`update public.assignments set completed = true where ${mine};`);
	await page.reload();
	await expect(page.getByTestId('assignment-completed').first()).toBeVisible();
	await expect(note).toHaveCount(0);
	await logout(page);

	// An author is not assigned, so it would only confuse them.
	await login(SEED.scholars.author1.email, page, context);
	await page.goto(PAGE);
	await expect(page.getByRole('heading', { name: SUBMISSION.title })).toBeVisible();
	await expect(note).toHaveCount(0);
	await logout(page);
});

test('the assignment email names the submission to look for', async ({ page, context }) => {
	await login(SEED.scholars.ae.email, page, context);
	await page.goto(PAGE);
	await page.waitForLoadState('networkidle');
	await page
		.getByRole('row')
		.filter({ hasText: OFFERER.name })
		.getByRole('button', { name: 'Accept this offer for compensation' })
		.click();
	await page
		.getByRole('button', { name: 'I confirm this is assigned in the reviewing system' })
		.click();
	await expect
		.poll(() =>
			sql(
				`select args->>5 from public.emails where event = 'AssignmentApproved' and scholar = '${OFFERER.id}';`
			)
		)
		.toBe(`${SUBMISSION.externalId}: ${SUBMISSION.title}`);
	await logout(page);
});
