import type { DraftFile, FileFormat, FileKindRow, PDFReportSetting } from '#data/types.js';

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

/** What an accessible version of a PDF can be, whatever the venue takes: `_takes_file`. */
export const ACCESSIBLE_FORMATS = ['pdf', 'docx', 'odt', 'txt'] as const satisfies FileFormat[];

/** What a file is measured against. */
export type FileLimits = Pick<FileKindRow, 'formats' | 'max_mb'>;

/** The limits on an accessible version of a kind of file, which the venue may no longer ask for. */
export const accessibleLimits = (kind: Pick<FileKindRow, 'max_mb'> | undefined): FileLimits => ({
	formats: [...ACCESSIBLE_FORMATS],
	max_mb: kind?.max_mb ?? MOST_MB
});

/** What a venue can make of the reports on authors' PDFs, in the order they are offered. */
export const PDF_REPORT_SETTINGS = [
	'off',
	'advice',
	'acknowledge'
] as const satisfies PDFReportSetting[];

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

/** The most common endings for each format, to offer when choosing a file. */
export const fileEndings = (formats: FileFormat[]) =>
	formats.flatMap((format) => (format === 'jpg' ? ['.jpg', '.jpeg'] : [`.${format}`])).join(',');

/** The format a file's name says it has, as `start_file_upload` reads it. */
export function formatOf(name: string): FileFormat | undefined {
	const ending = /\.([^.]+)$/.exec(name)?.[1].toLowerCase();
	return FILE_FORMATS.find((format) => format === (ending === 'jpeg' ? 'jpg' : ending));
}

/** Why a kind doesn't take a file, if it doesn't. `start_file_upload` decides; this says so
 * before anything is sent. */
export type FileProblem = 'format' | 'large' | 'empty';

export function fileProblem(
	kind: FileLimits,
	file: { name: string; size: number }
): FileProblem | undefined {
	const format = formatOf(file.name);
	if (format === undefined || !kind.formats.includes(format)) return 'format';
	if (file.size > kind.max_mb * 1024 * 1024) return 'large';
	return file.size === 0 ? 'empty' : undefined;
}

/** Whether a venue has stopped taking a file since it was uploaded. */
export const outdated = (
	kind: FileLimits,
	file: Pick<DraftFile, 'alternative' | 'format' | 'size'>
): boolean =>
	fileProblem(file.alternative ? accessibleLimits(kind) : kind, {
		name: `.${file.format}`,
		size: file.size
	}) !== undefined;

/** Whether a draft has the files its venue takes: every required one, and none that the venue
 * has stopped taking since it was uploaded. */
export function filesComplete(
	kinds: Pick<FileKindRow, 'id' | 'required' | 'formats' | 'max_mb'>[],
	files: Pick<DraftFile, 'kind' | 'alternative' | 'format' | 'size'>[]
): boolean {
	return kinds.every((kind) => {
		const own = files.filter((f) => f.kind === kind.id);
		if (kind.required && own.every((f) => f.alternative)) return false;
		return own.every((file) => !outdated(kind, file));
	});
}

/** A file's size, in the units a size limit is given in. */
export function fileSize(bytes: number): string {
	const kb = bytes / 1024;
	return kb < 1000
		? `${Math.max(1, Math.round(kb)).toLocaleString()} KB`
		: `${(kb / 1024).toLocaleString(undefined, { maximumFractionDigits: 1 })} MB`;
}
