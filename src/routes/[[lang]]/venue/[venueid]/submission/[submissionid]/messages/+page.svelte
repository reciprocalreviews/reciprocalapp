<script lang="ts">
	import { page } from '$app/state';
	import Conversations from '#lib/components/Conversations.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Page from '#lib/components/Page.svelte';
	import SubmissionLink from '#lib/components/SubmissionLink.svelte';
	import { venueBarName } from '#lib/data/venueBarLinks.js';
	import { venuePath } from '#lib/data/venuePath.js';
	import type { PageData } from './$types';

	let { data }: { data: PageData } = $props();
</script>

{#if data.venue === null || data.conversations.length === 0}
	<Page title={(l) => l.page.messages.title}>
		<Feedback
			error
			text={(l) => (data.scholar ? l.page.messages.notFound : l.page.messages.notLoggedIn)}
			testid="messages-not-found"
		/>
	</Page>
{:else}
	<Page title={(l) => l.page.messages.title} context={venueBarName(data.venue)}>
		{#snippet details()}<SubmissionLink submission={data.submission} />{/snippet}
		<Conversations
			conversations={data.conversations}
			paper="/venue/{venuePath(data.venue)}/submission/{page.params.submissionid}"
		/>
	</Page>
{/if}
