<script lang="ts">
	import { beforeNavigate, invalidate } from '$app/navigation';
	import type { PaperConversation, PaperMessage, ReviewRevision } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import Note from '#lib/components/Note.svelte';
	import Prose from '#lib/components/Prose.svelte';
	import RichTextField from '#lib/components/RichTextField.svelte';
	import Row from '#lib/components/Row.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { conversationAudience, LONGEST_MESSAGE, withRevisions } from '#lib/data/messages.js';
	import { reviewerName } from '#lib/data/reviewerLabels.js';
	import type LocaleText from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';
	import { onMount } from 'svelte';

	let {
		conversation,
		messages,
		revisions,
		showReview
	}: {
		conversation: PaperConversation;
		messages: PaperMessage[];
		/** Reviews changed since a discussion opened. None in any other conversation. */
		revisions: ReviewRevision[];
		/** Open the reviews at one of them */
		showReview: (review: string) => void;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();

	/** What is being written, which is kept nowhere but here */
	let text = $state('');
	/** The message being edited, and what it will say */
	let editing = $state<{ id: string; text: string; was: string }>();

	const unsent = $derived(
		text.trim() !== '' || (editing !== undefined && editing.text !== editing.was)
	);
	const sendable = (body: string) => body.trim() !== '' && body.length <= LONGEST_MESSAGE;
	const short = (body: string) =>
		body.length > LONGEST_MESSAGE ? (l: LocaleText) => l.page.messages.tooLong : undefined;
	const last = $derived(messages.at(-1)?.id);

	/** Everything on the page counts as read once the viewer could have seen it. */
	let read: string | undefined;
	function markRead() {
		if (last === undefined || last === read || document.visibilityState !== 'visible') return;
		read = last;
		// Quietly: nothing they can do about it, and it is tried again with the next message.
		void db().markRead(last);
	}
	$effect(() => {
		if (last !== undefined) markRead();
	});

	function refresh() {
		if (document.visibilityState === 'visible') void invalidate('paper:messages');
	}
	onMount(() => {
		const timer = setInterval(refresh, 60_000);
		return () => clearInterval(timer);
	});

	async function send() {
		if (await handle(db().postMessage(conversation.id, text))) text = '';
	}

	async function save() {
		if (editing === undefined) return;
		if (await handle(db().editMessage(editing.id, editing.text))) editing = undefined;
	}

	beforeNavigate(({ cancel, willUnload, from, to }) => {
		// A link to somewhere on this page leaves what is being written alone.
		if (!unsent || (!willUnload && from?.url.pathname === to?.url.pathname)) return;
		// Closing the tab: the browser asks.
		if (willUnload || !confirm(locale().page.messages.leave)) cancel();
	});

	const when = (date: string) =>
		new Date(date).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });

	/** What to call whoever wrote a message, before their name if the viewer is told it. */
	function by(message: PaperMessage): string {
		const { you, editor, author, admin } = locale().page.messages.by;
		if (message.mine) return you;
		if (message.side === 'author') return author;
		if (message.side === 'reviewer')
			return reviewerName(locale(), { ...message, role_name: message.role_name ?? '' });
		return message.role_name === null
			? admin
			: editor.replace('{role}', () => message.role_name ?? '');
	}
</script>

<svelte:document
	onvisibilitychange={() => {
		markRead();
		refresh();
	}}
/>

<Note path={(l) => conversationAudience(l, conversation)} />

