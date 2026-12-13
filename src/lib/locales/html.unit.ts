import { marked } from 'marked';
import { describe, expect, test } from 'vitest';
import { safeLinks } from './html';

const render = (markdown: string) => safeLinks(marked(markdown, { async: false }));

describe('safeLinks', () => {
	test('keeps web, email and on-site links', () => {
		expect(render('[a](https://example.org)')).toContain('href="https://example.org"');
		expect(render('[a](http://example.org)')).toContain('href="http://example.org"');
		expect(render('[a](mailto:x@example.org)')).toContain('href="mailto:x@example.org"');
		expect(render('[a](/venue/x)')).toContain('href="/venue/x"');
		expect(render('[a](#top)')).toContain('href="#top"');
	});

	test('drops script and data addresses but keeps the text', () => {
		for (const url of [
			'javascript:alert(1)',
			'JaVaScRiPt:alert(1)',
			'data:text/html,x',
			'vbscript:x'
		]) {
			const out = render(`[A-12](${url})`);
			expect(out).not.toContain('href');
			expect(out).toContain('A-12');
		}
	});

	test('reads the scheme the way a browser does, ignoring control characters', () => {
		expect(safeLinks('<a href="java\tscript:alert(1)">x</a>')).toBe('<a>x</a>');
		expect(safeLinks('<a href=" javascript:alert(1)">x</a>')).toBe('<a>x</a>');
	});

	test('drops unsafe image sources too', () => {
		expect(render('![x](javascript:alert(1))')).not.toContain('javascript');
	});
});
