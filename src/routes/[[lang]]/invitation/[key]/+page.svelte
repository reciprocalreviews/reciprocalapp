<script lang="ts">
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { loginHref } from '#lib/auth/next.js';
	import Button from '#lib/components/Button.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import { EditLabel, ScholarLabel, TaskLabel, VenueLabel } from '#lib/components/Labels.js';
	import Link from '#lib/components/Link.svelte';
	import Page from '#lib/components/Page.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import Prose from '#lib/components/Prose.svelte';
	import Row from '#lib/components/Row.svelte';
	import Subheader from '#lib/components/Subheader.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import tokenChip from '#lib/components/tokenChip.js';
	import { getDB } from '#lib/data/CRUD.js';
	import { showDay } from '#lib/data/invitation.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	let { data } = $props();

	const db = getDB();
	const locale = getLocaleContext();
	/** Accepting a paper they are already on closes the invitation, which alone would read as if the
	 * editors had cancelled it. */
	let already = $state(false);
	const invitation = $derived(data.invitation);

	let note = $state('');
	const goodNote = $derived(note.trim().length <= 1000);

	/** Afterward the page's data reloads, and says what became of the invitation. */
	const answer = (with_: 'accepted' | 'declined' | 'conflicted') => async () => {
		const said = with_ === 'accepted' ? '' : note;
		if (!data.emailed) return handle(db().answerInvitation(data.key, with_, said));
		const now = await handle(db().answerEmailedInvitation(data.key, with_, said));
		if (typeof now === 'object') already = now.state === 'already';
	};
</script>

{#if data.scholar === null && !data.emailed}
	<Page title={(l) => l.page.invitation.title}>
		<Paragraph text={(l) => l.page.invitation.signIn} />
		<Row>
			<Button
				strings={(l) => l.page.invitation.button.signIn}
				testid="invitation-sign-in"
				action={() => goto(loginHref(page.url))}
			/>
		</Row>
	</Page>
{:else if invitation === null}
	<Page title={(l) => l.page.invitation.title}>
		<Feedback error testid="invitation-missing" text={(l) => l.page.invitation.feedback.missing} />
	</Page>
{:else if invitation.state !== 'invited'}
	{@const state = already
		? 'already'
		: // Accepted, but not by whoever is looking.
			invitation.state === 'accepted' && invitation.path === null
			? 'taken'
			: invitation.state}
	<Page title={(l) => l.page.invitation.title}>
		<Feedback testid="invitation-{state}" text={(l) => l.page.invitation.feedback[state]} />
		{#if invitation.path}
			<Link to={invitation.path}><Text path={(l) => l.page.invitation.open} /></Link>
		{/if}
	</Page>
{:else}
	<Page title={invitation.title}>
		<Paragraph
			text={(l) => l.page.invitation.asked}
			inputs={{ venue: invitation.venue, role: invitation.role }}
		/>
		{#if invitation.role_description}
			<p>{invitation.role_description}</p>
		{/if}
		<p data-testid="invitation-terms">
			<Text
				markdown
				path={(l) => l.page.invitation.due}
				inputs={{ date: showDay(invitation.due_at) }}
			/>
			<Text path={(l) => l.page.invitation.reply} inputs={{ date: showDay(invitation.reply_by) }} />
			{#if invitation.pay !== null}
				<Text
					markdown
					path={(l) =>
						invitation.shares_pay ? l.page.invitation.payShared : l.page.invitation.pay}
					inputs={{ amount: tokenChip(locale().widget.tokens, invitation.pay) }}
				/>
			{/if}
		</p>

		<Subheader icon={EditLabel} text={(l) => l.page.invitation.header.abstract} />
		<p class="written" data-testid="invitation-abstract">{invitation.abstract}</p>

		{#if invitation.expertise}
			<Subheader icon={EditLabel} text={(l) => l.page.invitation.header.expertise} />
			<p class="written">{invitation.expertise}</p>
		{/if}

		<!-- Only when the role is told. -->
		{#if invitation.authors !== null && invitation.authors.length > 0}
			<Subheader icon={ScholarLabel} text={(l) => l.page.invitation.header.authors} />
			<p data-testid="invitation-authors">{invitation.authors.join(', ')}</p>
		{/if}

		{#if invitation.policies.trim()}
			<Subheader icon={VenueLabel} text={(l) => l.page.invitation.header.policies} />
			<Prose text={invitation.policies} under={2} testid="invitation-policies" />
		{/if}

		<Subheader icon={TaskLabel} text={(l) => l.page.invitation.header.answer} />
		<Paragraph text={(l) => l.page.invitation.terms} />
		{#if data.emailed}
			{#if data.scholar === null}
				<Paragraph text={(l) => l.page.invitation.withoutAccount} />
			{:else}
				<!-- Links get forwarded, and accepting ties this one to whoever is signed in. -->
				<div data-testid="invitation-account">
					<Paragraph
						text={(l) => l.page.invitation.signedInAs}
						inputs={{
							name: invitation.name ?? '',
							account: data.scholar.name || data.scholar.orcid || ''
						}}
					/>
				</div>
			{/if}
		{/if}
		<Row>
			{#if data.scholar === null}
				<Button
					strings={(l) => l.page.invitation.button.signInToAccept}
					testid="invitation-sign-in"
					action={() => goto(loginHref(page.url))}
				/>
			{:else}
				<Button
					strings={(l) => l.page.invitation.button.accept}
					testid="invitation-accept"
					action={answer('accepted')}
				/>
			{/if}
		</Row>
		<TextField
			bind:text={note}
			strings={(l) => l.page.invitation.field.note}
			inline={false}
			stretch
			valid={() => (goodNote ? undefined : (l) => l.page.invitation.field.note.invalid ?? '')}
			testid="invitation-note"
		/>
		<Row>
			<Button
				strings={(l) => l.page.invitation.button.decline}
				active={goodNote}
				testid="invitation-decline"
				action={answer('declined')}
			/>
			<Button
				strings={(l) => l.page.invitation.button.conflict}
				active={goodNote}
				testid="invitation-conflict"
				action={answer('conflicted')}
			/>
		</Row>
	</Page>
{/if}

<style>
	p {
		margin: 0;
	}

	/* As the author typed it, line breaks included. */
	.written {
		white-space: pre-line;
		overflow-wrap: anywhere;
	}
</style>
