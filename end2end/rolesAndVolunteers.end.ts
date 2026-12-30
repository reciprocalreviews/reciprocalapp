import { expect, test, type Page } from '@playwright/test';
import { login, logout } from '../src/routes/login';
import { SEED, answerRole, settingsPath, sql } from './test-utils';

const VENUE_ID = SEED.venue;
const VENUE_PATH = SEED.venuePath;
const EDITOR_EMAIL = SEED.scholars.editor.email;
const VOLUNTEER_EMAIL = SEED.scholars.r1.email; // already a Reviewer in the seed
const FRESH_SCHOLAR_EMAIL = SEED.scholars.author1.email; // no volunteer records in the seed
const INVITEE_EMAIL = SEED.scholars.author2.email;
const INVITEE_ORCID = SEED.scholars.author2.orcid;
// Not a holder of the venue's top role in the seed; the new-volunteer test makes them one
// so there is somebody to Cc.
const SECOND_EDITOR_EMAIL = SEED.scholars.r2.email;

/** Open the full roster. Those who assign others land on the Suggested view, which leaves
 * out volunteers with no track record; specs about the roster itself want all of it. */
async function showEveryone(page: Page) {
	await page.getByTestId('volunteer-filter').waitFor();
	const everyone = page.getByTestId('volunteer-view-everyone');
	if ((await everyone.count()) > 0) await everyone.click();
}

test('editor creates a role, edits its description, and deletes it', async ({ page, context }) => {
	await login(EDITOR_EMAIL, page, context);
	await page.goto(settingsPath('roles'));
	await page.waitForLoadState('networkidle');

	const roleName = `e2e-role-${Date.now()}`;

	// Create
	await page.getByTestId('new-role-name').fill(roleName);
	await page.getByTestId('create-role-button').click();
	await expect
		.poll(() =>
			Number(
				sql(
					`select count(*) from public.roles where venueid = '${VENUE_ID}' and name = '${roleName}';`
				)
			)
		)
		.toBe(1);

	// Wait for the new role's card to appear, expand the outer card (the
	// settings page now starts role cards collapsed), then expand the inner
	// admin settings card where the description editor and delete button live.
	await page.getByTestId(`role-${roleName}`).waitFor();
	await page.getByTestId(`role-${roleName}`).click();
	await page.getByTestId(`role-settings-${roleName}`).click();

	// Edit description. Wait for the toggle to be ready before clicking, then
	// fill and press Enter to commit (equivalent to clicking save again, but
	// avoids a class of timing issues where the second toggle click races
	// the bind:text propagation).
	const description = `Built by e2e at ${Date.now()}`;
	const descriptionToggle = page.getByTestId(`role-description-${roleName}-toggle`);
	await descriptionToggle.waitFor();
	await descriptionToggle.click();
	const descriptionField = page.getByTestId(`role-description-${roleName}`);
	await descriptionField.fill(description);
	await descriptionField.press('Enter');
	await expect
		.poll(() =>
			sql(
				`select description from public.roles where venueid = '${VENUE_ID}' and name = '${roleName}';`
			)
		)
		.toBe(description);

	// Delete (the button shows the email, and the one beneath it deletes).
	await page.getByTestId(`role-delete-${roleName}`).click();
	await page.getByTestId('role-delete-confirm').click();
	await expect
		.poll(() =>
			Number(
				sql(
					`select count(*) from public.roles where venueid = '${VENUE_ID}' and name = '${roleName}';`
				)
			)
		)
		.toBe(0);
});

test('editor invites a scholar to an invite-only role by ORCID', async ({ page, context }) => {
	const inviteeID = sql(`select id from public.scholars where orcid = '${INVITEE_ORCID}';`);
	// Clear any prior volunteer record for this scholar+role so the test can
	// re-run without colliding with createVolunteer's "AlreadyVolunteered" guard.
	sql(
		`delete from public.volunteers where scholarid = '${inviteeID}' and roleid in (select id from public.roles where venueid = '${VENUE_ID}' and name = 'Editor');`
	);

	await login(EDITOR_EMAIL, page, context);
	await page.goto(settingsPath('roles'));
	await page.waitForLoadState('networkidle');
	// The Editor role is invite-only in the seed; expand it to reveal the
	// invite form (which is admin-only).
	await page.getByTestId('role-Editor').click();
	// Type, choose, then send. The field offers whoever the entry matched; clicking moves
	// them to the list to be invited. The `delete` above is what keeps the invitee off
	// this role and therefore ON offer — someone already on a role is not matched, since
	// create_volunteer would refuse a second record for them.
	await page.getByTestId('role-invite-field-Editor').fill(INVITEE_ORCID);
	await page.getByTestId(`role-invite-match-Editor-${SEED.scholars.author2.id}`).click();
	await expect(
		page.getByTestId(`role-invite-invitee-Editor-${SEED.scholars.author2.id}`)
	).toBeVisible();
	await page.getByTestId('role-invite-button-Editor').click();
	await page.getByTestId('role-invite-Editor-confirm').click();

	// A volunteer record now exists for the invitee on the Editor role,
	// in the 'invited' state.
	await expect
		.poll(() =>
			sql(
				`select accepted::text from public.volunteers v join public.roles r on r.id = v.roleid where v.scholarid = '${inviteeID}' and r.venueid = '${VENUE_ID}' and r.name = 'Editor';`
			)
		)
		.toBe('invited');
});

