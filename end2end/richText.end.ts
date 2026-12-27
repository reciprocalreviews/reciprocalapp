import { expect, test, type Page } from '@playwright/test';
import { login } from '../src/routes/login';
import { SEED, sql } from './test-utils';

const description = () => sql(`select description from public.venues where id = '${SEED.venue}';`);
const describe = (text: string) =>
	sql(
		`update public.venues set description = array_to_string(array[${text
			.split('\n')
			.map((line) => `'${line.replace(/'/g, "''")}'`)
			.join(',')}], chr(10)) where id = '${SEED.venue}';`
	);

/** The rich text area itself, not the plain box that stands in for it while it loads. */
const editor = (page: Page) =>
	page.getByRole('textbox', { name: 'Description' }).and(page.locator('[contenteditable]'));
const markdown = (page: Page) => page.getByTestId('venue-description');

let original: string;
test.beforeAll(() => {
	original = description();
});
test.afterAll(() => {
	describe(original);
});

/** Open the description's editor from the keyboard. */
async function open(page: Page) {
	await page.goto(`/venue/${SEED.venuePath}`);
	await page.waitForLoadState('networkidle');
	await page.getByTestId('venue-description-edit').focus();
	await page.keyboard.press('Enter');
}

/** Paste as a browser would, with both kinds of content on the clipboard. */
async function paste(page: Page, html: string, text = '') {
	await editor(page).evaluate(
		(element, [html, text]) => {
			const clipboardData = new DataTransfer();
			clipboardData.setData('text/html', html);
			clipboardData.setData('text/plain', text);
			element.dispatchEvent(
				new ClipboardEvent('paste', { clipboardData, bubbles: true, cancelable: true })
			);
		},
		[html, text]
	);
}

const mod = process.platform === 'darwin' ? 'Meta' : 'Control';

test('a formatted text can be written with only a keyboard', async ({ page, context }) => {
	describe('');
	await login(SEED.scholars.editor.email, page, context);
	await open(page);
	const text = editor(page);
	await expect(text).toBeFocused();
	const { keyboard } = page;

	// Formatting as it's typed, and with shortcuts.
	await keyboard.type('# Scope');
	await keyboard.press('Enter');
	await keyboard.type('We publish ');
	await keyboard.press(`${mod}+b`);
	await keyboard.type('careful');
	await keyboard.press(`${mod}+b`);
	await keyboard.type(' work with ');
	await keyboard.press(`${mod}+e`);
	await keyboard.type('code');
	await keyboard.press(`${mod}+e`);
	await keyboard.type('.');
	await keyboard.press('Enter');
	await keyboard.type('- one');
	await keyboard.press('Enter');
	await keyboard.type('two');
	await keyboard.press('Enter');
	await keyboard.press('Enter');

	// The toolbar, reached and left without a mouse.
	await keyboard.press('Alt+F10');
	await expect(page.getByRole('button', { name: 'Bold', exact: true })).toBeFocused();
	for (let i = 0; i < 6; i++) await keyboard.press('ArrowRight');
	const quote = page.getByRole('button', { name: 'Quote', exact: true });
	await expect(quote).toBeFocused();
	await expect(quote).toHaveAttribute('aria-pressed', 'false');
	await keyboard.press('Enter');
	await expect(text).toBeFocused();
	await expect(quote).toHaveAttribute('aria-pressed', 'true');
	await keyboard.type('Be kind. See ');

	// A link.
	await keyboard.press(`${mod}+k`);
	await expect(page.getByTestId('venue-description-address')).toBeFocused();
	await keyboard.type('nowhere');
	await keyboard.press('Enter');
	await expect(page.getByRole('alert').filter({ hasText: 'website or an email' })).toBeVisible();
	await keyboard.press(`${mod}+a`);
	await keyboard.type('example.org/policy');
	await keyboard.press('Enter');
	await expect(text).toBeFocused();
	await keyboard.type(' first.');

	const written =
		'# Scope\n\nWe publish **careful** work with `code`.\n\n- one\n- two\n\n> Be kind. See <https://example.org/policy> first.';

	// Tab goes on to the next control rather than typing one, and Shift+Tab to the toolbar.
	await keyboard.press('Tab');
	await expect(text).not.toBeFocused();
	await keyboard.press('Shift+Tab');
	await expect(text).toBeFocused();
	await keyboard.press('Shift+Tab');
	await expect(quote).toBeFocused();
	await keyboard.press('Escape');
	await expect(text).toBeFocused();

	// To Markdown and back.
	await page.getByRole('radio', { name: 'Rich text' }).focus();
	await keyboard.press('ArrowRight');
	await expect(markdown(page)).toHaveValue(written);
	await markdown(page).focus();
	await keyboard.press(`${mod}+End`);
	await keyboard.press(`${mod}+ArrowDown`);
	await keyboard.type('\n\n![logo](https://images.example/logo.png)');
	await page.getByRole('radio', { name: 'Markdown' }).focus();
	await keyboard.press('ArrowLeft');
	await expect(text.locator('blockquote a')).toHaveText('https://example.org/policy');
	await expect(text).toContainText('![logo](https://images.example/logo.png)');

	await page.getByTestId('venue-description-save').focus();
	await keyboard.press('Enter');
	await expect(page.getByTestId('venue-description-edit')).toBeFocused();
	// Looking at it in rich text didn't rewrite what was typed.
	expect(description()).toBe(`${written}\n\n![logo](https://images.example/logo.png)`);

	const main = page.getByRole('main');
	await expect(main.getByRole('heading', { level: 2, name: 'Scope' })).toBeVisible();
	await expect(main.locator('blockquote')).toContainText('Be kind.');
	await expect(main.locator('li', { hasText: /^two$/ })).toBeVisible();
});

