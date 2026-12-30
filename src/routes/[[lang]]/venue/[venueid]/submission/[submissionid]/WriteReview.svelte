<script lang="ts">
	import { goto } from '$app/navigation';
	import Alert from '#lib/components/Alert.svelte';
	import Button from '#lib/components/Button.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { showDay } from '#lib/data/invitation.js';
	import { addError } from '#routes/feedback.svelte.js';

	/** Takes someone assigned to a paper to the review they owe. */
	let {
		assignment,
		role,
		due,
		started,
		paper
	}: {
		assignment: string;
		role: string;
		due: string | null;
		started: boolean;
		/** The paper's address */
		paper: string;
	} = $props();

	const db = getDB();
</script>

<Alert
	tone="attention"
	text={(l) =>
		l.page.submission.reviews[
			started ? (due ? 'continueDue' : 'continue') : due ? 'writeDue' : 'write'
		]}
	inputs={{ role, date: due ? showDay(due) : '' }}
	testid="review-owed"
>
	{#snippet action()}
		<Button
			strings={(l) => l.page.submission.reviews.button[started ? 'continue' : 'start']}
			testid="write-review"
			action={async () => {
				const { data, error } = await db().startReview(assignment);
				if (error) return addError(error);
				if (data !== undefined) await goto(`${paper}/review/${data}`);
			}}
		/>
	{/snippet}
</Alert>
