<script lang="ts">
	import type { PaperConversation } from '#data/types.js';
	import { conversationName } from '#lib/data/messages.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import Link from './Link.svelte';
	import ScholarLink from './ScholarLink.svelte';
	import Status from './Status.svelte';

	/** The conversations about a paper that the viewer is in. */
	let {
		conversations,
		paper
	}: {
		conversations: PaperConversation[];
		/** The paper's address */
		paper: string;
	} = $props();

	const locale = getLocaleContext();
</script>

<ul data-testid="conversations">
	{#each conversations as conversation (conversation.id)}
		<li data-testid="conversation">
			<Link to="{paper}/messages/{conversation.id}" testid="conversation-link">
				{conversationName(locale(), conversation)}
			</Link>
			{#if conversation.side === 'editor' && conversation.reviewer !== null}
				<ScholarLink id={conversation.reviewer} size="small" />
			{/if}
			<span class="count">
				{#if conversation.latest === null}
					<Text path={(l) => l.page.messages.list.none} />
				{:else}
					<Text
						path={(l) => l.page.messages.list[conversation.messages === 1 ? 'one' : 'count']}
						inputs={{ count: conversation.messages.toString() }}
					/>, <Text
						path={(l) => l.page.messages.list.latest}
						inputs={{
							date: new Date(conversation.latest).toLocaleDateString(undefined, {
								dateStyle: 'medium'
							})
						}}
					/>
				{/if}
			</span>
			{#if conversation.unread > 0}
				<Status
					good={false}
					label={(l) =>
						l.page.messages.list.unread.replace('{count}', () => conversation.unread.toString())}
					testid="conversation-unread"
				/>
			{/if}
		</li>
	{/each}
</ul>

<style>
	ul {
		list-style: none;
		margin: 0;
		padding: 0;
		width: 100%;
	}

	li {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: var(--spacing);
		padding-block: calc(var(--spacing) / 2);
	}

	.count {
		font-size: var(--small-font-size);
	}
</style>
