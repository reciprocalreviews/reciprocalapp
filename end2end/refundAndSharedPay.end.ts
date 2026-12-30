import { expect, test } from '@playwright/test';
import { login, logout } from '../src/routes/login';
import { asScholar, loginAndGoto, SEED, sql } from './test-utils';

const VENUE_ID = SEED.venue;
const VENUE_PATH = SEED.venuePath;
const AUTHOR = SEED.scholars.author1;
const EDITOR = SEED.scholars.editor;
const RESEARCH_ARTICLE = '17ca2095-e231-4d5e-a9be-95c7de79a9a5';

const balance = (scholar: string) =>
	Number(sql(`select count(*) from public.tokens where scholar = '${scholar}';`));

test('an editor refunds a paid submission and removes it, from the selection bar', async ({
	page,
	context
}) => {
	const external = `REFUND-${Date.now()}`;
	const cost = Number(
		sql(`select submission_cost from public.submission_types where id = '${RESEARCH_ARTICLE}';`)
	);
	const before = balance(AUTHOR.id);
	// The author pays for it, as the submission form does.
	asScholar(
		AUTHOR.id,
		`select public.create_submission('${VENUE_ID}', '${external}', null, null, '${RESEARCH_ARTICLE}', array['${AUTHOR.id}']::uuid[], array[${cost}], 'Refund test ${external}', 'x', null, 'Payment for ${external}')`
	);
	expect(balance(AUTHOR.id)).toBe(before - cost);

	try {
		await loginAndGoto(
			page,
			context,
			EDITOR.email,
			`/venue/${VENUE_PATH}/submissions`,
			'submissions-filter'
		);
		await page.waitForLoadState('networkidle');
		await page.getByTestId('submissions-filter').fill(external);
		await page
			.getByRole('row')
			.filter({ hasText: `Refund test ${external}` })
			.getByTestId(/^bulk-select-/)
			.check();
		await page.getByTestId('bulk-action').selectOption('refund');
		const apply = page.getByTestId('bulk-apply');
		await expect(apply).toContainText('Refund and remove 1');
		await apply.click();
		await page.getByTestId('bulk-apply-confirm').click();
		await expect(page.getByTestId('bulk-result')).toContainText(
			`Refunded the authors of ${external} and removed them.`
		);

		expect(sql(`select count(*) from public.submissions where externalid = '${external}';`)).toBe(
			'0'
		);
		expect(balance(AUTHOR.id)).toBe(before);
		await expect
			.poll(() =>
				sql(
					`select args ->> 2 from public.emails where event = 'SubmissionRefunded' and scholar = '${AUTHOR.id}' and args ->> 1 = '${external}';`
				)
			)
			.toBe(String(cost));
		await logout(page);
	} finally {
		// If the refund did not happen, undo the payment the same way.
		if (sql(`select count(*) from public.submissions where externalid = '${external}';`) !== '0')
			asScholar(
				EDITOR.id,
				`select public.refund_submissions('${VENUE_ID}', array(select id from public.submissions where externalid = '${external}'), 'e2e cleanup')`
			);
		sql(
			`delete from public.emails where event = 'SubmissionRefunded' and args ->> 1 = '${external}';`
		);
	}
});

test('a role whose holders share pay shows each holder their share', async ({ page, context }) => {
	const stamp = Date.now();
	const role = sql(
		`insert into public.roles (venueid, name, invited, priority, shares_compensation) values ('${VENUE_ID}', 'Guest Editor ${stamp}', true, 5, true) returning id;`
	);
	sql(
		`insert into public.compensation (submission_type, role, amount) values ('${RESEARCH_ARTICLE}', '${role}', 5);`
	);
	const id = sql(
		`insert into public.submissions (venue, externalid, submission_type, authors, payments, transactions, title) values ('${VENUE_ID}', 'SHARED-${stamp}', '${RESEARCH_ARTICLE}', array['${AUTHOR.id}']::uuid[], array[0], array['00000000-0000-0000-0000-000000000000']::uuid[], 'Shared pay test') returning id;`
	);
	sql(
		`insert into public.assignments (venue, submission, scholar, role, offer, approved) values ('${VENUE_ID}', '${id}', '${EDITOR.id}', '${SEED.roles.editor}', false, true);`
	);
	sql(
		`insert into public.assignments (venue, submission, scholar, role, offer, approved) values ('${VENUE_ID}', '${id}', '${SEED.scholars.r3.id}', '${role}', false, true), ('${VENUE_ID}', '${id}', '${SEED.scholars.r4.id}', '${role}', false, true);`
	);
	// The leftover token goes by coin toss: to the holder with the lower random assignment id.
	const lucky = sql(
		`select scholar from public.assignments where submission = '${id}' and role = '${role}' order by id limit 1;`
	);
	const [three, two] =
		lucky === SEED.scholars.r3.id
			? [SEED.scholars.r3, SEED.scholars.r4]
			: [SEED.scholars.r4, SEED.scholars.r3];
	try {
		await login(EDITOR.email, page, context);
		await page.goto(`/venue/${VENUE_PATH}/submission/${id}`);
		await page.waitForLoadState('networkidle');

		const lines = page.getByTestId('close-out-assignment');
		await expect(lines).toHaveCount(2);
		await expect(page.getByTestId('shared-by')).toHaveText(['shared by 2', 'shared by 2']);
		await expect(lines.filter({ hasText: three.name })).toContainText('3 tokens');
		await expect(lines.filter({ hasText: two.name })).toContainText('2 tokens');
		await logout(page);
	} finally {
		sql(`delete from public.assignments where submission = '${id}';`);
		sql(`delete from public.submissions where id = '${id}';`);
		sql(`delete from public.compensation where role = '${role}';`);
		sql(`delete from public.roles where id = '${role}';`);
	}
});
