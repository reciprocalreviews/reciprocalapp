<script lang="ts">
	import type { ReviewReminder, ReviewReminderKind } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Row from '#lib/components/Row.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { showDay } from '#lib/data/invitation.js';
	import { readWording } from '#lib/data/paperMail.js';
	import { describeReminders } from '#lib/data/reviewReminders.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	let {
		reminders,
		busy,
		edit
	}: {
		/** One person's reminders about their review */
		reminders: ReviewReminder[];
		/** Whether one of this person's emails is already open */
		busy: boolean;
		/** Open a reminder's email to change it */
		edit: (kind: ReviewReminderKind) => void;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();
	const cell = $derived(locale().page.submission.cell);
	const { sent, coming } = $derived(describeReminders(reminders));
</script>

{#if sent !== null}
	<em data-testid="review-reminded">{cell.reminded.replace('{date}', showDay(sent))}</em>
{/if}
{#each coming as reminder (reminder.kind)}
	{@const late = reminder.kind === 'overdue'}
	{@const message = readWording(reminder.message)}
	<em data-testid="review-reminder-{reminder.kind}">
		{reminder.off
			? late
				? cell.overdueOff
				: cell.dueSoonOff
			: (late ? cell.overdueOn : cell.remindOn).replace(
					'{date}',
					showDay(reminder.remind_at)
				)}{#if !reminder.off && message !== null}{' '}({cell.reworded}){/if}
	</em>
	<Row>
		{#if !reminder.off}
			<Button
				small
				background={false}
				testid="edit-reminder-{reminder.kind}"
				strings={(l) => l.page.submission.button.editReminder}
				active={!busy}
				action={() => edit(reminder.kind)}
			/>
		{/if}
		<Button
			small
			background={false}
			testid="toggle-reminder-{reminder.kind}"
			strings={(l) =>
				reminder.off
					? l.page.submission.button.sendReminder
					: l.page.submission.button.stopReminder}
			active={!busy}
			action={async () => {
				await handle(
					db().setReviewReminder(reminder.assignment, reminder.kind, reminder.off, message)
				);
			}}
		/>
	</Row>
{/each}
