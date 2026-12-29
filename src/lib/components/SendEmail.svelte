<script lang="ts">
	import {
		changedMessages,
		messagesReady,
		type EmailMessages,
		type Notice,
		type PaperMail
	} from '#lib/data/paperMail.js';
	import type LocaleText from '#lib/locales/Locale.js';
	import type { ButtonText, ConfirmButtonText } from '#lib/locales/Locale.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { onMount, untrack, type Snippet } from 'svelte';
	import type { EmailVenue } from '../../email/emailShell';
	import Button from './Button.svelte';
	import EmailNotice from './EmailNotice.svelte';
	import Row from './Row.svelte';

	/** Opened by a button whose action emails someone: shows the email, which can be changed, and
	 * then does it. In place of the button's own confirmation, whose question this asks. */
	let {
		notices,
		mail,
		venue,
		strings,
		start = {},
		ready = true,
		children,
		action,
		close,
		testid
	}: {
		notices: Notice[];
		mail: PaperMail | null;
		venue: EmailVenue;
		/** The button that opened this */
		strings: (locale: LocaleText) => ButtonText | ConfirmButtonText;
		/** What was already changed */
		start?: EmailMessages;
		/** Whether what `children` asks for has a good answer */
		ready?: boolean;
		/** Anything the action needs to know besides, above the email */
		children?: Snippet;
		/** Do it, with the emails that were changed. False if it failed, to leave this open. */
		action: (messages: EmailMessages) => Promise<unknown>;
		close: () => void;
		testid: string;
	} = $props();

	const locale = getLocaleContext();
	const button = $derived(strings(locale()));

	// Apart from the page's data, which every reload replaces.
	let messages = $state<EmailMessages>(untrack(() => $state.snapshot(start)));

	let panel = $state<HTMLElement>();
	onMount(() => {
		const opener = document.activeElement;
		panel?.focus();
		return () => {
			// Back to where they were, unless they have moved on or the button went with the action.
			if (
				opener instanceof HTMLElement &&
				opener.isConnected &&
				(document.activeElement === document.body || panel?.contains(document.activeElement))
			)
				opener.focus();
		};
	});
</script>

<div
	class="send"
	role="group"
	aria-label={button.warn ?? button.tip}
	tabindex="-1"
	bind:this={panel}
	data-testid="send-email"
>
	<p>{button.warn ?? button.tip}</p>
	{@render children?.()}
	<EmailNotice {notices} {mail} {venue} bind:messages />
	<Row>
		<Button
			strings={() => ({ label: button.label, tip: button.tip })}
			active={ready && messagesReady(messages)}
			action={async () => {
				if ((await action(mail === null ? {} : changedMessages(mail, messages))) !== false) close();
			}}
			testid="{testid}-confirm"
		/>
		<Button
			strings={(l) => l.component.emailNotice.close}
			background={false}
			action={close}
			testid="send-email-close"
		/>
	</Row>
</div>

<style>
	.send {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
		box-sizing: border-box;
		width: 100%;
		/* In a row of a table that scrolls sideways, stay on screen rather than span the table. */
		position: sticky;
		inset-inline-start: var(--spacing);
		max-width: calc(100vw - var(--spacing) * 4);
		padding: var(--spacing);
		border: var(--border-width) solid var(--border-color);
		border-radius: var(--roundedness);
	}

	p {
		margin: 0;
	}
</style>
