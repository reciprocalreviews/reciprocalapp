import {
	baseKeymap,
	chainCommands,
	exitCode,
	lift,
	setBlockType,
	toggleMark,
	wrapIn
} from 'prosemirror-commands';
import { history, redo, undo } from 'prosemirror-history';
import {
	InputRule,
	inputRules,
	textblockTypeInputRule,
	undoInputRule,
	wrappingInputRule
} from 'prosemirror-inputrules';
import { keymap } from 'prosemirror-keymap';
import type { Mark, MarkType, Node, NodeType } from 'prosemirror-model';
import { liftListItem, sinkListItem, splitListItem, wrapInList } from 'prosemirror-schema-list';
import { EditorState, Selection, TextSelection, type Command } from 'prosemirror-state';
import { EditorView } from 'prosemirror-view';
import 'prosemirror-view/style/prosemirror.css';
import { parse, schema, serialize } from './document';
import { isSafeLink, normalizeLink } from './format';
import { cleanPasted } from './paste';
import type { ToolName, ToolStates } from './tools';

const { nodes, marks } = schema;

/** The nearest list the selection is in. */
function listAround(state: EditorState): { node: Node; pos: number } | undefined {
	const { $from } = state.selection;
	for (let depth = $from.depth; depth > 0; depth--) {
		const node = $from.node(depth);
		if (node.type === nodes.bullet_list || node.type === nodes.ordered_list)
			return { node, pos: $from.before(depth) };
	}
	return undefined;
}

function isInside(state: EditorState, type: NodeType): boolean {
	const { $from } = state.selection;
	for (let depth = $from.depth; depth > 0; depth--)
		if ($from.node(depth).type === type) return true;
	return false;
}

/** Start a list, stop one, or change its kind. */
function toggleList(type: NodeType): Command {
	return (state, dispatch, view) => {
		const list = listAround(state);
		if (list === undefined) return wrapInList(type)(state, dispatch);
		if (list.node.type === type) return liftListItem(nodes.list_item)(state, dispatch, view);
		dispatch?.(state.tr.setNodeMarkup(list.pos, type));
		return true;
	};
}

/** Make a heading, or a paragraph again. A heading is one line, so its breaks become spaces. */
function toggleHeading(level: number): Command {
	return (state, dispatch, view) => {
		const { parent } = state.selection.$from;
		if (parent.type === nodes.heading && parent.attrs.level === level)
			return setBlockType(nodes.paragraph)(state, dispatch, view);
		if (!setBlockType(nodes.heading, { level })(state)) return false;
		if (dispatch) {
			const { from, to } = state.selection;
			const breaks: number[] = [];
			state.doc.nodesBetween(from, to, (block, start) => {
				if (block.isTextblock)
					block.forEach((child, offset) => {
						if (child.type === nodes.hard_break) breaks.push(start + 1 + offset);
					});
			});
			const tr = state.tr;
			for (const position of breaks) tr.replaceWith(position, position + 1, schema.text(' '));
			dispatch(tr.setBlockType(tr.selection.from, tr.selection.to, nodes.heading, { level }));
		}
		return true;
	};
}

const toggleCodeBlock: Command = (state, dispatch, view) =>
	setBlockType(
		state.selection.$from.parent.type === nodes.code_block ? nodes.paragraph : nodes.code_block
	)(state, dispatch, view);

const toggleQuote: Command = (state, dispatch, view) =>
	isInside(state, nodes.blockquote)
		? lift(state, dispatch, view)
		: wrapIn(nodes.blockquote)(state, dispatch, view);

const breakLine: Command = (state, dispatch) => {
	const { $from, $to } = state.selection;
	if (!$from.sameParent($to) || $from.parent.type !== nodes.paragraph) return false;
	dispatch?.(state.tr.replaceSelectionWith(nodes.hard_break.create()).scrollIntoView());
	return true;
};

const COMMANDS: Record<Exclude<ToolName, 'link'>, Command> = {
	bold: toggleMark(marks.strong),
	italic: toggleMark(marks.em),
	code: toggleMark(marks.code),
	heading: toggleHeading(1),
	subheading: toggleHeading(2),
	bullets: toggleList(nodes.bullet_list),
	numbers: toggleList(nodes.ordered_list),
	quote: toggleQuote,
	codeBlock: toggleCodeBlock,
	indent: sinkListItem(nodes.list_item),
	outdent: liftListItem(nodes.list_item),
	undo,
	redo
};

function hasMark(state: EditorState, type: MarkType): boolean {
	const { from, to, empty, $from } = state.selection;
	return empty
		? type.isInSet(state.storedMarks ?? $from.marks()) !== undefined
		: state.doc.rangeHasMark(from, to, type);
}

