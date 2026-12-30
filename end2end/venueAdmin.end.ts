import { expect, test } from '@playwright/test';
import { login, logout } from '../src/routes/login';
import { SEED, settingsPath, sql } from './test-utils';

const VENUE_ID = SEED.venue;
const VENUE_PATH = SEED.venuePath;
const CURRENCY_ID = SEED.currency;
const EDITOR_EMAIL = SEED.scholars.editor.email;
const MINTER_EMAIL = SEED.scholars.r1.email;
const RECIPIENT_EMAIL_FOR_GIFT = SEED.scholars.author2.email;
const SECOND_EDITOR_EMAIL = SEED.scholars.author2.email;
const SECOND_MINTER_EMAIL = SEED.scholars.r2.email;
// Someone with no work under way at the venue: an inactive venue lets in anyone who still
// has some, so the closed page is only what everyone else sees (#42).
const NON_EDITOR_EMAIL = SEED.scholars.outsider.email;
const EDITOR_ID = SEED.scholars.editor.id;

test('a venue description shows its formatting, and no more than that', async ({
	page,
	context
}) => {
	const original = sql(`select description from public.venues where id = '${VENUE_ID}';`);
	const lines = [
		'# Scope',
		'',
		'We publish **“careful”**work.',
		'See [our policy](https://example.org/policy) or [this](javascript:alert).',
		'',
		'- one',
		'- two',
		'',
		'![logo](https://images.example/logo.png) <b>x</b>'
	];
	sql(
		`update public.venues set description = array_to_string(array[${lines.map((line) => `'${line}'`).join(',')}], chr(10)) where id = '${VENUE_ID}';`
	);
	const elsewhere: string[] = [];
	page.on('request', (request) => {
		if (request.url().includes('images.example')) elsewhere.push(request.url());
	});

	/** What visitors and admins both see. */
	async function check() {
		const main = page.getByRole('main');
		await expect(main.getByRole('heading', { level: 2, name: 'Scope' })).toBeVisible();
		await expect(main.locator('strong', { hasText: '“careful”' })).toBeVisible();
		await expect(main.locator('li', { hasText: /^one$/ })).toBeVisible();
		await expect(main.getByRole('link', { name: 'our policy' })).toHaveAttribute(
			'rel',
			/noreferrer/
		);
		await expect(main.getByText('[this](javascript:alert)')).toBeVisible();
		await expect(main.getByText('<b>x</b>')).toBeVisible();
		await expect(main.getByRole('img', { name: 'logo' })).toHaveCount(0);
	}

	try {
		await page.goto(`/venue/${VENUE_PATH}`);
		await check();

		await login(EDITOR_EMAIL, page, context);
		await page.goto(`/venue/${VENUE_PATH}`);
		await page.waitForLoadState('networkidle');
		await check();
		// Editing starts from the Markdown itself.
		await page.getByTestId('venue-description-edit').click();
		await page.getByTestId('venue-description-markdown').check();
		await expect(page.getByTestId('venue-description')).toHaveValue(lines.join('\n'));
		expect(elsewhere).toEqual([]);
	} finally {
		sql(
			`update public.venues set description = '${original.replace(/'/g, "''")}' where id = '${VENUE_ID}';`
		);
	}
});

