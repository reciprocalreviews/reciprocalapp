import { isSafeLink } from './format';

export type ToolName =
	| 'bold'
	| 'italic'
	| 'code'
	| 'link'
	| 'heading'
	| 'subheading'
	| 'quote'
	| 'codeBlock'
	| 'bullets'
	| 'numbers'
	| 'indent'
	| 'outdent'
	| 'undo'
	| 'redo';

/** The toolbar's buttons, in order and in groups. Kept apart from editor.ts, which is large and
 * loads only when someone starts writing. */
export const TOOLS: readonly (readonly ToolName[])[] = [
	['bold', 'italic', 'code', 'link'],
	['heading', 'subheading', 'quote', 'codeBlock'],
	['bullets', 'numbers', 'indent', 'outdent'],
	['undo', 'redo']
];

/** `on` is missing for buttons that act rather than switch something on and off. */
export type ToolStates = Record<ToolName, { on?: boolean | undefined; can: boolean }>;

/** Read what someone typed as an address: `example.org` and `me@example.org` are fine without
 * their beginnings. Undefined if a link can't go there. */
export function readAddress(typed: string): string | undefined {
	const address = typed.trim();
	if (address === '' || /\s/.test(address)) return undefined;
	if (isSafeLink(address)) return address;
	if (/^[^@/:]+@[^@/:]+\.[^@/:]+$/.test(address)) return `mailto:${address}`;
	if (/^[^@/:.]+(\.[^@/:.]+)+([/?#:].*)?$/.test(address)) return `https://${address}`;
	return undefined;
}
