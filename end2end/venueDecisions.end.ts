import { expect, test } from '@playwright/test';
import { login } from '../src/routes/login';
import { SEED, settingsPath, sql } from './test-utils';

// An admin naming what the venue can decide about papers reviewed here (#298). Who may, and what a
// decision can be, is the database's rule (supabase/tests/rls/venue_decisions_rls.sql).
const VENUE = SEED.hostingVenue;
const ROLE = '5e8a0c60-bd41-11f1-9b6e-3f0c2a7d4e51';
const REVISION = '5e8a0c42-bd41-11f1-9b6e-3f0c2a7d4e51';
const restore = () => {
	sql(`delete from public.roles where id = '${ROLE}'`);
	sql(`update public.venues set reviewers_see = 'reviews' where id = '${VENUE.id}'`);
	sql(`delete from public.venue_decisions where venueid = '${VENUE.id}'`);
	sql(`select public._start_decisions('${VENUE.id}')`);
};
const names = () =>
	sql(
		`select string_agg(name, '|' order by rank) from public.venue_decisions where venueid = '${VENUE.id}'`
	);
const one = (name: string, column: string) =>
	sql(
		`select coalesce(${column}::text, 'none') from public.venue_decisions where venueid = '${VENUE.id}' and name = '${name}'`
	);

test.describe('venue decisions', () => {
	test.beforeEach(() => {
		restore();
		sql(
			`insert into public.roles (id, venueid, name, invited, priority) values ('${ROLE}', '${VENUE.id}', 'Associate Editor', true, 1)`
		);
	});
	test.afterEach(restore);

	test('an admin names decisions, and says who makes them', async ({ page, context }) => {
		await login(SEED.scholars.editor.email, page, context);
		await page.goto(settingsPath('decisions', VENUE.path));
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('decisions').locator(':scope > li')).toHaveCount(4);

		// A name is different from the others.
		await page.getByTestId('new-decision-name').fill('accept ');
		await expect(page.getByTestId('add-decision')).toBeDisabled();
		await page.getByTestId('new-decision-name').fill('Revise and resubmit');
		await page.getByTestId('new-decision-outcome').selectOption('revise');
		await page.getByTestId('add-decision').click();
		await expect(page.getByTestId('decision-4')).toBeVisible();
		// The venue has one type of revision, so it's already chosen.
		await expect(page.getByTestId('decision-type-4')).toHaveValue(REVISION);
		await expect(page.getByTestId('decision-unusable-4')).toHaveCount(0);

		await page.getByTestId('decision-type-4').selectOption({ label: 'Not chosen' });
		await expect(page.getByTestId('decision-unusable-4')).toBeVisible();
		await expect.poll(() => one('Revise and resubmit', 'revision_type')).toBe('none');

		await page.getByTestId('decision-letter-4-edit').click();
		await page.getByTestId('decision-letter-4').fill('Please try again.');
		await page.getByTestId('decision-letter-4-save').click();
		await expect.poll(() => one('Revise and resubmit', 'letter')).toBe('Please try again.');

		await page.getByTestId('decision-up-4').click();
		await expect
			.poll(names)
			.toBe(
				'Accept|Minor revisions|Major revisions|Revise and resubmit|Reject|Rejected without review'
			);
		await page.getByTestId('decision-delete-0').click();
		await page.getByRole('button', { name: 'Delete this decision?' }).click();
		await expect(page.getByTestId('decisions').locator(':scope > li')).toHaveCount(4);
		// Rejecting without review can be worded, but not deleted.
		await expect(page.getByTestId('decision-unreviewed').getByText('Delete')).toHaveCount(0);

		await page.getByTestId('role-decision-part-0').selectOption('recommends');
		await expect
			.poll(() => sql(`select decision_part from public.roles where id = '${ROLE}'`))
			.toBe('recommends');
		await page.getByTestId('venue-reviewers-see').selectOption('letter');
		await expect
			.poll(() => sql(`select reviewers_see from public.venues where id = '${VENUE.id}'`))
			.toBe('letter');
	});

	test('a venue that can’t review here has nothing to decide', async ({ page, context }) => {
		await login(SEED.scholars.editor.email, page, context);
		await page.goto(settingsPath('reviewing'));
		await expect(page.getByTestId('setup-reviewing')).toBeVisible();
		await expect(page.getByTestId('setup-decisions')).toHaveCount(0);
	});
});
