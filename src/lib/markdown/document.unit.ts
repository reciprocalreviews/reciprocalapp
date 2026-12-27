import { Fragment, type Mark, type Node } from 'prosemirror-model';
import { describe, expect, test } from 'vitest';
import { parse, schema, serialize } from './document';

const { nodes, marks } = schema;

/** Written in the style the editor writes. */
const standard = {
	review:
		'# Summary\n\nThis is **strong**, *emphasized* and `code`.\n\n- one\n- two\n  - nested\n\n1. first\n2. second\n\n> A quote\n>\n> in two parts\n\n[The paper](https://example.org "Title")\n\n---\n\n```r\nx <- 1\n\ny\n```',
	breaks: 'line one\nline two',
	'a list with paragraphs': '- one\n\n  more\n\n- two',
	'a numbered list from 3': '3. c\n4. d',
	'neighboring lists': '- a\n\n* b',
	'bold and italic': '***both* bold** and *a**b***',
	'bold beside punctuation': '**“so”**he said, **强调。**然后',
	'an address': '<https://example.org/a_b_c>',
	math: '$x_1 + p<0.05 & q>1$, snake_case',
	'escaped characters': '1\\. not a list\n\\# not a heading\n5 \\* 3 \\* 2 \\[x\\]',
	empty: ''
};

const other = {
	'other markers': '* one\n* two\n\n+ three\n\n1) four',
	underscores: '_a_ and __b__',
	'an underlined heading': 'Title\ntwo\n===\n\nSmaller\n---',
	'marked breaks': 'a  \nb\\\nc',
	'indented code': '    a\n    b',
	'a bare address': 'See https://example.org/a_b, or http://x.org.',
	table: '| a | b |\n|---|---|\n| 1 | 2 |',
	footnote: 'claim[^1]\n\n[^1]: note',
	'a reference link': '[a][1]\n\n[1]: https://x.org',
	image: '![alt](https://x.org/p.png) and wow![a](https://x.org)',
	html: '<script>alert(1)</script> <b>x</b> <!-- y --> &copy; &amp;lt;',
	strikethrough: '~~x~~',
	'a script link': '[x](javascript:alert(1))',
	unclosed: '**bold **text *a',
	'blank lines': '\n\na\n\n\n\nb\n\n',
	'windows line endings': '# a\r\n\r\nb\r\nc',
	'empty items': '-\n- b\n\n>\n\n#'
};

describe('Markdown and the editor', () => {
	test.each(Object.entries(standard))('%s: comes back identical', (_, text) => {
		expect(serialize(parse(text))).toBe(text);
	});

	test.each(Object.entries(other))('%s: keeps its meaning and settles', (_, text) => {
		const doc = parse(text);
		doc.check();
		const written = serialize(doc);
		expect(parse(written).toJSON()).toEqual(doc.toJSON());
		expect(serialize(parse(written))).toBe(written);
	});

	test.each(Object.entries({ ...standard, ...other }))(
		'%s: comes back as typed if nobody edits it',
		(_, text) => {
			expect(serialize(parse(text), text)).toBe(text);
		}
	);

	test('an edited text is rewritten, not returned as it was', () => {
		expect(serialize(parse('_new_'), '_old_')).toBe('*new*');
	});

	test('a web address is a link, whether or not anyone made it one', () => {
		const typed = nodes.doc.create(null, [
			nodes.paragraph.create(null, schema.text('See https://example.org/a_b.'))
		]);
		expect(serialize(typed)).toBe('See https://example.org/a_b.');
		expect(serialize(parse(serialize(typed)))).toBe('See <https://example.org/a_b>.');
	});

	test('formatting on the spaces around a word is dropped', () => {
		const doc = nodes.doc.create(null, [
			nodes.paragraph.create(null, [
				schema.text('a'),
				schema.text(' b ', [marks.strong.create()]),
				schema.text('c')
			])
		]);
		expect(serialize(doc)).toBe('a **b** c');
	});

	test('thousands of made-up documents survive', () => {
		let italicsLost = 0;
		for (let seed = 1; seed <= 6000; seed++) {
			const doc = plainSpaces(madeUp(seed));
			const written = serialize(doc);
			const read = plainSpaces(parse(written));
			if (read.eq(doc)) continue;
			// Bold and italics that overlap inside a word may lose the italics, and nothing else.
			italicsLost++;
			if (!withoutItalics(read).eq(withoutItalics(doc)))
				expect.fail(`seed ${seed}\n${written}\nwanted ${doc}\ngot    ${read}`);
		}
		expect(italicsLost).toBeLessThan(20);
	});
});

