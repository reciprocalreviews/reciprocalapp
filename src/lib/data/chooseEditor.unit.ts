import { describe, expect, test } from 'vitest';
import { eligibleEditors, presetEditor } from './chooseEditor';

/** The enforcing copy of this rule is public._choose_editor; its cases are asserted in
 * supabase/tests/rpc/default_editor.sql. These keep the presets on the submissions list in
 * step with what the database would seat. */

const chief = { id: 'chief', name: 'Chief' };
const acting = { id: 'acting', name: 'Acting' };
const third = { id: 'third', name: 'Third' };

describe('eligibleEditors', () => {
	test('leaves out authors of the submission', () => {
		expect(eligibleEditors([chief, acting], { id: 's1', authors: ['chief'] }, [])).toEqual([
			acting
		]);
	});

	test('leaves out editors conflicted with this submission only', () => {
		const conflicts = [
			{ submissionid: 's1', scholarid: 'chief' },
			{ submissionid: 's2', scholarid: 'acting' }
		];
		expect(eligibleEditors([chief, acting], { id: 's1', authors: [] }, conflicts)).toEqual([
			acting
		]);
	});
});

describe('presetEditor', () => {
	test('chooses the default editor when they are eligible', () => {
		expect(presetEditor('chief', [chief, acting, third])).toBe('chief');
	});

	test('falls back to the only eligible editor when the default is not eligible', () => {
		expect(presetEditor('chief', [acting])).toBe('acting');
	});

	test('chooses the only eligible editor when there is no default', () => {
		expect(presetEditor(null, [acting])).toBe('acting');
	});

	test('chooses nobody when several are eligible and none is the default', () => {
		expect(presetEditor(null, [chief, acting])).toBeUndefined();
		expect(presetEditor('third', [chief, acting])).toBeUndefined();
	});

	test('chooses nobody when nobody is eligible', () => {
		expect(presetEditor('chief', [])).toBeUndefined();
	});
});