/** The link the selection is in, and how far it reaches. */
function linkAround(state: EditorState): { mark: Mark; from: number; to: number } | undefined {
	const { $from } = state.selection;
	const { parent } = $from;
	const linkAt = (index: number) =>
		index >= 0 && index < parent.childCount
			? marks.link.isInSet(parent.child(index).marks)
			: undefined;
	let first = $from.index();
	// At the end of a link, the text before the cursor is what counts.
	let mark = linkAt(first);
	if (mark === undefined && $from.textOffset === 0) mark = linkAt(--first);
	if (mark === undefined) return undefined;
	let last = first;
	while (linkAt(first - 1)?.eq(mark)) first--;
	while (linkAt(last + 1)?.eq(mark)) last++;
	let from = $from.start();
	for (let index = 0; index < first; index++) from += parent.child(index).nodeSize;
	let to = from;
	for (let index = first; index <= last; index++) to += parent.child(index).nodeSize;
	return { mark, from, to };
}

function toolStates(state: EditorState): ToolStates {
	const { parent } = state.selection.$from;
	const list = listAround(state)?.node.type;
	const on: Partial<Record<ToolName, boolean>> = {
		bold: hasMark(state, marks.strong),
		italic: hasMark(state, marks.em),
		code: hasMark(state, marks.code),
		link: linkAround(state) !== undefined,
		heading: parent.type === nodes.heading && parent.attrs.level === 1,
		subheading: parent.type === nodes.heading && parent.attrs.level === 2,
		bullets: list === nodes.bullet_list,
		numbers: list === nodes.ordered_list,
		quote: isInside(state, nodes.blockquote),
		codeBlock: parent.type === nodes.code_block
	};
	const can = (name: keyof typeof COMMANDS) => on[name] === true || COMMANDS[name](state);
	return {
		bold: { on: on.bold, can: can('bold') },
		italic: { on: on.italic, can: can('italic') },
		code: { on: on.code, can: can('code') },
		link: { on: on.link, can: parent.type !== nodes.code_block },
		heading: { on: on.heading, can: can('heading') },
		subheading: { on: on.subheading, can: can('subheading') },
		bullets: { on: on.bullets, can: can('bullets') },
		numbers: { on: on.numbers, can: can('numbers') },
		quote: { on: on.quote, can: can('quote') },
		codeBlock: { on: on.codeBlock, can: can('codeBlock') },
		indent: { can: can('indent') },
		outdent: { can: can('outdent') },
		undo: { can: can('undo') },
		redo: { can: can('redo') }
	};
}

