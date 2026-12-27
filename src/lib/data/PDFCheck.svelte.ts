import type { PDFFacts } from './pdfReport';
import type { PDFFailure } from './readPDF';

/** Load pdf.js, which is large, only when a PDF is first checked. The legacy build is for
 * browsers more than a few months old. */
async function load() {
	// Known when building, so that none of it is packed into the server.
	if (import.meta.env.SSR) throw new Error('PDFs are only checked in a browser');
	const [pdfjs, worker, { readPDF }] = await Promise.all([
		import('pdfjs-dist/legacy/build/pdf.mjs'),
		import('pdfjs-dist/legacy/build/pdf.worker.min.mjs?url'),
		import('./readPDF')
	]);
	pdfjs.GlobalWorkerOptions.workerSrc = worker.default;
	return (data: Uint8Array<ArrayBuffer>) => readPDF(pdfjs, data);
}

/** One check of one PDF, made in the browser and never kept: a copy could be forged, and can
 * name the paper's authors. */
export class PDFCheck {
	result = $state.raw<PDFFacts | PDFFailure>();

	constructor(file: Blob | Promise<Blob>) {
		this.#run(file);
	}

	async #run(file: Blob | Promise<Blob>) {
		try {
			const [read, blob] = await Promise.all([load(), file]);
			this.result = await read(new Uint8Array(await blob.arrayBuffer()));
		} catch {
			this.result = 'unreadable';
		}
	}
}
