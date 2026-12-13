import { expect, test } from '@playwright/test';
import { login, logout } from '../src/routes/login';
import { SEED, sql } from './test-utils';

const VENUE_ID = SEED.venue;
const VENUE_PATH = SEED.venuePath;
const AUTHOR = SEED.scholars.author1;
const EDITOR = SEED.scholars.editor;
const RESEARCH_ARTICLE = '17ca2095-e231-4d5e-a9be-95c7de79a9a5';

/** A submission of the author's own, with the seed's editor seated on it, so the spec changes
 * nothing other specs read. */
function seedSubmission(externalID: string): string {
	const id = sql(
		`insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions, title) values ('${VENUE_ID}', '${externalID}', '${RESEARCH_ARTICLE}', array['${AUTHOR.id}']::uuid[], array[0], array['00000000-0000-0000-0000-000000000000']::uuid[], 'Corrections test') returning id;`
	);
	sql(
		`insert into public.assignments (venue, submission, scholar, role, offer, approved) values ('${VENUE_ID}', '${id}', '${EDITOR.id}', '${SEED.roles.editor}', false, true);`
	);
	return id;
}

function dropSubmission(id: string) {
	sql(`delete from public.emails where args ->> 5 = '${id}';`);
	sql(`delete from public.assignments where submission = '${id}';`);
	sql(`delete from public.submissions where id = '${id}';`);
}

/** Edit an EditableText by its testid: open it, type, and leave it to save. */
async function correct(page: import('@playwright/test').Page, testid: string, text: string) {
	await page.getByTestId(`${testid}-toggle`).click();
	const field = page.getByTestId(testid);
	await expect(field).toBeEditable();
	await field.fill(text);
	await field.blur();
}

test('an author corrects the manuscript IDs while under review, and the editor is told', async ({
	page,
	context
}) => {
	const stamp = Date.now();
	const wrongID = `TOK-WRONG-${stamp}`;
	const rightID = `TOK-RIGHT-${stamp}`;
	const id = seedSubmission(wrongID);
	try {
		await login(AUTHOR.email, page, context);
		await page.goto(`/venue/${VENUE_PATH}/submission/${id}`);
		await page.waitForLoadState('networkidle');

		// The original manuscript, found only after paying, was paid for here too, so it links.
		await correct(page, 'submission-previousid', SEED.submissions.tok001.externalId);
		await expect
			.poll(() => sql(`select previous from public.submissions where id = '${id}';`))
			.toBe(SEED.submissions.tok001.id);

		await correct(page, 'submission-externalid', rightID);
		await expect
			.poll(() => sql(`select externalid from public.submissions where id = '${id}';`))
			.toBe(rightID);

		// The seated editor is told the old and new IDs.
		await expect
			.poll(() =>
				sql(
					`select args ->> 2 || ' -> ' || (args ->> 3) from public.emails where event = 'SubmissionIDChanged' and scholar = '${EDITOR.id}' and args ->> 5 = '${id}';`
				)
			)
			.toBe(`${wrongID} -> ${rightID}`);
		await logout(page);
	} finally {
		dropSubmission(id);
	}
});

test('once a submission is done, its authors can no longer change it', async ({
	page,
	context
}) => {
	const id = seedSubmission(`TOK-DONE-${Date.now()}`);
	sql(`update public.submissions set status = 'done', completed_at = now() where id = '${id}';`);
	try {
		await login(AUTHOR.email, page, context);
		await page.goto(`/venue/${VENUE_PATH}/submission/${id}`);
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('submission-externalid-toggle')).toHaveCount(0);
		await expect(page.getByTestId('submission-previousid-toggle')).toHaveCount(0);
		await logout(page);

		// Its editor still can.
		await login(EDITOR.email, page, context);
		await page.goto(`/venue/${VENUE_PATH}/submission/${id}`);
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('submission-externalid-toggle')).toBeVisible();
		await logout(page);
	} finally {
		dropSubmission(id);
	}
});
