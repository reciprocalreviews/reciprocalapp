import type { Token } from 'markdown-it';
import { paragraphsToHtml } from './emailShell.ts';
import { renderTokens, startInline, tokenize } from './markdown.ts';
import {
	DEFAULT_ORIGIN,
	defangURLs,
	isFixed,
	renderEmail,
	VenueEmails,
	venueEmailFor,
	type EmailContext,
	type EmailType,
	type VenueEmail,
	type Wording
} from './templates.ts';

/**
 * Emails a venue worded itself (#59, #295). The venue writes a subject and a Markdown message with
 * names such as `{paper}` where values go; the paragraphs `isFixed` keeps stay in our words.
 *
 * The app uses this to preview what `resend` will send, so the two can't disagree.
 */

/** Inline, because many mail clients ignore a stylesheet. */
const STYLES: Record<string, string> = {
	p: 'margin: 0 0 16px 0;',
	h1: 'margin: 0 0 12px 0; font-size: 20px; line-height: 1.3;',
	h2: 'margin: 0 0 12px 0; font-size: 17px; line-height: 1.3;',
	h3: 'margin: 0 0 12px 0; font-size: 15px; line-height: 1.3;',
	ul: 'margin: 0 0 16px 0; padding-left: 24px;',
	ol: 'margin: 0 0 16px 0; padding-left: 24px;',
	li: 'margin: 0 0 6px 0;',
	blockquote: 'margin: 0 0 16px 0; padding-left: 12px; border-left: 3px solid #cccccc;',
	pre: 'margin: 0 0 16px 0; white-space: pre-wrap;'
};

/** Where a link goes, as its reader should see it: the site, or the address it writes to. */
function destination(href: string): string {
	try {
		const url = new URL(href);
		return url.protocol === 'mailto:' ? decodeURIComponent(url.pathname) : url.host;
	} catch {
		return href;
	}
}

/** An address, and nothing that could add a subject or another recipient to a mailto link. */
const ADDRESS = /^[^\s@<>"'?&%,;:]+@[^\s@<>"'?&%,;:]+$/;
/** A venue's path, as formatVolunteerDigest checks it. */
const PATH = /^[A-Za-z0-9-]+$/;

/** Marks a link that a name made, rather than one somebody typed. */
const NAME = 'name';

/** Each name in this text that links somewhere, as a link, and the rest of the text around it. */
function linkNames(token: Token, linked: (name: string) => string | undefined): Token[] {
	const line = startInline();
	for (const text of token.content.split(/(\{[^{}\n]*\})/)) {
		const href = /^\{.*\}$/.test(text) ? linked(text.slice(1, -1)) : undefined;
		if (href !== undefined) {
			const open = line.push('link_open', 'a', 1);
			open.attrSet('href', href);
			open.markup = NAME;
		}
		line.push('text', '', 0).content = text;
		if (href !== undefined) line.push('link_close', 'a', -1);
	}
	return line.tokens;
}

function render(
	markdown: string,
	value: (name: string) => string | undefined,
	linked: (name: string) => string | undefined
): string {
	const fill = (text: string) =>
		// Defanged like any argument, so that a title can't become a link in a mail client that
		// makes its own.
		text.replace(/\{([^{}\n]*)\}/g, (written, name) => {
			const filled = value(name);
			return filled === undefined ? written : defangURLs(filled);
		});

	const tokens = tokenize(markdown);
	for (const token of tokens) {
		const style = STYLES[token.tag];
		if (style && token.nesting === 1) token.attrSet('style', style);
		if (token.type === 'fence' || token.type === 'code_block') token.content = fill(token.content);
		if (!token.children) continue;

		// Values go in after the Markdown is read, so a title with an asterisk or an address in it
		// is only ever text.
		const links: { href: string; bare: boolean }[] = [];
		let inLink = 0;
		token.children = token.children.flatMap((child) => {
			inLink += child.type === 'link_open' ? 1 : child.type === 'link_close' ? -1 : 0;
			return child.type === 'text' && inLink === 0 ? linkNames(child, linked) : [child];
		});
		for (const child of token.children) {
			if (child.type === 'text' || child.type === 'code_inline')
				child.content = fill(child.content);
			else if (child.type === 'link_open')
				links.push({
					href: String(child.attrGet('href') ?? ''),
					// A name's link is ours, and goes where the email always did.
					bare: child.info === 'auto' || child.markup === 'linkify' || child.markup === NAME
				});
			else if (child.type === 'link_close') {
				const link = links.pop();
				// The words of a link can say anything, so say where it goes.
				if (link && !link.bare) child.meta = { destination: destination(link.href) };
			}
		}
	}
	return renderTokens(tokens);
}

/** An email in a venue's own wording: its subject, and its message as HTML for renderBrandedEmail. */
export function renderWording(
	event: EmailType,
	args: string[],
	wording: Wording,
	origin: string = DEFAULT_ORIGIN,
	context: EmailContext = {}
): { subject: string; bodyHtml: string } {
	const template = venueEmailFor(event);
	if (template === undefined) throw new Error(`${event} can't be reworded`);
	const { names, links = {}, keep = {} }: VenueEmail = VenueEmails[template];
	const value = (name: string): string | undefined => {
		const index = names.indexOf(name);
		if (index !== -1) return args[index];
		return name === 'venue' ? context.venue?.trim() || 'the venue' : undefined;
	};
	const linked = (name: string): string | undefined => {
		if (!Object.hasOwn(links, name)) return undefined;
		const { to, arg } = links[name];
		const target = args[arg - 1] ?? '';
		if (to === 'mail') return ADDRESS.test(target) ? `mailto:${target}` : undefined;
		return PATH.test(target) ? `${origin.replace(/\/+$/, '')}/venue/${target}` : undefined;
	};
	const ours = (choose: (paragraphs: string[]) => string[]) => {
		const { message } = renderEmail(event, args, origin, context, choose);
		return message === '' ? [] : [paragraphsToHtml(message)];
	};
	/** Where the venue's message goes: in place of the first paragraph it can reword. */
	const start = (paragraphs: string[]) => {
		const first = paragraphs.findIndex((paragraph) => !isFixed(event, paragraph));
		return first === -1 ? paragraphs.length : first;
	};
	const missing = Object.keys(keep)
		.filter((name) => !wording.body.includes(`{${name}}`))
		.map((name) => keep[name]);
	return {
		// A header, so one line and no markup.
		subject: wording.subject
			.replace(/\{([^{}\n]*)\}/g, (written, name) => value(name) ?? written)
			.replace(/\s+/g, ' ')
			.trim(),
		bodyHtml: [
			...ours((paragraphs) => paragraphs.slice(0, start(paragraphs))),
			render(wording.body, value, linked),
			...ours((paragraphs) => [
				...missing,
				...paragraphs.slice(start(paragraphs)).filter((paragraph) => isFixed(event, paragraph))
			])
		].join('\n')
	};
}
