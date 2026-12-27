/**
 * Whether a file is what its name says it is, for files authors send with a paper (#59).
 *
 * Storage believes whatever type an upload declares, so the `files` edge function reads what
 * arrived before anyone can open it. This says what it reads for. It is a check that a file is
 * the kind the venue asked for, not that it is safe: nothing here looks for viruses, or inside a
 * ZIP. Kept out of the function so that vitest can reach it.
 */

/** The type each format is stored and downloaded as. The bucket accepts no others. */
export const FILE_TYPES = {
	pdf: 'application/pdf',
	docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
	odt: 'application/vnd.oasis.opendocument.text',
	xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
	csv: 'text/csv',
	txt: 'text/plain',
	png: 'image/png',
	jpg: 'image/jpeg',
	zip: 'application/zip'
} as const satisfies Record<string, string>;

export type StoredFormat = keyof typeof FILE_TYPES;

/** How much of each end of a file is kept to look at. A ZIP's index of names is at its end. */
const HEAD_BYTES = 4096;
const TAIL_BYTES = 1024 * 1024;

/** Keeps the two ends of a file and its size as it streams past, so that a file of any size
 * takes the same memory. */
export class FileEnds {
	size = 0;
	head = new Uint8Array(0);
	tail = new Uint8Array(0);

	add(chunk: Uint8Array) {
		this.size += chunk.length;
		if (this.head.length < HEAD_BYTES)
			this.head = join(this.head, chunk.subarray(0, HEAD_BYTES - this.head.length));
		// Let the tail grow to twice what is kept, so that each byte is copied only a few times.
		this.tail = join(this.tail, chunk.subarray(-TAIL_BYTES));
		if (this.tail.length > TAIL_BYTES * 2) this.tail = this.tail.slice(-TAIL_BYTES);
	}
}

function join(a: Uint8Array, b: Uint8Array) {
	const both = new Uint8Array(a.length + b.length);
	both.set(a);
	both.set(b, a.length);
	return both;
}

/** Bytes as text, one character each, to search for the ASCII that formats are marked with. */
const ascii = (bytes: Uint8Array) => new TextDecoder('latin1').decode(bytes);

/** Whether the ends of a file are those of this format. */
export function looksLike(format: StoredFormat, { head, tail }: Pick<FileEnds, 'head' | 'tail'>) {
	const start = ascii(head);
	const isZip = start.startsWith('PK\x03\x04');
	// Office files with macros are a different format, whatever they are named.
	const office = (folder: string) => {
		const names = ascii(tail);
		return isZip && names.includes(folder) && !/vbaProject\.bin/i.test(names);
	};
	switch (format) {
		case 'pdf':
			// Readers accept a PDF that starts within the first kilobyte.
			return start.slice(0, 1024).includes('%PDF-');
		case 'docx':
			return office('word/');
		case 'xlsx':
			return office('xl/');
		case 'odt':
			// Its first entry is its type, uncompressed.
			return isZip && start.includes(`mimetype${FILE_TYPES.odt}`);
		case 'zip':
			return isZip;
		case 'png':
			return head[0] === 0x89 && start.slice(1, 8) === 'PNG\r\n\x1a\n';
		case 'jpg':
			return head[0] === 0xff && head[1] === 0xd8 && head[2] === 0xff;
		case 'csv':
		case 'txt': {
			// Text has no zero bytes, unless it says that it is UTF-16.
			const utf16 =
				(head[0] === 0xff && head[1] === 0xfe) || (head[0] === 0xfe && head[1] === 0xff);
			return utf16 || !(head.includes(0) || tail.includes(0));
		}
	}
}
