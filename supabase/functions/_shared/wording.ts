import { paragraphsToHtml } from './emailShell.ts';
import { renderTokens, tokenize } from './markdown.ts';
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
 * names such as `{paper}` where values go; the paragraphs `isFixed` keeps follow in our words.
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

function render(markdown: string, value: (name: string) => string | undefined): string {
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
		for (const child of token.children) {
			if (child.type === 'text' || child.type === 'code_inline')
				child.content = fill(child.content);
			else if (child.type === 'link_open')
				links.push({
					href: String(child.attrGet('href') ?? ''),
					bare: child.info === 'auto' || child.markup === 'linkify'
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
	const { names }: VenueEmail = VenueEmails[template];
	const value = (name: string): string | undefined => {
		const index = names.indexOf(name);
		return index === -1 ? undefined : args[index];
	};
	const fixed = renderEmail(event, args, origin, context, (paragraph) => isFixed(event, paragraph));
	return {
		// A header, so one line and no markup.
		subject: wording.subject
			.replace(/\{([^{}\n]*)\}/g, (written, name) => value(name) ?? written)
			.replace(/\s+/g, ' ')
			.trim(),
		bodyHtml: `${render(wording.body, value)}\n${paragraphsToHtml(fixed.message)}`
	};
}