/** The same document without formatting on spaces and line breaks, which nobody can see. */
function plainSpaces(node: Node): Node {
	if (node.isText || node.type === nodes.code_block) return node;
	const children: Node[] = [];
	node.forEach((child) => {
		if (child.isText && !marks.code.isInSet(child.marks)) {
			for (const part of (child.text ?? '').split(/(\s+)/))
				if (part) children.push(schema.text(part, part.trim() ? child.marks : []));
		} else children.push(child.type === nodes.hard_break ? child.mark([]) : plainSpaces(child));
	});
	return node.copy(Fragment.fromArray(children));
}

function withoutItalics(node: Node): Node {
	if (node.isText) return node.mark(marks.em.removeFromSet(node.marks));
	return node.copy(Fragment.fromArray(node.children.map(withoutItalics)));
}

/** A document made of awkward pieces. The same seed always makes the same one. */
function madeUp(seed: number): Node {
	let state = seed * 2654435761;
	const random = (below: number) => {
		state = (state + 0x6d2b79f5) | 0;
		let t = Math.imul(state ^ (state >>> 15), 1 | state);
		t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
		return ((t ^ (t >>> 14)) >>> 0) % below;
	};
	const pick = <T>(options: readonly T[]) => options[random(options.length)];
	const words =
		'word|a|1.|2)|#|##|-|+|*|**|_|__|snake_case|>|<b>|<|&amp;|&|`|``|```|~~~|---|===|=|[x](y)|[|]|(|)|!|![|\\|\\*|$x_1$|“so”|强调。|é|😀|https:|mailto:|:|"|\'|{x}|\\||1|-1|.|a*b|[^1]:'
			.split('|')
			.filter((word) => word !== '');
	const markSets: readonly Mark[][] = [
		[],
		[],
		[],
		[marks.strong.create()],
		[marks.em.create()],
		[marks.strong.create(), marks.em.create()],
		[marks.code.create()],
		[marks.link.create({ href: 'https://example.org/a_(b)?c=1&d=2' })],
		[marks.link.create({ href: 'mailto:a@b.org', title: 'A "title" \\ &amp;' }), marks.em.create()]
	];
	const line = (breaks: boolean) => {
		const line: Node[] = [];
		const count = 1 + random(6);
		let last: readonly Mark[] = [];
		for (let i = 0; i < count; i++) {
			const next = pick(markSets);
			const shared = last.filter((mark) => mark.type !== marks.code && mark.isInSet(next));
			if (i > 0) {
				const gap = random(5);
				if (gap === 0 && breaks) line.push(nodes.hard_break.create(null, null, shared));
				else if (gap < 4) line.push(schema.text(' ', shared));
			}
			line.push(schema.text(pick(words), next));
			last = next;
		}
		return Fragment.fromArray(line);
	};
	const list = (depth: number) =>
		Array.from({ length: 1 + random(3) }, () => nodes.list_item.create(null, content(depth + 1)));
	const one = (depth: number): Node => {
		const kind = random(depth > 2 ? 6 : 10);
		if (kind < 3) return nodes.paragraph.create(null, line(true));
		if (kind === 3) return nodes.heading.create({ level: 1 + random(6) }, line(false));
		if (kind === 4) return nodes.horizontal_rule.create();
		if (kind === 5)
			return nodes.code_block.create(
				{ language: pick(['', 'r']) },
				schema.text(`${pick(words)}\n\n  ${pick(words)}`)
			);
		if (kind === 6) return nodes.blockquote.create(null, content(depth + 1));
		if (kind === 7) return nodes.ordered_list.create({ start: pick([0, 1, 1, 9]) }, list(depth));
		return nodes.bullet_list.create(null, list(depth));
	};
	const content = (depth: number) => Array.from({ length: 1 + random(3) }, () => one(depth));
	return nodes.doc.create(null, content(0));
}
