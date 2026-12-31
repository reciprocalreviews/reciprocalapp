<script lang="ts">
	import {
		byTemplate,
		changedMessages,
		usualWording,
		type EmailMessages,
		type Notice,
		type PaperMail
	} from '#lib/data/paperMail.js';
	import Text from '#lib/locales/Text.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { untrack } from 'svelte';
	import type { EmailVenue } from '../../email/emailShell';
	import { VenueEmails, type VenueEmail, type VenueEmailType } from '../../email/templates';
	import Button from './Button.svelte';
	import EmailPreview from './EmailPreview.svelte';
	import Feedback from './Feedback.svelte';
	import Row from './Row.svelte';
	import Tag from './Tag.svelte';
	import Tip from './Tip.svelte';
	import WordingEditor from './WordingEditor.svelte';

	/** The emails an action is about to send, as they will arrive, each with a way to change it for
	 * this once. The caller sends `changedMessages(mail, messages)` with the action, and waits for
	 * `messagesReady(messages)`. */
	let {
		notices,
		mail,
		venue,
		messages = $bindable()
	}: {
		notices: Notice[];
		/** Null when how the venue words its emails couldn't be read, so there is nothing to show */
		mail: PaperMail | null;
		venue: EmailVenue;
		messages: EmailMessages;
	} = $props();

	const locale = getLocaleContext();
	const text = $derived(locale().component.emailNotice);
	const names = $derived(locale().view.venueEmails.email);

	const emails = $derived(byTemplate(notices));
	const changed = $derived(mail === null ? {} : changedMessages(mail, messages));

	let editing = $state<VenueEmailType>();
	/** Which are open, when there are several. One closed isn't drawn, as it would have no height. */
	let open = $state<Partial<Record<VenueEmailType, boolean>>>({});

	const db = getDB();
	/** Which won't reach anyone, by what was asked. The page's data is replaced by every reload, so
	 * this asks again only when the question changes. */
	let unreached = $state<Record<string, boolean>>({});
	const question = ({ event, about, to }: Notice) => JSON.stringify([event, about, to]);
	const questions = $derived(
		JSON.stringify(
			emails.filter(({ notice }) => notice.about).map(({ notice }) => question(notice))
		)
	);
	$effect(() => {
		const asked: string[] = JSON.parse(questions);
		for (const key of asked) {
			if (untrack(() => unreached[key]) !== undefined) continue;
			const [event, about, to] = JSON.parse(key);
			void db()
				.emailReaches(event, about, to)
				.then((reaches) => (unreached[key] = !reaches));
		}
	});

	const about = (template: VenueEmailType): VenueEmail => VenueEmails[template];
</script>

{#snippet email(mail: PaperMail, template: VenueEmailType, notice: Notice)}
	{@const message = messages[template]}
	{@const [many, count] =
		(notice.each ?? 0) > 1
			? ['each' as const, notice.each]
			: (notice.copies ?? 0) > 1
				? ['copies' as const, notice.copies]
				: ['all' as const, notice.all]}
	{#if count !== undefined && count > 1}
		<Tip border={false}>
			<Text path={(l) => l.component.emailNotice[many]} inputs={{ count: count.toString() }} />
		</Tip>
	{/if}
	{#if about(template).unsaid !== undefined && about(template).to === 'authors'}
		<Tip border={false}>{text.tokens}</Tip>
	{/if}
	{#if editing === template && message !== undefined}
		<Tip>{text.once}</Tip>
		<WordingEditor
			{template}
			event={notice.event}
			args={notice.args}
			bind:subject={message.subject}
			bind:body={message.body}
			{venue}
			replyTo={mail.replyTo}
			note={text.fixed}
		/>
		<Row>
			<Button
				strings={(l) => l.component.emailNotice.done}
				action={() => (editing = undefined)}
				testid="notice-done"
			/>
			{#if changed[template]}
				<Button
					strings={(l) => l.component.emailNotice.undo}
					action={() => {
						delete messages[template];
						editing = undefined;
					}}
					testid="notice-undo"
				/>
			{/if}
		</Row>
	{:else}
		<EmailPreview
			event={notice.event}
			args={notice.args}
			wording={message ?? usualWording(mail, template)}
			{venue}
			replyTo={mail.replyTo}
			testid="notice-preview"
		/>
		<Row>
			<Button
				strings={(l) => l.component.emailNotice.edit}
				action={() => {
					messages[template] ??= usualWording(mail, template);
					editing = template;
				}}
				testid="notice-edit"
			/>
		</Row>
	{/if}
{/snippet}

<div class="notices" data-testid="email-notice">
	{#if mail === null}
		<Feedback text={(l) => l.component.emailNotice.unknown} />
	{:else}
		{#each emails as { template, notice } (template)}
			{#if unreached[question(notice)]}
				<p data-testid="notice-unreached">
					<Text
						path={(l) => l.component.emailNotice.unreached}
						inputs={{ email: names[template].name }}
					/>
				</p>
			{:else if emails.length === 1}
				<p>
					<strong><Text path={(l) => l.component.emailNotice.sends} /></strong>
					{names[template].name}
					{#if changed[template]}<Tag testid="notice-changed">{text.changed}</Tag>{/if}
				</p>
				{@render email(mail, template, notice)}
			{:else}
				<details
					data-testid="notice-{template}"
					ontoggle={(event) => (open[template] = event.currentTarget.open)}
				>
					<summary>
						<strong><Text path={(l) => l.component.emailNotice.sends} /></strong>
						{names[template].name}
						{#if changed[template]}<Tag testid="notice-changed">{text.changed}</Tag>{/if}
					</summary>
					{#if open[template]}
						<div class="notices">{@render email(mail, template, notice)}</div>
					{/if}
				</details>
			{/if}
		{/each}
	{/if}
</div>

<style>
	.notices {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
		width: 100%;
	}

	p {
		margin: 0;
	}

	summary {
		cursor: pointer;
	}

	details .notices {
		padding-block-start: var(--spacing);
	}
</style>
