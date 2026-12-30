import { expect, test } from '@playwright/test';
import { login } from '../src/routes/login';
import { SEED, settingsPath, sql } from './test-utils';

// An admin writing the form a role's reviewers fill in (#296). Who may, and what a question can
// be, is the database's rule (supabase/tests/rls/review_forms_rls.sql).
const VENUE = SEED.hostingVenue;
const ROLE = '5e8a0c5f-bd41-11f1-9b6e-3f0c2a7d4e51';
const clean = () => sql(`delete from public.roles where id = '${ROLE}'`);
const prompts = () =>
	sql(
		`select string_agg(prompt, '|' order by rank) from public.review_questions where roleid = '${ROLE}'`
	).split('|');

test.describe('review forms', () => {
	test.beforeEach(() => {
		clean();
		sql(
			`insert into public.roles (id, venueid, name, invited, priority) values ('${ROLE}', '${VENUE.id}', 'Reviewer', true, 1)`
		);
	});
	test.afterEach(clean);

	test('an admin starts with a short form, then makes it their own', async ({ page, context }) => {
		await login(SEED.scholars.editor.email, page, context);
		await page.goto(settingsPath('forms', VENUE.path));
		await page.waitForLoadState('networkidle');

		await page.getByTestId('review-form-starter-0').click();
		await expect(page.getByTestId('review-form-count-0')).toHaveText('4 questions');

		// A scale needs different labels, one for each rank.
		await page.getByTestId('new-review-question-kind-0').selectOption('scale');
		await page.getByTestId('new-review-question-prompt-0').fill('How sound are the methods?');
		await page.getByTestId('new-review-question-options-0').fill('Unsound\nunsound');
		await expect(page.getByTestId('add-review-question-0')).toBeDisabled();
		await page.getByTestId('new-review-question-options-0').fill('Unsound\nQuestionable\nSound');
		await page.getByTestId('add-review-question-0').click();
		await expect(page.getByTestId('review-form-question-0-4')).toContainText('How sound');
		expect(
			sql(
				`select options, required, audience from public.review_questions where roleid = '${ROLE}' and kind = 'scale'`
			)
		).toBe('{Unsound,Questionable,Sound}|f|editors');

		// Asked about new papers only, and shared with the other reviewers.
		await page.getByTestId('review-type-0-4-1').click();
		await expect
			.poll(() =>
				sql(
					`select t.name from public.review_questions q join public.submission_types t on t.id = any(q.submission_types) where q.roleid = '${ROLE}'`
				)
			)
			.toBe('Method');
		// The last type can't be unchecked: a question is about something.
		await expect(page.getByTestId('review-type-0-4-0')).toBeDisabled();
		await page.getByTestId('review-audience-0-4').selectOption('reviewers');
		await expect
			.poll(() =>
				sql(
					`select audience from public.review_questions where roleid = '${ROLE}' and kind = 'scale'`
				)
			)
			.toBe('reviewers');

		await page.getByTestId('review-up-0-4').click();
		await expect.poll(() => prompts()[3]).toBe('How sound are the methods?');
		await expect(page.getByTestId('review-form-question-0-3')).toContainText('How sound');

		await page.getByTestId('new-review-question-kind-0').selectOption('choice');
		await page.getByTestId('new-review-question-prompt-0').fill('Is the data available?');
		await page.getByTestId('new-review-question-options-0').fill('Yes\nNo\nNot applicable');
		await page.getByTestId('add-review-question-0').click();
		await expect(page.getByTestId('review-form-question-0-5')).toContainText('Is the data');

		// The preview shows what each type of paper is asked, with nothing chosen in advance.
		await page.getByTestId('review-form-preview-0').click();
		const scale = page.getByTestId('review-answer-3');
		await expect(scale.getByRole('radio')).toHaveCount(4);
		await expect(scale.locator('input:checked')).toHaveCount(0);
		await scale.getByRole('radio', { name: 'Questionable' }).check();
		await expect(scale.locator('input:checked')).toHaveCount(1);
		await expect(page.getByTestId('review-question-5')).toBeVisible();
		// A short choice is shown the same way, and one that's required can't be skipped.
		const choice = page.getByTestId('review-answer-5');
		await expect(choice.getByRole('radio')).toHaveCount(3);
		await choice.getByRole('radio', { name: 'Not applicable' }).check();
		await page.getByTestId('review-preview-type').selectOption({ label: 'Method - Revision' });
		await expect(page.getByTestId('review-question-5')).toHaveCount(0);
		await expect(page.getByTestId('review-preview')).not.toContainText('How sound');

		await page.getByTestId('review-delete-0-3').click();
		await page.getByRole('button', { name: 'Delete this question?' }).click();
		await expect.poll(() => prompts().length).toBe(5);
		await expect(page.getByTestId('review-form-count-0')).toHaveText('5 questions');
	});

	test('a venue that can’t review here has no step for forms', async ({ page, context }) => {
		await login(SEED.scholars.editor.email, page, context);
		await page.goto(settingsPath('reviewing'));
		await expect(page.getByTestId('setup-reviewing')).toBeVisible();
		await expect(page.getByTestId('setup-forms')).toHaveCount(0);
	});
});