test('editor invites a scholar to an invite-only role by email', async ({ page, context }) => {
	const inviteeID = sql(`select id from public.scholars where email = '${INVITEE_EMAIL}';`);
	sql(
		`delete from public.volunteers where scholarid = '${inviteeID}' and roleid in (select id from public.roles where venueid = '${VENUE_ID}' and name = 'Associate Editor');`
	);

	await login(EDITOR_EMAIL, page, context);
	await page.goto(settingsPath('roles'));
	await page.waitForLoadState('networkidle');
	// Use the Associate Editor role (also invite-only) so this test doesn't
	// collide with the by-ORCID test above.
	await page.getByTestId('role-Associate Editor').click();
	// Type, choose, then send. The field offers whoever the entry matched; clicking moves
	// them to the list to be invited. The `delete` above is what keeps the invitee off
	// this role and therefore ON offer — someone already on a role is not matched, since
	// create_volunteer would refuse a second record for them.
	await page.getByTestId('role-invite-field-Associate Editor').fill(INVITEE_EMAIL);
	await page.getByTestId(`role-invite-match-Associate Editor-${SEED.scholars.author2.id}`).click();
	await expect(
		page.getByTestId(`role-invite-invitee-Associate Editor-${SEED.scholars.author2.id}`)
	).toBeVisible();
	await page.getByTestId('role-invite-button-Associate Editor').click();
	await page.getByTestId('role-invite-Associate Editor-confirm').click();

	await expect
		.poll(() =>
			sql(
				`select accepted::text from public.volunteers v join public.roles r on r.id = v.roleid where v.scholarid = '${inviteeID}' and r.venueid = '${VENUE_ID}' and r.name = 'Associate Editor';`
			)
		)
		.toBe('invited');
});

test('an invited scholar declines the invitation from the role card', async ({ page, context }) => {
	const inviteeID = sql(`select id from public.scholars where email = '${INVITEE_EMAIL}';`);

	// Reset prior state so this test can re-run cleanly.
	sql(
		`delete from public.volunteers where scholarid = '${inviteeID}' and roleid in (select id from public.roles where venueid = '${VENUE_ID}' and name = 'Editor');`
	);

	// Editor invites the scholar to the invite-only Editor role.
	await login(EDITOR_EMAIL, page, context);
	await page.goto(settingsPath('roles'));
	await page.waitForLoadState('networkidle');
	await page.getByTestId('role-Editor').click();
	// Type, choose, then send. The field offers whoever the entry matched; clicking moves
	// them to the list to be invited. The `delete` above is what keeps the invitee off
	// this role and therefore ON offer — someone already on a role is not matched, since
	// create_volunteer would refuse a second record for them.
	await page.getByTestId('role-invite-field-Editor').fill(INVITEE_EMAIL);
	await page.getByTestId(`role-invite-match-Editor-${SEED.scholars.author2.id}`).click();
	await expect(
		page.getByTestId(`role-invite-invitee-Editor-${SEED.scholars.author2.id}`)
	).toBeVisible();
	await page.getByTestId('role-invite-button-Editor').click();
	await page.getByTestId('role-invite-Editor-confirm').click();
	await expect
		.poll(() =>
			sql(
				`select accepted::text from public.volunteers v join public.roles r on r.id = v.roleid where v.scholarid = '${inviteeID}' and r.venueid = '${VENUE_ID}' and r.name = 'Editor';`
			)
		)
		.toBe('invited');

	// Swap to the invitee and visit the venue page. Invite-only role cards with
	// a pending invitation for the viewer auto-expand, so the decline button is
	// directly clickable without first expanding. Dismiss the invite success
	// toast(s) first — they intercept clicks on the logout button.
	const dismissButtons = page.locator('[data-testid="feedback-success"] button');
	while ((await dismissButtons.count()) > 0) {
		await dismissButtons.first().click();
	}
	await logout(page);
	await login(INVITEE_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}`);
	await page.waitForLoadState('networkidle');

	// Decline is a confirm button: first click enters confirm mode, second
	// commits. Scope to the Editor card — earlier tests in this file may have
	// left author2 with a pending invite on Associate Editor too.
	const decline = page.getByTestId('role-Editor').getByTestId('volunteer-decline-invite');
	await decline.click();
	await decline.click();

	await expect
		.poll(() =>
			sql(
				`select accepted::text from public.volunteers v join public.roles r on r.id = v.roleid where v.scholarid = '${inviteeID}' and r.venueid = '${VENUE_ID}' and r.name = 'Editor';`
			)
		)
		.toBe('declined');
});

test('an invited scholar accepts the invitation from the role card', async ({ page, context }) => {
	const inviteeID = sql(`select id from public.scholars where email = '${INVITEE_EMAIL}';`);

	// Reset prior state so this test can re-run cleanly. Clear ALL of the
	// invitee's volunteer rows (not just Editor) so the welcome-tokens guard
	// in acceptRoleInvite — which fires only when the scholar has exactly one
	// volunteer row total — actually triggers. Also clear any prior
	// welcome-token transaction so the "minted exactly once" assertion below
	// isn't poisoned by earlier runs.
	sql(`delete from public.volunteers where scholarid = '${inviteeID}';`);
	sql(
		`delete from public.transactions where to_scholar = '${inviteeID}' and purpose = 'Welcome tokens for accepting role invite';`
	);

	// Editor invites the scholar to the invite-only Editor role.
	await login(EDITOR_EMAIL, page, context);
	await page.goto(settingsPath('roles'));
	await page.waitForLoadState('networkidle');
	await page.getByTestId('role-Editor').click();
	// Type, choose, then send. The field offers whoever the entry matched; clicking moves
	// them to the list to be invited. The `delete` above is what keeps the invitee off
	// this role and therefore ON offer — someone already on a role is not matched, since
	// create_volunteer would refuse a second record for them.
	await page.getByTestId('role-invite-field-Editor').fill(INVITEE_EMAIL);
	await page.getByTestId(`role-invite-match-Editor-${SEED.scholars.author2.id}`).click();
	await expect(
		page.getByTestId(`role-invite-invitee-Editor-${SEED.scholars.author2.id}`)
	).toBeVisible();
	await page.getByTestId('role-invite-button-Editor').click();
	await page.getByTestId('role-invite-Editor-confirm').click();
	await expect
		.poll(() =>
			sql(
				`select accepted::text from public.volunteers v join public.roles r on r.id = v.roleid where v.scholarid = '${inviteeID}' and r.venueid = '${VENUE_ID}' and r.name = 'Editor';`
			)
		)
		.toBe('invited');

	// Swap to the invitee. Dismiss success toasts first — they intercept the
	// logout button click.
	const dismissButtons = page.locator('[data-testid="feedback-success"] button');
	while ((await dismissButtons.count()) > 0) {
		await dismissButtons.first().click();
	}
	await logout(page);
	await login(INVITEE_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}`);
	await page.waitForLoadState('networkidle');

	// Accept opens the role's questions, which must be answered before it takes effect.
	// Scope to the Editor card — earlier tests in this file may have left author2 with a
	// pending invite on Associate Editor too.
	await page.getByTestId('role-Editor').getByTestId('volunteer-accept-invite').click();
	await answerRole(page);

	// The volunteer row should now read accepted='accepted', active=true.
	await expect
		.poll(() =>
			sql(
				`select accepted::text || ',' || active::text from public.volunteers v join public.roles r on r.id = v.roleid where v.scholarid = '${inviteeID}' and r.venueid = '${VENUE_ID}' and r.name = 'Editor';`
			)
		)
		.toBe('accepted,true');

	// Welcome tokens minted exactly once for the accept-invite path.
	await expect
		.poll(() =>
			Number(
				sql(
					`select count(*) from public.transactions where to_scholar = '${inviteeID}' and purpose = 'Welcome tokens for accepting role invite';`
				)
			)
		)
		.toBe(1);
});