<!-- A log, so that a screen reader says what arrives while the page is open. -->
<div role="log" aria-label={locale().page.messages.title} data-testid="messages">
	{#each withRevisions(messages, revisions) as { message, revision } (message?.id ?? `${revision?.review}-${revision?.version}`)}
		{#if revision}
			<div class="revision" data-testid="review-revised">
				<Button
					strings={(l) => ({
						label: revision.mine
							? l.page.messages.revisedMine
							: l.page.messages.revised.replace('{reviewer}', () => reviewerName(l, revision)),
						tip: l.page.messages.reviews
					})}
					small
					background={false}
					action={() => showReview(revision.review)}
				/>
				<time datetime={revision.submitted_at}>{when(revision.submitted_at)}</time>
			</div>
		{:else if message}
			<article data-testid="message">
				<div class="by">
					<strong>{by(message)}</strong>
					<!-- Who wrote it, to an editor, and among authors. -->
					{#if !message.mine && (conversation.side === 'editor' || message.side === 'author' || message.writer !== null)}
						{#if message.writer !== null}<ScholarLink id={message.writer} size="small" />
						{:else}<Text path={(l) => l.page.messages.by.erased} />{/if}
					{/if}
					<time datetime={message.created_at}>{when(message.created_at)}</time>
					{#if message.edited_at !== null}
						<em data-testid="message-edited"><Text path={(l) => l.page.messages.edited} /></em>
					{/if}
				</div>
				{#if message.withdrawn}
					<em data-testid="message-withdrawn">
						<Text
							path={(l) => l.page.messages[message.body === '' ? 'withdrawn' : 'withdrawnVisible']}
						/>
					</em>
				{/if}
				{#if message.hidden}
					<em data-testid="message-hidden">
						<Text
							path={(l) =>
								l.page.messages[
									message.mine
										? 'hiddenMine'
										: conversation.side === 'editor'
											? 'hiddenVisible'
											: 'hidden'
								]}
						/>
					</em>
				{/if}
				{#if editing?.id === message.id}
					<Form>
						<RichTextField
							bind:text={editing.text}
							strings={(l) => l.page.messages.field.edit}
							valid={short}
							under={2}
							testid="message-edit-field"
						/>
						<Row>
							<Button
								strings={(l) => l.page.messages.button.save}
								active={sendable(editing.text) && editing.text !== editing.was}
								action={save}
								testid="message-save"
							/>
							<Button
								strings={(l) => l.page.messages.button.cancel}
								background={false}
								action={() => (editing = undefined)}
								testid="message-cancel"
							/>
						</Row>
					</Form>
				{:else if message.body !== ''}
					<Prose text={message.body} under={2} testid="message-body" />
				{/if}
				{#if message.mine && !message.withdrawn && editing?.id !== message.id}
					<Row>
						{#if message.editable}
							<Button
								strings={(l) => l.page.messages.button.edit}
								small
								action={() => (editing = { id: message.id, text: message.body, was: message.body })}
								testid="message-edit"
							/>
						{/if}
						<Button
							strings={(l) => l.page.messages.button.withdraw}
							small
							action={async () => {
								await handle(db().withdrawMessage(message.id));
							}}
							testid="message-withdraw"
						/>
					</Row>
				{/if}
				{#if conversation.kind === 'reviewers' && conversation.side === 'editor' && message.side === 'reviewer'}
					<Row>
						<Button
							strings={(l) => l.page.messages.button[message.hidden ? 'show' : 'hide']}
							small
							action={async () => {
								await handle(db().hideMessage(message.id, !message.hidden));
							}}
							testid="message-hide"
						/>
					</Row>
				{/if}
			</article>
		{/if}
	{:else}
		<Text path={(l) => l.page.messages.empty} />
	{/each}
</div>

{#if conversation.open}
	<Form>
		<RichTextField
			bind:text
			strings={(l) => l.page.messages.field.message}
			valid={short}
			under={2}
			testid="message-field"
		/>
		<Note path={(l) => l.page.messages.told} />
		<Button
			strings={(l) => l.page.messages.button.send}
			active={sendable(text)}
			action={send}
			testid="message-send"
		/>
	</Form>
{:else}
	<Feedback
		text={(l) =>
			l.page.messages[
				conversation.kind === 'authors'
					? 'closedAuthors'
					: conversation.kind === 'reviewers'
						? 'closedReviewers'
						: 'closed'
			]}
		testid="messages-closed"
	/>
{/if}

<style>
	[role='log'] {
		display: flex;
		flex-direction: column;
		width: 100%;
	}

	article {
		display: flex;
		flex-direction: column;
		gap: calc(var(--spacing) / 2);
		padding-block: var(--spacing);
		border-block-end: var(--border-width) solid var(--border-color);
	}

	.revision {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: var(--spacing);
		padding-block: var(--spacing);
		border-block-end: var(--border-width) solid var(--border-color);
	}

	.by {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: var(--spacing);
	}

	time {
		font-size: var(--small-font-size);
	}
</style>
