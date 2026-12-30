import { expect, test, type Page } from '@playwright/test';
import { login } from '../src/routes/login';
import { SEED, settingsPath, sql } from './test-utils';

// The seating rule itself (the default editor, else the only one who could take it, else
// nobody) and the conflict handoff are pinned against the database in
// supabase/tests/rpc/default_editor.sql. These cover what only a browser shows: setting the
// default, choosing editors for many submissions on the list, and stepping down.

const VENUE_ID = SEED.venue;
const VENUE_PATH = SEED.venuePath;
// The seed's only accepted editor, who is also a venue admin.
const EDITOR = SEED.scholars.editor;
// Enrolled as a second editor by these tests. Not a venue admin, so the bulk assignment below
// runs through public.assign_submissions rather than an admin's own write access.
const SECOND = SEED.scholars.author2;

const editorRole = () =>
	sql(`select id from public.roles where venueid = '${VENUE_ID}' and priority = 0;`);

/** Wait until Svelte has attached its handlers, so a selection or click is not dropped. */
async function hydrated(page: Page) {
	await expect(page.locator('body')).not.toHaveClass(/hydrating/);
}

function enrolSecondEditor() {
	sql(
		`insert into public.volunteers (scholarid, roleid, active, accepted, expertise) values ('${SECOND.id}', '${editorRole()}', true, 'accepted', '');`
	);
}

function removeSecondEditor() {
	sql(
		`delete from public.volunteers where roleid = '${editorRole()}' and scholarid = '${SECOND.id}';`
	);
}

/** An imported submission with no editor: no authors, charges or assignments. */
function editorlessSubmission(externalID: string): string {
	return sql(
		`insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions, title, imported) select '${VENUE_ID}', '${externalID}', id, array[]::uuid[], array[]::integer[], array[]::uuid[], '${externalID}', true from public.submission_types where venue = '${VENUE_ID}' limit 1 returning id;`
	);
}

function editorOf(submission: string): string {
	return sql(
		`select coalesce(string_agg(a.scholar::text, ','), '') from public.assignments a join public.roles r on r.id = a.role where a.submission = '${submission}' and r.priority = 0;`
	);
}

function removeSubmission(submission: string) {
	sql(`delete from public.conflicts where submissionid = '${submission}';`);
	sql(`delete from public.assignments where submission = '${submission}';`);
	sql(`delete from public.submissions where id = '${submission}';`);
}

test('an admin sets and clears the venue’s default editor', async ({ page, context }) => {
	enrolSecondEditor();
	try {
		await login(EDITOR.email, page, context);
		await page.goto(settingsPath('roles'));
		await hydrated(page);

		const select = page.getByTestId('venue-default-editor');
		await expect(select).toHaveValue('');
		await select.selectOption(EDITOR.id);
		await expect
			.poll(() => sql(`select default_editor from public.venues where id = '${VENUE_ID}';`))
			.toBe(EDITOR.id);

		await select.selectOption('');
		await expect
			.poll(() =>
				sql(
					`select coalesce(default_editor::text, '') from public.venues where id = '${VENUE_ID}';`
				)
			)
			.toBe('');
	} finally {
		sql(`update public.venues set default_editor = null where id = '${VENUE_ID}';`);
		removeSecondEditor();
	}
});

test('an editor who is not an admin assigns editors to several submissions at once', async ({
	page,
	context
}) => {
	enrolSecondEditor();
	sql(`update public.venues set default_editor = '${EDITOR.id}' where id = '${VENUE_ID}';`);
	const prefix = `BULK-EDITOR-${Date.now()}`;
	const first = editorlessSubmission(`${prefix}-1`);
	const second = editorlessSubmission(`${prefix}-2`);
	try {
		await login(SECOND.email, page, context);
		await page.goto(`/venue/${VENUE_PATH}/submissions`);
		await hydrated(page);

		// Only the submissions shown are assigned, so narrow the list to these two.
		await page.getByTestId('submissions-filter').fill(prefix);
		const firstRow = page.getByRole('row').filter({ hasText: `${prefix}-1` });
		const secondRow = page.getByRole('row').filter({ hasText: `${prefix}-2` });

		// Each starts on the venue's default editor.
		await expect(firstRow.getByTestId(/^editor-pick-/)).toHaveValue(EDITOR.id);
		await expect(secondRow.getByTestId(/^editor-pick-/)).toHaveValue(EDITOR.id);

		// Hand the second to the viewer instead.
		await secondRow.getByTestId(/^editor-pick-/).selectOption(SECOND.id);

		// Select both, then assign each its chosen editor. The email shows first.
		await page.getByTestId('bulk-select-all').check();
		await page.getByTestId('bulk-action').selectOption('assignEditors');
		await page.getByTestId('bulk-apply').click();
		await page.getByTestId('bulk-apply-confirm').click();

		await expect.poll(() => editorOf(first)).toBe(EDITOR.id);
		await expect.poll(() => editorOf(second)).toBe(SECOND.id);
		await expect(page.getByTestId('bulk-result')).toContainText(
			`Assigned the chosen Editor to ${prefix}-1, ${prefix}-2.`
		);
	} finally {
		removeSubmission(first);
		removeSubmission(second);
		sql(`update public.venues set default_editor = null where id = '${VENUE_ID}';`);
		removeSecondEditor();
	}
});

test('an editor who declares a conflict hands the submission to the other editor', async ({
	page,
	context
}) => {
	enrolSecondEditor();
	const externalID = `STEP-DOWN-${Date.now()}`;
	const submission = editorlessSubmission(externalID);
	sql(
		`insert into public.assignments (venue, submission, scholar, role, offer, approved) values ('${VENUE_ID}', '${submission}', '${EDITOR.id}', '${editorRole()}', false, true);`
	);
	try {
		await login(EDITOR.email, page, context);
		await page.goto(`/venue/${VENUE_PATH}/submission/${submission}`);
		await hydrated(page);

		// The email shows first.
		await page.getByTestId('step-down-editor').click();
		await page.getByTestId('step-down-editor').click();

		await expect.poll(() => editorOf(submission)).toBe(SECOND.id);
		expect(
			sql(
				`select count(*) from public.emails where event = 'SubmissionHandedOff' and scholar = '${SECOND.id}' and args ->> 3 = '${submission}';`
			)
		).toBe('1');
	} finally {
		sql(`delete from public.emails where args ->> 3 = '${submission}';`);
		removeSubmission(submission);
		removeSecondEditor();
	}
});