/** Send `author2` an invitation to the invite-only Editor role, as the editor. Shared by the two
 * task-list tests below; the role-card tests above inline the same steps. */
async function inviteAuthor2ToEditor(page: Page, inviteeID: string) {
	await login(EDITOR_EMAIL, page);
	await page.goto(settingsPath('roles'));
	await page.waitForLoadState('networkidle');
	await page.getByTestId('role-Editor').click();
	await page.getByTestId('role-invite-field-Editor').fill(INVITEE_EMAIL);
	await page.getByTestId(`role-invite-match-Editor-${SEED.scholars.author2.id}`).click();
	await expect(
		page.getByTestId(`role-invite-invitee-Editor-${SEED.scholars.author2.id}`)
	).toBeVisible();
	await page.getByTestId('role-invite-button-Editor').click();
	await page.getByTestId('role-invite-Editor-confirm').click();
	await expect
		.poll(() =>
			sql(
				`select accepted::text from public.volunteers v join public.roles r on r.id = v.roleid where v.scholarid = '${inviteeID}' and r.venueid = '${VENUE_ID}' and r.name = 'Editor';`
			)
		)
		.toBe('invited');
	// Success toasts intercept the logout button.
	const dismissButtons = page.locator('[data-testid="feedback-success"] button');
	while ((await dismissButtons.count()) > 0) {
		await dismissButtons.first().click();
	}
	await logout(page);
}

/** The Tasks row on the invitee's own profile for the Editor invitation. Matched by the role's
 * whole name, since earlier tests may have left a pending Associate Editor invitation too and
 * "Editor" is a substring of that. */
function editorInvitationRow(page: Page) {
	return page
		.locator('tr[data-testid^="invitation-"]')
		.filter({ has: page.locator('strong', { hasText: /^Editor$/ }) });
}

test('an invited scholar accepts the invitation from the task list on their profile', async ({
	page
}) => {
	const inviteeID = sql(`select id from public.scholars where email = '${INVITEE_EMAIL}';`);

	// As in the role-card test: clear every volunteer row and any earlier welcome grant, so
	// this acceptance is the invitee's first role at the venue and the grant fires.
	sql(`delete from public.volunteers where scholarid = '${inviteeID}';`);
	sql(
		`delete from public.transactions where to_scholar = '${inviteeID}' and purpose = 'Welcome tokens for accepting role invite';`
	);

	await inviteAuthor2ToEditor(page, inviteeID);

	// The invitee finds the invitation among the tasks on their own profile — the path a
	// scholar reaches from the invitation email, and the one reported as doing nothing.
	await login(INVITEE_EMAIL, page);
	await page.goto(`/scholar/${inviteeID}`);
	await page.waitForLoadState('networkidle');

	// Accept takes them to the venue, where the role's questions are answered before the
	// invitation is accepted.
	await editorInvitationRow(page)
		.getByTestId(/^invitation-accept-\d+$/)
		.click();
	await page.waitForURL(/\/venue\//);
	await page.waitForLoadState('networkidle');
	await page.getByTestId('role-Editor').getByTestId('volunteer-accept-invite').click();
	await answerRole(page);

	await expect
		.poll(() =>
			sql(
				`select accepted::text || ',' || active::text from public.volunteers v join public.roles r on r.id = v.roleid where v.scholarid = '${inviteeID}' and r.venueid = '${VENUE_ID}' and r.name = 'Editor';`
			)
		)
		.toBe('accepted,true');

	// The page says so, the task is gone, and the welcome grant was minted exactly once.
	await expect(page.getByTestId('feedback-success').first()).toBeVisible();
	await page.goto(`/scholar/${inviteeID}`);
	await page.waitForLoadState('networkidle');
	await expect(editorInvitationRow(page)).toHaveCount(0);
	await expect
		.poll(() =>
			Number(
				sql(
					`select count(*) from public.transactions where to_scholar = '${inviteeID}' and purpose = 'Welcome tokens for accepting role invite';`
				)
			)
		)
		.toBe(1);
});

test('an invited scholar declines the invitation from the task list on their profile', async ({
	page
}) => {
	const inviteeID = sql(`select id from public.scholars where email = '${INVITEE_EMAIL}';`);
	sql(
		`delete from public.volunteers where scholarid = '${inviteeID}' and roleid in (select id from public.roles where venueid = '${VENUE_ID}' and name = 'Editor');`
	);

	await inviteAuthor2ToEditor(page, inviteeID);

	await login(INVITEE_EMAIL, page);
	await page.goto(`/scholar/${inviteeID}`);
	await page.waitForLoadState('networkidle');

	const decline = editorInvitationRow(page).getByTestId(/^invitation-decline-\d+$/);
	await decline.click();
	await decline.click();

	await expect
		.poll(() =>
			sql(
				`select accepted::text from public.volunteers v join public.roles r on r.id = v.roleid where v.scholarid = '${inviteeID}' and r.venueid = '${VENUE_ID}' and r.name = 'Editor';`
			)
		)
		.toBe('declined');
	await expect(editorInvitationRow(page)).toHaveCount(0);
});

test('an active volunteer updates their expertise', async ({ page, context }) => {
	await login(VOLUNTEER_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}`);
	await page.waitForLoadState('networkidle');

	// Reviewer is the only role r1 holds and it's not invite-only, so its
	// card is expanded by default.
	const newExpertise = `e2e expertise ${Date.now()}`;
	await page.getByTestId('volunteer-expertise-toggle').click();
	await page.getByTestId('volunteer-expertise').fill(newExpertise);
	await page.getByTestId('volunteer-expertise-toggle').click();

	await expect
		.poll(() =>
			sql(
				`select expertise from public.volunteers v join public.roles r on r.id = v.roleid join public.scholars s on s.id = v.scholarid where s.email = '${VOLUNTEER_EMAIL}' and r.name = 'Reviewer' and r.venueid = '${VENUE_ID}';`
			)
		)
		.toBe(newExpertise);
});

test('volunteer stops and re-volunteers; welcome tokens are minted only once', async ({
	page,
	context
}) => {
	const scholarID = sql(`select id from public.scholars where email = '${FRESH_SCHOLAR_EMAIL}';`);

	// Reset state: ensure FRESH_SCHOLAR has no prior volunteer records anywhere
	// (so welcomeVolunteer's "first time" guard fires on the volunteer click)
	// and no prior welcome transactions for them.
	sql(`delete from public.volunteers where scholarid = '${scholarID}';`);
	sql(
		`delete from public.transactions where to_scholar = '${scholarID}' and purpose = 'Welcome tokens for volunteering';`
	);

	await login(FRESH_SCHOLAR_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}`);
	await page.waitForLoadState('networkidle');

	// Volunteer for the (non-invite-only) Reviewer role.
	await page.getByTestId('volunteer-for-role').click();
	await answerRole(page);
	await expect(page.getByTestId('volunteered-for-role')).toBeVisible();

	// Welcome-token transaction count after first volunteer.
	const welcomeAfterFirst = Number(
		sql(
			`select count(*) from public.transactions where to_scholar = '${scholarID}' and purpose = 'Welcome tokens for volunteering';`
		)
	);
	expect(welcomeAfterFirst).toBe(1);

	// Stop volunteering — the seed's "Stop..." button is the volunteered-for-role
	// testid (it's the same Button rendered when active).
	await page.getByTestId('volunteered-for-role').click();
	await expect(page.getByTestId('volunteer-resume')).toBeVisible();

	// Re-volunteer via Resume — this calls updateVolunteerActive(true), which
	// must not trigger another welcomeVolunteer call.
	await page.getByTestId('volunteer-resume').click();
	await expect(page.getByTestId('volunteered-for-role')).toBeVisible();

	const welcomeAfterResume = Number(
		sql(
			`select count(*) from public.transactions where to_scholar = '${scholarID}' and purpose = 'Welcome tokens for volunteering';`
		)
	);
	expect(welcomeAfterResume).toBe(1);
});

