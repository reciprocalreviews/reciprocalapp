<script lang="ts">
	import { page } from '$app/state';
	import type { CurrencyID, ExchangeRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Cards from '#lib/components/Cards.svelte';
	import CurrencyLink from '#lib/components/CurrencyLink.svelte';
	import DateView from '#lib/components/Date.svelte';
	import Dialog from '#lib/components/Dialog.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import { ExchangeLabel } from '#lib/components/Labels.js';
	import Page from '#lib/components/Page.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import Subheader from '#lib/components/Subheader.svelte';
	import Table from '#lib/components/Table.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { reloadOnChanges } from '#lib/data/SupabaseRealtime.js';
	import Text from '#lib/locales/Text.svelte';
	import { getAuth } from '#routes/Auth.svelte.js';
	import { handle } from '#routes/feedback.svelte.js';
	import Convert from './Convert.svelte';
	import Proposal from './Proposal.svelte';
	import ProposeMerger from './ProposeMerger.svelte';
	import ProposeRate, { type RateDraft } from './ProposeRate.svelte';

	let { data } = $props();
	let { currency, exchanges, currencies, volumes, balances, health, signedIn } = $derived(data);

	const db = getDB();
	const auth = getAuth();

	// A proposal is approved, or a rate ended, by someone else: show it without a reload.
	reloadOnChanges('exchange_changes', [{ table: 'exchanges', filter: undefined }]);

	const user = $derived(auth().getUserID());
	const isMinter = $derived(currency !== null && user !== null && currency.minters.includes(user));

	const names = $derived<Record<CurrencyID, string>>(
		Object.fromEntries((currencies ?? []).map((c) => [c.id, c.name]))
	);
	const mintersOf = $derived<Record<CurrencyID, string[]>>(
		Object.fromEntries((currencies ?? []).map((c) => [c.id, c.minters]))
	);
	/** Every current minter of either currency in an exchange. */
	const minters = (x: ExchangeRow) => [
		...(mintersOf[x.currency_from] ?? []),
		...(mintersOf[x.currency_to] ?? [])
	];

	const rates = $derived(
		(exchanges ?? []).filter((x) => x.kind === 'rate' && x.status === 'active')
	);
	/** Rates and mergers alike: both wait on every minter of both currencies. */
	const proposals = $derived((exchanges ?? []).filter((x) => x.status === 'proposed'));
	const history = $derived((exchanges ?? []).filter((x) => outcome(x) !== undefined));
	/** A merger under way, which freezes the currency being retired until it finishes. */
	const merging = $derived((exchanges ?? []).find((x) => x.status === 'merging'));
	/** This currency was merged into another: it keeps its history and nothing else. */
	const merged = $derived(currency !== null && currency.merged_into !== null);
	/** Every other currency still in use: a merged one takes no new rate. */
	const others = $derived(
		(currencies ?? []).filter((c) => c.id !== currency?.id && c.merged_into === null && !c.merging)
	);

	let draft = $state<RateDraft>({
		other: undefined,
		direction: 'out',
		from: '',
		to: '',
		note: ''
	});

	let ending = $state<ExchangeRow | undefined>(undefined);
	let showEnd = $state(false);
	let endReason = $state('');

	function outcome(x: ExchangeRow) {
		return x.status === 'ended' ||
			x.status === 'replaced' ||
			x.status === 'declined' ||
			x.status === 'withdrawn' ||
			x.status === 'merged'
			? x.status
			: undefined;
	}
</script>

{#snippet rateText(x: ExchangeRow)}
	<Text
		path={(l) =>
			x.kind === 'merger' ? l.page.currencyExchange.merger : l.page.currencyExchange.rate}
		inputs={{
			from: x.amount_from.toString(),
			fromName: names[x.currency_from] ?? '',
			to: x.amount_to.toString(),
			toName: names[x.currency_to] ?? ''
		}}
	/>
{/snippet}

{#if currency && exchanges && currencies}
	<Page title={(l) => l.page.currencyExchange.title} context={currency.name}>
		{#if merging}
			<Feedback
				warning
				inline={false}
				testid="merging-notice"
				text={(l) => l.page.currencyExchange.paragraph.merging}
				inputs={{
					fromName: names[merging.currency_from] ?? '',
					toName: names[merging.currency_to] ?? ''
				}}
			/>
		{/if}
		{#if merged && currency.merged_into}
			<Feedback
				inline={false}
				testid="merged-notice"
				text={(l) => l.page.currencyExchange.paragraph.merged}
				inputs={{ toName: names[currency.merged_into] ?? '' }}
			/>
		{:else}
			<Paragraph text={(l) => l.page.currencyExchange.paragraph.intro} />
		{/if}

		{#if rates.length > 0}
			<Subheader
				icon={ExchangeLabel}
				id="convert"
				text={(l) => l.page.currencyExchange.header.convert}
			/>
			{#if signedIn}
				<Cards>
					<Convert
						{rates}
						{names}
						{balances}
						initial={page.url.searchParams.get('rate') ?? undefined}
					/>
				</Cards>
			{:else}
				<Feedback text={(l) => l.page.currencyExchange.paragraph.signIn} />
			{/if}
		{/if}

		{#if !merged}
			<Subheader
				icon={ExchangeLabel}
				id="rates"
				text={(l) => l.page.currencyExchange.header.rates}
			/>
		{/if}
		{#if merged}
			<!-- A merged currency has no rates, and never will. -->
		{:else if rates.length === 0}
			<Feedback text={(l) => l.page.currencyExchange.paragraph.noRates} testid="no-rates" />
		{:else}
			<Table>
				{#snippet header()}
					<th><Text path={(l) => l.page.currencyExchange.rates.headers.rate} /></th>
					<th><Text path={(l) => l.page.currencyExchange.rates.headers.since} /></th>
					{#if signedIn}
						<th><Text path={(l) => l.page.currencyExchange.rates.headers.converted} /></th>
					{/if}
					{#if isMinter}
						<th><Text path={(l) => l.page.currencyExchange.rates.headers.action} /></th>
					{/if}
				{/snippet}
				{#each rates as rate, index (rate.id)}
					<tr data-testid="rate-{index}">
						<td>
							<div class="pair">
								<span class="side">
									{rate.amount_from}
									<CurrencyLink
										currency={{ id: rate.currency_from, name: names[rate.currency_from] ?? '' }}
									/>
								</span>
								<span class="side">
									<Text path={(l) => l.page.currencyExchange.rates.buys} />
									{rate.amount_to}
									<CurrencyLink
										currency={{ id: rate.currency_to, name: names[rate.currency_to] ?? '' }}
									/>
								</span>
							</div>
						</td>
						<td>
							{#if rate.decided_at}<DateView time={rate.decided_at} />{/if}
						</td>
						{#if signedIn}
							<td class="number">
								<Text
									path={(l) => l.page.currencyExchange.rates.converted}
									inputs={{ count: (volumes[rate.id] ?? 0).toLocaleString() }}
								/>
							</td>
						{/if}
						{#if isMinter}
							<td>
								<div class="buttons">
									<Button
										strings={(l) => l.page.currencyExchange.rates.change}
										testid="rate-{index}-change"
										action={() => {
											const outgoing = rate.currency_from === currency.id;
											draft = {
												other: outgoing ? rate.currency_to : rate.currency_from,
												direction: outgoing ? 'out' : 'in',
												from: rate.amount_from.toString(),
												to: rate.amount_to.toString(),
												note: ''
											};
											document.getElementById('propose')?.scrollIntoView({ behavior: 'smooth' });
										}}
									/>
									<Button
										strings={(l) => l.page.currencyExchange.rates.end}
										testid="rate-{index}-end"
										action={() => {
											ending = rate;
											endReason = '';
											showEnd = true;
										}}
									/>
								</div>
							</td>
						{/if}
					</tr>
				{/each}
			</Table>
		{/if}

		{#if proposals.length > 0 || (isMinter && !merged)}
			<Subheader
				icon={ExchangeLabel}
				id="proposals"
				text={(l) => l.page.currencyExchange.header.proposals}
			/>
			{#if proposals.length === 0}
				<Feedback text={(l) => l.page.currencyExchange.paragraph.noProposals} />
			{/if}
			<div class="proposals">
				{#each proposals as proposal, index (proposal.id)}
					<Proposal
						exchange={proposal}
						replaced={rates.find((r) => r.id === proposal.replaces)}
						{names}
						minters={minters(proposal)}
						{user}
						{index}
					/>
				{/each}
			</div>
		{/if}

		{#if isMinter && user !== null && !merged}
			<div id="propose">
				<Cards>
					<ProposeRate {currency} {others} {exchanges} {health} {user} bind:draft />
				</Cards>
				<!-- Its own row: a merger's preview holds tables, which half a row can't. -->
				<Cards>
					<ProposeMerger {currency} {others} {exchanges} {user} />
				</Cards>
			</div>
		{/if}

		{#if history.length > 0}
			<Subheader
				icon={ExchangeLabel}
				id="history"
				text={(l) => l.page.currencyExchange.header.history}
			/>
			<Table>
				{#snippet header()}
					<th><Text path={(l) => l.page.currencyExchange.history.headers.rate} /></th>
					<th><Text path={(l) => l.page.currencyExchange.history.headers.outcome} /></th>
					<th><Text path={(l) => l.page.currencyExchange.history.headers.when} /></th>
					<th><Text path={(l) => l.page.currencyExchange.history.headers.reason} /></th>
				{/snippet}
				{#each history as past, index (past.id)}
					{@const status = outcome(past)}
					{@const when = past.ended_at ?? past.decided_at}
					<tr data-testid="history-{index}">
						<td>{@render rateText(past)}</td>
						<td>
							{#if status}
								<Text path={(l) => l.page.currencyExchange.history.status[status]} />
							{/if}
						</td>
						<td>
							{#if when}<DateView time={when} />{/if}
						</td>
						<td>{past.end_reason ?? past.decline_reason ?? ''}</td>
					</tr>
				{/each}
			</Table>
		{/if}

		<Dialog bind:show={showEnd}>
			{#if ending}
				<p><strong>{@render rateText(ending)}</strong></p>
				<Paragraph text={(l) => l.page.currencyExchange.rates.endExplanation} />
				<TextField
					strings={(l) => l.page.currencyExchange.rates.endReason}
					testid="end-reason"
					stretch
					bind:text={endReason}
				/>
				<Button
					strings={(l) => l.page.currencyExchange.rates.endConfirm}
					testid="end-confirm"
					action={async () => {
						if (ending === undefined) return;
						await handle(db().endExchange(ending.id, endReason));
						showEnd = false;
					}}
				/>
			{/if}
		</Dialog>
	</Page>
{:else}
	<Page title={(l) => l.page.error.title}>
		<Feedback error text={(l) => l.page.currencyExchange.feedback.notLoaded} />
	</Page>
{/if}

<style>
	/* Each amount stays on one line with its currency, so a narrow column breaks the rate
	   between its two halves and never strands a number. */
	.pair {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: var(--spacing-half);
	}

	.side {
		display: inline-flex;
		align-items: center;
		gap: var(--spacing-half);
		white-space: nowrap;
	}

	/* The currency chip sets its own wrapping, so say it again inside. */
	.side :global(*) {
		white-space: nowrap;
	}

	.number {
		font-variant-numeric: tabular-nums;
	}

	.buttons {
		display: flex;
		gap: var(--spacing-half);
	}

	.proposals {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
	}
</style>
