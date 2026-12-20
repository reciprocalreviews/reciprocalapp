<script lang="ts">
	import type { CurrencyID, ExchangeRow, ScholarID } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Dialog from '#lib/components/Dialog.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { outstandingApprovers } from '#lib/data/exchange.js';
	import Text from '#lib/locales/Text.svelte';
	import { handle } from '#routes/feedback.svelte.js';

	/** One open proposal: what it is, who has approved, and what the viewer may do about it. */
	let {
		exchange,
		replaced,
		names,
		minters,
		user,
		index
	}: {
		exchange: ExchangeRow;
		/** The active rate this would replace, if it changes one. */
		replaced: ExchangeRow | undefined;
		names: Record<CurrencyID, string>;
		/** Every current minter of either currency: the people who must all approve. */
		minters: ScholarID[];
		user: ScholarID | null;
		index: number;
	} = $props();

	const db = getDB();

	const waiting = $derived(outstandingApprovers(exchange.approvers, minters));
	const total = $derived(new Set(minters).size);
	const mayDecide = $derived(user !== null && minters.includes(user));
	const approved = $derived(user !== null && exchange.approvers.includes(user));
	/** The viewer's approval is the only one missing, so approving puts it into effect. */
	const last = $derived(user !== null && waiting.length === 1 && waiting[0] === user);

	const merger = $derived(exchange.kind === 'merger');

	let showDecline = $state(false);
	let reason = $state('');
</script>

<article data-testid="proposal-{index}">
	<h3>
		<Text
			path={(l) => (merger ? l.page.currencyExchange.merger : l.page.currencyExchange.rate)}
			inputs={{
				from: exchange.amount_from.toString(),
				fromName: names[exchange.currency_from] ?? '',
				to: exchange.amount_to.toString(),
				toName: names[exchange.currency_to] ?? ''
			}}
		/>
	</h3>
	{#if replaced}
		<p>
			<Text
				path={(l) => l.page.currencyExchange.proposals.replaces}
				inputs={{ from: replaced.amount_from.toString(), to: replaced.amount_to.toString() }}
			/>
		</p>
	{/if}
	{#if merger}
		<p data-testid="proposal-{index}-terms">
			<Text
				path={(l) => l.page.currencyExchange.proposals.mergerTerms}
				inputs={{
					fromName: names[exchange.currency_from] ?? '',
					toName: names[exchange.currency_to] ?? ''
				}}
			/>
		</p>
	{/if}
	<p>
		<Text path={(l) => l.page.currencyExchange.proposals.proposedBy} />
		<ScholarLink id={exchange.proposer} />
	</p>
	{#if exchange.note.length > 0}
		<blockquote>{exchange.note}</blockquote>
	{/if}
	<p data-testid="proposal-{index}-approvals">
		<Text
			markdown
			path={(l) => l.page.currencyExchange.proposals.approvals}
			inputs={{ approved: (total - waiting.length).toString(), total: total.toString() }}
		/>
		{#if waiting.length > 0}
			<Text path={(l) => l.page.currencyExchange.proposals.waiting} />
			{#each waiting as minter, i (minter)}{#if i > 0},{/if}
				<ScholarLink id={minter} />{/each}.
		{/if}
	</p>
	{#if user !== null && mayDecide}
		<div class="actions">
			{#if approved}
				<em><Text path={(l) => l.page.currencyExchange.proposals.youApproved} /></em>
			{:else}
				<Button
					strings={(l) =>
						last
							? merger
								? l.page.currencyExchange.proposals.approveLastMerger
								: l.page.currencyExchange.proposals.approveLast
							: l.page.currencyExchange.proposals.approve}
					testid="proposal-{index}-approve"
					action={() => handle(db().approveExchange(exchange.id, merger))}
				/>
				<Button
					strings={(l) => l.page.currencyExchange.proposals.decline}
					testid="proposal-{index}-decline"
					active={!showDecline}
					action={() => (showDecline = true)}
				/>
			{/if}
			{#if exchange.proposer === user}
				<Button
					strings={(l) => l.page.currencyExchange.proposals.withdraw}
					testid="proposal-{index}-withdraw"
					action={() => handle(db().withdrawExchange(exchange.id))}
				/>
			{/if}
		</div>
		<Dialog bind:show={showDecline}>
			<Paragraph text={(l) => l.page.currencyExchange.proposals.declineExplanation} />
			<TextField
				strings={(l) => l.page.currencyExchange.proposals.declineReason}
				testid="proposal-{index}-decline-reason"
				stretch
				bind:text={reason}
			/>
			<Button
				strings={(l) => l.page.currencyExchange.proposals.declineConfirm}
				testid="proposal-{index}-decline-confirm"
				active={reason.trim().length > 0}
				action={async () => {
					await handle(db().declineExchange(exchange.id, reason));
					showDecline = false;
				}}
			/>
		</Dialog>
	{/if}
</article>

<style>
	article {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
		padding: var(--spacing);
		border: var(--border-width) solid var(--border-color);
		border-radius: var(--roundedness);
	}

	h3,
	p,
	blockquote {
		margin: 0;
	}

	blockquote {
		padding-inline-start: var(--spacing);
		border-inline-start: var(--thick-border-width) solid var(--border-color);
		white-space: pre-wrap;
	}

	.actions {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: var(--spacing);
	}
</style>