test('editor edits venue title, description, and URL', async ({ page, context }) => {
	// Snapshot the original values so we can restore them at the end — keeps
	// manual exploration after an e2e run from finding a venue with the
	// rename/description gibberish still applied.
	const originalTitle = sql(`select title from public.venues where id = '${VENUE_ID}';`);
	const originalDescription = sql(
		`select description from public.venues where id = '${VENUE_ID}';`
	);
	const originalUrl = sql(`select url from public.venues where id = '${VENUE_ID}';`);
	const originalShortTitle = sql(`select short_title from public.venues where id = '${VENUE_ID}';`);

	try {
		await login(EDITOR_EMAIL, page, context);

		// The description is prose about the venue, so it is still edited in place on
		// /venue/[id].
		await page.goto(`/venue/${VENUE_PATH}`);
		await page.waitForLoadState('networkidle');

		const newDescription = `Description updated by e2e at ${Date.now()}`;
		const newUrl = `https://example.com/e2e-${Date.now()}`;

		await page.getByTestId('venue-description-edit').click();
		await page.getByRole('textbox', { name: 'Description' }).fill(newDescription);
		await page.getByTestId('venue-description-save').click();
		await expect(page.getByText(newDescription)).toBeVisible();

		// Title, short name and URL are all settings now (#176). They used to be edited
		// from the page's own title band, which no longer exists inside a venue: the venue
		// bar names the venue instead, and metadata is changed where metadata is changed.
		await page.goto(settingsPath('name'));
		await page.waitForLoadState('networkidle');

		await page.getByTestId('venue-url-toggle').click();
		await page.getByTestId('venue-url').fill(newUrl);
		await page.getByTestId('venue-url-toggle').click();
		// Poll the DB so we don't race the in-flight save when reloading.
		await expect
			.poll(() => sql(`select url from public.venues where id = '${VENUE_ID}';`))
			.toBe(newUrl);

		// The optional reply addresses: a list with an invalid one is not saved, a valid list is,
		// and clearing it leaves none.
		const replyEmails = () =>
			sql(`select array_to_string(reply_emails, '|') from public.venues where id = '${VENUE_ID}';`);
		await page.getByTestId('venue-reply-emails-toggle').click();
		await page.getByTestId('venue-reply-emails').fill('office@example.org, not an address');
		await page.getByTestId('venue-reply-emails-toggle').click();
		expect(replyEmails()).toBe('');
		await page.getByTestId('venue-reply-emails-toggle').click();
		await page.getByTestId('venue-reply-emails').fill('office@example.org, editor@uni.edu');
		await page.getByTestId('venue-reply-emails-toggle').click();
		await expect.poll(replyEmails).toBe('office@example.org|editor@uni.edu');
		await page.getByTestId('venue-reply-emails-toggle').click();
		await page.getByTestId('venue-reply-emails').fill('');
		await page.getByTestId('venue-reply-emails-toggle').click();
		await expect.poll(replyEmails).toBe('');

		// The optional reviewing system address: set it, then clear it back to null.
		await page.getByTestId('step-connect').click();
		const reviewSystem = 'https://mc.manuscriptcentral.com/tok?a=1&b=2';
		await page.getByTestId('venue-review-system-url-toggle').click();
		await page.getByTestId('venue-review-system-url').fill(reviewSystem);
		await page.getByTestId('venue-review-system-url-toggle').click();
		await expect
			.poll(() => sql(`select review_system_url from public.venues where id = '${VENUE_ID}';`))
			.toBe(reviewSystem);
		await page.getByTestId('venue-review-system-url-toggle').click();
		await page.getByTestId('venue-review-system-url').fill('');
		await page.getByTestId('venue-review-system-url-toggle').click();
		await expect
			.poll(() =>
				sql(
					`select coalesce(review_system_url, 'null') from public.venues where id = '${VENUE_ID}';`
				)
			)
			.toBe('null');

		await page.getByTestId('step-name').click();
		const newShortTitle = `E2E${Date.now() % 10000}`;
		await page.getByTestId('venue-short-title-toggle').click();
		await page.getByTestId('venue-short-title').fill(newShortTitle);
		await page.getByTestId('venue-short-title-toggle').click();
		await expect
			.poll(() => sql(`select short_title from public.venues where id = '${VENUE_ID}';`))
			.toBe(newShortTitle);

		// The short name exists to be what the venue bar shows, so assert it there rather
		// than only in the database.
		await expect(page.getByTestId('venue-bar-home')).toContainText(newShortTitle);

		const newTitle = `Renamed by e2e ${Date.now()}`;
		await page.getByTestId('venue-title-toggle').click();
		await page.getByTestId('venue-title').fill(newTitle);
		await page.getByTestId('venue-title-toggle').click();
		await expect
			.poll(() => sql(`select title from public.venues where id = '${VENUE_ID}';`))
			.toBe(newTitle);
	} finally {
		// Restore the originals so subsequent manual testing finds the seeded
		// venue intact. Pg-escape single quotes by doubling them.
		const esc = (s: string) => s.replaceAll("'", "''");
		sql(
			`update public.venues set title = '${esc(originalTitle)}', short_title = '${esc(originalShortTitle)}', description = '${esc(originalDescription)}', url = '${esc(originalUrl)}', review_system_url = null, reply_emails = '{}' where id = '${VENUE_ID}';`
		);
	}
});