test('volunteering reports the actual welcome grant and updates the header balance', async ({
	page,
	context
}) => {
	// The confirmation used to promise tokens "once the minter approves them",
	// which was wrong on both counts once grants started settling immediately —
	// and it said the same thing whether or not a grant had happened at all. It
	// now reports what the RPC actually granted.
	const scholarID = sql(`select id from public.scholars where email = '${FRESH_SCHOLAR_EMAIL}';`);
	sql(`delete from public.volunteers where scholarid = '${scholarID}';`);
	sql(
		`delete from public.transactions where to_scholar = '${scholarID}' and purpose = 'Welcome tokens for volunteering';`
	);

	const before = Number(sql(`select count(*) from public.tokens where scholar = '${scholarID}';`));
	const welcome = Number(sql(`select welcome_amount from public.venues where id = '${VENUE_ID}';`));

	await login(FRESH_SCHOLAR_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}`);
	await page.waitForLoadState('networkidle');
	await expect(page.getByTestId('header-balance')).toContainText(String(before));

	await page.getByTestId('volunteer-for-role').click();
	await answerRole(page);

	// The banner names the real amount, and says nothing about minter approval.
	await expect(
		page.getByText(new RegExp(`${welcome} welcome tokens have been added`))
	).toBeVisible();
	await expect(page.getByText(/minter approves/)).toHaveCount(0);

	// The header balance follows, so earning tokens is visible without hunting
	// for it on the profile page.
	await expect(page.getByTestId('header-balance')).toContainText(String(before + welcome));
});

test('editor exports volunteers as CSV with name, email, ORCID, role, expertise, active', async ({
	page,
	context
}) => {
	await login(EDITOR_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}/volunteers`);
	await page.waitForLoadState('networkidle');

	const downloadPromise = page.waitForEvent('download');
	await page.getByTestId('volunteer-export-csv').click();
	const download = await downloadPromise;

	const csvPath = await download.path();
	const fs = await import('fs');
	const csv = fs.readFileSync(csvPath, 'utf-8');

	// Header includes every required column.
	const header = csv.split('\n', 1)[0];
	for (const column of ['Name', 'Email', 'ORCID', 'Role', 'Expertise', 'Active']) {
		expect(header).toContain(column);
	}

	// Body has at least one volunteer row that includes a seeded scholar's
	// email. The seed always has the editor as the venue's Editor volunteer.
	expect(csv).toContain(EDITOR_EMAIL);

	// Active column carries Yes/No values, not raw booleans.
	expect(csv).toMatch(/"(Yes|No)"/);
});

/** The volunteers CSV the signed-in viewer downloads, as text. */
async function exportVolunteersCSV(page: Page) {
	const downloadPromise = page.waitForEvent('download');
	await page.getByTestId('volunteer-export-csv').click();
	const fs = await import('fs');
	return fs.readFileSync(await (await downloadPromise).path(), 'utf-8');
}

