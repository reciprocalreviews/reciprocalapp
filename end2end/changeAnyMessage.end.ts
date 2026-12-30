import { expect, test } from '@playwright/test';
import { login, logout } from '../src/routes/login';
import { asScholar, SEED, sql } from './test-utils';

// Whoever acts on a paper sees the email it sends first and can change it for this once (#328).

const EDITOR = SEED.scholars.editor;
const AUTHOR = SEED.scholars.author1;
const REVIEWER = SEED.scholars.r5;
const PAPER = `/venue/${SEED.venuePath}/submission`;
const TYPE = '17ca2095-e231-4d5e-a9be-95c7de79a9a5';

/** A paper of its own, written by AUTHOR, that costs nothing unless asked. */
function paper(title: string, status = 'reviewing'): string {
	return sql(
		`insert into public.submissions (venue, submission_type, externalid, title, authors, payments, transactions, status) values ('${SEED.venue}', '${TYPE}', '${title}-${Date.now()}', '${title}', array['${AUTHOR.id}']::uuid[], array[0], array['00000000-0000-0000-0000-000000000000']::uuid[], '${status}') returning id;`
	);
}
function assign(submission: string, scholar: string, role: string, approved = true): string {
	return sql(
		`insert into public.assignments (venue, submission, scholar, role, approved) values ('${SEED.venue}', '${submission}', '${scholar}', '${role}', ${approved}) returning id;`
	);
}
function forget(submission: string) {
	sql(`delete from public.emails where args::text like '%${submission}%';`);
	sql(`delete from public.thanks where submission = '${submission}';`);
	sql(`delete from public.assignments where submission = '${submission}';`);
	sql(`delete from public.submissions where id = '${submission}';`);
}
/** The subject an email about a paper went out with, and to whom */
const sent = (submission: string, event: string) =>
	sql(
		`select string_agg(email || '=' || coalesce(wording ->> 'subject', 'usual'), ',') from public.emails where event = '${event}' and args::text like '%${submission}%';`
	);

test('an editor changes the email about removing someone', async ({ page, context }) => {
	const id = paper('Unassign test');
	assign(id, REVIEWER.id, SEED.roles.reviewer);
	try {
		await login(EDITOR.email, page, context);
		await page.goto(`${PAPER}/${id}`);
		await page.waitForLoadState('networkidle');
		await page.getByTestId('unassign').click();
		const form = page.getByTestId('send-email');
		await expect(form).toContainText('Unassign this scholar?');
		await expect(form.getByTestId('notice-preview')).toBeVisible();

		// Never mind sends nothing.
		await page.getByTestId('send-email-close').click();
		await expect(form).toHaveCount(0);
		expect(sent(id, 'AssignmentRemoved')).toBe('');

		await page.getByTestId('unassign').click();
		await page.getByTestId('notice-edit').click();
		await page.getByTestId('email-subject').fill('We found someone else');
		await page.getByTestId('notice-done').click();
		await expect(page.getByTestId('notice-changed')).toBeVisible();
		await page.getByTestId('unassign-confirm').click();
		await expect
			.poll(() => sent(id, 'AssignmentRemoved'))
			.toBe(`${REVIEWER.email}=We found someone else`);
		await logout(page);
	} finally {
		forget(id);
	}
});

test('an email nobody would get says so, and the action still works', async ({ page, context }) => {
	const id = paper('Unreached test');
	const seat = assign(id, REVIEWER.id, SEED.roles.reviewer);
	sql(`update public.scholars set email = null where id = '${REVIEWER.id}';`);
	try {
		await login(EDITOR.email, page, context);
		await page.goto(`${PAPER}/${id}`);
		await page.waitForLoadState('networkidle');
		await page.getByTestId('unassign').click();
		await expect(page.getByTestId('notice-unreached')).toBeVisible();
		await expect(page.getByTestId('notice-preview')).toHaveCount(0);
		await page.getByTestId('unassign-confirm').click();
		await expect
			.poll(() => sql(`select approved from public.assignments where id = '${seat}';`))
			.toBe('f');
		await logout(page);
	} finally {
		sql(`update public.scholars set email = '${REVIEWER.email}' where id = '${REVIEWER.id}';`);
		forget(id);
	}
});

test('approving a thank-you note shows both emails, and declining shows its reason', async ({
	page,
	context
}) => {
	const id = paper('Thanks test', 'done');
	assign(id, REVIEWER.id, SEED.roles.reviewer);
	asScholar(AUTHOR.id, `select public.propose_thanks('${id}', 'Your review helped a lot.')`);
	try {
		await login(EDITOR.email, page, context);
		await page.goto(`${PAPER}/${id}`);
		await page.waitForLoadState('networkidle');

		await page.getByTestId('thanks-decline').click();
		await page.getByTestId('thanks-decline-reason').fill('It names a reviewer.');
		await expect(
			page.getByTestId('notice-preview').locator('iframe').contentFrame().locator('body')
		).toContainText('It names a reviewer.');

		await page.getByTestId('thanks-approve').click();
		await expect(page.getByTestId('thanks-decline-reason')).toHaveCount(0);
		await expect(page.getByTestId('notice-ThanksReceived')).toBeVisible();
		const shared = page.getByTestId('notice-ThanksShared');
		await shared.locator('summary').click();
		await shared.getByTestId('notice-edit').click();
		await shared.getByTestId('email-subject').fill('They have your note');
		await shared.getByTestId('notice-done').click();
		await page.getByTestId('thanks-approve-confirm').click();
		await expect.poll(() => sent(id, 'ThanksShared')).toBe(`${AUTHOR.email}=They have your note`);
		expect(sent(id, 'ThanksReceived')).toBe(`${REVIEWER.email}=usual`);
		await logout(page);
	} finally {
		forget(id);
	}
});
