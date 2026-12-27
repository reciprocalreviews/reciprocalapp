import type { FileFormat, FileKindRow } from '#data/types.js';

/** The formats a venue can take, in the order they are offered. */
export const FILE_FORMATS = [
	'pdf',
	'docx',
	'odt',
	'xlsx',
	'csv',
	'txt',
	'png',
	'jpg',
	'zip'
] as const satisfies FileFormat[];

/** The largest file any venue can take, in megabytes: venue_file_kinds_max_mb_check. */
export const MOST_MB = 50;

/** Whether a kind could have this name: venue_file_kinds_name_check, and the index that keeps a
 * venue's names different. */
export function validKindName(name: string, others: Pick<FileKindRow, 'name'>[]): boolean {
	const key = (text: string) => text.trim().toLowerCase();
	return (
		name.trim().length > 0 &&
		name.trim().length <= 100 &&
		!others.some((other) => key(other.name) === key(name))
	);
}

/** Read a size limit as typed, or undefined when a kind could not have it. */
export function parseMegabytes(text: string): number | undefined {
	if (!/^\d+$/.test(text.trim())) return undefined;
	const size = parseInt(text.trim(), 10);
	return size >= 1 && size <= MOST_MB ? size : undefined;
}

/** The formats with one added or removed, in the order they are offered. Never none: removing
 * the last leaves it. */
export function toggleFormat(formats: FileFormat[], format: FileFormat, on: boolean): FileFormat[] {
	const next = FILE_FORMATS.filter((f) => (f === format ? on : formats.includes(f)));
	return next.length === 0 ? formats : next;
}
