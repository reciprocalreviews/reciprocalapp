import { describe, expect, test } from 'vitest';
import { formatIDs, pastedSearch, readSearch } from './searchQuery';

describe('readSearch', () => {
	test('a word is a search', () => {
		expect(readSearch('stack traces')).toEqual({ kind: 'text', term: 'stack traces' });
	});

	test('a single ID is a search, which already matches IDs', () => {
		expect(readSearch('TOK-2026-0101')).toEqual({ kind: 'text', term: 'TOK-2026-0101' });
	});

	test('a spreadsheet column of IDs is a list', () => {
		expect(readSearch('TOK-1\nTOK-2\r\nTOK-3\n')).toEqual({
			kind: 'ids',
			ids: ['TOK-1', 'TOK-2', 'TOK-3']
		});
	});

	test('commas, semicolons and tabs separate a list too, and repeats collapse', () => {
		expect(readSearch('A-1, A-2;A-3\tA-1')).toEqual({ kind: 'ids', ids: ['A-1', 'A-2', 'A-3'] });
	});

	// A name written "Last, First" must not become a list of two IDs.
	test('entries without digits keep it a search', () => {
		expect(readSearch('Ko, Amy').kind).toBe('text');
		expect(readSearch('Peer review, 2026').kind).toBe('text');
	});
});

describe('pasting', () => {
	test('a pasted list goes in one per line', () => {
		expect(pastedSearch('A-1, A-2, A-3')).toBe('A-1\nA-2\nA-3');
		expect(formatIDs(['A-1', 'A-2'])).toBe('A-1\nA-2');
	});

	test('anything else pastes as is', () => {
		expect(pastedSearch('learning to read')).toBe(undefined);
		expect(pastedSearch('A-1')).toBe(undefined);
	});
});
