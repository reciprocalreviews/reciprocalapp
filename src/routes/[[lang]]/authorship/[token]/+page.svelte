<script lang="ts">
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { loginHref } from '#lib/auth/next.js';
	import Button from '#lib/components/Button.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Link from '#lib/components/Link.svelte';
	import Page from '#lib/components/Page.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import Row from '#lib/components/Row.svelte';
	import { getDB, type AuthorshipState } from '#lib/data/CRUD.js';
	import type LocaleText from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	let { data } = $props();

	const db = getDB();
	const locale = getLocaleContext();

	/** What answering just now did, which outlasts the page's data reloading. */
	let answer = $state<{ state: AuthorshipState; path: string | null } | null>(null);
	let invitation = $derived(data.invitation);
	let submitter = $derived(invitation?.submitter || locale().page.authorship.someone);

	/** Why the link can't be used, when it can't. */
	function closed(state: AuthorshipState): (l: LocaleText) => string {
		return (l) => {
			const feedback = l.page.authorship.feedback;
			if (state === 'already' || state === 'expired' || state === 'invalid') return feedback[state];
			return feedback.used;
		};
	}

	async function accept() {
		const result = await handle(db().acceptAuthorship(data.token));
		if (typeof result === 'object') answer = result;
	}

	async function decline() {
		const result = await handle(db().declineAuthorship(data.token));
		if (typeof result === 'string') answer = { state: result, path: null };
	}
</script>

<Page title={(l) => l.page.authorship.title}>
	{#if answer?.path}
		<Feedback testid="authorship-accepted" text={(l) => l.page.authorship.feedback.accepted} />
		<Link to={answer.path}><Text path={(l) => l.page.authorship.open} /></Link>
	{:else if answer?.state === 'declined'}
		<Feedback testid="authorship-declined" text={(l) => l.page.authorship.feedback.declined} />
	{:else if answer}
		<Feedback error testid="authorship-closed" text={closed(answer.state)} />
	{:else if invitation === null}
		<Feedback error testid="authorship-error" text={(l) => l.page.authorship.feedback.error} />
	{:else if invitation.state !== 'open'}
		<Feedback error testid="authorship-closed" text={closed(invitation.state)} />
	{:else}
		<Paragraph
			text={(l) => l.page.authorship.listed}
			inputs={{
				submitter,
				title: invitation.title ?? '',
				venue: invitation.venue ?? '',
				name: invitation.name ?? ''
			}}
		/>
		<Paragraph text={(l) => l.page.authorship.explanation} />
		{#if data.scholar}
			<Paragraph
				text={(l) => l.page.authorship.signedInAs}
				inputs={{ name: data.scholar.name ?? data.scholar.orcid ?? '', submitter }}
			/>
		{/if}
		<Row>
			{#if data.scholar}
				<Button
					strings={(l) => l.page.authorship.button.accept}
					testid="authorship-accept"
					action={accept}
				/>
			{:else}
				<Button
					strings={(l) => l.page.authorship.button.signIn}
					testid="authorship-sign-in"
					action={() => goto(loginHref(page.url))}
				/>
			{/if}
			<Button
				strings={(l) => l.page.authorship.button.decline}
				testid="authorship-decline"
				action={decline}
			/>
		</Row>
	{/if}
</Page>