test('pasting keeps the formatting and drops the rest', async ({ page, context }) => {
	describe('');
	const elsewhere: string[] = [];
	const errors: string[] = [];
	page.on('pageerror', (error) => errors.push(String(error.stack)));
	page.on('request', (request) => {
		if (request.url().includes('.example')) elsewhere.push(request.url());
	});
	await login(SEED.scholars.editor.email, page, context);
	await open(page);
	await expect(editor(page)).toBeFocused();

	const item = (level: number, mark: string, words: string) =>
		`<p class=MsoListParagraph style='margin-left:.5in;mso-list:l0 level${level} lfo1'><![if !supportLists]><span style='mso-list:Ignore'>${mark}<span style='font:7.0pt "Times New Roman"'>&nbsp;&nbsp; </span></span><![endif]>${words}<o:p></o:p></p>`;
	await paste(
		page,
		`<html xmlns:o="urn:schemas-microsoft-com:office:office"><head><style>p{color:red}</style></head><body><!--StartFragment-->
<p class=MsoTitle>Report<o:p></o:p></p>
<p class=MsoNormal style='color:red;font-family:Papyrus'>Some <b>bold</b>&nbsp;and <i>italic</i><a class=msocomanchor href="#_msocom_1">[A1]</a> <del>gone</del><a href="https://link.example/a">link</a> <a href="javascript:alert(1)">bad</a><img src="https://images.example/a.png"></p>
${item(1, '·', 'one')}${item(2, 'o', 'inner')}${item(1, '·', 'two')}
<p class=MsoNormal>Then</p>
${item(1, '3.', 'three')}${item(1, '4.', 'four')}
<table><tr><td><p>a</p></td><td><p>b</p></td></tr><tr><td><p>1</p></td><td><p>2</p></td></tr></table>
<!--EndFragment--></body></html>`
	);
	expect(errors).toEqual([]);
	await page.getByTestId('venue-description-markdown').check();
	await expect(markdown(page)).toHaveValue(
		'# Report\n\nSome **bold** and *italic* [link](https://link.example/a) bad\n\n- one\n  - inner\n- two\n\nThen\n\n3. three\n4. four\n\n| a | b |\n| 1 | 2 |'
	);

	// Google Docs: everything in a <b> that isn't bold, and lists directly inside lists.
	await markdown(page).fill('');
	await page.getByTestId('venue-description-rich').check();
	await editor(page).click();
	await paste(
		page,
		`<meta charset="utf-8"><b style="font-weight:normal;" id="docs-internal-guid-1"><h2><span style="font-weight:400">Aims</span></h2><p><span style="font-weight:400;">Plain </span><span style="font-weight:700;">bold</span><span style="font-style:italic;font-weight:400"> leaning</span></p><ul><li style="font-weight:400"><p><span style="font-weight:400">one</span></p></li><ul><li><p><span>inner</span></p></li></ul><li><p><span>two</span></p></li></ul></b>`
	);
	await page.getByTestId('venue-description-markdown').check();
	await expect(markdown(page)).toHaveValue(
		'## Aims\n\nPlain **bold** *leaning*\n\n- one\n  - inner\n- two'
	);
	expect(elsewhere).toEqual([]);
	await page.getByTestId('venue-description-rich').check();
});

test('a live update does not disturb what someone is writing, and cancel drops it', async ({
	page,
	context
}) => {
	let arrived = false;
	page.on('websocket', (socket) =>
		socket.on('framereceived', ({ payload }) => {
			if (String(payload).includes('Someone else changed it.')) arrived = true;
		})
	);
	describe('Before.');
	await login(SEED.scholars.editor.email, page, context);
	await open(page);
	await expect(editor(page)).toBeFocused();
	await page.keyboard.type(' Mine.');
	await expect(editor(page)).toHaveText('Before. Mine.');
	// Again until it gets through: the page may still be subscribing.
	await expect(async () => {
		describe('Someone else changed it.');
		await page.waitForTimeout(500);
		expect(arrived).toBe(true);
	}).toPass({ timeout: 20_000 });
	// Long enough for the page to load its data again.
	await page.waitForTimeout(1500);
	await expect(editor(page)).toContainText('Mine.');

	const cancel = page.getByTestId('venue-description-cancel');
	await cancel.click();
	await expect(cancel).toHaveText('Discard your changes?');
	await cancel.click();
	await expect(page.getByTestId('venue-description-edit')).toBeFocused();
	// The page had the update all along.
	await expect(page.getByRole('main').getByText('Someone else changed it.')).toBeVisible();
	expect(description()).toBe('Someone else changed it.');
});

test('the editor loads only when writing starts, and Markdown works without it', async ({
	page,
	context
}) => {
	describe('Before.');
	let asked = 0;
	await login(SEED.scholars.editor.email, page, context);
	await page.route('**/*.js', async (route) => {
		const response = await route.fetch();
		const body = await response.text();
		// Only the editor's own code has this in it.
		if (!body.includes('ProseMirror-selectednode')) return route.fulfill({ response, body });
		asked++;
		return route.abort();
	});
	await page.goto(`/venue/${SEED.venuePath}`);
	await page.waitForLoadState('networkidle');
	expect(asked).toBe(0);

	await page.getByTestId('venue-description-edit').click();
	await expect(page.getByText("The rich text editor didn't load")).toBeVisible();
	expect(asked).toBeGreaterThan(0);
	await markdown(page).fill('Written **without** it.');
	await page.getByTestId('venue-description-save').click();
	await expect(page.getByTestId('venue-description-edit')).toBeVisible();
	expect(description()).toBe('Written **without** it.');
});
