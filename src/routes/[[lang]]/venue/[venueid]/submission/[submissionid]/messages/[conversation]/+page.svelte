<script lang="ts">
	import Feedback from '#lib/components/Feedback.svelte';
	import Page from '#lib/components/Page.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import SubmissionLink from '#lib/components/SubmissionLink.svelte';
	import { conversationName } from '#lib/data/messages.js';
	import { venueBarName } from '#lib/data/venueBarLinks.js';
	import Text from '#lib/locales/Text.svelte';
	import type { PageData } from './$types';
	import Conversation from './Conversation.svelte';

	let { data }: { data: PageData } = $props();
	const conversation = $derived(data.conversation);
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
		<!-- Keyed, because it keeps what is being written. -->
		{#key conversation.id}
			<Conversation {conversation} messages={data.messages} />
		{/key}
	</Page>
{/if}
