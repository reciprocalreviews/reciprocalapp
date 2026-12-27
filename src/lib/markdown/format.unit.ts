import { describe, expect, test } from 'vitest';
import { isSafeLink, renderMarkdown } from './format';

const render = (markdown: string) => renderMarkdown(markdown, 1);

describe('renderMarkdown', () => {
	test('shows the formatting the editor offers', () => {
		const html = render('**a** *b* `c`\n\n- d\n\n1. e\n\n> f\n\n---\n\n```\ng\n```');
		for (const tag of ['strong', 'em', 'code', 'ul', 'ol', 'blockquote', 'hr', 'pre'])
			expect(html).toContain(`<${tag}>`);
	});

	test('keeps line breaks', () => {
		expect(render('a\nb')).toBe('<p>a<br>\nb</p>\n');
	});

	test('puts headings below the one the text sits under, and never past the last level', () => {
		expect(renderMarkdown('# a\n\n### b', 2)).toBe('<h3>a</h3>\n<h5>b</h5>\n');
		expect(renderMarkdown('###### a', 3)).toBe('<h6>a</h6>\n');
	});

	test('leaves what it does not support as the characters typed', () => {
		const table = '| a | b |\n|---|---|\n| 1 | 2 |';
		expect(render(table)).toBe(`<p>${table.replaceAll('\n', '<br>\n')}</p>\n`);
		expect(render('claim[^1]\n\n[^1]: note')).toBe('<p>claim[^1]</p>\n<p>[^1]: note</p>\n');
		expect(render('~~x~~')).toBe('<p>~~x~~</p>\n');
		expect(render('[a][1]\n\n[1]: /x')).toBe('<p>[a][1]</p>\n<p>[1]: /x</p>\n');
		expect(render('![alt](x.png)')).toBe('<p>![alt](x.png)</p>\n');
	});

	test('never writes markup, or loads an image, that a person typed', () => {
		const attacks = [
			'<script>alert(1)</script>',
			'<img src=x onerror=alert(1)>',
			'a <b onclick="x">b</b>',
			'![x](https://tracker.example/p.png)',
			'![x](javascript:alert(1))',
			'![[x](https://a.example)](https://tracker.example/p.png)',
			'```"><img src=x>\ncode\n```',
			'[a](https://x.example "\\" onclick=\\"alert(1)")',
			'<https://x.example/"onclick=alert(1)>'
		];
		for (const attack of attacks) {
			const html = render(attack);
			expect(html).not.toMatch(/<(?!\/?(?:p|a|pre|code|br)\b)/);
			expect(html.replace(/"[^"]*"/g, '""')).not.toMatch(/<[^>]*\son\w+=/);
		}
	});

	test('links only to the web and to email addresses', () => {
		expect(render('[a](https://x.example)')).toBe(
			'<p><a href="https://x.example" rel="noreferrer nofollow">a</a></p>\n'
		);
		expect(render('[a](mailto:a@b.example)')).toContain('href="mailto:a@b.example"');
		expect(render('see https://x.example/a.')).toContain('href="https://x.example/a"');
		for (const url of [
			'javascript:alert(1)',
			'JaVaScRiPt:alert(1)',
			'java&#9;script:alert(1)',
			'&#1;javascript:alert(1)',
			'data:text/html,x',
			'vbscript:x',
			'//x.example',
			'/venue/1',
			'ftp://x.example'
		]) {
			expect(render(`[a](${url})`)).not.toContain('<a');
			expect(render(`<${url}>`)).not.toContain('<a');
			expect(isSafeLink(url)).toBe(false);
		}
	});
});
