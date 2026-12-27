import { Fragment, Mark, Schema, type Node } from 'prosemirror-model';
import type { Token } from 'markdown-it';
import { isSafeLink, normalizeLink, normalizeLinkText, tokenize } from './format';

/** Text is bold or italic when pasted if its style says so, whatever its tag: Google Docs wraps
 * everything it copies in a `<b>` that isn't bold. */
const styled = (dom: HTMLElement, property: 'font-weight' | 'font-style') =>
	dom.style.getPropertyValue(property);

/** The documents the rich text editor can hold: exactly what format.ts reads as formatting.
 *
 * `toDOM` is how the editor draws each, and `parseDOM` what it accepts from a paste. */
export const schema = new Schema({
	nodes: {
		doc: { content: 'block+' },
		paragraph: {
			content: 'inline*',
			group: 'block',
			parseDOM: [{ tag: 'p' }],
			toDOM: () => ['p', 0]
		},
		blockquote: {
			content: 'block+',
			group: 'block',
			defining: true,
			parseDOM: [{ tag: 'blockquote' }],
			toDOM: () => ['blockquote', 0]
		},
		horizontal_rule: { group: 'block', parseDOM: [{ tag: 'hr' }], toDOM: () => ['hr'] },
		heading: {
			content: 'text*',
			group: 'block',
			defining: true,
			attrs: { level: { default: 1, validate: 'number' } },
			parseDOM: [1, 2, 3, 4, 5, 6].map((level) => ({ tag: `h${level}`, attrs: { level } })),
			toDOM: (node) => [`h${node.attrs.level}`, 0]
		},
		code_block: {
			content: 'text*',
			marks: '',
			group: 'block',
			code: true,
			defining: true,
			attrs: { language: { default: '', validate: 'string' } },
			parseDOM: [{ tag: 'pre', preserveWhitespace: 'full' }],
			toDOM: () => ['pre', ['code', 0]]
		},
		ordered_list: {
			content: 'list_item+',
			group: 'block',
			attrs: { start: { default: 1, validate: 'number' } },
			parseDOM: [
				{
					tag: 'ol',
					getAttrs: (dom) => ({
						start: Math.max(0, parseInt(dom.getAttribute('start') ?? '') || 1)
					})
				}
			],
			toDOM: (node) =>
				node.attrs.start === 1 ? ['ol', 0] : ['ol', { start: String(node.attrs.start) }, 0]
		},
		bullet_list: {
			content: 'list_item+',
			group: 'block',
			parseDOM: [{ tag: 'ul' }],
			toDOM: () => ['ul', 0]
		},
		list_item: {
			content: 'block+',
			defining: true,
			parseDOM: [{ tag: 'li' }],
			toDOM: () => ['li', 0]
		},
		text: { group: 'inline' },
		hard_break: {
			inline: true,
			group: 'inline',
			selectable: false,
			linebreakReplacement: true,
			parseDOM: [{ tag: 'br' }],
			toDOM: () => ['br']
		}
	},
	// The order is the nesting order: a link goes around bold, and code is always innermost.
	marks: {
		link: {
			attrs: {
				href: { validate: 'string' },
				title: { default: null, validate: 'string|null' }
			},
			inclusive: false,
			parseDOM: [
				{
					tag: 'a[href]',
					getAttrs: (dom) => {
						const href = dom.getAttribute('href') ?? '';
						return isSafeLink(href) ? { href: normalizeLink(href.trim()), title: null } : false;
					}
				}
			],
			toDOM: (mark) => ['a', { href: mark.attrs.href, rel: 'noreferrer nofollow' }, 0]
		},
		strong: {
			parseDOM: [
				{
					tag: 'b, strong',
					getAttrs: (dom) => !/^(normal|400)$/.test(styled(dom, 'font-weight')) && null
				},
				{
					style: 'font-weight',
					getAttrs: (value) => /^(bold(er)?|[6-9]\d{2})$/.test(value) && null
				}
			],
			toDOM: () => ['strong', 0]
		},
		em: {
			parseDOM: [
				{ tag: 'i, em', getAttrs: (dom) => styled(dom, 'font-style') !== 'normal' && null },
				{ style: 'font-style=italic' }
			],
			toDOM: () => ['em', 0]
		},
		code: { code: true, parseDOM: [{ tag: 'code' }], toDOM: () => ['code', 0] }
	}
});

const { nodes, marks } = schema;

// ---- Markdown to document ----