test('editor adds and removes another editor; last-editor constraint blocks removing the only one', async ({
	page,
	context
}) => {
	await login(EDITOR_EMAIL, page, context);

	await page.goto(settingsPath('roles'));
	await page.waitForLoadState('networkidle');

	// At seed, the venue has one admin and the "remove admin" button isn't
	// rendered at all (the markup only renders it when admins.length > 1).
	// That's the last-editor invariant surfaced in the UI.
	await expect(page.getByTestId('remove-admin-0')).toHaveCount(0);

	// Add a second admin.
	await page.getByTestId('add-admin-field').fill(SECOND_EDITOR_EMAIL);
	await page.getByTestId('add-admin-button').click();
	await page.getByTestId('add-admin-confirm').click();

	// The second admin is now present in the venue's admins list (verify via
	// DB rather than UI text, which can vary).
	await expect
		.poll(() =>
			Number(sql(`select cardinality(admins) from public.venues where id = '${VENUE_ID}';`))
		)
		.toBe(2);

	// Remove buttons should now be visible (one per admin).
	await expect(page.getByTestId('remove-admin-0')).toBeVisible();

	// Remove the newly-added admin. The button shows the email they
	// get, and the one beneath it removes them. Index
	// corresponds to admin position; the original editor is at 0.
	await page.getByTestId('remove-admin-1').click();
	await page.getByTestId('remove-admin-confirm').click();
	await expect
		.poll(() =>
			Number(sql(`select cardinality(admins) from public.venues where id = '${VENUE_ID}';`))
		)
		.toBe(1);

	// Last-editor invariant: the remove button disappears once only one
	// admin remains.
	await expect(page.getByTestId('remove-admin-0')).toHaveCount(0);
});

test('minter adds and removes another minter; last-minter constraint blocks removing the only one', async ({
	page,
	context
}) => {
	await login(MINTER_EMAIL, page, context);

	await page.goto(`/currency/${CURRENCY_ID}`);
	await page.waitForLoadState('networkidle');

	// At seed, the currency has one minter; no remove button rendered.
	await expect(page.getByTestId('remove-minter-0')).toHaveCount(0);

	// Expand the add-minter card to reveal its form.
	await page.getByTestId('add-minter-card').click();
	await page.getByTestId('add-minter-field').fill(SECOND_MINTER_EMAIL);
	await page.getByTestId('add-minter-button').click();

	await expect
		.poll(() =>
			Number(sql(`select cardinality(minters) from public.currencies where id = '${CURRENCY_ID}';`))
		)
		.toBe(2);

	await expect(page.getByTestId('remove-minter-0')).toBeVisible();

	// Removing a minter revokes minting authority, so it confirms: first click
	// arms, second commits.
	await page.getByTestId('remove-minter-1').click();
	await page.getByTestId('remove-minter-1').click();
	await expect
		.poll(() =>
			Number(sql(`select cardinality(minters) from public.currencies where id = '${CURRENCY_ID}';`))
		)
		.toBe(1);

	await expect(page.getByTestId('remove-minter-0')).toHaveCount(0);
});

test('editor sets the venue inactive; non-editor sees the inactive notice on the venue page', async ({
	page,
	context
}) => {
	await login(EDITOR_EMAIL, page, context);
	await page.goto(settingsPath('activate'));
	await page.waitForLoadState('networkidle');

	await page.getByTestId('inactive-checkbox').click();
	await page.getByTestId('venue-status-confirm').click();
	await expect
		.poll(() => sql(`select inactive is not null from public.venues where id = '${VENUE_ID}';`))
		.toBe('t');

	// Edit the inactive message to something distinctive so the test isn't
	// asserting on default seed text.
	const message = `Closed for e2e testing ${Date.now()}`;
	await page.getByTestId('venue-inactive-message-toggle').click();
	await page.getByTestId('venue-inactive-message').fill(message);
	await page.getByTestId('venue-inactive-message-toggle').click();
	await expect
		.poll(() => sql(`select inactive from public.venues where id = '${VENUE_ID}';`))
		.toBe(message);

	// Switch to a scholar with no admin role on this venue and verify the
	// inactive notice is what they see when visiting the venue page.
	await context.clearCookies();
	await login(NON_EDITOR_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}`);
	await page.waitForLoadState('networkidle');
	await expect(page.getByTestId('venue-inactive-notice')).toBeVisible();
});

test('editor reactivates the venue; the inactive notice disappears for non-editors', async ({
	page,
	context
}) => {
	// Set inactive via SQL so this test doesn't depend on the previous one
	// having run, and so it cleans up after itself when reactivating below.
	sql(`update public.venues set inactive = 'temp' where id = '${VENUE_ID}';`);

	await login(EDITOR_EMAIL, page, context);
	await page.goto(settingsPath('activate'));
	await page.waitForLoadState('networkidle');

	// Toggle the checkbox off to reactivate.
	await page.getByTestId('inactive-checkbox').click();
	await page.getByTestId('venue-status-confirm').click();
	await expect
		.poll(() => sql(`select inactive is null from public.venues where id = '${VENUE_ID}';`))
		.toBe('t');

	// A non-editor now sees the venue without the inactive notice.
	await context.clearCookies();
	await login(NON_EDITOR_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}`);
	await page.waitForLoadState('networkidle');
	await expect(page.getByTestId('venue-inactive-notice')).toHaveCount(0);
});

