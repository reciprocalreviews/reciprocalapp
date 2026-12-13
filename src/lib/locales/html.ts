/** Values that are already HTML, and are trusted to be.
 *
 * `interpolate` escapes every input it substitutes into a string bound for
 * `{@html}` — see the comment there for why. That default is what makes the
 * substitution safe, but a few values genuinely are markup we generated
 * ourselves (the token chip). Wrapping one in `html()` is how a caller says so,
 * and the wrapper is deliberately unpleasant to construct by accident: a bare
 * string can never satisfy it, so no call site can opt out of escaping without
 * naming this function, and every place that does is one `grep` away. */
export type Html = { readonly html: string };

/** Mark a string as trusted markup, exempting it from escaping.
 *
 * Only ever call this on markup this codebase built. Never on a value that
 * originated with a scholar, a venue, or a request. */
export function html(markup: string): Html {
	return { html: markup };
}

export function isHtml(value: string | Html): value is Html {
	return typeof value !== 'string';
}

/** Neutralize the characters that would let a value introduce markup of its own. */
export function escapeHTML(text: string): string {
	return text
		.replace(/&/g, '&amp;')
		.replace(/</g, '&lt;')
		.replace(/>/g, '&gt;')
		.replace(/"/g, '&quot;')
		.replace(/'/g, '&#39;');
}

/** Link targets a rendered `<a href>` or `<img src>` may keep: the web, email, and this site
 * (a path, a fragment or a query). */
const SAFE_URL = /^(?:https?:|mailto:|[/#?]|$)/i;

/** Drop any link or image address that isn't on the web, an email or this site.
 *
 * `escapeHTML` stops an input from writing markup, but `<Text markdown>` deliberately lets an
 * input's markdown through (a venue's description has links), so an input of
 * `[A-12](javascript:…)`, such as a manuscript ID an author typed, still became a live
 * `javascript:` link once marked rendered it. Run on marked's output, where every attribute
 * is double-quoted with `"` escaped. Control characters and spaces are ignored when reading
 * the scheme, as browsers do, so `java\tscript:` is caught too. */
export function safeLinks(markup: string): string {
	return markup.replace(/\s(href|src)="([^"]*)"/gi, (match, _attribute: string, url: string) =>
		SAFE_URL.test(url.replace(/[\u0000- ]/g, '')) ? match : ''
	);
}
