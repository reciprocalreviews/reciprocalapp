<script lang="ts">
	import type { SubmissionRow, VisibleThanks } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import { ThanksLabel } from '#lib/components/Labels.js';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import Row from '#lib/components/Row.svelte';
	import Subheader from '#lib/components/Subheader.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import EmailNotice from '#lib/components/EmailNotice.svelte';
	import { opens } from '#lib/components/opens.js';
	import SendEmail from '#lib/components/SendEmail.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import {
		changedMessages,
		messagesReady,
		thanksNotices,
		type EmailMessages,
		type EmailVenue,
		type PaperMail,
		type PaperWork
	} from '#lib/data/paperMail.js';
	import { handle } from '#routes/feedback.svelte.js';

	/** Author thank-you notes to reviewers (#22). This component renders three
	 * audience-specific views off the same RLS-filtered `thanks` list:
	 *  - author (on a done submission): compose / status of their own note;
	 *  - vetter (venue admin / editor): approve or decline pending notes;
	 *  - recipient reviewer: read approved notes.
	 * It owns its own local form state so realtime refetches of `thanks` don't
	 * clobber in-progress edits. */
	let {
		submission,
		thanks,
		isAuthor,
		isAssigned,
		isVetter,
		done,
		mail,
		venue,
		work
	}: {
		submission: SubmissionRow;
		thanks: VisibleThanks[] | null;
		isAuthor: boolean;
		isAssigned: boolean;
		isVetter: boolean;
		done: boolean;
		/** What a vetter's emails take: how the venue words them, and what they are about */
		mail: PaperMail | null;
		venue: EmailVenue;
		work: PaperWork;
	} = $props();

	const db = getDB();

	/** This author's own note for this submission, if any. */
	const myThanks = $derived(thanks?.find((t) => t.mine) ?? null);
	/** Proposed notes awaiting a vetter's decision. */
	const proposedThanks = $derived(thanks?.filter((t) => t.status === 'proposed') ?? []);
	/** Approved notes a recipient reviewer may read. */
	const receivedThanks = $derived(thanks?.filter((t) => t.status === 'approved') ?? []);
	/** Whether the author may (re)write a note: none yet, or a declined one. */
	const canWrite = $derived(myThanks === null || myThanks.status === 'declined');

	let message = $state('');
	let decliningID = $state<string | null>(null);
	let declineReason = $state('');
	let approvingID = $state<string | null>(null);
	/** The email declining a note, if it was changed */
	let messages = $state<EmailMessages>({});
</script>

<!-- Author view: once a submission is done, its authors may send one note of
     thanks to everyone who reviewed it. Notes are vetted by an editor unless the
     venue disables vetting; reviewers stay anonymous to the author and delivery
     happens server-side. -->
{#if done && isAuthor}
	<Subheader icon={ThanksLabel} text={(l) => l.page.submission.thanks.header}></Subheader>
	{#if myThanks && myThanks.status === 'proposed'}
		<Feedback text={(l) => l.page.submission.thanks.pending} />
		<blockquote class="thanks-note">{myThanks.message}</blockquote>
	{:else if myThanks && myThanks.status === 'approved'}
		<Feedback text={(l) => l.page.submission.thanks.delivered} />
		<blockquote class="thanks-note">{myThanks.message}</blockquote>
	{/if}
	{#if canWrite}
		{#if myThanks && myThanks.status === 'declined'}
			<Feedback error text={(l) => l.page.submission.thanks.declinedReason} />
			{#if myThanks.decline_reason}
				<blockquote class="thanks-note">{myThanks.decline_reason}</blockquote>
			{/if}
		{/if}
		<Form>
			<Paragraph text={(l) => l.page.submission.thanks.intro} />
			<TextField
				bind:text={message}
				strings={(l) => l.page.submission.thanks.field.message}
				testid="thanks-message"
				stretch
				valid={(t) =>
					t.trim().length === 0 || t.length > 1000
						? (l) => l.page.submission.thanks.field.message.invalid
						: undefined}
			></TextField>
			<Button
				testid="thanks-send"
				strings={(l) => l.page.submission.thanks.button.send}
				active={message.trim().length > 0 && message.length <= 1000}
				action={async () => {
					await handle(db().proposeThanks(submission.id, message));
					message = '';
				}}
			/>
		</Form>
	{/if}
{/if}

<!-- Vetter view: venue admins / editors approve or decline pending notes. -->
{#if isVetter && proposedThanks.length > 0}
	<Subheader icon={ThanksLabel} text={(l) => l.page.submission.thanks.header}></Subheader>
	<Paragraph text={(l) => l.page.submission.thanks.review} />
	{#each proposedThanks as note (note.id)}
		<blockquote class="thanks-note">{note.message}</blockquote>
		<Row>
			<Button
				testid="thanks-approve"
				strings={opens((l) => l.page.submission.thanks.button.approve)}
				active={approvingID !== note.id}
				action={() => {
					approvingID = note.id;
					decliningID = null;
				}}
			/>
			<Button
				testid="thanks-decline"
				strings={(l) => l.page.submission.thanks.button.declineInitiate}
				active={decliningID !== note.id}
				action={() => {
					decliningID = note.id;
					approvingID = null;
					declineReason = '';
					messages = {};
					return undefined;
				}}
			/>
		</Row>
		{#if approvingID === note.id}
			<SendEmail
				notices={thanksNotices(note, work)}
				{mail}
				{venue}
				strings={(l) => l.page.submission.thanks.button.approve}
				action={(messages) => handle(db().approveThanks(note.id, messages))}
				close={() => (approvingID = null)}
				testid="thanks-approve"
			/>
		{/if}
		{#if decliningID === note.id}
			<Form>
				<Paragraph text={(l) => l.page.submission.thanks.declineReasonPrompt} />
				<TextField
					bind:text={declineReason}
					strings={(l) => l.page.submission.thanks.field.declineReason}
					testid="thanks-decline-reason"
					stretch
				></TextField>
				{#if declineReason.trim().length > 0}
					<EmailNotice
						notices={thanksNotices(note, work, declineReason)}
						{mail}
						{venue}
						bind:messages
					/>
				{/if}
				<Button
					testid="thanks-decline-confirm"
					strings={(l) => l.page.submission.thanks.button.declineConfirm}
					active={declineReason.trim().length > 0 && messagesReady(messages)}
					action={async () => {
						const declined = await handle(
							db().declineThanks(
								note.id,
								declineReason,
								mail === null ? {} : changedMessages(mail, messages)
							)
						);
						if (declined === false) return;
						decliningID = null;
						declineReason = '';
					}}
				/>
			</Form>
		{/if}
	{/each}
{/if}

<!-- Recipient view: reviewers read approved notes of thanks. -->
{#if isAssigned && !isAuthor && receivedThanks.length > 0}
	<Subheader icon={ThanksLabel} text={(l) => l.page.submission.thanks.received}></Subheader>
	{#each receivedThanks as note (note.id)}
		<blockquote class="thanks-note">{note.message}</blockquote>
	{/each}
{/if}

<style>
	.thanks-note {
		margin-block: var(--spacing-half);
		padding-inline-start: var(--spacing);
		border-inline-start: 3px solid var(--salient-color);
		font-style: italic;
		white-space: pre-wrap;
	}
</style>
