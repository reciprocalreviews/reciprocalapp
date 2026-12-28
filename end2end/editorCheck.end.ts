import { expect, test, type Page } from '@playwright/test';
import { login } from '../src/routes/login';
import { addManuscript, asScholar, SEED, settingsPath, sql } from './test-utils';

// An editor checking a submitted paper, returning it, and its authors correcting it (#295). Who
// may is the database's rule (supabase/tests/rls/editor_checks_rls.sql).
const VENUE = SEED.hostingVenue;
const { author2: AUTHOR, r3: COAUTHOR, ae: EDITOR, r2: REVIEWER } = SEED.scholars;
const EDITOR_ROLE = '5e8a0c5b-bd41-11f1-9b6e-3f0c2a7d4e51';
const REVIEWER_ROLE = '5e8a0c5c-bd41-11f1-9b6e-3f0c2a7d4e51';
const TYPE = '5e8a0c5d-bd41-11f1-9b6e-3f0c2a7d4e51';

function clean() {
	sql(`delete from public.submission_drafts where venue = '${VENUE.id}'`);
	sql(`delete from public.submissions where venue = '${VENUE.id}'`);
	sql(`delete from public.volunteers where roleid in ('${EDITOR_ROLE}', '${REVIEWER_ROLE}')`);
	sql(`delete from public.roles where id in ('${REVIEWER_ROLE}', '${EDITOR_ROLE}')`);
	sql(`delete from public.submission_types where id = '${TYPE}'`);
	sql(`delete from public.venue_check_items where venueid = '${VENUE.id}'`);
}

/** Submit a free paper by the author and co-author. */
function submit(title: string): string {
	const people = JSON.stringify([
		{ scholar: AUTHOR.id, payment: 0 },
		{ scholar: COAUTHOR.id, payment: 0 }
	]);
	const answers = `(select jsonb_object_agg(id, case kind when 'statement' then 'agreed' when 'choice' then options[1] else 'x' end) from public.submission_questions where venueid = '${VENUE.id}')`;
	const draft = sql(
		`with d as (insert into public.submission_drafts (venue, creator, submission_type, title, abstract, people, answers) values ('${VENUE.id}', '${AUTHOR.id}', '${TYPE}', '${title}', 'Abstract.', '${people}', ${answers}) returning id) select id from d`
	);
	addManuscript(draft);
	asScholar(AUTHOR.id, `select public.submit_draft('${draft}', 1)`);
	return sql(
		`select id from public.submissions where venue = '${VENUE.id}' and title = '${title}'`
	);
}

async function open(page: Page, email: string, path: string) {
	await login(email, page, page.context());
	await page.goto(`/venue/${VENUE.path}${path}`);
	await page.waitForLoadState('networkidle');
}

const stage = (paper: string) =>
	expect.poll(() => sql(`select stage from public.submissions where id = '${paper}'`));

