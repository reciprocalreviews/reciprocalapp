<script lang="ts">
	import type { ExtensionRequest } from '#data/types.js';
	import { dayIn, dayOf, endOfDay, validDueDay } from '#lib/data/invitation.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { onMount, untrack } from 'svelte';
	import Button from './Button.svelte';
	import DateField from './DateField.svelte';
	import Row from './Row.svelte';
	import TextField from './TextField.svelte';

	/** Someone assigned to a paper asks for a later due date, and says why if they like. */
	let {
		due,
		request,
		ask,
		close
	}: {
		/** When it is due now */
		due: string;
		/** What they already asked for, if it hasn't been answered, to change */
		request: ExtensionRequest | undefined;
		/** False if it failed, to leave this open */
		ask: (due: string, reason: string) => Promise<unknown>;
		close: () => void;
	} = $props();

	const locale = getLocaleContext();

	// Apart from the page's data, which every reload replaces.
	const now = untrack(() => dayOf(due));
	let day = $state(untrack(() => (request ? dayOf(request.due_at) : laterThan(now))));
	let reason = $state(untrack(() => request?.reason ?? ''));

	/** A week more than they have, or than today when that has gone by. */
	function laterThan(current: string) {
		const week = 7 * 24 * 60 * 60 * 1000;
		const from = Math.max(new Date(current).getTime(), Date.now());
		return new Date(from + week).toISOString().slice(0, 10);
	}
	const later = (day: string) => validDueDay(day) && day > now;
	const short = (text: string) => text.trim().length <= 1000;

	let panel = $state<HTMLElement>();
	onMount(() => panel?.focus());
</script>

<div
	class="ask"
	role="group"
	aria-label={locale().page.submission.button.askForTime.tip}
	tabindex="-1"
	bind:this={panel}
	data-testid="ask-for-time-form"
>
	<p>{locale().page.submission.button.askForTime.tip}</p>
	<DateField
		bind:day
		strings={(l) => l.page.submission.field.newDue}
		valid={later}
		min={dayIn(1)}
		max={dayIn(365)}
		testid="ask-due"
	/>
	<TextField
		bind:text={reason}
		strings={(l) => l.page.submission.field.extensionReason}
		inline={false}
		valid={(text) =>
			short(text) ? undefined : (l) => l.page.submission.field.extensionReason.invalid}
		testid="ask-reason"
	/>
	<Row>
		<Button
			strings={(l) => l.page.submission.button.sendAskForTime}
			active={later(day) && short(reason)}
			action={async () => {
				if ((await ask(endOfDay(day), reason.trim())) !== false) close();
			}}
			testid="ask-for-time-send"
		/>
		<Button
			strings={(l) => l.component.emailNotice.close}
			background={false}
			action={close}
			testid="ask-for-time-close"
		/>
	</Row>
</div>

<style>
	.ask {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
		box-sizing: border-box;
		width: 100%;
		/* As in SendEmail: stay on screen rather than span a table that scrolls sideways. */
		position: sticky;
		inset-inline-start: var(--spacing);
		max-width: calc(100vw - var(--spacing) * 4);
		padding: var(--spacing);
		border: var(--border-width) solid var(--border-color);
		border-radius: var(--roundedness);
	}

	p {
		margin: 0;
	}
</style>