test('editor edits welcome amount, submission cost, and per-role compensation', async ({
	page,
	context
}) => {
	await login(EDITOR_EMAIL, page, context);
	await page.goto(settingsPath('tokens'));
	await page.waitForLoadState('networkidle');

	// Change welcome amount.
	const originalWelcome = sql(`select welcome_amount from public.venues where id = '${VENUE_ID}';`);
	await page.getByTestId('venue-welcome-amount-toggle').click();
	await page.getByTestId('venue-welcome-amount').fill('25');
	await page.getByTestId('venue-welcome-amount-toggle').click();
	await expect
		.poll(() => sql(`select welcome_amount from public.venues where id = '${VENUE_ID}';`))
		.toBe('25');

	// Change a submission type's cost. Cost is now per submission type, edited in
	// the submission types table on the venue dashboard (not venue-wide settings).
	// Snapshot the original cost first so we can restore it — other suites
	// (submission.end.ts, submissionLifecycle.end.ts) hardcode the seeded cost of
	// 10, and locally the DB is not reset between runs, so leaving it at 12 would
	// break them on the next run.
	const originalCost = sql(
		`select submission_cost from public.submission_types where venue = '${VENUE_ID}' and name = 'Research Article';`
	);
	await page.goto(`/venue/${VENUE_PATH}`);
	await page.waitForLoadState('networkidle');
	await page.getByTestId('submission-cost-0-toggle').click();
	await page.getByTestId('submission-cost-0').fill('12');
	await page.getByTestId('submission-cost-0-toggle').click();
	await expect
		.poll(() =>
			sql(
				`select count(*) from public.submission_types where venue = '${VENUE_ID}' and submission_cost = 12;`
			)
		)
		.toBe('1');

	// Return to the settings page for the remaining edits.
	await page.goto(settingsPath('roles'));
	await page.waitForLoadState('networkidle');

	// Change Reviewer×Research Article compensation. The slider exposes a
	// stable testid `compensation-{role.name}-{type.name}`. Role cards on the
	// settings page now start collapsed, so expand the Reviewer card first.
	// Snapshot the original amount first so we can restore it (same shared-DB
	// reasoning as the submission cost above).
	const originalReviewerComp = sql(
		`select amount from public.compensation c join public.roles r on r.id = c.role join public.submission_types t on t.id = c.submission_type where t.venue = '${VENUE_ID}' and r.name = 'Reviewer' and t.name = 'Research Article';`
	);
	await page.getByTestId('role-Reviewer').click();
	const slider = page.getByTestId('compensation-Reviewer-Research Article');
	await expect(slider).toBeVisible();
	await slider.fill('7');
	// Slider commits on blur (immediately={false}).
	await slider.blur();
	await expect
		.poll(() =>
			sql(
				`select amount from public.compensation c join public.roles r on r.id = c.role join public.submission_types t on t.id = c.submission_type where r.name = 'Reviewer' and t.name = 'Research Article';`
			)
		)
		.toBe('7');

	// Restore the welcome amount so later tests (and usability scenarios) see
	// the seed value.
	await page.getByTestId('step-tokens').click();
	await page.getByTestId('venue-welcome-amount-toggle').click();
	await page.getByTestId('venue-welcome-amount').fill(originalWelcome);
	await page.getByTestId('venue-welcome-amount-toggle').click();

	// Restore the submission cost and Reviewer compensation to their original
	// values via SQL. These feed other suites that assume the seed values, and
	// the local DB persists between runs.
	sql(
		`update public.submission_types set submission_cost = ${originalCost} where venue = '${VENUE_ID}' and name = 'Research Article';`
	);
	sql(
		`update public.compensation set amount = ${originalReviewerComp} where role = (select id from public.roles where venueid = '${VENUE_ID}' and name = 'Reviewer') and submission_type = (select id from public.submission_types where venue = '${VENUE_ID}' and name = 'Research Article');`
	);
});

