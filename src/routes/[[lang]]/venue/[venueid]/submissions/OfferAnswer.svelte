<script lang="ts">
	import Button from '#lib/components/Button.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import { offerQuestion } from '#lib/data/expertisePrompts.js';

	/** What a volunteer says they can evaluate in one submission, asked when they offer to
	 * review it. An offer used to be one click, so an approver choosing between volunteers knew
	 * nothing about why any of them fit the paper; the answer now travels with the offer to the
	 * approvers, and to no one else. */
	let {
		prompt,
		role,
		submit,
		cancel,
		testid
	}: {
		/** The venue's wording of the question, or null for the default. */
		prompt: string | null;
		/** The role's name, for the button's tip. */
		role: string;
		submit: (expertise: string) => Promise<unknown>;
		cancel: () => void;
		testid: string;
	} = $props();

	/** Local, so the realtime refetch every write triggers cannot clear a half-written answer. */
	let expertise = $state('');
</script>

<div class="offer" data-testid={testid}>
	<TextField
		bind:text={expertise}
		strings={(l) => ({
			label: offerQuestion(prompt, l),
			placeholder: l.view.expertisePrompts.offer.expertise.placeholder
		})}
		valid={(text) =>
			text.trim().length > 0 ? undefined : (l) => l.view.expertisePrompts.offer.expertise.invalid}
		inline={false}
		stretch
		maxLines={6}
		testid="{testid}-expertise"
	/>
	<div class="actions">
		<Button
			strings={(l) => ({
				tip: l.view.expertisePrompts.offer.submit.tip.replaceAll('{role}', role),
				label: l.view.expertisePrompts.offer.submit.label
			})}
			active={expertise.trim().length > 0}
			testid="{testid}-submit"
			action={() => submit(expertise.trim())}
		/>
		<Button
			strings={(l) => l.view.expertisePrompts.offer.cancel}
			testid="{testid}-cancel"
			action={cancel}
		/>
	</div>
</div>

<style>
	.offer {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
		min-width: 16em;
	}

	.actions {
		display: flex;
		gap: var(--spacing);
		flex-wrap: wrap;
	}
</style>
