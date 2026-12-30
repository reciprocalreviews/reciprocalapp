<script lang="ts">
	import type { RoleRow, VenueRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Loading from '#lib/components/Loading.svelte';
	import { opens } from '#lib/components/opens.js';
	import VenueSend from '#lib/components/VenueSend.svelte';
	import type { EmailMessages } from '#lib/data/paperMail.js';
	import { assignedNotices, roleNotice } from '#lib/data/venueMail.js';
	import type LocaleText from '#lib/locales/Locale.js';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import { getDB, type UnmatchedNameScholar } from '#lib/data/CRUD.js';
	import { addFeedback } from '#routes/feedback.svelte.js';

	/** For whoever staffs the role (canStaffRole): the scholars named like an imported person who are not in the role
	 * yet, each with a button that adds them to it and matches them in one step. The button
	 * asks the viewer to confirm the person agreed, since it puts a commitment on their
	 * profile without them clicking anything.
	 *
	 * Looked up only when asked for. The page can hold hundreds of names, and most are
	 * matched from the role's volunteers without ever needing this. */
	let {
		venue,
		name,
		role,
		count,
		exclude,
		add,
		testid
	}: {
		venue: VenueRow;
		/** The name as the import spelled it. */
		name: string;
		role: RoleRow;
		/** How many submissions list this name */
		count: number;
		/** Scholars the volunteer picker already offers, so nobody is listed twice. */
		exclude: Set<string>;
		add: (scholar: UnmatchedNameScholar, messages: EmailMessages) => Promise<unknown>;
		testid: string;
	} = $props();

	const db = getDB();

	let found = $state<UnmatchedNameScholar[] | undefined>(undefined);
	let searching = $state(false);
	/** Who the emails are showing for, before they are sent */
	let adding = $state<string>();

	const offered = $derived((found ?? []).filter((s) => !exclude.has(s.id)));

	async function find() {
		searching = true;
		const { data, error } = await db().getUnmatchedNameScholars(venue.id, name, role.id);
		searching = false;
		// A failed lookup is not an answer; leave the button so the admin can try again.
		if (error) addFeedback(error.message, 'error');
		else found = data;
	}
</script>

{#if found === undefined}
	{#if searching}<Loading />{:else}
		<Button small testid="{testid}-find" strings={(l) => l.page.unmatched.add.find} action={find} />
	{/if}
{:else if offered.length === 0}
	<Feedback
		testid="{testid}-nobody"
		text={(l) => l.page.unmatched.add.nobody.replaceAll('{name}', name)}
	/>
{:else}
	{#each offered as scholar (scholar.id)}
		{@const who = scholar.name ?? name}
		{@const strings = (l: LocaleText) => {
			const fill = (text: string) => text.replaceAll('{name}', who).replaceAll('{role}', role.name);
			const text = l.page.unmatched.add.button;
			return { tip: fill(text.tip), label: fill(text.label), warn: fill(text.warn) };
		}}
		<div class="candidate" data-testid="{testid}-candidate-{scholar.id}">
			<span class="who">
				<ScholarLink id={{ id: scholar.id, name: scholar.name }} newTab />
				{#if scholar.email}<span class="detail">{scholar.email}</span>{/if}
				{#if scholar.orcid}<span class="detail">{scholar.orcid}</span>{/if}
			</span>
			<Button
				small
				testid="{testid}-add-{scholar.id}"
				strings={opens(strings)}
				active={adding !== scholar.id}
				action={() => (adding = scholar.id)}
			/>
		</div>
		{#if adding === scholar.id}
			<VenueSend
				{venue}
				notices={(names) => [
					...roleNotice('RoleEnrolled', names, role, [scholar.id]),
					...assignedNotices('SubmissionsAssignedEditor', names, new Map([[scholar.id, count]]))
				]}
				{strings}
				action={(messages) => add(scholar, messages)}
				close={() => (adding = undefined)}
				testid="{testid}-add"
			/>
		{/if}
	{/each}
{/if}

<style>
	.candidate {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: var(--spacing-half) var(--spacing);
	}

	.who {
		display: inline-flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: var(--spacing-half);
	}

	.detail {
		font-size: var(--small-font-size);
	}
</style>
