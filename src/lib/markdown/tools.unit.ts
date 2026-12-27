import { expect, test } from 'vitest';
import { readAddress } from './tools';

test('reads an address the way people type them', () => {
	expect(readAddress(' https://example.org/a ')).toBe('https://example.org/a');
	expect(readAddress('example.org/a?b')).toBe('https://example.org/a?b');
	expect(readAddress('me@example.org')).toBe('mailto:me@example.org');
	expect(readAddress('mailto:me@example.org')).toBe('mailto:me@example.org');
});

test('refuses what a link may not go to', () => {
	for (const typed of ['', 'word', 'two words.org', 'javascript:alert(1)', '/venue/x', 'data:a.b'])
		expect(readAddress(typed)).toBeUndefined();
});
