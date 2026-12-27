/** Turn what word processors put on the clipboard into plain HTML the editor understands.
 *
 * The editor already ignores tags and styles it has no use for. This handles what it would
 * otherwise get wrong: Word writes lists as paragraphs with a typed bullet, Google Docs nests
 * lists in a way HTML doesn't allow, and comments, deleted text and images have to go.
 *
 * It reads into a document of its own that is never shown, where images don't load. */
export function cleanPasted(html: string): string {
	// Copied from an editor like this one, so there is nothing to clean.
	if (html.includes('data-pm-slice')) return html;
	const page = new DOMParser().parseFromString(html, 'text/html');
	const { body } = page;
	const all = (selector: string) => [...body.querySelectorAll<HTMLElement>(selector)];

	for (const dropped of all(
		'img, picture, svg, video, audio, iframe, object, style, script, del, s.deleted, ' +
			'.msocomanchor, .MsoCommentReference, [style*="mso-element:comment"], br.Apple-interchange-newline'
	))
		dropped.remove();

	const spaces = page.createTreeWalker(body, NodeFilter.SHOW_TEXT);
	while (spaces.nextNode())
		if (spaces.currentNode.nodeValue)
			spaces.currentNode.nodeValue = spaces.currentNode.nodeValue.replace(/\u00a0/g, ' ');

	for (const title of all('p.MsoTitle')) {
		const heading = page.createElement('h1');
		heading.append(...title.childNodes);
		title.replaceWith(heading);
	}

	rebuildWordLists(page, all('p, h1, h2, h3, h4, h5, h6'));

	// A list directly inside a list belongs to the item before it.
	for (const nested of all('ul > ul, ul > ol, ol > ul, ol > ol')) {
		const item = nested.previousElementSibling;
		if (item?.tagName === 'LI') item.append(nested);
	}

	// Tables aren't formatting here, so they read as they would when typed.
	for (const table of all('table').reverse()) {
		const rows = page.createElement('p');
		for (const row of table.querySelectorAll('tr')) {
			if (rows.hasChildNodes()) rows.append(page.createElement('br'));
			const cells = [...row.children].map((cell) =>
				(cell.textContent ?? '').replace(/\s+/g, ' ').trim()
			);
			rows.append(`| ${cells.join(' | ')} |`);
		}
		table.replaceWith(rows);
	}

	return body.innerHTML;
}

/** Word marks each paragraph of a list with its depth, as in `mso-list:l0 level2 lfo1`, and
 * writes the bullet or number into the text. */
function rebuildWordLists(page: Document, paragraphs: HTMLElement[]) {
	/** The open lists, outermost first. */
	let open: HTMLElement[] = [];
	let last: Element | undefined;
	for (const paragraph of paragraphs) {
		const depth = Number(
			/mso-list:[^;]*level(\d)/.exec(paragraph.getAttribute('style') ?? '')?.[1] ?? 0
		);
		if (depth === 0) continue;
		if (paragraph.previousElementSibling !== last) open = [];

		const marker = [...paragraph.querySelectorAll<HTMLElement>('span')].find((span) =>
			/mso-list:\s*ignore/i.test(span.getAttribute('style') ?? '')
		);
		const written = (marker?.textContent ?? '').trim();
		const tag = /^\(?[0-9a-z]+[.)]/i.test(written) ? 'ol' : 'ul';
		marker?.remove();

		const item = page.createElement('li');
		const text = page.createElement('p');
		text.append(...paragraph.childNodes);
		item.append(text);

		open = open.slice(0, depth);
		if (open.length === depth && open[depth - 1].tagName !== tag.toUpperCase()) open.pop();
		const opening = open.length < depth;
		const list = opening ? page.createElement(tag) : open[open.length - 1];
		if (opening) {
			const start = parseInt(written.replace('(', ''));
			if (start > 1) list.setAttribute('start', String(start));
			const outer = open.at(-1);
			if (outer?.lastElementChild) outer.lastElementChild.append(list);
			else paragraph.before(list);
			open.push(list);
		}
		list.append(item);
		paragraph.remove();
		last = open[0];
	}
}