test("only those who assign others see volunteers' emails, on the page and in the export", async ({
	page,
	context
}) => {
	// The AE approves Reviewers without administering the venue, and needs to reach a
	// reviewer who has not volunteer for anything.
	await login(SEED.scholars.ae.email, page, context);
	await page.goto(`/venue/${VENUE_PATH}/volunteers`);
	await showEveryone(page);
	await expect(
		page.getByTestId('volunteer-email').getByRole('link', { name: SEED.scholars.r4.email })
	).toHaveAttribute('href', `mailto:${SEED.scholars.r4.email}`);
	expect(await exportVolunteersCSV(page)).toContain(SEED.scholars.r4.email);
	await expect(
		page.getByTestId('volunteer-orcid').filter({ hasText: SEED.scholars.r4.orcid })
	).toHaveAttribute('href', `https://orcid.org/${SEED.scholars.r4.orcid}`);
	await logout(page);

	// A reviewer assigns nobody, so sees the roster without anyone's address.
	await login(VOLUNTEER_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}/volunteers`);
	await showEveryone(page);
	await expect(page.locator('tr[data-testid^="volunteer-row-"]').first()).toBeVisible();
	await expect(page.getByTestId('volunteer-email')).toHaveCount(0);
	// The iD stays: it is public on every profile, and the export has always carried it.
	await expect(
		page.getByTestId('volunteer-orcid').filter({ hasText: SEED.scholars.r4.orcid })
	).toBeVisible();
	const csv = await exportVolunteersCSV(page);
	expect(csv.split('\n', 1)[0]).not.toContain('Email');
	expect(csv).not.toContain(SEED.scholars.r4.email);
	await logout(page);
});

test('volunteer filter on /venue/[id]/volunteers narrows the table by name, email, or expertise', async ({
	page,
	context
}) => {
	await login(EDITOR_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}/volunteers`);
	await page.waitForLoadState('networkidle');
	await showEveryone(page);

	// Without a filter, multiple Reviewer rows are visible (r1..r5).
	const reviewerRowsUnfiltered = await page.locator('tr[data-testid^="volunteer-row-2-"]').count();
	expect(reviewerRowsUnfiltered).toBeGreaterThan(1);

	// Set a filter that uniquely picks out r1 by name.
	await page.getByTestId('volunteer-filter').fill(SEED.filters.authorAndReviewer);

	await expect
		.poll(async () => page.locator('tr[data-testid^="volunteer-row-2-"]').count())
		.toBe(1);

	// Clear the filter; rows return.
	await page.getByTestId('volunteer-filter').fill('');
	await expect
		.poll(async () => page.locator('tr[data-testid^="volunteer-row-2-"]').count())
		.toBeGreaterThan(1);
});

test('expertise keywords narrow the volunteers table, and say how many claim each', async ({
	page,
	context
}) => {
	await login(EDITOR_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}/volunteers`);
	await page.waitForLoadState('networkidle');
	await showEveryone(page);

	// The chip's key is the lowercased tag, and its label is the spelling the most
	// volunteers wrote. The seed writes "peer review" in lowercase throughout, so
	// that is the label — a tie would break toward the capitalized spelling, which
	// is why the seed does not mix them. The count is a pattern rather than a
	// number: the e2e database is shared, and other specs add reviewers.
	const chip = page.getByTestId('volunteer-tag-peer review');
	await expect(chip).toBeVisible();
	await expect(chip).toHaveText(/^peer review \(\d+\)$/);
	await expect(chip).toHaveAttribute('aria-pressed', 'false');

	const allRows = await page.locator('tr[data-testid^="volunteer-row-"]').count();

	await chip.click();
	await expect(chip).toHaveAttribute('aria-pressed', 'true');
	await expect
		.poll(async () => page.locator('tr[data-testid^="volunteer-row-"]').count())
		.toBeLessThan(allRows);

	// The chip's number is the number of rows selecting it alone shows: a volunteer
	// counts once per keyword however many times they wrote it.
	const claimed = Number(/\((\d+)\)/.exec((await chip.textContent()) ?? '')?.[1]);
	await expect
		.poll(async () => page.locator('tr[data-testid^="volunteer-row-"]').count())
		.toBe(claimed);

	await page.getByTestId('volunteer-tags-clear').click();
	await expect
		.poll(async () => page.locator('tr[data-testid^="volunteer-row-"]').count())
		.toBe(allRows);
});

test('each role section says how many volunteers it is showing', async ({ page, context }) => {
	await login(EDITOR_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}/volunteers`);
	await page.waitForLoadState('networkidle');
	await showEveryone(page);

	// Both sides are read from the DOM, so a shared database that other specs have
	// added reviewers to cannot make this wrong.
	const sectionCount = async () =>
		Number(/\((\d+)\)/.exec((await page.getByTestId('volunteer-role-2').textContent()) ?? '')?.[1]);

	expect(await sectionCount()).toBe(
		await page.locator('tr[data-testid^="volunteer-row-2-"]').count()
	);

	// It tracks the search box, not just the initial load.
	await page.getByTestId('volunteer-filter').fill(SEED.filters.authorAndReviewer);
	await expect.poll(sectionCount).toBe(1);
	expect(await page.locator('tr[data-testid^="volunteer-row-2-"]').count()).toBe(1);
});

