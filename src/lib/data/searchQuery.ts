/** How the submissions list reads its search box: a word or phrase to search for, or a list
 * of manuscript IDs pasted from the venue's reviewing system.
 *
 * One box serves both, so the reading has to be unambiguous to the person typing. A list is
 * two or more entries, split on newlines, tabs, commas or semicolons, that EACH contain a
 * digit: a manuscript ID always has one, and a name ("Ko, Amy") or a title with a comma in
 * it almost never has one in every part. Anything else is searched as text, exactly as
 * before. The page says which reading it took, so a wrong guess is visible. */

import { parseManuscriptIDs } from './submissionPayment';

export type SearchReading = { kind: 'text'; term: string } | { kind: 'ids'; ids: string[] };

const hasDigit = (entry: string) => /\d/.test(entry);

/** The IDs in `text` if it reads as a list of them, else null. */
function idsIn(text: string): string[] | null {
	if (!/[\r\n\t,;]/.test(text)) return null;
	const ids = parseManuscriptIDs(text);
	return ids.length >= 2 && ids.every(hasDigit) ? ids : null;
}

export function readSearch(text: string): SearchReading {
	const ids = idsIn(text);
	return ids === null ? { kind: 'text', term: text } : { kind: 'ids', ids };
}

/** One ID per line: how a pasted list is put in the box, so the box shows how it was read. */
export function formatIDs(ids: string[]): string {
	return ids.join('\n');
}

/** What to put in the box in place of a paste: the list one per line when the paste reads
 * as one, else undefined to paste it as is. */
export function pastedSearch(pasted: string): string | undefined {
	const ids = idsIn(pasted);
	return ids === null ? undefined : formatIDs(ids);
}