test('editor toggles volunteering off and back on for a role', async ({ page, context }) => {
	await login(EDITOR_EMAIL, page, context);
	await page.goto(settingsPath('roles'));
	await page.waitForLoadState('networkidle');

	// Expand the Reviewer role card and its inner admin-settings card so
	// the "takes offers" checkbox renders.
	await page.getByTestId('role-Reviewer').click();
	await page.getByTestId('role-settings-Reviewer').click();

	const reviewerRoleID = sql(
		`select id from public.roles where venueid = '${VENUE_ID}' and name = 'Reviewer';`
	);
	const takes_offers = page.getByTestId('role-takes-offers-Reviewer');
	await expect(takes_offers).toBeVisible();

	// Reviewer takes offers in the seed. Toggle off, verify, toggle back on.
	await takes_offers.click();
	await expect
		.poll(() => sql(`select takes_offers from public.roles where id = '${reviewerRoleID}';`))
		.toBe('f');

	await takes_offers.click();
	await expect
		.poll(() => sql(`select takes_offers from public.roles where id = '${reviewerRoleID}';`))
		.toBe('t');
});

test('editor gifts tokens from the venue reserve to a scholar', async ({ page, context }) => {
	await login(EDITOR_EMAIL, page, context);

	const recipientID = sql(
		`select id from public.scholars where email = '${RECIPIENT_EMAIL_FOR_GIFT}';`
	);
	const balanceBefore = Number(
		sql(
			`select count(*) from public.tokens where scholar = '${recipientID}' and currency = '${CURRENCY_ID}';`
		)
	);

	await page.goto(`/venue/${VENUE_PATH}/transactions`);
	await page.waitForLoadState('networkidle');

	// Expand the gift card so its form is rendered.
	await page.getByTestId('venue-gift-card').click();
	await page.getByTestId('gift-recipient').fill(RECIPIENT_EMAIL_FOR_GIFT);
	await page.getByTestId('gift-amount').fill('3');
	await page.getByTestId('gift-purpose').fill('e2e gift test');
	await page.getByTestId('gift-consent').click();
	await page.getByTestId('gift-submit').click();

	// Recipient's balance should rise by exactly 3.
	await expect
		.poll(() =>
			Number(
				sql(
					`select count(*) from public.tokens where scholar = '${recipientID}' and currency = '${CURRENCY_ID}';`
				)
			)
		)
		.toBe(balanceBefore + 3);

	// A new approved transaction from the venue to the recipient was logged.
	const newTxnCount = Number(
		sql(
			`select count(*) from public.transactions where from_venue = '${VENUE_ID}' and to_scholar = '${recipientID}' and status = 'approved' and purpose = 'e2e gift test';`
		)
	);
	expect(newTxnCount).toBeGreaterThanOrEqual(1);
});

test('editor sees reviewing-platform email-template snippets and can copy them', async ({
	page,
	context
}) => {
	// Clipboard write needs an explicit grant on Chromium in CI environments;
	// granting both read and write so the assertion below can read it back.
	await context.grantPermissions(['clipboard-read', 'clipboard-write']);

	// Earlier tests in this file may have renamed the venue; query the live
	// title so assertions match what's actually rendered.
	const venueTitle = sql(`select title from public.venues where id = '${VENUE_ID}';`);

	await login(EDITOR_EMAIL, page, context);
	await page.goto(settingsPath('connect'));
	await page.waitForLoadState('networkidle');

	// The snippets start collapsed.
	for (const kind of ['payment', 'acknowledgement', 'compensation', 'decision'])
		await page.getByTestId(`template-${kind}-card`).getByRole('button').first().click();

	// Default platform is HotCRP → its submission variable is {{PID}}.
	const paymentBody = page.getByTestId('template-payment');
	await expect(paymentBody).toContainText(venueTitle);
	await expect(paymentBody).toContainText('{{PID}}');
	// The snippet links back to the environment the editor is looking at. It
	// hardcoded production before, so an editor testing locally or on staging
	// copied links that left the environment under test.
	const origin = new URL(page.url()).origin;
	await expect(paymentBody).toContainText(
		`${origin}/venue/${VENUE_PATH}/submissions/new?manuscript={{PID}}`
	);
	await expect(paymentBody).not.toContainText('reciprocal.reviews');

	// Switch the platform selector to OJS; the snippet body should re-render
	// with OJS's {$submissionId} syntax.
	await page.getByLabel('Reviewing platform').selectOption('ojs');
	await expect(paymentBody).toContainText('{$submissionId}');
	await expect(paymentBody).not.toContainText('{{PID}}');

	// Copy the snippet and verify the clipboard contains it.
	await page.getByTestId('template-payment-copy').click();
	const clipboard = await page.evaluate(() => navigator.clipboard.readText());
	expect(clipboard).toContain(venueTitle);
	expect(clipboard).toContain('{$submissionId}');

	// The other template cards render (acknowledgement, compensation and decision
	// also present and update with the platform switch).
	await expect(page.getByTestId('template-acknowledgement')).toContainText('{$submissionId}');
	await expect(page.getByTestId('template-compensation')).toContainText('{$submissionId}');
	// The decision letter's snippet sends the editor back to close the submission out.
	await expect(page.getByTestId('template-decision')).toContainText(
		`${origin}/venue/${VENUE_PATH}/submissions?close={$submissionId}`
	);
});

