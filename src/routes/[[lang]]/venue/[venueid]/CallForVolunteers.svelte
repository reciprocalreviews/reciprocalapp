<script lang="ts">
	import type { RoleRow, VenueRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import { opens } from '#lib/components/opens.js';
	import TextField from '#lib/components/TextField.svelte';
	import VenueSend from '#lib/components/VenueSend.svelte';
	import { getDB, type CallForVolunteersStatus } from '#lib/data/CRUD.js';
	import { noteIsSendable } from '#lib/data/callForVolunteers.js';
	import { callNotice } from '#lib/data/venueMail.js';
	import { handle } from '#routes/feedback.svelte.js';

	/** Lets a venue's editor or admin write a short personal note to the volunteers of one
	 * role that takes offers, asking them to come and volunteer.
	 *
	 * Volunteering only works if volunteers actually come and volunteer, and every other notice RR sends
	 * fires on something having already happened. Nothing said "we are short of offers this week
	 * and would like you to look", so a program chair's only recourse was to export the
	 * volunteer list and mail it from outside RR, losing the opt-out, the mail log, the
	 * delivery tracking and the data download in one step.
	 *
	 * The note is the only prose anybody writes into RR's mail, and it never becomes a body:
	 * `queue_call_for_volunteers` passes it as one template argument, and the registry escapes it and
	 * defangs any URL scheme in it at send time.
	 *
	 * An affordance, not authorization — the RPC re-derives the caller's authority over the
	 * venue and refuses anyone else. */
	let {
		venue,
		role,
		title
	}: {
		venue: VenueRow;
		role: RoleRow;
		/** The venue's name for its top role, if the viewer holds it. The email introduces them by it. */
		title: string | undefined;
	} = $props();

	const db = getDB();

	/** Local, so the realtime refetch that `handle()` triggers on every write elsewhere on the
	 * page cannot clobber a half-written message. */
	let note = $state('');

	/** How many people would actually receive this, and when the venue last asked. Both need
	 * privileges the client lacks, so they come from `call_for_volunteers_status` rather than from
	 * counting the role's volunteers here — that count would include people the send skips. */
	let status = $state<CallForVolunteersStatus | undefined>(undefined);

	async function loadStatus(roleID: string) {
		const { data } = await db().getCallForVolunteersStatus(roleID);
		if (data) status = data;
	}

	$effect(() => {
		loadStatus(role.id);
	});

	const sendable = $derived(noteIsSendable(note));

	/** Whether the email is showing, before it is sent */
	let sending = $state(false);
</script>

<Form>
	<Paragraph text={(l) => l.view.roles.paragraph.callForVolunteers} />

	{#if status !== undefined}
		{#if status.eligible === 0}
			<Feedback warning text={(l) => l.view.roles.feedback.callForVolunteersNobody} />
		{:else}
			<Feedback
				text={(l) => l.view.roles.feedback.callForVolunteersRecipients}
				inputs={{ count: status.eligible.toString() }}
			/>
		{/if}

		<!-- Plain information, not a warning, and it gates nothing: an editor decides when
		     their community needs asking. It is here so two co-chairs do not unknowingly send
		     the same nudge an hour apart. -->
		{#if status.last_sent !== null}
			<Feedback
				size="small"
				text={(l) => l.view.roles.feedback.callForVolunteersLast}
				inputs={{
					name: status.last_sender ?? '',
					when: new Date(status.last_sent).toLocaleDateString()
				}}
			/>
		{/if}
	{/if}

	<TextField
		bind:text={note}
		strings={(l) => l.view.roles.field.callForVolunteers}
		testid="call-for-volunteers-note-{role.name}"
		inline={false}
		stretch
		valid={(t) =>
			noteIsSendable(t) ? undefined : (l) => l.view.roles.field.callForVolunteers.invalid}
	></TextField>

	{#if sending && status !== undefined && status.eligible > 0}
		{@const count = status.eligible}
		<VenueSend
			{venue}
			notices={(names) => callNotice(names, role, title, note, count)}
			strings={(l) => l.view.roles.button.callForVolunteers}
			ready={sendable}
			action={async (messages) => {
				const result = await handle(db().callForVolunteers(role.id, note, messages));
				if (result) {
					note = '';
					// Refetched rather than assumed: `last_sent` is now this send, and the eligible
					// count can have moved if somebody opted out while the form sat open.
					await loadStatus(role.id);
				}
				return result;
			}}
			close={() => (sending = false)}
			testid="call-for-volunteers-{role.name}"
		/>
	{:else}
		<Button
			strings={opens((l) => l.view.roles.button.callForVolunteers)}
			testid="call-for-volunteers-send-{role.name}"
			active={sendable && status !== undefined && status.eligible > 0}
			action={() => (sending = true)}
		/>
	{/if}
</Form>
