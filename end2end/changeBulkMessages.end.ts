import { expect, test, type Page } from '@playwright/test';
import { login, logout } from '../src/routes/login';
import { SEED, settingsPath, sql } from './test-utils';

// Bulk actions, volunteers and running the venue show the email they send first, and let whoever
// sends it change it for this once (#328).

const EDITOR = SEED.scholars.editor;
const SUBMISSIONS = `/venue/${SEED.venuePath}/submissions`;
const TYPE = '17ca2095-e231-4d5e-a9be-95c7de79a9a5';

/** The subjects an email went out with since a moment, and to whom */
const sent = (event: string, since: string) =>
	sql(
		`select coalesce(string_agg(email || '=' || coalesce(wording ->> 'subject', 'usual'), ',' order by email), '') from public.emails where event = '${event}' and venue = '${SEED.venue}' and time_sent >= '${since}';`
	);

async function reword(page: Page, subject: string) {
	await page.getByTestId('notice-edit').click();
	await page.getByTestId('email-subject').fill(subject);
	await page.getByTestId('notice-done').click();
	await expect(page.getByTestId('notice-changed')).toBeVisible();
}

test('one changed message goes to everyone on a list, filled in for each', async ({
	page,
	context
}) => {
	const prefix = `BULKMAIL-${Date.now()}`;
	const since = sql('select now();');
	const people = [SEED.scholars.r2, SEED.scholars.r3];
	const role = sql(
		`insert into public.roles (venueid, name, invited, priority) values ('${SEED.venue}', '${prefix}', true, 7) returning id;`
	);
	for (const person of people)
		sql(
			`insert into public.volunteers (scholarid, roleid, expertise, accepted, active) values ('${person.id}', '${role}', '', 'accepted', true);`
		);
	for (const n of [1, 2, 3])
		sql(
			`insert into public.submissions (venue, submission_type, externalid, title, authors, payments, transactions) values ('${SEED.venue}', '${TYPE}', '${prefix}-${n}', 'Paper ${n}', array['${SEED.scholars.author1.id}']::uuid[], array[0], array['00000000-0000-0000-0000-000000000000']::uuid[]);`
		);
	try {
		await login(EDITOR.email, page, context);
		await page.goto(`${SUBMISSIONS}/assign`);
		await page.waitForLoadState('networkidle');
		await page.getByTestId('assign-list-role').selectOption({ label: prefix });
		await page
			.getByTestId('assign-list-text')
			.fill(
				[
					`${prefix}-1, ${people[0].email}`,
					`${prefix}-2, ${people[0].email}`,
					`${prefix}-3, ${people[1].email}`
				].join('\n')
			);
		await page.getByTestId('assign-list-check').click();
		await page.getByTestId('assign-list-assign').click();
		await expect(page.getByTestId('send-email')).toContainText('2 people will get this');

		await reword(page, 'You have {number} from {venue}');
		await page.getByTestId('assign-list-assign-confirm').click();
		await expect
			.poll(() => sent('SubmissionsAssigned', since))
			.toBe(people.map(({ email }) => `${email}=You have {number} from {venue}`).join(','));
		// The same words, with each person's own number.
		expect(
			sql(
				`select string_agg(args ->> 0, ',' order by email) from public.emails where event = 'SubmissionsAssigned' and time_sent >= '${since}';`
			)
		).toBe('2,1');
		await logout(page);
	} finally {
		sql(
			`delete from public.assignments where submission in (select id from public.submissions where externalid like '${prefix}-%');`
		);
		sql(`delete from public.submissions where externalid like '${prefix}-%';`);
		sql(`delete from public.volunteers where roleid = '${role}';`);
		sql(`delete from public.roles where id = '${role}';`);
	}
});