test('volunteers who have stopped are listed after those who have not', async ({
	page,
	context
}) => {
	await login(EDITOR_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}/volunteers`);
	await page.waitForLoadState('networkidle');
	await showEveryone(page);

	// Per section, not across the whole table: the ordering restarts at each role,
	// so an active row following an inactive one is only wrong within a section.
	// Derived rather than pinned to names, because which scholars are active here
	// depends on what the rest of the suite has done.
	let checked = 0;
	for (const roleIndex of [0, 1, 2]) {
		const statuses = await page
			.locator(`tr[data-testid^="volunteer-row-${roleIndex}-"] [data-testid="volunteer-status"]`)
			.allTextContents();
		const firstInactive = statuses.findIndex((s) => s !== 'active');
		if (firstInactive === -1) continue;
		checked += 1;
		// Active, then inactive, then invited, then declined.
		const order = ['active', 'inactive', 'invited', 'declined'];
		const ranks = statuses.map((s) => order.indexOf(s));
		expect(ranks.every((rank, i) => rank >= 0 && (i === 0 || rank >= ranks[i - 1]))).toBe(true);
	}
	// The seed deactivates volunteers in at least one section; if none did, this
	// test proved nothing and should say so rather than pass quietly.
	expect(checked).toBeGreaterThan(0);
});

test("volunteering tells the venue's top role on one thread that replies to the newcomer", async ({
	page,
	context
}) => {
	// A scholar volunteered and nobody was told: the venue found out when someone happened
	// to open its volunteers list. The notice has to reach the holders of the venue's
	// priority-0 role as ONE message — the longest-standing holder addressed, the rest
	// copied — with Reply going to the newcomer rather than to the stewards.
	const scholarID = sql(`select id from public.scholars where email = '${FRESH_SCHOLAR_EMAIL}';`);
	const editorID = sql(`select id from public.scholars where email = '${EDITOR_EMAIL}';`);
	const secondID = sql(`select id from public.scholars where email = '${SECOND_EDITOR_EMAIL}';`);
	const topRole = sql(
		`select id from public.roles where venueid = '${VENUE_ID}' and priority = 0 order by id limit 1;`
	);

	// This test asserts an EXACT recipient list, so it states its preconditions rather than
	// inheriting them. The invitation tests above leave scholars accepted on this very role
	// — by design, since the convention in this file is to reset at the start of a test
	// rather than at the end — and each of them would legitimately appear in the Cc. So set
	// everyone else on the role aside for the duration, and put them back afterwards.
	const strangers = sql(
		`select coalesce(string_agg(id::text, ''','''), '') from public.volunteers where roleid = '${topRole}' and active and accepted = 'accepted' and scholarid not in ('${editorID}', '${secondID}');`
	);
	if (strangers) sql(`update public.volunteers set active = false where id in ('${strangers}');`);

	// The seed venue has exactly ONE accepted, active holder of its top role, so a second
	// one has to exist for there to be anything to Cc. Joined "now", which is later than
	// the seed's, so the ordering the notice depends on is unambiguous.
	sql(`delete from public.volunteers where scholarid = '${scholarID}';`);
	sql(
		`delete from public.transactions where to_scholar = '${scholarID}' and purpose = 'Welcome tokens for volunteering';`
	);
	sql(`delete from public.emails where event = 'NewVolunteer' and venue = '${VENUE_ID}';`);
	sql(`delete from public.notification_settings where scholar = '${secondID}';`);
	sql(`delete from public.volunteers where scholarid = '${secondID}' and roleid = '${topRole}';`);
	sql(
		`insert into public.volunteers (scholarid, roleid, expertise, active, accepted, created_at) values ('${secondID}', '${topRole}', '', true, 'accepted', now());`
	);

	// One row per notice, so read the most recent rather than counting: the other tests in
	// this file also self-volunteer, and each of those now queues a notice too.
	const latest = () =>
		sql(
			`select email || ' | ' || coalesce(array_to_string(cc, ','), '') || ' | ' || coalesce(reply_to, '') from public.emails where event = 'NewVolunteer' and venue = '${VENUE_ID}' order by time_sent desc limit 1;`
		);

	// try/finally so a failed assertion cannot leave an extra holder on the venue's top
	// role. Later files assume the seed's single-editor venue, and a leak from here showed
	// up over there as an unrelated-looking timeout.
	try {
		await login(FRESH_SCHOLAR_EMAIL, page, context);
		await page.goto(`/venue/${VENUE_PATH}`);
		await page.waitForLoadState('networkidle');
		await page.getByTestId('volunteer-for-role').click();
		await answerRole(page);
		await expect(page.getByTestId('volunteered-for-role')).toBeVisible();

		await expect
			.poll(latest)
			.toBe(`${EDITOR_EMAIL} | ${SECOND_EDITOR_EMAIL} | ${FRESH_SCHOLAR_EMAIL}`);

		// The same again with the second holder opted out. They should be neither addressed
		// nor copied, and with only one recipient left there is no Cc at all — an empty
		// array would be a malformed field to Resend, which the emails_cc_shape constraint
		// forbids storing in the first place.
		sql(`delete from public.volunteers where scholarid = '${scholarID}';`);
		sql(`delete from public.emails where event = 'NewVolunteer' and venue = '${VENUE_ID}';`);
		sql(
			`insert into public.notification_settings (scholar, event, enabled) values ('${secondID}', 'NewVolunteer', false) on conflict (scholar, event) do update set enabled = false;`
		);

		await page.reload();
		await page.waitForLoadState('networkidle');
		await page.getByTestId('volunteer-for-role').click();
		await answerRole(page);
		await expect(page.getByTestId('volunteered-for-role')).toBeVisible();

		await expect.poll(latest).toBe(`${EDITOR_EMAIL} |  | ${FRESH_SCHOLAR_EMAIL}`);
	} finally {
		// Leave the venue as this test found it.
		sql(`delete from public.notification_settings where scholar = '${secondID}';`);
		sql(`delete from public.volunteers where scholarid = '${secondID}' and roleid = '${topRole}';`);
		sql(`delete from public.emails where event = 'NewVolunteer' and venue = '${VENUE_ID}';`);
		if (strangers) sql(`update public.volunteers set active = true where id in ('${strangers}');`);
	}
	await logout(page);
});

test('an admin invites from the venue page, not only from settings', async ({ page, context }) => {
	const inviteeID = sql(`select id from public.scholars where orcid = '${INVITEE_ORCID}';`);
	sql(
		`delete from public.volunteers where scholarid = '${inviteeID}' and roleid in (select id from public.roles where venueid = '${VENUE_ID}' and name = 'Associate Editor');`
	);

	await login(EDITOR_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}`);
	await page.waitForLoadState('networkidle');
	// No click to expand: an invite-only role's card is open for somebody who may
	// invite, which is the whole point of putting the form here.
	await expect(page.getByTestId('role-invite-field-Associate Editor')).toBeVisible();

	await page.getByTestId('role-invite-field-Associate Editor').fill(INVITEE_ORCID);
	// The match is labelled with who the entry found, so the right person is confirmed by
	// name before anything is sent.
	const match = page.getByTestId(`role-invite-match-Associate Editor-${SEED.scholars.author2.id}`);
	await expect(match).toHaveText(SEED.scholars.author2.name);
	await match.click();
	await expect(
		page.getByTestId(`role-invite-invitee-Associate Editor-${SEED.scholars.author2.id}`)
	).toBeVisible();

	await page.getByTestId('role-invite-button-Associate Editor').click();
	await page.getByTestId('role-invite-Associate Editor-confirm').click();

	await expect
		.poll(() =>
			sql(
				`select accepted::text from public.volunteers v join public.roles r on r.id = v.roleid where v.scholarid = '${inviteeID}' and r.venueid = '${VENUE_ID}' and r.name = 'Associate Editor';`
			)
		)
		.toBe('invited');

	// The card is still open and the field still there afterwards: a successful invite
	// calls invalidateAll(), which re-evaluates the card's expand rule, and an admin who
	// has just invited one person often has another to add.
	await expect(page.getByTestId('role-invite-field-Associate Editor')).toBeVisible();
	await expect(page.getByTestId('role-invite-field-Associate Editor')).toHaveValue('');
});