test('deep-link pre-fill populates the new-submission form from a ?manuscript query', async ({
	page,
	context
}) => {
	// Editor visits the new-submission page with a manuscript ID query param,
	// as if they followed the link from a reviewing-platform-generated email.
	await login(EDITOR_EMAIL, page, context);
	await page.goto(`/venue/${VENUE_PATH}/submissions/new?manuscript=TEST-001`);
	await page.waitForLoadState('networkidle');

	await expect(page.getByTestId('submission-manuscript-id')).toHaveValue('TEST-001');
});

test('a venue whose admin mints its currency discloses it, and is not blocked by it', async ({
	page,
	context
}) => {
	// The platform used to refuse this arrangement outright, which stopped a venue going
	// live and could not describe a community too small to staff both roles. It is now
	// permitted and disclosed instead, so the two halves have to agree: nothing blocks the
	// admin, and everyone who is neither admin nor minter is told.
	const originalMinters = sql(
		`select array_to_string(minters, ',') from public.currencies where id = '${CURRENCY_ID}';`
	);

	try {
		// Make the venue's own admin a minter of its currency.
		sql(
			`update public.currencies set minters = minters || '${EDITOR_ID}'::uuid ` +
				`where id = '${CURRENCY_ID}' and not ('${EDITOR_ID}' = any(minters));`
		);

		// The admin is advised, not stopped: the Activate checkbox stays usable.
		await login(EDITOR_EMAIL, page, context);
		await page.goto(settingsPath('activate'));
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('venue-admin-mints')).toBeVisible();
		await expect(page.getByTestId('inactive-checkbox')).toBeEnabled();

		// The admin does not get the public notice — they are the subject of it.
		await page.goto(`/venue/${VENUE_PATH}`);
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('venue-admin-mints-notice')).toHaveCount(0);

		// A minter does not either.
		await logout(page);
		await login(MINTER_EMAIL, page, context);
		await page.goto(`/venue/${VENUE_PATH}`);
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('venue-admin-mints-notice')).toHaveCount(0);

		// Everyone else does, signed out included.
		await logout(page);
		await page.goto(`/venue/${VENUE_PATH}`);
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('venue-admin-mints-notice')).toBeVisible();
	} finally {
		sql(
			`update public.currencies set minters = string_to_array('${originalMinters}', ',')::uuid[] ` +
				`where id = '${CURRENCY_ID}';`
		);
	}
});

test('an id URL redirects to the venue web address, on every subpage', async ({
	page,
	context
}) => {
	await login(EDITOR_EMAIL, page, context);

	// The promise that makes renaming survivable: every link sent before a venue named
	// itself still lands, and lands on the canonical address.
	for (const suffix of ['', '/submissions', '/volunteers', '/settings']) {
		await page.goto(`/venue/${VENUE_ID}${suffix}`);
		await page.waitForURL(`**/venue/${VENUE_PATH}${suffix}`);
	}

	// The query string survives the redirect — the copy-paste snippets in settings hand
	// reviewing platforms links with one on.
	const filter = SEED.submissions.tok001.externalId;
	await page.goto(`/venue/${VENUE_ID}/submissions?filter=${filter}`);
	await page.waitForURL(`**/venue/${VENUE_PATH}/submissions?filter=${filter}`);
});

