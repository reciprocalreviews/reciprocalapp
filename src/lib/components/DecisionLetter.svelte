<script lang="ts">
	import type { AuthorReview } from '#lib/data/paperDecisions.js';
	import { showDay } from '#lib/data/invitation.js';
	import { reviewerName } from '#lib/data/reviewerLabels.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import Prose from './Prose.svelte';
	import ReviewAnswers from './ReviewAnswers.svelte';
	import ScholarLink from './ScholarLink.svelte';
	import Tokens from './Tokens.svelte';

	/** A decision as the authors of a paper read it: the letter, what a revision needs, and the
	 * reviews. The same before it is released as after, so an editor sees what they are sending. */
	let {
		name = null,
		letter,
		reason = null,
		revision = null,
		reviews,
		under
	}: {
		/** What was decided, unless it is said just above */
		name?: string | null;
		letter: string;
		/** Why it replaced the decision before it */
		reason?: string | null;
		/** For one that asks for a revision */
		revision?: { due: string | null; cost: number } | null;
		/** Null where the viewer isn't shown them here */
		reviews: AuthorReview[] | null;
		/** The level of the heading this sits beneath, from 2 to 3 */
		under: 2 | 3;
	} = $props();

	const locale = getLocaleContext();
	const level = $derived(under + 1);
</script>

<article data-testid="decision-letter">
	{#if name !== null}<p><strong data-testid="decision-name">{name}</strong></p>{/if}
	{#if reason !== null}
		<div class="reason" data-testid="decision-reason">
			<strong><Text path={(l) => l.page.submission.decision.reason} /></strong>
			<Prose text={reason} {under} />
		</div>
	{/if}
	<Prose text={letter} {under} />
	{#if revision !== null}
		<p data-testid="decision-revision">
			{#if revision.due === null}<Text path={(l) => l.page.submission.decision.noDue} />
			{:else}<Text
					markdown
					path={(l) => l.page.submission.decision.due}
					inputs={{ date: showDay(revision.due) }}
				/>{/if}
			{#if revision.cost > 0}
				{@const [before, after] = locale().page.submission.decision.cost.split('{cost}')}
				{before}<Tokens amount={revision.cost} />{after}
			{/if}
		</p>
	{/if}
	{#if reviews !== null}
		{#each reviews as review, index (index)}
			<section data-testid="decision-review">
				<svelte:element this={`h${level}`}>
					{reviewerName(locale(), review)}{#if !review.hidden}:{' '}
						{#if review.scholar !== null}<ScholarLink id={review.scholar} />
						{:else}<Text path={(l) => l.page.submission.decision.erased} />{/if}
					{/if}
				</svelte:element>
				<ReviewAnswers
					answers={review.answers}
					own={false}
					audiences={false}
					under={level}
					testid="decision-review-answers"
				/>
			</section>
		{:else}
			<p data-testid="decision-no-reviews">
				<em><Text path={(l) => l.page.submission.decision.noReviews} /></em>
			</p>
		{/each}
	{/if}
</article>

<style>
	article,
	section {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
		box-sizing: border-box;
		width: 100%;
	}

	article {
		padding: var(--spacing);
		border: var(--border-width) solid var(--border-color);
		border-radius: var(--roundedness);
	}

	.reason {
		padding-inline-start: var(--spacing);
		border-inline-start: var(--border-width) solid var(--border-color);
	}

	section {
		padding-block-start: var(--spacing);
		border-top: var(--border-width) solid var(--border-color);
	}

	p,
	h3,
	h4 {
		margin: 0;
	}
</style>
