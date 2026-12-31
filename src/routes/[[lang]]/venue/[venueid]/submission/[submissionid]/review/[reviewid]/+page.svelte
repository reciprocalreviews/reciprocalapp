<script lang="ts">
	import Feedback from '#lib/components/Feedback.svelte';
	import Page from '#lib/components/Page.svelte';
	import ReviewOutcome from '#lib/components/ReviewOutcome.svelte';
	import ReviewAnswers from '#lib/components/ReviewAnswers.svelte';
	import { answersGiven } from '#lib/data/review.js';
	import { venueBarName } from '#lib/data/venueBarLinks.js';
	import type { PageData } from './$types';
	import ReviewForm from './ReviewForm.svelte';

	let { data }: { data: PageData } = $props();
</script>

{#if data.review === null || data.venue === null}
	<Page title={(l) => l.page.review.title}>
		<Feedback
			error
			text={(l) => (data.scholar ? l.page.review.notFound : l.page.review.notLoggedIn)}
			testid="review-not-found"
		/>
	</Page>
{:else}
	<Page title={(l) => l.page.review.title} context={venueBarName(data.venue)}>
		<ReviewOutcome {...data.review} own pays={!data.venue.payment_free} under={2} />
		{#if data.review.open && data.submission !== null}
			<!-- Keyed, because the form keeps its own copy of the review it opened with. -->
			{#key data.review.id}
				<ReviewForm
					venue={data.venue}
					submission={data.submission}
					review={data.review}
					submitted={data.submitted}
					due={data.due}
				/>
			{/key}
		{:else}
			{#if data.review.outcome !== 'withheld'}
				<Feedback text={(l) => l.page.review.closed} testid="review-closed" />
			{/if}
			{#if data.submitted === null}
				<Feedback text={(l) => l.page.review.notSubmitted} testid="review-not-submitted" />
			{/if}
			<ReviewAnswers
				answers={data.submitted?.answers ?? answersGiven(data.review.form, data.review.draft)}
				own
				separate={data.review.separate}
				withheld={data.review.outcome === 'withheld'}
				under={2}
				testid="review-answers"
			/>
		{/if}
	</Page>
{/if}
