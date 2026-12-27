/** What a PDF made for a test has in it. Everything is absent unless asked for, except one page
 * of ordinary text. */
export type TestPDF = {
	tagged?: boolean;
	title?: string;
	author?: string;
	language?: string;
	/** What the first page says. Only plain ASCII. */
	text?: string;
	/** Heading levels, in order. Needs `tagged`, as do figure and table. */
	headings?: number[];
	figure?: 'described' | 'undescribed';
	table?: 'headed' | 'headless';
	/** Who a comment on the page is by. */
	comment?: string;
	/** An image in place of any text. */
	scanned?: boolean;
	/** Whether it asks for a password to open. */
	locked?: boolean;
	pages?: number;
};

/** A paper with nothing wrong with it. */
export const GOOD_PDF = {
	tagged: true,
	title: 'A study of studies',
	language: 'en',
	text: 'A study of studies',
	headings: [1, 2, 3, 2],
	figure: 'described',
	table: 'headed'
} as const satisfies TestPDF;

/** Make a small PDF, so that no real paper has to be kept to test with. */
export function testPDF(wants: TestPDF = {}): Uint8Array<ArrayBuffer> {
	const objects: string[] = [];
	/** Add an object, giving its number. */
	const add = (body: string) => objects.push(body);
	const text = (value: string) => `(${value.replace(/[\\()]/g, '\\$&')})`;
	const stream = (dictionary: string, body: string) =>
		`<< ${dictionary} /Length ${body.length} >>\nstream\n${body}\nendstream`;

	const catalog = add('');
	const tree = add('');
	const root = add('');
	const font = add('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>');
	const image = add(
		stream(
			'/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8',
			'0'
		)
	);

	const pages: number[] = [];
	const elements: number[] = [];
	const parents: string[] = [];
	const count = wants.pages ?? 1;
	for (let index = 0; index < count; index++) {
		const page = add('');
		const marks: number[] = [];
		let content = '';
		let y = 760;
		/** Draw something, tagged as a new element of the structure when the PDF has one. */
		const mark = (role: string, parent: number, draw: string, more = '') => {
			if (!wants.tagged) {
				content += `${draw}\n`;
				return 0;
			}
			const id = marks.length;
			const element = add(
				`<< /Type /StructElem /S /${role} /P ${parent} 0 R /Pg ${page} 0 R /K ${id} ${more} >>`
			);
			marks.push(element);
			content += `/${role} << /MCID ${id} >> BDC\n${draw}\nEMC\n`;
			return element;
		};
		const write = (line: string) => `BT /F1 12 Tf 50 ${(y -= 20)} Td ${text(line)} Tj ET`;
		const picture = () => `q 100 0 0 100 50 ${(y -= 120)} cm /Im1 Do Q`;

		if (wants.scanned) content += `${picture()}\n`;
		else {
			elements.push(mark('P', root, write(index === 0 ? (wants.text ?? 'Some text') : 'More')));
			if (index === 0) {
				for (const level of wants.headings ?? [])
					elements.push(mark(`H${level}`, root, write(`Heading ${level}`)));
				if (wants.figure)
					elements.push(
						mark(
							'Figure',
							root,
							picture(),
							wants.figure === 'described' ? `/Alt ${text('A grey square')}` : ''
						)
					);
				if (wants.table && wants.tagged) {
					const table = add('');
					const rows = ['TH', 'TD'].map((role) => {
						const row = add('');
						const cell = mark(wants.table === 'headed' ? role : 'TD', row, write('A cell'));
						objects[row - 1] = `<< /Type /StructElem /S /TR /P ${table} 0 R /K [${cell} 0 R] >>`;
						return row;
					});
					objects[table - 1] =
						`<< /Type /StructElem /S /Table /P ${root} 0 R /K [${rows.map((r) => `${r} 0 R`).join(' ')}] >>`;
					elements.push(table);
				}
			}
		}
		const body = add(stream('', content));
		const comment =
			wants.comment !== undefined && index === 0
				? add(
						`<< /Type /Annot /Subtype /Text /Rect [10 10 30 30] /T ${text(wants.comment)} /Contents (A remark) >>`
					)
				: undefined;
		objects[page - 1] =
			`<< /Type /Page /Parent ${tree} 0 R /MediaBox [0 0 612 792] /Contents ${body} 0 R ` +
			`/Resources << /Font << /F1 ${font} 0 R >> /XObject << /Im1 ${image} 0 R >> >> ` +
			`/StructParents ${index} ${comment ? `/Annots [${comment} 0 R]` : ''} >>`;
		parents.push(`${index} [${marks.map((m) => `${m} 0 R`).join(' ')}]`);
		pages.push(page);
	}

	objects[tree - 1] =
		`<< /Type /Pages /Count ${count} /Kids [${pages.map((p) => `${p} 0 R`).join(' ')}] >>`;
	objects[root - 1] = wants.tagged
		? `<< /Type /StructTreeRoot /K [${elements.map((e) => `${e} 0 R`).join(' ')}] /ParentTree << /Nums [${parents.join(' ')}] >> >>`
		: 'null';
	objects[catalog - 1] =
		`<< /Type /Catalog /Pages ${tree} 0 R ` +
		(wants.tagged ? `/MarkInfo << /Marked true >> /StructTreeRoot ${root} 0 R ` : '') +
		`${wants.language ? `/Lang ${text(wants.language)}` : ''} >>`;
	const info = add(
		`<< ${wants.title ? `/Title ${text(wants.title)}` : ''} ${wants.author ? `/Author ${text(wants.author)}` : ''} >>`
	);
	// Nothing opens this one: its check values are nonsense, so no password is right.
	const lock = wants.locked
		? add(`<< /Filter /Standard /V 1 /R 2 /P -4 /O <${'41'.repeat(32)}> /U <${'42'.repeat(32)}> >>`)
		: undefined;

	let file = '%PDF-1.7\n';
	const offsets = objects.map((body, index) => {
		const offset = file.length;
		file += `${index + 1} 0 obj\n${body}\nendobj\n`;
		return offset;
	});
	const start = file.length;
	file +=
		`xref\n0 ${objects.length + 1}\n0000000000 65535 f \n` +
		offsets.map((offset) => `${offset.toString().padStart(10, '0')} 00000 n \n`).join('') +
		`trailer\n<< /Size ${objects.length + 1} /Root ${catalog} 0 R /Info ${info} 0 R ` +
		(lock ? `/Encrypt ${lock} 0 R /ID [<00> <00>] ` : '') +
		`>>\nstartxref\n${start}\n%%EOF\n`;
	return Uint8Array.from(file, (character) => character.charCodeAt(0));
}
