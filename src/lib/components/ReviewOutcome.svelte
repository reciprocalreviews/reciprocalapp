<script lang="ts">
	import { showDay } from '#lib/data/invitation.js';
	import type { ReviewDecision } from '#lib/data/review.js';
	import Text from '#lib/locales/Text.svelte';
	import Prose from './Prose.svelte';
	import Status from './Status.svelte';

	/** How a submitted review was answered, to its writer or to whoever answers it. */
	let {
		outcome,
		message,
		paid,
		decided_at,
		submitted_at,
		own,
		pays,
		under
	}: ReviewDecision & {
		submitted_at: string | null;
		/** Whether the viewer wrote it */
		own: boolean;
		/** Whether the venue pays its reviewers */
		pays: boolean;
		/** The level of the heading this sits beneath */
		under: number;
	} = $props();
</script>

{#if outcome !== null && decided_at !== null}
	<div class="outcome" data-testid="review-outcome" data-outcome={outcome}>
		<p>
			{#if own}
				<strong>
					<Text
						path={(l) => l.page.submission.reviews.answeredYours[outcome]}
						inputs={{ date: showDay(decided_at) }}
					/>
				</strong>
			{:else}
				<Status
					good={outcome === 'accepted'}
					neutral={outcome === 'returned'}
					label={(l) =>
						l.page.submission.reviews.answered[outcome].replace('{date}', showDay(decided_at))}
				/>
			{/if}
			{#if pays && outcome !== 'returned'}
				{' '}<Text
					path={(l) =>
						l.page.submission.reviews[
							own ? (paid ? 'paidYou' : 'unpaidYou') : paid ? 'paid' : 'unpaid'
						]}
				/>
			{/if}
			{#if !own && outcome === 'accepted' && submitted_at !== null && submitted_at > decided_at}
				{' '}<em><Text path={(l) => l.page.submission.reviews.revisedSince} /></em>
			{/if}
		</p>
		{#if message}
			<blockquote><Prose text={message} {under} /></blockquote>
		{/if}
	</div>
{:else if !own && submitted_at !== null}
	<p data-testid="review-waiting">
		<Status good={false} label={(l) => l.page.submission.reviews.waiting} />
	</p>
{/if}

<style>
	.outcome {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
	}

	p {
		margin: 0;
	}

	blockquote {
		margin: 0;
		padding-inline-start: var(--spacing);
		border-inline-start: var(--border-width) solid var(--border-color);
	}
</style>
