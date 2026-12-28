<script lang="ts">
	import { getLocaleContext } from '#routes/Contexts.js';
	import type { EmailVenue } from '../../email/emailShell';
	import type { EmailType, Wording } from '../../email/templates';
	import Tip from './Tip.svelte';

	type Props = {
		event: EmailType;
		args: string[];
		wording: Wording;
		venue: EmailVenue;
		replyTo?: string[];
		testid?: string;
	};

	const { event, args, wording, venue, replyTo = [], testid }: Props = $props();

	const locale = getLocaleContext();
	const text = $derived(locale().component.emailPreview);

	/** What `resend` would send, made by the same code. */
	let email = $state.raw<{ subject: string; html: string }>();
	/** Whether there has been one, apart from `email` so that showing one doesn't ask for another */
	let shown = false;
	let height = $state(300);
	let frame = $state<HTMLIFrameElement>();

	$effect(() => {
		const rendering = { event, args, wording: { ...wording }, venue, replyTo };
		let stale = false;
		// Each change reloads the frame, so wait for a pause in typing.
		const timer = setTimeout(
			async () => {
				// Loaded only here, because it brings the Markdown parser with it.
				const [{ renderWording }, { renderBrandedEmail }] = await Promise.all([
					import('../../email/wording'),
					import('../../email/emailShell')
				]);
				if (stale) return;
				const { origin } = window.location;
				const { subject, bodyHtml } = renderWording(
					rendering.event,
					rendering.args,
					rendering.wording,
					origin,
					{ venue: rendering.venue.title }
				);
				const { html } = renderBrandedEmail(
					subject,
					{ html: bodyHtml },
					origin,
					rendering.replyTo,
					false,
					undefined,
					rendering.venue
				);
				email = { subject, html };
				shown = true;
			},
			shown ? 300 : 0
		);
		return () => {
			stale = true;
			clearTimeout(timer);
		};
	});
</script>

{#if email}
	<div class="email" data-testid={testid}>
		<p class="subject"><strong>{text.subject}</strong>: {email.subject}</p>
		<!-- A frame, so that the email's styles and ours can't affect each other. The sandbox keeps
		     its links from going anywhere; same-origin only lets us read its height. -->
		<iframe
			title={text.message}
			srcdoc={email.html}
			sandbox="allow-same-origin"
			style:height="{height}px"
			bind:this={frame}
			onload={() => (height = frame?.contentDocument?.documentElement.scrollHeight ?? height)}
		></iframe>
	</div>
{:else}
	<Tip border={false}>{text.loading}</Tip>
{/if}

<style>
	.email {
		width: 100%;
		border: var(--border-width) solid var(--border-color);
		border-radius: var(--roundedness);
		overflow: hidden;
	}

	.subject {
		margin: 0;
		padding: var(--spacing);
		overflow-wrap: anywhere;
	}

	iframe {
		display: block;
		width: 100%;
		border: none;
	}
</style>