test('the invite field matches several scholars at once and invites them in one batch', async ({
	page,
	context
}) => {
	const byOrcid = SEED.scholars.author2;
	const byEmail = SEED.scholars.author1;
	const byName = SEED.scholars.r5;
	sql(
		`delete from public.volunteers where scholarid in ('${byOrcid.id}', '${byEmail.id}', '${byName.id}') and roleid in (select id from public.roles where venueid = '${VENUE_ID}' and name = 'Editor');`
	);

	await login(EDITOR_EMAIL, page, context);
	await page.goto(settingsPath('roles'));
	await page.waitForLoadState('networkidle');

	await page.getByTestId('role-Editor').click();
	const field = page.getByTestId('role-invite-field-Editor');
	const button = page.getByTestId('role-invite-button-Editor');

	// Three entries, three kinds of entry, one round of matches — an ORCID iD, an email
	// address, and a name, all searched at once. Searching several names at a time is the
	// whole point of the field taking a comma-separated list.
	await field.fill(`${byOrcid.orcid}, ${byEmail.email}, ${SEED.filters.uniqueInvitee}`);

	for (const scholar of [byOrcid, byEmail, byName]) {
		const match = page.getByTestId(`role-invite-match-Editor-${scholar.id}`);
		await expect(match).toHaveText(scholar.name);
		await match.click();
		await expect(page.getByTestId(`role-invite-invitee-Editor-${scholar.id}`)).toBeVisible();
	}

	// Choosing each of them took the entry that found them out of the field, so by the
	// time all three are staged there is nothing left to search for.
	await expect(field).toHaveValue('');
	await expect(button).toBeEnabled();
	await button.click();
	await page.getByTestId('role-invite-Editor-confirm').click();

	await expect
		.poll(() =>
			Number(
				sql(
					`select count(*) from public.volunteers v join public.roles r on r.id = v.roleid where v.scholarid in ('${byOrcid.id}', '${byEmail.id}', '${byName.id}') and r.venueid = '${VENUE_ID}' and r.name = 'Editor' and v.accepted = 'invited';`
				)
			)
		)
		.toBe(3);
});

test('a name matching several scholars offers all of them, and invites only the one chosen', async ({
	page,
	context
}) => {
	const chosen = SEED.scholars.author2;
	const other = SEED.scholars.r5;
	sql(
		`delete from public.volunteers where scholarid in ('${chosen.id}', '${other.id}') and roleid in (select id from public.roles where venueid = '${VENUE_ID}' and name = 'Editor');`
	);

	await login(EDITOR_EMAIL, page, context);
	await page.goto(settingsPath('roles'));
	await page.waitForLoadState('networkidle');

	await page.getByTestId('role-Editor').click();

	// The fragment is ambiguous, which is why choosing is a step rather than a guess.
	await page.getByTestId('role-invite-field-Editor').fill(SEED.filters.sharedPrefix);
	await expect(page.getByTestId(`role-invite-match-Editor-${chosen.id}`)).toBeVisible();
	await expect(page.getByTestId(`role-invite-match-Editor-${other.id}`)).toBeVisible();

	await page.getByTestId(`role-invite-match-Editor-${chosen.id}`).click();
	await expect(page.getByTestId(`role-invite-invitee-Editor-${chosen.id}`)).toBeVisible();
	await expect(page.getByTestId(`role-invite-invitee-Editor-${other.id}`)).toHaveCount(0);

	await page.getByTestId('role-invite-button-Editor').click();
	await page.getByTestId('role-invite-Editor-confirm').click();

	await expect
		.poll(() =>
			sql(
				`select coalesce(string_agg(v.scholarid::text, ','), '') from public.volunteers v join public.roles r on r.id = v.roleid where v.scholarid in ('${chosen.id}', '${other.id}') and r.venueid = '${VENUE_ID}' and r.name = 'Editor';`
			)
		)
		.toBe(chosen.id);
});

test('an entry matching nobody is named, and does not hold up the rest', async ({
	page,
	context
}) => {
	const invitee = SEED.scholars.author2;
	sql(
		`delete from public.volunteers where scholarid = '${invitee.id}' and roleid in (select id from public.roles where venueid = '${VENUE_ID}' and name = 'Associate Editor');`
	);

	await login(EDITOR_EMAIL, page, context);
	await page.goto(settingsPath('roles'));
	await page.waitForLoadState('networkidle');

	await page.getByTestId('role-Associate Editor').click();
	const field = page.getByTestId('role-invite-field-Associate Editor');
	const button = page.getByTestId('role-invite-button-Associate Editor');

	await field.fill(`${invitee.orcid}, nobody@nowhere.example`);
	await expect(page.getByTestId('role-invite-unmatched-Associate Editor')).toContainText(
		'nobody@nowhere.example'
	);

	// The entry that matched nobody is named, but it does not refuse the batch: an editor
	// who cannot find one of two people invites the other and comes back for them. This
	// assertion is the inverse of the all-or-nothing rule it replaced.
	await page.getByTestId(`role-invite-match-Associate Editor-${invitee.id}`).click();
	await expect(button).toBeEnabled();
	await button.click();
	await page.getByTestId('role-invite-Associate Editor-confirm').click();

	await expect
		.poll(() =>
			sql(
				`select accepted::text from public.volunteers v join public.roles r on r.id = v.roleid where v.scholarid = '${invitee.id}' and r.venueid = '${VENUE_ID}' and r.name = 'Associate Editor';`
			)
		)
		.toBe('invited');

	// The unfinished entry survives the send, because it is still unfinished work.
	await expect(field).toHaveValue('nobody@nowhere.example');
});