function inlineNodes(tokens: Token[]): Node[] {
	const result: Node[] = [];
	let active: readonly Mark[] = Mark.none;
	for (const token of tokens) {
		switch (token.type) {
			case 'text':
				if (token.content) result.push(schema.text(token.content, active));
				break;
			case 'code_inline':
				if (token.content)
					result.push(schema.text(token.content, marks.code.create().addToSet(active)));
				break;
			case 'softbreak':
			case 'hardbreak':
				result.push(nodes.hard_break.create(null, null, active));
				break;
			case 'strong_open':
				active = marks.strong.create().addToSet(active);
				break;
			case 'strong_close':
				active = marks.strong.removeFromSet(active);
				break;
			case 'em_open':
				active = marks.em.create().addToSet(active);
				break;
			case 'em_close':
				active = marks.em.removeFromSet(active);
				break;
			case 'link_open':
				active = marks.link
					.create({ href: token.attrGet('href') ?? '', title: token.attrGet('title') })
					.addToSet(active);
				break;
			case 'link_close':
				active = marks.link.removeFromSet(active);
				break;
			default:
				throw new Error(`Unexpected Markdown: ${token.type}`);
		}
	}
	return result;
}

/** Read Markdown into a document. Every text has one: what isn't formatting is just text. */
export function parse(markdown: string): Node {
	// Each open block, with the children collected for it so far.
	const stack: { token: Token | undefined; children: Node[] }[] = [
		{ token: undefined, children: [] }
	];
	const add = (node: Node) => stack[stack.length - 1].children.push(node);
	/** Blocks can't be empty, so an empty quote or list item holds an empty paragraph. */
	const blocks = (children: Node[]) => (children.length ? children : [nodes.paragraph.create()]);

	for (const token of tokenize(markdown)) {
		if (token.type === 'inline') {
			for (const node of inlineNodes(token.children ?? [])) add(node);
		} else if (token.type === 'fence' || token.type === 'code_block') {
			const code = token.content.replace(/\n$/, '');
			add(
				nodes.code_block.create(
					{ language: token.info.trim() },
					code ? schema.text(code) : undefined
				)
			);
		} else if (token.type === 'hr') {
			add(nodes.horizontal_rule.create());
		} else if (token.nesting === 1) {
			stack.push({ token, children: [] });
		} else {
			const closed = stack.pop();
			if (closed?.token === undefined) throw new Error(`Unexpected Markdown: ${token.type}`);
			const { token: open, children } = closed;
			const inline = Fragment.fromArray(children);
			if (open.type === 'paragraph_open') add(nodes.paragraph.create(null, inline));
			else if (open.type === 'heading_open')
				add(nodes.heading.create({ level: Number(open.tag.slice(1)) }, inline));
			else if (open.type === 'blockquote_open')
				add(nodes.blockquote.create(null, blocks(children)));
			else if (open.type === 'list_item_open') add(nodes.list_item.create(null, blocks(children)));
			else if (open.type === 'bullet_list_open') add(nodes.bullet_list.create(null, children));
			else if (open.type === 'ordered_list_open')
				add(nodes.ordered_list.create({ start: Number(open.attrGet('start') ?? 1) }, children));
			else throw new Error(`Unexpected Markdown: ${open.type}`);
		}
	}
	return nodes.doc.create(null, blocks(stack[0].children));
}

// ---- Document to Markdown ----

/** Put a backslash before characters that would otherwise become formatting. */
function escapeText(text: string, startsLine: boolean, beforeLink: boolean): string {
	let escaped = text
		.replace(/[\\`*[\]]/g, '\\$&')
		.replace(/(?<![A-Za-z0-9])_|_(?![A-Za-z0-9])/g, '\\_')
		.replace(/<(?=[A-Za-z]|$)/g, '\\<')
		.replace(/&(?=#?[A-Za-z0-9]+;)/g, '\\&');
	if (beforeLink) escaped = escaped.replace(/!$/, '\\!');
	if (startsLine)
		escaped = escaped
			.replace(/^(?=#{1,6}(?:\s|$)|[-+](?:\s|$)|--|>|~~~|=+\s*$)/, '\\')
			.replace(/^(\d{1,9})(?=[.)](?:\s|$))/, '$1\\');
	return escaped;
}

function codeSpan(text: string): string {
	const runs = new Set((text.match(/`+/g) ?? []).map((run) => run.length));
	let length = 1;
	while (runs.has(length)) length++;
	const fence = '`'.repeat(length);
	const pad = /^`|`$/.test(text) || (/^ .* $/.test(text) && text.trim() !== '') ? ' ' : '';
	return fence + pad + text + pad + fence;
}

type Piece = { text: string; marks: readonly Mark[]; kind: 'text' | 'space' | 'break' };

/** Split a line of text into words and the spaces around them, and take formatting off a space
 * unless both its neighbors have it. `**bold **` isn't bold in Markdown. */
