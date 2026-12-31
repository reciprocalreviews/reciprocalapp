import { describe, expect, test } from 'vitest';
import type { ReviewReminder } from '../../data/types';
import { describeReminders } from './reviewReminders';

const reminder = (
	kind: ReviewReminder['kind'],
	changes: Partial<ReviewReminder> = {}
): ReviewReminder => ({
	assignment: 'a',
	kind,
	remind_at: `${kind} day`,
	sent_at: null,
	off: false,
	message: null,
	...changes
});
const said = (...reminders: ReviewReminder[]) => {
	const { sent, coming } = describeReminders(reminders);
	return [sent, coming.map((r) => r.kind)];
};

describe('what is said about reminders', () => {
	test('only the next one, whatever order they come in', () => {
		expect(said(reminder('overdue'), reminder('due_soon'))).toEqual([null, ['due_soon']]);
	});
	test('turning off the first brings up the one for a late review', () => {
		expect(said(reminder('due_soon', { off: true }), reminder('overdue'))).toEqual([
			null,
			['due_soon', 'overdue']
		]);
	});
	test('both can be off', () => {
		expect(said(reminder('due_soon', { off: true }), reminder('overdue', { off: true }))).toEqual([
			null,
			['due_soon', 'overdue']
		]);
	});
	test('once one is sent, when it was and the next', () => {
		expect(
			said(reminder('due_soon', { remind_at: null, sent_at: 'Monday' }), reminder('overdue'))
		).toEqual(['Monday', ['overdue']]);
	});
	test('once both are, only the latest', () => {
		expect(
			said(
				reminder('due_soon', { remind_at: null, sent_at: 'Monday' }),
				reminder('overdue', { remind_at: null, sent_at: 'Friday' })
			)
		).toEqual(['Friday', []]);
	});
	test('nothing for someone with none', () => {
		expect(said()).toEqual([null, []]);
	});
});