test('a scholar already on the role is not offered', async ({ page, context }) => {
	await login(EDITOR_EMAIL, page, context);

	const invitee = SEED.scholars.author2;
	// Put them on the role first, in the state that reads least like a member: declined.
	// create_volunteer refuses a second record whatever state the first is in.
	sql(
		`delete from public.volunteers where scholarid = '${invitee.id}' and roleid in (select id from public.roles where venueid = '${VENUE_ID}' and name = 'Editor');`
	);
	sql(
		`insert into public.volunteers (scholarid, roleid, accepted, active, expertise) select '${invitee.id}', id, 'declined', false, '' from public.roles where venueid = '${VENUE_ID}' and name = 'Editor';`
	);

	await page.goto(settingsPath('roles'));
	await page.waitForLoadState('networkidle');
	await page.getByTestId('role-Editor').click();

	await page.getByTestId('role-invite-field-Editor').fill(invitee.email);
	await expect(page.getByTestId('role-invite-already-Editor')).toContainText(invitee.email);
	await expect(page.getByTestId(`role-invite-match-Editor-${invitee.id}`)).toHaveCount(0);
	await expect(page.getByTestId('role-invite-button-Editor')).toBeDisabled();
});

test('a scholar who does not administer the venue is offered no invite field', async ({
	page,
	context
}) => {
	await login(VOLUNTEER_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}`);
	await page.waitForLoadState('networkidle');

	await expect(page.getByTestId('role-Reviewer')).toBeVisible();
	await expect(page.getByTestId('role-invite-field-Reviewer')).toHaveCount(0);
	await expect(page.getByTestId('role-invite-field-Editor')).toHaveCount(0);
});

test('an editor restricts a role, and the public roster stops naming its volunteers', async ({
	page,
	context
}) => {
	// The seed's Reviewer role is the venue's only open (not invite-only) role below
	// priority 0, which is what makes it the one role the setting actually governs:
	// invite-only roles and the venue's editor role are exempt, because an invitation
	// and the editor role are both status nobody can award themselves.
	const ROLE = 'Reviewer';

	await login(EDITOR_EMAIL, page, context);
	await page.goto(settingsPath('roles'));
	await page.waitForLoadState('networkidle');

	await page.getByTestId(`role-${ROLE}`).click();
	await page.getByTestId(`role-settings-${ROLE}`).click();

	await page.getByTestId(`role-volunteer-visibility-${ROLE}`).selectOption('none');

	// Assert against the database rather than the control: the select showing 'none'
	// only proves the browser redrew it.
	await expect
		.poll(() =>
			sql(`select volunteer_visibility from public.roles where id = '${SEED.roles.reviewer}';`)
		)
		.toBe('none');

	// The admin who set it still sees the whole roster — the setting governs the
	// public view, not the people who staff the role.
	await page.goto(`/venue/${VENUE_PATH}/volunteers`);
	await expect(
		page.getByTestId('volunteer-row-2-0'),
		'Expect the venue admin to still see the reviewers'
	).toBeVisible();

	await logout(page);

	// Signed out, the reviewers are gone but the role and its size are not: hiding a
	// roster must not take the venue's recruiting signal with it.
	await page.goto(`/venue/${VENUE_PATH}/volunteers`);
	await page.waitForLoadState('networkidle');

	// r5 volunteers for Reviewer and nothing else, so their name disappearing is a
	// fact about this setting rather than about one of the exempt roles. Several seed
	// scholars hold the Editor or Associate Editor role as well, and those rosters
	// stay public whatever Reviewer is set to.
	await expect(
		page.getByText(SEED.scholars.r5.name),
		'Expect a signed-out visitor not to see a reviewer-only volunteer by name'
	).toHaveCount(0);
	await expect(page.getByTestId('volunteer-row-2-0'), 'Expect no reviewer rows at all').toHaveCount(
		0
	);
	await expect(
		page.getByTestId('volunteer-withheld-2'),
		'Expect the page to say the roster is withheld rather than omit the role'
	).toBeVisible();
	await expect(
		page.getByTestId('volunteer-row-0-0'),
		'Expect the editor role, which is exempt, to still name its volunteers'
	).toBeVisible();

	// Put it back, so this test does not decide what the others see.
	sql(`update public.roles set volunteer_visibility = 'all' where id = '${SEED.roles.reviewer}';`);
});

test('an editor removes a volunteer from a role, who is emailed and can resume', async ({
	page,
	context
}) => {
	// Leaving a role was always possible; taking someone else out of one was not. The venue's
	// top role (and its admins) may now mark another volunteer inactive. It is a deactivation,
	// not a deletion, so the volunteer is told and may resume.
	const scholarID = sql(`select id from public.scholars where email = '${VOLUNTEER_EMAIL}';`);
	const name = sql(`select name from public.scholars where id = '${scholarID}';`);
	const volunteerID = sql(
		`select v.id from public.volunteers v join public.roles r on r.id = v.roleid where v.scholarid = '${scholarID}' and r.name = 'Reviewer' and r.venueid = '${VENUE_ID}';`
	);
	sql(`update public.volunteers set active = true where id = '${volunteerID}';`);
	const emailsBefore = Number(
		sql(
			`select count(*) from public.emails where event = 'RoleRemoved' and scholar = '${scholarID}';`
		)
	);

	await login(EDITOR_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}/volunteers`);
	await page.waitForLoadState('networkidle');
	await showEveryone(page);

	const row = page.locator('tr[data-testid^="volunteer-row-"]', { hasText: name }).filter({
		has: page.getByTestId('volunteer-remove')
	});
	// The button shows the email; the one beneath it removes them.
	await row.getByTestId('volunteer-remove').click();
	await page.getByTestId('volunteer-remove-confirm').click();

	await expect
		.poll(() => sql(`select active from public.volunteers where id = '${volunteerID}';`))
		.toBe('f');
	await expect
		.poll(() =>
			Number(
				sql(
					`select count(*) from public.emails where event = 'RoleRemoved' and scholar = '${scholarID}';`
				)
			)
		)
		.toBe(emailsBefore + 1);

	// The volunteer may come back.
	await logout(page);
	await login(VOLUNTEER_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}`);
	await page.waitForLoadState('networkidle');
	await page.getByTestId('volunteer-resume').click();
	await expect
		.poll(() => sql(`select active from public.volunteers where id = '${volunteerID}';`))
		.toBe('t');
});