function pieces(parent: Node): Piece[] {
	const split: Piece[] = [];
	parent.forEach((node) => {
		if (node.type === nodes.hard_break) {
			split.push({ text: '\n', marks: [], kind: 'break' });
		} else if (marks.code.isInSet(node.marks)) {
			split.push({ text: node.text ?? '', marks: node.marks, kind: 'text' });
		} else {
			const text = (node.text ?? '').replace(/\n/g, ' ');
			const start = text.length - text.trimStart().length;
			const end = Math.max(start, text.trimEnd().length);
			if (start > 0) split.push({ text: text.slice(0, start), marks: [], kind: 'space' });
			if (end > start)
				split.push({ text: text.slice(start, end), marks: node.marks, kind: 'text' });
			if (end < text.length) split.push({ text: text.slice(end), marks: [], kind: 'space' });
		}
	});
	split.forEach((piece, index) => {
		if (piece.kind === 'text') return;
		const before = split.slice(0, index).findLast((other) => other.kind === 'text');
		const after = split.slice(index).find((other) => other.kind === 'text');
		piece.marks = (before?.marks ?? []).filter(
			(mark) => mark.type !== marks.code && mark.isInSet(after?.marks ?? [])
		);
	});
	const merged: Piece[] = [];
	for (const piece of split) {
		const last = merged.at(-1);
		if (
			last &&
			last.kind !== 'break' &&
			piece.kind !== 'break' &&
			!marks.code.isInSet(piece.marks) &&
			Mark.sameSet(last.marks, piece.marks)
		)
			merged[merged.length - 1] = {
				text: last.text + piece.text,
				marks: last.marks,
				kind: last.kind === 'text' ? 'text' : piece.kind
			};
		else merged.push(piece);
	}
	return merged;
}

/** Whether a link shows only its own address, so it can be written as `<https://…>`. */
function isBare(link: Mark, text: string) {
	return (
		link.attrs.title === null &&
		/^https?:/i.test(link.attrs.href) &&
		normalizeLinkText(link.attrs.href) === text &&
		!/[\s<>]/.test(link.attrs.href)
	);
}

