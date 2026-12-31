import type { ReviewReminder } from '#data/types.js';

/**
 * What to say about someone's reminders: the last one sent, and those still to come. The one for a
 * late review stays unmentioned until it is the next to go, so that most rows say one thing. Turning
 * off an earlier one brings it up, or whoever did would think there were none left.
 */
export function describeReminders(reminders: ReviewReminder[]): {
	sent: string | null;
	coming: (ReviewReminder & { remind_at: string })[];
} {
	const inOrder = [...reminders].sort(
		(a, b) => Number(a.kind === 'overdue') - Number(b.kind === 'overdue')
	);
	const coming: (ReviewReminder & { remind_at: string })[] = [];
	for (const reminder of inOrder) {
		if (reminder.remind_at === null) continue;
		coming.push({ ...reminder, remind_at: reminder.remind_at });
		if (!reminder.off) break;
	}
	return { sent: inOrder.findLast((r) => r.sent_at !== null)?.sent_at ?? null, coming };
}