test('closing out several papers says how many emails go, and changes all of them', async ({
	page,
	context
}) => {
	const prefix = `BULKCLOSE-${Date.now()}`;
	const since = sql('select now();');
	for (const n of [1, 2]) {
		const id = sql(
			`insert into public.submissions (venue, submission_type, externalid, title, authors, payments, transactions) values ('${SEED.venue}', '${TYPE}', '${prefix}-${n}', 'Paper ${n}', array['${SEED.scholars.author1.id}']::uuid[], array[0], array['00000000-0000-0000-0000-000000000000']::uuid[]) returning id;`
		);
		sql(
			`insert into public.assignments (venue, submission, scholar, role, approved) values ('${SEED.venue}', '${id}', '${SEED.scholars.r5.id}', '${SEED.roles.reviewer}', true);`
		);
	}
	try {
		await login(EDITOR.email, page, context);
		await page.goto(SUBMISSIONS);
		await page.waitForLoadState('networkidle');
		await page.getByTestId('submissions-filter').fill(prefix);
		await page.getByTestId('bulk-select-all').check();
		await page.getByTestId('bulk-action').selectOption('closePayNobody');
		await page.getByTestId('bulk-apply').click();
		const removed = page.getByTestId('notice-AssignmentClosedUnpaid');
		await removed.locator('summary').click();
		await expect(removed).toContainText('This sends 2 emails');

		// Choosing other papers closes it: it was only about those two.
		await page
			.getByTestId(/^bulk-select-\d|^bulk-select-[0-9a-f]{8}/)
			.first()
			.uncheck();
		await expect(page.getByTestId('send-email')).toHaveCount(0);
		await page.getByTestId('bulk-select-all').check();
		await page.getByTestId('bulk-apply').click();

		await removed.locator('summary').click();
		await removed.getByTestId('notice-edit').click();
		await removed.getByTestId('email-subject').fill('No longer needed');
		await removed.getByTestId('notice-done').click();
		await page.getByTestId('bulk-apply-confirm').click();
		await expect(page.getByTestId('bulk-result')).toContainText('without paying anyone');
		expect(sent('AssignmentClosedUnpaid', since)).toBe(
			[1, 2].map(() => `${SEED.scholars.r5.email}=No longer needed`).join(',')
		);
		// Its authors get the usual one, which nobody changed.
		expect(sent('SubmissionDone', since)).toContain(`${SEED.scholars.author1.email}=usual`);
		await logout(page);
	} finally {
		sql(
			`delete from public.assignments where submission in (select id from public.submissions where externalid like '${prefix}-%');`
		);
		sql(`delete from public.submissions where externalid like '${prefix}-%';`);
	}
});

test('an admin changes the emails about inviting someone and deleting their role', async ({
	page,
	context
}) => {
	const name = `Mail ${Date.now()}`;
	const since = sql('select now();');
	const { id: person, email } = SEED.scholars.r4;
	const role = sql(
		`insert into public.roles (venueid, name, invited, priority) values ('${SEED.venue}', '${name}', true, 7) returning id;`
	);
	try {
		await login(EDITOR.email, page, context);
		await page.goto(settingsPath('roles'));
		await page.waitForLoadState('networkidle');
		await page.getByTestId(`role-${name}`).click();
		await page.getByTestId(`role-invite-field-${name}`).fill(email);
		await page.getByTestId(`role-invite-match-${name}-${person}`).click();
		await page.getByTestId(`role-invite-button-${name}`).click();
		await reword(page, 'Would you join us?');
		await page.getByTestId(`role-invite-${name}-confirm`).click();
		await expect.poll(() => sent('RoleInvite', since)).toBe(`${email}=Would you join us?`);

		sql(`update public.volunteers set accepted = 'accepted' where roleid = '${role}';`);
		await page.reload();
		await page.waitForLoadState('networkidle');
		await page.getByTestId(`role-${name}`).click();
		await page.getByTestId(`role-settings-${name}`).click();
		await page.getByTestId(`role-delete-${name}`).click();
		await reword(page, 'We are closing this role');
		await page.getByTestId('role-delete-confirm').click();
		// The role is gone, and whoever had it was still told.
		await expect.poll(() => sent('RoleDeleted', since)).toBe(`${email}=We are closing this role`);
		expect(sql(`select count(*) from public.roles where id = '${role}';`)).toBe('0');
		await logout(page);
	} finally {
		sql(`delete from public.volunteers where roleid = '${role}';`);
		sql(`delete from public.roles where id = '${role}';`);
	}
});

test('closing the venue shows the email first, and changing your mind leaves it open', async ({
	page,
	context
}) => {
	const inactive = () =>
		sql(`select inactive is not null from public.venues where id = '${SEED.venue}';`);
	const since = sql('select now();');
	try {
		await login(EDITOR.email, page, context);
		await page.goto(settingsPath('activate'));
		await page.waitForLoadState('networkidle');
		await page.getByTestId('inactive-checkbox').click();
		await expect(page.getByTestId('send-email')).toContainText('Make this venue inactive?');
		await page.getByTestId('send-email-close').click();
		await expect(page.getByTestId('inactive-checkbox')).not.toBeChecked();
		expect(inactive()).toBe('f');
		expect(sent('VenueDeactivated', since)).toBe('');

		await page.getByTestId('inactive-checkbox').click();
		await reword(page, 'A short break');
		await page.getByTestId('venue-status-confirm').click();
		await expect.poll(inactive).toBe('t');
		await expect
			.poll(() => sent('VenueDeactivated', since))
			.toContain(`${EDITOR.email}=A short break`);
		await expect(page.getByTestId('inactive-checkbox')).toBeChecked();
		await logout(page);
	} finally {
		sql(`update public.venues set inactive = null where id = '${SEED.venue}';`);
	}
});
