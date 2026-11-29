<script lang="ts">
	import Status from '#lib/components/Status.svelte';
	import Table from '#lib/components/Table.svelte';
	import VenueLink from '#lib/components/VenueLink.svelte';
	import { runwayWeeks, RunwayWeeks, type CurrencyReserve } from '#lib/data/currencyHealth.js';
	import Text from '#lib/locales/Text.svelte';

	/** What each paying venue's reserve holds against what it owes. */
	let { reserves }: { reserves: CurrencyReserve[] } = $props();
</script>

<Table>
	{#snippet header()}
		<th><Text path={(l) => l.page.currency.health.reserves.headers.venue} /></th>
		<th><Text path={(l) => l.page.currency.health.reserves.headers.reserve} /></th>
		<th><Text path={(l) => l.page.currency.health.reserves.headers.owed} /></th>
		<th><Text path={(l) => l.page.currency.health.reserves.headers.paid} /></th>
		<th><Text path={(l) => l.page.currency.health.reserves.headers.charged} /></th>
		<th><Text path={(l) => l.page.currency.health.reserves.headers.runway} /></th>
	{/snippet}
	{#each reserves as r (r.venue)}
		{@const weeks = runwayWeeks(r)}
		<tr data-testid="reserve-{r.path}">
			<td>
				<VenueLink id={r.venue} slug={r.path} name={r.title} />
				{#if r.owed > r.reserve}
					<Status good={false} label={(l) => l.page.currency.health.reserves.underfunded} />
				{:else if weeks !== undefined && weeks < RunwayWeeks}
					<Status good={false} label={(l) => l.page.currency.health.reserves.low} />
				{/if}
				{#if r.pending_mints > 0}
					<div class="pending">
						<Text
							path={(l) => l.page.currency.health.reserves.pending}
							inputs={{ tokens: r.pending_mint_tokens.toLocaleString() }}
						/>
					</div>
				{/if}
			</td>
			<td class="number">{r.reserve.toLocaleString()}</td>
			<td class="number">{r.owed.toLocaleString()}</td>
			<td class="number">{r.paid_out_90d.toLocaleString()}</td>
			<td class="number">{r.charged_90d.toLocaleString()}</td>
			<td>
				{#if weeks === undefined}
					<Text path={(l) => l.page.currency.health.reserves.steady} />
				{:else}
					<Text
						path={(l) => l.page.currency.health.reserves.weeks}
						inputs={{ weeks: Math.max(1, Math.round(weeks)).toString() }}
					/>
				{/if}
			</td>
		</tr>
	{/each}
</Table>

<style>
	.pending {
		font-size: var(--small-font-size);
		color: var(--inactive-color);
	}

	.number {
		text-align: right;
		font-variant-numeric: tabular-nums;
	}
</style>
