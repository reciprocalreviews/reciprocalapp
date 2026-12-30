<script lang="ts">
	import type { AutosaveStatus } from '#lib/data/autosave.js';
	import Text from '#lib/locales/Text.svelte';
	import Button from './Button.svelte';

	/** Where a form that saves itself has got to. Follows the form down the page, since the change
	 * being saved is wherever its writer is. */
	let {
		status,
		savedAt,
		tooLong = false,
		retry,
		reload,
		testid
	}: {
		status: AutosaveStatus;
		savedAt: string;
		/** Held back until a field is shortened */
		tooLong?: boolean;
		retry: () => void;
		/** Load what was saved somewhere else, losing what is here */
		reload: () => void;
		testid: string;
	} = $props();

	const time = $derived(
		new Date(savedAt).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })
	);
</script>

<div
	class="status"
	role="status"
	data-testid="{testid}-status"
	data-status={tooLong ? 'long' : status}
>
	{#if status === 'stale'}
		<Text path={(l) => l.page.submissionDraft.status.stale} />
		<Button
			strings={(l) => l.page.submissionDraft.button.reload}
			testid="{testid}-reload"
			action={reload}
		/>
	{:else if tooLong}
		<Text path={(l) => l.page.submissionDraft.status.tooLong} />
	{:else if status === 'failed'}
		<Text path={(l) => l.page.submissionDraft.status.failed} />
		<Button
			strings={(l) => l.page.submissionDraft.button.retry}
			testid="{testid}-retry"
			action={retry}
		/>
	{:else if status === 'saved'}
		<Text path={(l) => l.page.submissionDraft.status.saved} inputs={{ time }} />
	{:else}
		<Text path={(l) => l.page.submissionDraft.status.saving} />
	{/if}
</div>

<style>
	.status {
		position: sticky;
		bottom: 0;
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: var(--spacing);
		padding: var(--spacing);
		background: var(--background-color);
		border-top: var(--border-width) solid var(--border-color);
		font-size: var(--small-font-size);
	}
</style>
