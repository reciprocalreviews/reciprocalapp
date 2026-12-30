<script lang="ts">
	import type { ScholarID, TransactionRow, VenueRow } from '#data/types.js';
	import Button from './Button.svelte';
	import Dialog from './Dialog.svelte';
	import Paragraph from './Paragraph.svelte';
	import TextField from './TextField.svelte';
	import VenueSend from './VenueSend.svelte';
	import { opens } from './opens';
	import type { EmailMessages } from '#lib/data/paperMail.js';
	import { decidedNotice, type VenueNames } from '#lib/data/venueMail.js';
	import { venuePath } from '#lib/data/venuePath.js';
	import { getDB } from '#lib/data/CRUD.js';
	import { handle } from '../../routes/feedback.svelte';

	let {
		transaction,
		index,
		userid,
		testid,
		venue,
		currency,
		onChange
	}: {
		transaction: Pick<TransactionRow, 'id' | 'creator' | 'purpose'> & { amount: number };
		index: number;
		userid: ScholarID;
		testid: string;
		/** The venue whose tokens these are, if any */
		venue: VenueRow | undefined;
		/** The currency's name */
		currency: string;
		/** Called after a decision commits, so a row on a cached page past the first
		 * can refetch itself. Page 0 comes straight from the load function, which
		 * `handle()`'s invalidateAll has already refreshed by the time it resolves. */
		onChange?: (id: TransactionRow['id']) => Promise<void>;
	} = $props();

	const db = getDB();

	let showDecline = $state(false);
	let declineReason = $state('');
	let showApprove = $state(false);

	/** Whether deciding this sends an email in the venue's name, which its admin sees first.
	 * Nobody is told about their own proposal. */
	const tells = $derived(
		venue !== undefined && venue.admins.includes(userid) && transaction.creator !== userid
	);

	function notices(names: VenueNames, reason?: string) {
		const link = `${window.location.origin}/venue/${venue ? venuePath(venue) : ''}/transactions`;
		return [decidedNotice(names, { ...transaction, currency }, link, reason)];
	}

	async function approve(messages: EmailMessages = {}) {
		// Read the id ONCE, before awaiting. `handle()` invalidates the page, and the
		// list this row sits in reorders when a transaction is decided, so `transaction`
		// may be a different row by the time the await resolves.
		const id = transaction.id;
		const result = await handle(db().approveTransaction(userid, id, messages));
		if (result !== false) await onChange?.(id);
		return result;
	}

	async function decline(messages: EmailMessages = {}) {
		// The id before the await, for the reason above.
		const id = transaction.id;
		const result = await handle(db().declineTransaction(userid, id, declineReason, messages));
		if (result !== false) await onChange?.(id);
		return result;
	}
</script>

{#snippet reason()}
	<Paragraph text={(l) => l.view.transactions.paragraph.declineReason} />
	<TextField
		strings={(l) => l.view.transactions.field.declineReason}
		testid={testid + '-' + index + '-decline-reason'}
		bind:text={declineReason}
	/>
{/snippet}

<div class="column">
	<!-- If the authenticated scholar is a minter of the given currency, or the giver, then show an approve button -->
	<Button
		strings={tells
			? opens((l) => l.view.transactions.button.approve)
			: (l) => l.view.transactions.button.approve}
		testid={testid + '-' + index + '-approve'}
		active={!showApprove}
		action={async () => {
			if (tells) showApprove = true;
			else await approve();
		}}
	/>
	<Button
		strings={(l) => l.view.transactions.button.declineInitiate}
		testid={testid + '-' + index + '-decline-initiate'}
		active={!showDecline}
		action={() => (showDecline = true)}
	/>
	{#if venue !== undefined && tells}
		<Dialog bind:show={showApprove}>
			<!-- Only once opened: it reads the venue's wording, and there is one of these per row. -->
			{#if showApprove}
				<VenueSend
					{venue}
					{notices}
					strings={(l) => l.view.transactions.button.approve}
					action={approve}
					close={() => (showApprove = false)}
					testid={testid + '-' + index + '-approve'}
				/>
			{/if}
		</Dialog>
	{/if}
	<Dialog bind:show={showDecline}>
		{#if venue !== undefined && tells}
			{#if showDecline}
				<VenueSend
					{venue}
					notices={(names) => notices(names, declineReason)}
					strings={(l) => l.view.transactions.button.declineConfirm}
					ready={declineReason.length > 0}
					action={decline}
					close={() => (showDecline = false)}
					testid={testid + '-' + index + '-decline'}
				>
					{@render reason()}
				</VenueSend>
			{/if}
		{:else}
			{@render reason()}
			<Button
				strings={(l) => l.view.transactions.button.declineConfirm}
				testid={testid + '-' + index + '-decline-confirm'}
				active={declineReason.length > 0}
				action={async () => {
					await decline();
					showDecline = false;
				}}
			/>
		{/if}
	</Dialog>
</div>

<style>
	.column {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
	}
</style>