function closeLink(link: Mark): string {
	const quote = (text: string) =>
		text.replace(/\\/g, '\\\\').replace(/&(?=#?[A-Za-z0-9]+;)/g, '\\&');
	const href = quote(link.attrs.href).replace(/[()]/g, '\\$&');
	const title =
		link.attrs.title === null
			? ''
			: ` "${quote(link.attrs.title)
					.replace(/"/g, '\\"')
					.replace(/\s*\n\s*/g, ' ')}"`;
	return `](${href}${title})`;
}

/** Write a line of text with `*` or `_` for italics. */
function writeInline(line: Piece[], startsBlock: boolean, italic: '*' | '_'): string {
	let out = '';
	let active: Mark[] = [];
	const symbol = (mark: Mark) => (mark.type === marks.strong ? '**' : italic);
	const close = (mark: Mark) => (mark.type === marks.link ? closeLink(mark) : symbol(mark));

	line.forEach((piece, index) => {
		const code = marks.code.isInSet(piece.marks) !== undefined;
		const wanted = piece.marks.filter((mark) => mark.type !== marks.code);
		// Close back to the first mark that ends here, then open whatever is missing.
		const ended = active.findIndex((mark) => !mark.isInSet(wanted));
		if (ended >= 0) {
			for (const mark of active.slice(ended).reverse()) out += close(mark);
			active = active.slice(0, ended);
		}
		if (piece.kind === 'break') {
			out += '\n';
			return;
		}
		const next = line[index + 1];
		const beforeLink = next !== undefined && marks.link.isInSet(next.marks) !== undefined;
		const startsLine = out === '' ? startsBlock : out.endsWith('\n');
		if (piece.kind === 'space') {
			out += piece.text;
			return;
		}

		// Marks that last longest open first, so they needn't be closed and reopened.
		const lasts = (mark: Mark) => {
			let end = index;
			while (end < line.length && mark.isInSet(line[end].marks)) end++;
			return end;
		};
		const opening = wanted
			.filter((mark) => !mark.isInSet(active))
			.sort((a, b) => lasts(b) - lasts(a));
		// Formatting opens after a space, never before one.
		const text = code || opening.length === 0 ? piece.text : piece.text.trimStart();
		out += piece.text.slice(0, piece.text.length - text.length);

		const link = opening.find((mark) => mark.type === marks.link);
		if (link && !code && lasts(link) === index + 1 && isBare(link, text)) {
			const around = opening.filter((mark) => mark !== link);
			for (const mark of around) out += symbol(mark);
			active.push(...around);
			out += `<${link.attrs.href}>`;
			return;
		}
		for (const mark of opening) out += mark.type === marks.link ? '[' : symbol(mark);
		active.push(...opening);
		out += code ? codeSpan(text) : escapeText(text, startsLine && opening.length === 0, beforeLink);
	});
	for (const mark of active.reverse()) out += close(mark);
	// A heading may end in `#`s that aren't part of it.
	return startsBlock ? out : out.replace(/(^|\s)(#+)$/, '$1\\$2');
}

const sameLine = (a: Piece[], b: Piece[]) =>
	a.length === b.length &&
	a.every(
		(piece, index) =>
			piece.text === b[index].text &&
			(piece.kind !== 'text' || Mark.sameSet(piece.marks, b[index].marks))
	);

/** Write the text of a paragraph or heading.
 *
 * Bold and italics that overlap partway through a word can't always be written in Markdown: the
 * asterisks run together. So when both are present, check that the result reads back the same.
 * Failing that, give up the italics where they overlap, then all of them, rather than show
 * someone stray asterisks. The words themselves are never changed. */
function inline(parent: Node, startsBlock: boolean): string {
	const line = pieces(parent);
	const has = (mark: 'strong' | 'em') =>
		line.some((piece) => marks[mark].isInSet(piece.marks) !== undefined);
	if (!has('strong') || !has('em')) return writeInline(line, startsBlock, '*');

	const overlaps = (piece: Piece) => marks.strong.isInSet(piece.marks) !== undefined;
	const without = (drop: (piece: Piece) => boolean) =>
		line.map((piece) =>
			drop(piece) ? { ...piece, marks: marks.em.removeFromSet(piece.marks) } : piece
		);
	for (const attempt of [line, without(overlaps)])
		for (const italic of ['*', '_'] as const) {
			const written = writeInline(attempt, startsBlock, italic);
			const read = parse(startsBlock ? written : `# ${written}`).firstChild;
			if (read && sameLine(pieces(read), attempt)) return written;
		}
	return writeInline(
		without(() => true),
		startsBlock,
		'*'
	);
}

/** Whether a list can be written without blank lines between its items. */
function isTight(list: Node): boolean {
	return list.children.every((item) =>
		item.children.every((block, index) => {
			if (block.type === nodes.paragraph) return index === 0;
			if (block.type !== nodes.bullet_list && block.type !== nodes.ordered_list) return false;
			// Only a list that starts at 1, with something in it, can follow a line of text.
			const follows =
				(block.type === nodes.bullet_list || block.attrs.start === 1) &&
				block.firstChild?.textContent !== '';
			return follows && isTight(block);
		})
	);
}

const indent = (text: string, first: string, rest: string) =>
	text
		.split('\n')
		.map((line, index) => (index === 0 ? first + line : line ? rest + line : rest.trimEnd()))
		.join('\n');

function block(node: Node, parent: Node, repeats: boolean): string {
	switch (node.type) {
		case nodes.paragraph:
			return inline(node, true);
		case nodes.heading:
			return `${'#'.repeat(node.attrs.level)} ${inline(node, false)}`;
		case nodes.horizontal_rule:
			// `- ---` would be one long rule rather than a rule in a list.
			return parent.type === nodes.list_item ? '___' : '---';
		case nodes.code_block: {
			const longest = Math.max(2, ...(node.textContent.match(/`+/g) ?? []).map((r) => r.length));
			const fence = '`'.repeat(longest + 1);
			return `${fence}${node.attrs.language}\n${node.textContent}${node.textContent ? '\n' : ''}${fence}`;
		}
		case nodes.blockquote:
			return indent(blocks(node, false), '> ', '> ');
		default: {
			// Two lists in a row need different markers, or they would read as one.
			const tight = isTight(node);
			return node.children
				.map((item, index) => {
					const marker =
						node.type === nodes.bullet_list
							? repeats
								? '* '
								: '- '
							: `${node.attrs.start + index}${repeats ? ')' : '.'} `;
					return indent(blocks(item, tight), marker, ' '.repeat(marker.length)).trimEnd();
				})
				.join(tight ? '\n' : '\n\n');
		}
	}
}

function blocks(parent: Node, tight: boolean): string {
	let repeats = false;
	const written: string[] = [];
	parent.children.forEach((node, index) => {
		const previous = parent.children[index - 1];
		repeats = previous?.type === node.type && !repeats;
		const text = block(node, parent, repeats);
		// Markdown has no empty paragraphs.
		if (text !== '') written.push(text);
	});
	return written.join(tight ? '\n' : '\n\n');
}

/** Write a document as Markdown, always in the same style.
 *
 * Given the Markdown it was read from, a document nobody has changed comes back exactly as it
 * was typed, so looking at a text in the rich text mode never rewrites it. */
export function serialize(doc: Node, original?: string): string {
	if (original !== undefined && parse(original).eq(doc)) return original;
	return blocks(doc, false);
}
