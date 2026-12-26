import { afterEach, beforeEach, describe, expect, test, vi } from 'vitest';
import { Autosave, type AutosaveStatus, type SaveOutcome } from './autosave';

describe('Autosave', () => {
	beforeEach(() => void vi.useFakeTimers());
	afterEach(() => void vi.useRealTimers());

	/** An autosave whose saves wait to be answered. */
	function setup() {
		const saved: string[] = [];
		const statuses: AutosaveStatus[] = [];
		const answers: ((outcome: SaveOutcome) => void)[] = [];
		const autosave = new Autosave<string>(
			(value) => {
				saved.push(value);
				return new Promise((resolve) => answers.push(resolve));
			},
			(status) => statuses.push(status),
			1000
		);
		const answer = async (outcome: SaveOutcome) => {
			answers.shift()?.(outcome);
			await vi.advanceTimersByTimeAsync(0);
		};
		return { autosave, saved, statuses, answer };
	}

	test('saves once, after typing stops', async () => {
		const { autosave, saved, statuses, answer } = setup();
		autosave.change('a');
		await vi.advanceTimersByTimeAsync(900);
		autosave.change('ab');
		await vi.advanceTimersByTimeAsync(900);
		expect(saved).toEqual([]);
		await vi.advanceTimersByTimeAsync(100);
		expect(saved).toEqual(['ab']);
		await answer('saved');
		expect(statuses.at(-1)).toBe('saved');
	});

	test('never has two saves in flight, and sends the newest after', async () => {
		const { autosave, saved, answer } = setup();
		autosave.change('a');
		void autosave.flush();
		autosave.change('ab');
		autosave.change('abc');
		await vi.advanceTimersByTimeAsync(5000);
		expect(saved).toEqual(['a']);
		await answer('saved');
		expect(saved).toEqual(['a', 'abc']);
	});

	test('keeps a failed save for a retry', async () => {
		const { autosave, saved, statuses, answer } = setup();
		autosave.change('a');
		void autosave.flush();
		await answer('failed');
		expect(statuses.at(-1)).toBe('failed');
		void autosave.flush();
		expect(saved).toEqual(['a', 'a']);
		await answer('saved');
		expect(statuses.at(-1)).toBe('saved');
	});

	test('a retry sends what was typed since, not what failed', async () => {
		const { autosave, saved, answer } = setup();
		autosave.change('a');
		void autosave.flush();
		autosave.change('ab');
		await answer('failed');
		void autosave.flush();
		expect(saved).toEqual(['a', 'ab']);
	});

	test('a stale save is the last', async () => {
		const { autosave, saved, statuses, answer } = setup();
		autosave.change('a');
		void autosave.flush();
		autosave.change('ab');
		await answer('stale');
		autosave.change('abc');
		await vi.advanceTimersByTimeAsync(5000);
		expect(saved).toEqual(['a']);
		expect(statuses.at(-1)).toBe('stale');
	});

	test('a save that throws is a failed one', async () => {
		const statuses: AutosaveStatus[] = [];
		const autosave = new Autosave<string>(
			() => Promise.reject(new Error('offline')),
			(status) => statuses.push(status)
		);
		autosave.change('a');
		await autosave.flush();
		expect(statuses.at(-1)).toBe('failed');
	});
});
