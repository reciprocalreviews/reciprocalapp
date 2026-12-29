<script lang="ts">
	import { validBody, validSubject } from '#lib/data/paperMail.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import type { Snippet } from 'svelte';
	import type { EmailVenue } from '../../email/emailShell';
	import {
		namesIn,
		unknownNames,
		type EmailType,
		type VenueEmailType
	} from '../../email/templates';
	import Button from './Button.svelte';
	import EmailPreview from './EmailPreview.svelte';
	import RichTextField from './RichTextField.svelte';
	import TextField from './TextField.svelte';
	import Tip from './Tip.svelte';

	/** Where the wording of an email is changed, for a venue or for one message, above a preview of
	 * what it sends. */
	let {
		template,
		event,
		args,
		subject = $bindable(),
		body = $bindable(),
		venue,
		replyTo,
		note,
		children
	}: {
		template: VenueEmailType;
		/** Which email the preview is of, when several share a wording */
		event: EmailType;
		args: string[];
		subject: string;
		body: string;
		venue: EmailVenue;
		replyTo: string[];
		/** What to know about the preview */
		note: string;
		/** Shown above the preview */
		children?: Snippet;
	} = $props();

	const locale = getLocaleContext();
	const text = $derived(locale().view.venueEmails);
	const unknown = $derived(unknownNames(template, `${subject}\n${body}`));

	let field = $state<RichTextField>();
</script>

<div class="editor">
	<TextField
		bind:text={subject}
		strings={(l) => l.view.venueEmails.field.subject}
		valid={validSubject}
		stretch
		testid="email-subject"
	/>
	<RichTextField
		bind:this={field}
		bind:text={body}
		strings={(l) => l.view.venueEmails.field.body}
		under={1}
		valid={validBody}
		testid="email-body"
	/>
	<div class="names" role="group" aria-label={text.insert.label}>
		<span>{text.insert.label}:</span>
		{#each namesIn(template) as name (name)}
			<Button
				small
				background={false}
				strings={() => ({
					label: `{${name}}`,
					tip: text.insert.tip.replace('{name}', `{${name}}`)
				})}
				action={() => field?.insert(`{${name}}`)}
				testid="email-insert-{name.replace(' ', '-')}"
			/>
		{/each}
		<Tip border={false}>{text.names}</Tip>
	</div>
	<div role="status">
		{#if unknown.length > 0}
			<Tip>
				<span data-testid="email-unknown">
					{text.unknown.replace('{names}', unknown.map((name) => `{${name}}`).join(', '))}
				</span>
			</Tip>
		{/if}
	</div>
	<h5>{text.preview.header}</h5>
	<Tip border={false}>{note}</Tip>
	{@render children?.()}
	<EmailPreview
		{event}
		{args}
		wording={{ subject, body }}
		{venue}
		{replyTo}
		testid="email-preview"
	/>
</div>

<style>
	.editor {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
		width: 100%;
	}

	h5 {
		margin: 0;
	}

	.names {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: var(--spacing-half);
		font-size: var(--small-font-size);
	}
</style>
