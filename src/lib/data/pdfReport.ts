/** What a check read from a PDF. Page numbers count from one. */
export type PDFFacts = {
	pages: number;
	/** How many pages were read before the check ran out of time, from the first. */
	read: number;
	tagged: boolean;
	title: string;
	language: string;
	/** Who its hidden details say wrote it. */
	authors: string[];
	/** Its other hidden details, besides the title. */
	details: string[];
	/** Pages with a figure that has no description. */
	undescribed: number[];
	/** Pages where a heading is more than one level below the last. */
	skipped: number[];
	/** Pages with a table that has no header cells. */
	headless: number[];
	/** Pages with images and no text. */
	scanned: number[];
	/** Who its comments say they are by. */
	commenters: string[];
	/** The text of its first page. */
	firstPage: string;
};

/** What can get in the way of reading a PDF, in the order worth fixing. */
export type ReadingProblem =
	'scanned' | 'untagged' | 'title' | 'language' | 'figures' | 'headings' | 'tables';

/** Where a PDF says who wrote it. */
export type NameProblem = 'author' | 'details' | 'comments' | 'firstPage';

export type Found<Problem> = {
	problem: Problem;
	/** Where, when it is only on some pages. */
	pages?: number[];
	/** The names found, when that is the problem. */
	names?: string[];
};

export type PDFReport = { reading: Found<ReadingProblem>[]; names: Found<NameProblem>[] };

/** Letters and numbers only, without case or accents, one space apart. */
const plain = (text: string) =>
	text
		.normalize('NFKD')
		.replace(/\p{M}/gu, '')
		.toLowerCase()
		.replace(/[^\p{L}\p{N}]+/gu, ' ')
		.trim();

/** Whether a text has somebody's name in it, either way round, with or without what comes
 * between the first and last. A name of one word has to be there as it is. */
export function mentions(text: string, name: string): boolean {
	const within = plain(text);
	const words = plain(name).split(' ');
	if (words[0] === '') return false;
	const [first, last] = [words[0], words[words.length - 1]];
	// Scripts that don't put spaces between words have none to look for around a name.
	const spaced = /^[\p{Script=Latin}\p{Script=Cyrillic}\p{Script=Greek}\p{N} ]+$/u.test(
		words.join(' ')
	);
	if (!spaced) return within.replaceAll(' ', '').includes(words.join(''));
	const between =
		words.length === 1 ? [first] : [`${first}( \\S+){0,2} ${last}`, `${last} ${first}`];
	return between.some((pattern) => new RegExp(`(^| )${pattern}($| )`, 'u').test(within));
}

/** What is wrong with a PDF by these authors, or null when only people who may know them can open
 * it, as with a title page. A venue can leave out all but the names. Nothing found doesn't make it accessible, or
 * anonymous: only a person can judge that. */
export function pdfReport(
	facts: PDFFacts,
	authors: string[] | null,
	about: 'all' | 'names' = 'all'
): PDFReport {
	const reading: Found<ReadingProblem>[] = [];
	const onPages = (problem: ReadingProblem, pages: number[]) => {
		if (pages.length > 0) reading.push({ problem, pages });
	};
	if (about === 'all') {
		onPages('scanned', facts.scanned);
		if (!facts.tagged) reading.push({ problem: 'untagged' });
		if (facts.title.trim() === '') reading.push({ problem: 'title' });
		if (facts.language.trim() === '') reading.push({ problem: 'language' });
		// These are only known from the tags.
		if (facts.tagged) {
			onPages('figures', facts.undescribed);
			onPages('headings', facts.skipped);
			onPages('tables', facts.headless);
		}
	}

	const names: Found<NameProblem>[] = [];
	if (authors === null) return { reading, names };
	const named = (problem: NameProblem, found: string[]) => {
		const each = [...new Set(found.map((name) => name.trim()))].filter((name) => name !== '');
		if (each.length > 0) names.push({ problem, names: each });
	};
	const mentioned = (text: string) => authors.filter((author) => mentions(text, author));
	const anonymous = (name: string) => /^anonym/i.test(name.trim());
	named(
		'author',
		facts.authors.filter((name) => !anonymous(name))
	);
	named('details', mentioned([facts.title, ...facts.details].join('\n')));
	named(
		'comments',
		facts.commenters.filter((name) => !anonymous(name))
	);
	named('firstPage', mentioned(facts.firstPage));
	return { reading, names };
}

/** Pages as people write them, like "1, 3–5 and more". */
export function pageList(pages: number[], most = 6): string {
	const ranges: [number, number][] = [];
	for (const page of pages) {
		const last = ranges.at(-1);
		if (last && last[1] === page - 1) last[1] = page;
		else ranges.push([page, page]);
	}
	const text = ranges
		.slice(0, most)
		.map(([from, to]) => (from === to ? `${from}` : `${from}–${to}`))
		.join(', ');
	return ranges.length > most ? `${text}…` : text;
}
