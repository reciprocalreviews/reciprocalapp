<script lang="ts">
	import ReviewOutcome from '#lib/components/ReviewOutcome.svelte';
	import Link from '#lib/components/Link.svelte';
	import Note from '#lib/components/Note.svelte';
	import ReviewAnswers from '#lib/components/ReviewAnswers.svelte';
	import Row from '#lib/components/Row.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import { showDay } from '#lib/data/invitation.js';
	import type { MyReview, SubmittedReview } from '#lib/data/review.js';
	import { reviewerName } from '#lib/data/reviewerLabels.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import type { Snippet } from 'svelte';

	/** The submitted reviews of a paper that the viewer may read. */
	let {
		reviews,
		mine,
		viewer,
		paper,
		pays,
		separate,
		decided,
		answer
	}: {
		reviews: SubmittedReview[];
		/** The viewer's own, which they may be able to revise */
		mine: MyReview[];
		viewer: string;
		/** The paper's address */
		paper: string;
		/** Whether the venue pays its reviewers */
		pays: boolean;
		/** Whether the venue keeps reviews separate until a decision */
		separate: boolean;
		/** Whether there has been a decision, after which no more reviews will appear */
		decided: boolean;
		/** What whoever answers a review can do about it, where they can */
		answer?: Snippet<[SubmittedReview]>;
	} = $props();

	const locale = getLocaleContext();
	/** Someone who has reviewed the paper reads the others' (public._reads_reviews). What this says
	 * never depends on whether there are any. */
	const reviewer = $derived(
		mine.some(({ submitted_at, outcome }) => submitted_at !== null && outcome !== 'withheld')
	);
</script>

{#if reviewer && !decided}
	<Note path={(l) => l.page.submission.reviews[separate ? 'othersSeparate' : 'others']} />
{/if}

{#each reviews as review (review.id)}
	<article data-testid="paper-review" id="review-{review.id}" tabindex="-1">
		<h3>
			{reviewerName(locale(), review)}{#if !review.hidden}:{' '}
				{#if review.scholar === viewer}<Text path={(l) => l.page.submission.reviews.yours} />
				{:else if review.scholar !== null}<ScholarLink id={review.scholar} />
				{:else}<Text path={(l) => l.page.submission.reviews.erased} />{/if}
			{/if}
		</h3>
		<Row>
			<em>
				<Text
					path={(l) => l.page.submission.reviews[review.version === 1 ? 'submitted' : 'revised']}
					inputs={{ date: showDay(review.submitted_at) }}
				/>
			</em>
			{#if mine.some(({ id, open }) => id === review.id && open)}
				<Link to="{paper}/review/{review.id}" testid="revise-review">
					<Text path={(l) => l.page.submission.reviews.button.revise.label} />
				</Link>
			{/if}
		</Row>
		<!-- How it was answered is between its writer and the editors. -->
		{#if review.whole}
			<ReviewOutcome {...review} own={review.scholar === viewer} {pays} under={3} />
		{/if}
		<ReviewAnswers
			answers={review.answers}
			own={review.scholar === viewer}
			separate={mine.some(({ id, separate }) => id === review.id && separate)}
			withheld={review.outcome === 'withheld'}
			under={3}
			testid="paper-review-answers"
		/>
		{#if review.partial}<Note path={(l) => l.page.submission.reviews.partial} />{/if}
		{@render answer?.(review)}
	</article>
{/each}

<style>
	article {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
		width: 100%;
		padding-block-end: var(--spacing);
	}

	article + article {
		border-top: var(--border-width) solid var(--border-color);
		padding-block-start: var(--spacing);
	}

	h3 {
		margin: 0;
	}
</style>