/** Formatting that appears as it's typed, as in other editors. Backspace takes it back. */
const typing = inputRules({
	rules: [
		textblockTypeInputRule(/^(#{1,6})\s$/, nodes.heading, (match) => ({ level: match[1].length })),
		wrappingInputRule(/^\s*[-*+]\s$/, nodes.bullet_list),
		wrappingInputRule(
			/^(\d{1,9})[.)]\s$/,
			nodes.ordered_list,
			(match) => ({ start: Number(match[1]) }),
			(match, node) => node.childCount + node.attrs.start === Number(match[1])
		),
		wrappingInputRule(/^\s*>\s$/, nodes.blockquote),
		textblockTypeInputRule(/^```$/, nodes.code_block),
		new InputRule(/^---$/, (state, _match, start, end) => {
			const $start = state.doc.resolve(start);
			const { parent } = $start;
			if (parent.type !== nodes.paragraph) return null;
			const after = parent.content.cut(end - $start.start());
			const tr = state.tr.replaceWith($start.before(), $start.after(), [
				nodes.horizontal_rule.create(),
				nodes.paragraph.create(null, after)
			]);
			return tr.setSelection(TextSelection.create(tr.doc, $start.before() + 2));
		}),
		// A web address becomes a link once a space follows it.
		new InputRule(
			/(https?:\/\/[^\s<>]*[^\s<>.,;:!?'")\]}])([.,;:!?'")\]}]*)\s$/i,
			(state, match, start, end) => {
				const [, address, after] = match;
				if (state.doc.rangeHasMark(start, end, marks.link)) return null;
				const tr = state.tr.insertText(' ', end);
				return tr
					.addMark(
						start,
						end - after.length,
						marks.link.create({ href: normalizeLink(address), title: null })
					)
					.removeStoredMark(marks.link);
			}
		)
	]
});

export interface EditorOptions {
	markdown: string;
	/** The level of the heading the text will sit beneath, so that it looks here as it will there */
	under: number;
	/** Name and describe the text area to a screen reader */
	attributes: Record<string, string>;
	/** The text changed. Called with the new Markdown. */
	onchange: (markdown: string) => void;
	/** The selection or text changed, so the toolbar may look different */
	ontools: (tools: ToolStates) => void;
	/** Someone asked for the toolbar, or to make a link, from the keyboard */
	ontoolbar: () => void;
	onlink: () => void;
}

/** The rich text half of RichTextField.svelte. Loaded only when someone starts writing. */
export class RichTextEditor {
	readonly #view: EditorView;
	readonly #options: EditorOptions;
	/** The Markdown last loaded and the document it became, so that it can be given back as it was
	 * if the text is changed and then changed back. */
	#original: { markdown: string; doc: Node };

	constructor(mount: HTMLElement, options: EditorOptions) {
		this.#options = options;
		const doc = parse(options.markdown);
		this.#original = { markdown: options.markdown, doc };
		this.#view = new EditorView(mount, {
			state: this.#state(doc),
			attributes: {
				role: 'textbox',
				'aria-multiline': 'true',
				class: 'prose',
				...options.attributes
			},
			transformPastedHTML: cleanPasted,
			nodeViews: {
				heading: (node) => {
					const dom = document.createElement(`h${Math.min(6, node.attrs.level + options.under)}`);
					return { dom, contentDOM: dom };
				}
			},
			dispatchTransaction: (transaction) => {
				this.#view.updateState(this.#view.state.apply(transaction));
				options.ontools(toolStates(this.#view.state));
				if (transaction.docChanged) options.onchange(this.markdown);
			}
		});
		options.ontools(toolStates(this.#view.state));
	}

	#state(doc: Node): EditorState {
		return EditorState.create({
			doc,
			plugins: [
				typing,
				keymap({
					'Mod-b': COMMANDS.bold,
					'Mod-i': COMMANDS.italic,
					'Mod-e': COMMANDS.code,
					'Mod-k': () => (this.#options.onlink(), true),
					'Mod-Alt-1': COMMANDS.heading,
					'Mod-Alt-2': COMMANDS.subheading,
					'Mod-Shift-7': COMMANDS.numbers,
					'Mod-Shift-8': COMMANDS.bullets,
					'Mod-Shift-9': COMMANDS.quote,
					'Mod-]': COMMANDS.indent,
					'Mod-[': COMMANDS.outdent,
					'Mod-z': undo,
					'Mod-Shift-z': redo,
					'Mod-y': redo,
					'Alt-F10': () => (this.#options.ontoolbar(), true),
					Backspace: undoInputRule,
					Enter: splitListItem(nodes.list_item),
					'Shift-Enter': chainCommands(exitCode, breakLine)
				}),
				// Tab is left alone, so that it always moves on to the next control.
				keymap(baseKeymap),
				history()
			]
		});
	}

	get markdown(): string {
		const { doc } = this.#view.state;
		return doc.eq(this.#original.doc) ? this.#original.markdown : serialize(doc);
	}

	/** Replace everything, as when a form is cleared. Undo starts over. */
	load(markdown: string) {
		const doc = parse(markdown);
		this.#original = { markdown, doc };
		this.#view.updateState(this.#state(doc));
		this.#options.ontools(toolStates(this.#view.state));
	}

	focus() {
		this.#view.focus();
	}

	/** Start writing after what's there, which may have been typed while this loaded. */
	focusEnd() {
		const { state } = this.#view;
		this.#view.dispatch(state.tr.setSelection(Selection.atEnd(state.doc)));
		this.#view.focus();
	}

	/** Type this where the cursor is. */
	insert(text: string) {
		this.#view.dispatch(this.#view.state.tr.insertText(text).scrollIntoView());
	}

	run(tool: Exclude<ToolName, 'link'>) {
		COMMANDS[tool](this.#view.state, this.#view.dispatch, this.#view);
	}

	/** The address of the link the selection is in. */
	get address(): string | undefined {
		return linkAround(this.#view.state)?.mark.attrs.href;
	}

	/** Link the selection, or the link it's in, to an address. With nothing selected, the address
	 * is also the text. */
	link(address: string) {
		if (!isSafeLink(address)) return;
		const { state } = this.#view;
		const link = marks.link.create({ href: normalizeLink(address), title: null });
		const existing = linkAround(state);
		const { from, to } = existing ?? state.selection;
		const tr = state.tr;
		if (from === to) tr.insert(from, schema.text(address, link.addToSet(state.storedMarks ?? [])));
		else tr.removeMark(from, to, marks.link).addMark(from, to, link);
		const end = from === to ? from + address.length : to;
		this.#view.dispatch(
			tr
				.setSelection(TextSelection.create(tr.doc, end))
				.removeStoredMark(marks.link)
				.scrollIntoView()
		);
	}

	unlink() {
		const existing = linkAround(this.#view.state);
		if (existing)
			this.#view.dispatch(this.#view.state.tr.removeMark(existing.from, existing.to, marks.link));
	}

	destroy() {
		this.#view.destroy();
	}
}