test('editor changes the venue web address, is warned, and the old address stops working', async ({
	page,
	context
}) => {
	const taken = `taken-${Date.now()}`;
	const wanted = `wanted-${Date.now()}`;
	// A second venue holding an address, so the availability check has something to find.
	// Created inactive, since nothing here needs it live.
	// One statement on one line: sql() JSON-encodes what it is given, so a newline inside
	// this string reaches psql as a literal backslash-n.
	sql(
		`insert into public.venues (title, currency, welcome_amount, admins, slug) select 'Address Rival', currency, 0, admins, '${taken}' from public.venues where id = '${VENUE_ID}';`
	);

	try {
		await login(EDITOR_EMAIL, page, context);
		await page.goto(settingsPath('name'));
		await page.waitForLoadState('networkidle');

		// The venue already has an address, so the step says which one.
		await expect(page.getByTestId('venue-address-current')).toBeVisible();

		// Too short: the format rule is stated by the field, before any lookup happens.
		await page.getByTestId('venue-address').fill('chi');
		await expect(page.getByTestId('venue-address-save')).toBeDisabled();

		// Taken: the lookup finds the rival and the button stays refused.
		await page.getByTestId('venue-address').fill(taken);
		await expect(page.getByTestId('venue-address-taken')).toBeVisible();
		await expect(page.getByTestId('venue-address-save')).toBeDisabled();

		// Free: the lookup finds nobody.
		await page.getByTestId('venue-address').fill(wanted);
		await expect(page.getByTestId('venue-address-free')).toBeVisible();

		// Changing an address the venue already has takes two clicks: the first asks whether
		// to release the old one, since nothing redirects from it afterwards.
		await page.getByTestId('venue-address-save').click();
		await page.getByTestId('venue-address-confirm').click();

		await expect
			.poll(() => sql(`select slug from public.venues where id = '${VENUE_ID}';`))
			.toBe(wanted);

		// The new address serves the venue...
		await page.goto(`/venue/${wanted}`);
		await expect(page.getByTestId('role-Editor')).toBeVisible();

		// ...and the old one is gone, not redirected. That is what the warning warned about.
		await page.goto(`/venue/${VENUE_PATH}`);
		await expect(page.getByText('Unable to find this venue.')).toBeVisible();
	} finally {
		// The suite shares one database, so put the seed venue back at its own address and
		// take the rival away.
		sql(`delete from public.venues where slug = '${taken}';`);
		sql(`update public.venues set slug = '${VENUE_PATH}' where id = '${VENUE_ID}';`);
	}
});

test('a venue with no web address cannot be activated', async ({ page, context }) => {
	// Deactivate and clear the address, the state every venue created before addresses
	// existed is in the moment it is taken offline.
	sql(`update public.venues set inactive = 'temp', slug = null where id = '${VENUE_ID}';`);

	try {
		await login(EDITOR_EMAIL, page, context);
		await page.goto(`/venue/${VENUE_ID}/settings#status`);
		await page.waitForLoadState('networkidle');

		// The checkbox is refused rather than allowed and then failing at the database.
		await expect(page.getByTestId('inactive-checkbox')).toBeDisabled();
		await expect(page.getByTestId('venue-address-required')).toBeVisible();

		// Naming it enables activation. The warning links to the step that does it.
		await page.getByTestId('venue-address-required').getByRole('link').click();
		await page.getByTestId('venue-address').fill(VENUE_PATH);
		await page.getByTestId('venue-address-save').click();
		await page.getByTestId('venue-address-confirm').click();
		await expect
			.poll(() => sql(`select slug from public.venues where id = '${VENUE_ID}';`))
			.toBe(VENUE_PATH);

		await page.goto(settingsPath('activate'));
		await page.waitForLoadState('networkidle');
		await expect(page.getByTestId('inactive-checkbox')).toBeEnabled();
		await page.getByTestId('inactive-checkbox').click();
		await page.getByTestId('venue-status-confirm').click();
		await expect
			.poll(() => sql(`select inactive is null from public.venues where id = '${VENUE_ID}';`))
			.toBe('t');
	} finally {
		sql(
			`update public.venues set inactive = null, slug = '${VENUE_PATH}' where id = '${VENUE_ID}';`
		);
	}
});
