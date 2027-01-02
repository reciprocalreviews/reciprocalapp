<script lang="ts">
	import Feedback from '#lib/components/Feedback.svelte';
	import Page from '#lib/components/Page.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import SubmissionLink from '#lib/components/SubmissionLink.svelte';
	import { conversationName } from '#lib/data/messages.js';
	import { venueBarName } from '#lib/data/venueBarLinks.js';
	import Text from '#lib/locales/Text.svelte';
	import { page } from '$app/state';
	import { venuePath } from '#lib/data/venuePath.js';
	import { tick } from 'svelte';
	import type { PageData } from './$types';
	import Reviews from '../../Reviews.svelte';
	import Conversation from './Conversation.svelte';

	let { data }: { data: PageData } = $props();
	const conversation = $derived(data.conversation);
	/** Whether the reviews are open above the discussion */
	let reading = $state(false);

	async function showReview(review: string) {
		reading = true;
		await tick();
		const element = document.getElementById(`review-${review}`);
		element?.scrollIntoView();
		element?.focus();
	}
</script>

{#if conversation === null || data.venue === null}
	<Page title={(l) => l.page.messages.title}>
		<Feedback
			error
			text={(l) => (data.scholar ? l.page.messages.notFound : l.page.messages.notLoggedIn)}
			testid="messages-not-found"
		/>
	</Page>
{:else}
	<Page title={(l) => conversationName(l, conversation)} context={venueBarName(data.venue)}>
		{#snippet subtitle()}<Text path={(l) => l.page.messages.title} />{/snippet}
		{#snippet details()}
			{#if conversation.side === 'editor' && conversation.reviewer !== null}
				<ScholarLink id={conversation.reviewer} />
			{/if}
			<SubmissionLink submission={data.submission} />
		{/snippet}
		{#if data.scholar && data.reviews.length > 0}
			<details bind:open={reading} data-testid="discussed-reviews">
				<summary><Text path={(l) => l.page.messages.reviews} /></summary>
				<Reviews
					reviews={data.reviews}
					mine={data.myReviews}
					viewer={data.scholar.id}
					paper={`/venue/${venuePath(data.venue)}/submission/${page.params.submissionid}`}
					pays={!data.venue.payment_free}
					separate={data.venue.reviews_separate}
					decided={data.submission?.stage === 'decided'}
				/>
			</details>
		{/if}
		<!-- Keyed, because it keeps what is being written. -->
		{#key conversation.id}
			<Conversation
				{conversation}
				messages={data.messages}
				revisions={data.revisions}
				{showReview}
			/>
		{/key}
	</Page>
{/if}
