<script lang="ts">
	import { page } from '$app/state';
	import Feedback from '#lib/components/Feedback.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { reloadOnChanges } from '#lib/data/SupabaseRealtime.js';
	import { default as ScholarView } from './Scholar.svelte';
	import Page from '#lib/components/Page.svelte';

	let { data } = $props();

	let {
		commitments,
		venues,
		giftVenues,
		admins,
		balances,
		transactions,
		submissions,
		drafts,
		currencies,
		minting,
		pending,
		outgoingPending,
		rates,
		exchangeTasks,
		tasks,
		attention,
		invitations,
		approvals,
		compensating,
		notifications,
		pendingEmail,
		orcid
	} = $derived(data);

	let volunteering = $derived(
		commitments
			?.map((c) => {
				return {
					id: c.id,
					invited: c.accepted === 'invited',
					name: c.roles?.name,
					venue: venues?.find((v) => v.id === c.roles?.venueid)?.title,
					venueid: c.roles?.venueid,
					// The venue's web address, so links from a profile show it rather than the
					// id form that only redirects there. Null for a venue that has none.
					venueSlug: venues?.find((v) => v.id === c.roles?.venueid)?.slug ?? null
				};
			})
			.filter(
				(
					v
				): v is {
					id: string;
					invited: boolean;
					name: string;
					venue: string;
					venueid: string;
					venueSlug: string | null;
				} => v.name !== undefined && v.venue !== undefined && v.venueid !== undefined
			) ?? []
	);

	let db = getDB();

	/** Register a scholar state. */
	let state = $derived(data.scholar ? db().registerScholar(data.scholar) : null);

	// Reload when any related scholar info changes.
	reloadOnChanges('scholar_info_changes', [
		{ table: 'volunteers', filter: `scholarid=eq.${page.params.id}` },
		// No `tokens` filter: the two transactions filters below wake on the same
		// events, and one row per movement rather than one per token.
		{ table: 'transactions', filter: `from_scholar=eq.${page.params.id}` },
		{ table: 'transactions', filter: `to_scholar=eq.${page.params.id}` },
		{ table: 'assignments', filter: `scholar=eq.${page.params.id}` },
		{ table: 'venues', filter: `admins=in.(${page.params.id})` },
		{ table: 'currencies', filter: `minters=in.(${page.params.id})` }
	]);
</script>

{#if state === null}
	<Page title={(l) => l.page.error.title}>
		<Feedback error text={(l) => l.page.scholar.feedback.notLoaded}></Feedback>
	</Page>
{:else}
	<ScholarView
		scholar={state}
		commitments={volunteering}
		{admins}
		{balances}
		{transactions}
		{submissions}
		{drafts}
		{currencies}
		{minting}
		{pending}
		{outgoingPending}
		{rates}
		{exchangeTasks}
		{giftVenues}
		{tasks}
		{attention}
		{invitations}
		{approvals}
		{compensating}
		{notifications}
		{pendingEmail}
		{orcid}
	/>
{/if}
