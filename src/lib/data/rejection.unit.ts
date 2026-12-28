import { describe, expect, it } from 'vitest';
import { returnedTo } from './rejection';

describe('returnedTo', () => {
	const share = { scholar: 'a', is_editor: false, amount: 3, kept: 1 };
	it('returns all, none, or all but the share the database keeps', () => {
		expect(returnedTo(share, 'full')).toBe(3);
		expect(returnedTo(share, 'none')).toBe(0);
		expect(returnedTo(share, 'partial')).toBe(2);
	});
});
