import type * as Library from 'pdfjs-dist';
import type { PDFFacts } from './pdfReport';

/** Why a PDF couldn't be checked. */
export type PDFFailure = 'locked' | 'unreadable';

/** How long a check may go on for, after which it reports on the pages it has read. */
const MOST_MS = 30_000;

type Structure = { role: string; alt?: string; children: Structure[] };

/** The library types a page's structure loosely, so it is read as whatever it turns out to be. */
function structure(node: unknown): Structure | undefined {
	if (typeof node !== 'object' || node === null || !('role' in node)) return undefined;
	const children = 'children' in node && Array.isArray(node.children) ? node.children : [];
	return {
		role: typeof node.role === 'string' ? node.role : '',
		alt: 'alt' in node && typeof node.alt === 'string' ? node.alt : undefined,
		children: children.flatMap((child: unknown) => structure(child) ?? [])
	};
}

/** An element and everything inside it, in reading order. */
const all = (node: Structure): Structure[] => [node, ...node.children.flatMap(all)];

/** The words in a hidden detail, which can be one text, several, or something else. */
function words(value: unknown): string[] {
	if (typeof value === 'string') return value.trim() === '' ? [] : [value.trim()];
	if (Array.isArray(value)) return value.flatMap(words);
	if (value instanceof Map) return [...value.values()].flatMap(words);
	return [];
}

/** Whether a PDF says it is tagged. Typed as an object, but a Map when it arrives. */
function marked(info: unknown): boolean {
	if (info instanceof Map) return info.get('Marked') === true;
	return typeof info === 'object' && info !== null && 'Marked' in info && info.Marked === true;
}

/** Read what a report needs from a PDF, using a copy of pdf.js the caller has loaded. Nothing
 * in the PDF is run or drawn, and nothing leaves the browser. */
export async function readPDF(
	pdfjs: typeof Library,
	data: Uint8Array<ArrayBuffer>,
	mostMs = MOST_MS
): Promise<PDFFacts | PDFFailure> {
	const loading = pdfjs.getDocument({
		data,
		disableFontFace: true,
		useSystemFonts: false,
		verbosity: 0
	});
	const deadline = Date.now() + mostMs;
	let facts: PDFFacts | undefined;

	async function read(): Promise<PDFFacts> {
		const pdf = await loading.promise;
		const { info, metadata } = await pdf.getMetadata();
		const hidden = new Map<string, unknown>(Object.entries(info));
		const more = (name: string) => words(metadata?.get(name));
		const about: PDFFacts = {
			pages: pdf.numPages,
			read: 0,
			tagged: false,
			title: [...words(hidden.get('Title')), ...more('dc:title')][0] ?? '',
			language: words(hidden.get('Language'))[0] ?? '',
			authors: [...new Set([...words(hidden.get('Author')), ...more('dc:creator')])],
			details: [
				...['Subject', 'Keywords', 'Creator', 'Producer', 'Custom'].flatMap((name) =>
					words(hidden.get(name))
				),
				...['dc:description', 'dc:subject', 'dc:rights', 'pdf:keywords'].flatMap(more)
			],
			undescribed: [],
			skipped: [],
			headless: [],
			scanned: [],
			commenters: [],
			firstPage: ''
		};
		const saysTagged = marked(await pdf.getMarkInfo());
		const images = new Set([
			pdfjs.OPS.paintImageXObject,
			pdfjs.OPS.paintImageXObjectRepeat,
			pdfjs.OPS.paintInlineImageXObject,
			pdfjs.OPS.paintInlineImageXObjectGroup,
			pdfjs.OPS.paintImageMaskXObject,
			pdfjs.OPS.paintImageMaskXObjectGroup,
			pdfjs.OPS.paintImageMaskXObjectRepeat
		]);
		let level = 0;

		for (let number = 1; number <= pdf.numPages && Date.now() < deadline; number++) {
			const page = await pdf.getPage(number);

			const { items } = await page.getTextContent();
			const text = items.map((item) => ('str' in item ? item.str : '')).join(' ');
			if (number === 1) about.firstPage = text;
			// Slow, so only for the pages that could be a scan.
			if (text.trim() === '') {
				const { fnArray } = await page.getOperatorList();
				if (fnArray.some((operation) => images.has(operation))) about.scanned.push(number);
			}

			const tree = structure(await page.getStructTree());
			const elements = tree ? all(tree) : [];
			if (saysTagged && elements.length > 1) about.tagged = true;
			if (elements.some((e) => e.role === 'Figure' && (e.alt ?? '').trim() === ''))
				about.undescribed.push(number);
			if (elements.some((e) => e.role === 'Table' && !all(e).some(({ role }) => role === 'TH')))
				about.headless.push(number);
			let skips = false;
			for (const { role } of elements) {
				const heading = /^H([1-6])$/.exec(role);
				if (!heading) continue;
				const next = parseInt(heading[1], 10);
				if (next > level + 1) skips = true;
				level = next;
			}
			if (skips) about.skipped.push(number);

			for (const annotation of await page.getAnnotations())
				about.commenters.push(...words(annotation.titleObj?.str));

			page.cleanup();
			about.read = number;
			// Whatever has been read so far still counts if a later page never finishes.
			facts = { ...about };
		}
		return about;
	}

	let timer: ReturnType<typeof setTimeout> | undefined;
	try {
		return await Promise.race([
			read(),
			new Promise<PDFFacts | PDFFailure>((resolve) => {
				// A page that is still going a little after the deadline is given up on.
				timer = setTimeout(() => resolve(facts ?? 'unreadable'), mostMs * 1.2);
			})
		]);
	} catch (error) {
		if (error instanceof Error && error.name === 'PasswordException') return 'locked';
		return facts ?? 'unreadable';
	} finally {
		clearTimeout(timer);
		// Stops the worker. What it was doing no longer matters, nor does failing to stop.
		loading.destroy().catch(() => {});
	}
}
