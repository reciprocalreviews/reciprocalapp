<script lang="ts">
	import Link from '#lib/components/Link.svelte';
	import ReviewAnswers from '#lib/components/ReviewAnswers.svelte';
	import Row from '#lib/components/Row.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import { showDay } from '#lib/data/invitation.js';
	import type { MyReview, SubmittedReview } from '#lib/data/review.js';
	import Text from '#lib/locales/Text.svelte';

	/** The submitted reviews of a paper that the viewer may read. */
	let {
		reviews,
		mine,
		viewer,
		paper
	}: {
		reviews: SubmittedReview[];
		/** The viewer's own, which they may be able to revise */
		mine: MyReview[];
		viewer: string;
		/** The paper's address */
		paper: string;
	} = $props();
</script>

{#each reviews as review (review.id)}
	<article data-testid="paper-review">
		<h3>
			{review.role_name}:
			{#if review.scholar === viewer}<Text path={(l) => l.page.submission.reviews.yours} />
			{:else if review.scholar !== null}<ScholarLink id={review.scholar} />
			{:else}<Text path={(l) => l.page.submission.reviews.erased} />{/if}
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
		<ReviewAnswers
			answers={review.answers}
			own={review.scholar === viewer}
			under={3}
			testid="paper-review-answers"
		/>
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
