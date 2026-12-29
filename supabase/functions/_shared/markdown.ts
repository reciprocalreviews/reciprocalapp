import MarkdownIt, { type StateInline, type Token } from 'markdown-it';

/** What Markdown means when a person writes it: a venue's description today, and reviews,
 * messages and letters later (#59).
 *
 * The editor and the page that displays the text both read Markdown through this one setup, so
 * what someone sees while writing is what their reader gets. The site's own wording goes
 * through `marked` in Text.svelte instead, because it contains markup we wrote.
 *
 * It is standard Markdown (CommonMark) with these differences:
 * - Raw HTML, images, tables, strikethrough, footnotes and reference links are left as the
 *   characters typed. An image would load from another site and tell it who opened the page.
 * - A line break is a line break, so the rows of a typed table stay apart.
 * - Links go to the web or an email address, and nowhere else.
 * - `**“so”**he` is bold. CommonMark refuses it because of the quotation mark, which also
 *   breaks bold in languages written without spaces. */
const md = new MarkdownIt('commonmark', {
	html: false,
	breaks: true,
	linkify: true,
	xhtmlOut: false
});

md.block.ruler.disable('reference');
md.core.ruler.enable('linkify');
md.linkify.set({ fuzzyLink: false, fuzzyEmail: false, fuzzyIP: false });
md.linkify.add('ftp:', null).add('//', null);

/** Whether a link may go to this address. Control characters and spaces are ignored when
 * reading the scheme, as browsers do. */
export function isSafeLink(url: string): boolean {
	return /^(?:https?:\/\/|mailto:)./i.test(url.replace(/[\u0000- ]/g, ''));
}

md.validateLink = isSafeLink;

/** The form an address takes in a link, with unusual characters encoded. */
export const normalizeLink = (url: string) => md.normalizeLink(url);
/** The readable form of an address, as shown when it's written without any other text. */
export const normalizeLinkText = (url: string) => md.normalizeLinkText(url);

// Take the start of an image as plain characters, so the rest reads as text too.
md.inline.ruler.at('image', (state: StateInline, silent: boolean) => {
	if (!state.src.startsWith('![', state.pos)) return false;
	if (!silent) state.pending += '![';
	state.pos += 2;
	return true;
});

/** Decides where emphasis may start and stop by looking only at spaces, not at punctuation. */
class LenientInline extends md.inline.State {
	override scanDelims(start: number, canSplitWord: boolean) {
		const scanned = super.scanDelims(start, canSplitWord);
		if (!canSplitWord) return scanned;
		const before = start === 0 ? ' ' : this.src[start - 1];
		const after = this.src[start + scanned.length] ?? ' ';
		return {
			can_open: !/\s/.test(after),
			can_close: !/\s/.test(before),
			length: scanned.length
		};
	}
}
md.inline.State = LenientInline;

// A heading is one line, so a break in an underlined heading is a space.
md.core.ruler.push('heading_breaks', (state) => {
	state.tokens.forEach((token, index) => {
		if (token.type !== 'inline' || state.tokens[index - 1]?.type !== 'heading_open') return;
		for (const child of token.children ?? [])
			if (child.type === 'softbreak' || child.type === 'hardbreak') {
				child.type = 'text';
				child.tag = '';
				child.content = ' ';
			}
	});
});

md.renderer.rules.link_open = (tokens, index, options, _env, self) => {
	// The address of the page someone followed a link from could say what they were reading.
	tokens[index].attrSet('rel', 'noreferrer nofollow');
	return self.renderToken(tokens, index, options);
};

md.renderer.rules.link_close = (tokens, index) => {
	// Set by wording.ts, for an email: where the link goes, beside whatever its words claim.
	const destination: unknown = tokens[index].meta?.destination;
	return typeof destination === 'string' ? `</a> (${md.utils.escapeHtml(destination)})` : '</a>';
};

/** Read Markdown into tokens, which document.ts turns into the editor's document, and
 * wording.ts into an email. */
export function tokenize(markdown: string): Token[] {
	return md.parse(markdown, {});
}

/** Markdown as HTML that is safe to put on a page: only the markup this module writes.
 *
 * `under` is the level of the heading the text sits beneath. The text's own headings start
 * one below it, so they can't disturb the outline a screen reader navigates by. */
export function renderMarkdown(markdown: string, under: number): string {
	const tokens = tokenize(markdown);
	for (const token of tokens)
		if (token.type === 'heading_open' || token.type === 'heading_close')
			token.tag = `h${Math.min(6, Number(token.tag.slice(1)) + under)}`;
	return renderTokens(tokens);
}

/** An empty line of text, for a caller to `push` tokens onto. */
export function startInline(): StateInline {
	return new md.inline.State('', md, {}, []);
}

/** Tokens as HTML, for a caller that changed them first. */
export function renderTokens(tokens: Token[]): string {
	return md.renderer.render(tokens, md.options, {});
}