test.describe.serial('checking a paper before review', () => {
	test.beforeAll(() => {
		clean();
		sql(
			`insert into public.roles (id, venueid, name, invited, takes_offers, priority) values ('${EDITOR_ROLE}', '${VENUE.id}', 'Editor', true, false, 0)`
		);
		sql(
			`insert into public.roles (id, venueid, name, invited, takes_offers, priority, approver) values ('${REVIEWER_ROLE}', '${VENUE.id}', 'Reviewer', true, true, 1, '${EDITOR_ROLE}')`
		);
		sql(
			`insert into public.volunteers (scholarid, roleid, expertise, accepted) values ('${EDITOR.id}', '${EDITOR_ROLE}', '', 'accepted'), ('${REVIEWER.id}', '${REVIEWER_ROLE}', '', 'accepted')`
		);
		sql(
			`insert into public.submission_types (id, venue, name, description, submission_cost) values ('${TYPE}', '${VENUE.id}', 'Free', 'Free', 0)`
		);
	});
	test.afterAll(clean);

	test('an admin writes the checklist', async ({ page }) => {
		const admin = sql(
			`select s.email from public.scholars s join public.venues v on s.id = v.admins[1] where v.id = '${VENUE.id}'`
		);
		await login(admin, page, page.context());
		await page.goto(settingsPath('reviewing', VENUE.path));
		await page.waitForLoadState('networkidle');
		for (const [index, item] of ['It is in scope', 'It is anonymous'].entries()) {
			await page.getByTestId('new-check-item').fill(item);
			await page.getByTestId('add-check-item').click();
			await expect(page.getByTestId(`check-item-${index}`)).toContainText(item);
		}
		await page.getByTestId('check-item-up-1').click();
		await expect(page.getByTestId('check-item-0')).toContainText('It is anonymous');
	});

	test('an editor returns a paper, its author corrects it, and it passes', async ({
		page,
		browser
	}) => {
		test.slow();
		const paper = submit('Needs work');
		await open(page, EDITOR.email, `/submission/${paper}`);
		await expect(page.getByTestId('submission-stage-status')).toContainText('check');
		await expect(page.getByTestId('submission-open-to-volunteers')).toBeDisabled();
		await page.getByTestId('check-tick-1').check();
		await expect
			.poll(() =>
				sql(
					`select cardinality(ticked) from public.submission_checks where submission = '${paper}'`
				)
			)
			.toBe('1');
		await page.getByTestId('return-paper').click();
		await expect(page.getByTestId('return-send')).toBeDisabled();
		const letter = page.getByRole('textbox', { name: 'letter to the authors' });
		await expect(letter).toBeFocused();
		await page.keyboard.type('Please remove your names.');
		await page.getByTestId('return-send').click();
		await page.getByRole('button', { name: 'Return this paper to its authors?' }).click();
		await stage(paper).toBe('returned');
		await expect(page.getByTestId('editor-check')).toHaveAttribute('data-stage', 'returned');
		await expect(page.getByTestId('paper-letter')).toContainText(EDITOR.name);

		const author = await (await browser.newContext()).newPage();
		await open(author, AUTHOR.email, `/submission/${paper}`);
		await expect(author.getByTestId('paper-returned')).toBeVisible();
		await expect(author.getByTestId('paper-letter')).toContainText('Please remove your names.');
		await expect(author.getByTestId('paper-letter')).not.toContainText(EDITOR.name);
		await expect(author.getByTestId('editor-check')).toHaveCount(0);
		// The form has the abstract, so the page doesn't repeat it.
		await expect(author.getByTestId('submission-abstract')).toHaveCount(0);
		await author.getByTestId('correct-title').fill('');
		await expect(author.getByTestId('correct-send')).toBeDisabled();
		await author.getByTestId('correct-title').fill('Works now');
		await author.getByTestId('correct-save').click();
		await expect(author.getByTestId('correct-status')).toHaveText('');
		await expect(author.getByRole('heading', { level: 1 })).toContainText('Works now');

		// A co-author saves while the author is typing, who must not overwrite them.
		await author.getByTestId('correct-abstract').fill('Mine.');
		asScholar(
			COAUTHOR.id,
			`select public.save_corrections('${paper}', 2, 'Works now', 'Theirs.', '', '', (select jsonb_object_agg(question, answer) from public.submission_answers where submission = '${paper}'))`
		);
		await expect(author.getByTestId('correct-reload')).toBeVisible();
		await expect(author.getByTestId('correct-abstract')).toHaveValue('Mine.');
		await author.getByTestId('correct-reload').click();
		await expect(author.getByTestId('correct-abstract')).toHaveValue('Theirs.');
		await author.getByTestId('correct-abstract').fill('Both of ours.');
		await author.getByTestId('correct-send').click();
		await author.getByRole('button', { name: 'Send this paper back?' }).click();
		await stage(paper).toBe('submitted');
		await expect(author.getByTestId('correct-send')).toHaveCount(0);
		await expect(author.getByTestId('submission-abstract')).toHaveText('Both of ours.');

		await page.reload();
		await expect(page.getByTestId('check-tick-1')).toBeChecked();
		await page.getByTestId('pass-check').click();
		await page.getByRole('button', { name: 'Pass it with items unticked?' }).click();
		await stage(paper).toBe('checked');
		await expect(page.getByTestId('check-passed')).toContainText(EDITOR.name);
		await expect(page.getByTestId('submission-open-to-volunteers')).toBeEnabled();
	});

	test('a letter survives a live update, and nobody else sees the check', async ({
		page,
		browser
	}) => {
		const paper = submit('Being read');
		await open(page, EDITOR.email, `/submission/${paper}`);
		await page.getByTestId('return-paper').click();
		await page.keyboard.type('Half a thought');
		sql(`update public.submissions set note = 'changed' where id = '${paper}'`);
		await expect(page.getByText('changed', { exact: true })).toBeVisible();
		await expect(page.getByRole('textbox', { name: 'letter to the authors' })).toContainText(
			'Half a thought'
		);

		const author = await (await browser.newContext()).newPage();
		await open(author, AUTHOR.email, `/submission/${paper}`);
		await expect(author.getByTestId('submission-stage-status')).toBeVisible();
		await expect(author.getByTestId('editor-check')).toHaveCount(0);
		await expect(author.getByTestId('correct-send')).toHaveCount(0);
	});
});
