<script lang="ts">
	import CurrencyLink from '#lib/components/CurrencyLink.svelte';
	import DateView from '#lib/components/Date.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import { ExchangeLabel, TokenLabel } from '#lib/components/Labels.js';
	import Page from '#lib/components/Page.svelte';
	import Subheader from '#lib/components/Subheader.svelte';
	import Table from '#lib/components/Table.svelte';
	import VenueLink from '#lib/components/VenueLink.svelte';
	import { reloadOnChanges } from '#lib/data/SupabaseRealtime.js';
	import Text from '#lib/locales/Text.svelte';

	/** Every currency on the platform and every rate between them: the one place that shows
	 * how the communities' tokens relate. Public, as each currency's own page is. */
	let { data } = $props();
	let { currencies, venues, rates, counts } = $derived(data);

	reloadOnChanges('currencies_changes', [
		{ table: 'currencies', filter: undefined },
		{ table: 'exchanges', filter: undefined }
	]);

	const byName = (a: { name: string }, b: { name: string }) => a.name.localeCompare(b.name);
	const live = $derived((currencies ?? []).filter((c) => c.merged_into === null).toSorted(byName));
	const merged = $derived(
		(currencies ?? []).filter((c) => c.merged_into !== null).toSorted(byName)
	);
	const name = (id: string) => currencies?.find((c) => c.id === id)?.name ?? '';
	/** A currency's venues that are open, by title. */
	const venuesOf = (id: string) =>
		venues
			.filter((v) => v.currency === id && v.inactive === null)
			.toSorted((a, b) => a.title.localeCompare(b.title));
</script>

<Page title={(l) => l.page.currencies.title}>
	<Text markdown path={(l) => l.page.currencies.description} />

	<Subheader icon={TokenLabel} id="currencies" text={(l) => l.page.currencies.header.currencies} />
	{#if currencies === null}
		<Feedback error text={(l) => l.page.currencies.feedback.notLoaded} />
	{:else if live.length === 0}
		<Feedback text={(l) => l.page.currencies.feedback.noCurrencies} />
	{:else}
		<Table>
			{#snippet header()}
				<th><Text path={(l) => l.page.currencies.headers.currency} /></th>
				<th><Text path={(l) => l.page.currencies.headers.venues} /></th>
				<th class="number"><Text path={(l) => l.page.currencies.headers.tokens} /></th>
				<th class="number"><Text path={(l) => l.page.currencies.headers.scholars} /></th>
			{/snippet}
			{#each live as currency, index (currency.id)}
				{@const open = venuesOf(currency.id)}
				<tr data-testid="currency-{index}">
					<td class="name">
						<CurrencyLink {currency} />
						{#if currency.merging}
							<em><Text path={(l) => l.page.currencies.merging} /></em>
						{/if}
					</td>
					<td>
						{#each open as venue, v (venue.id)}{#if v > 0},
							{/if}<VenueLink id={venue.id} name={venue.title} slug={venue.slug} />{:else}
							<em><Text path={(l) => l.page.currencies.noVenues} /></em>
						{/each}
					</td>
					<td class="number">{counts[currency.id]?.supply.toLocaleString() ?? '—'}</td>
					<td class="number">{counts[currency.id]?.scholars.toLocaleString() ?? '—'}</td>
				</tr>
			{/each}
		</Table>
	{/if}

	<Subheader icon={ExchangeLabel} id="rates" text={(l) => l.page.currencies.header.rates} />
	<Text markdown path={(l) => l.page.currencies.ratesDescription} />
	{#if rates.length === 0}
		<Feedback text={(l) => l.page.currencies.feedback.noRates} testid="no-rates" />
	{:else}
		<Table>
			{#snippet header()}
				<th><Text path={(l) => l.page.currencyExchange.rates.headers.rate} /></th>
				<th><Text path={(l) => l.page.currencyExchange.rates.headers.since} /></th>
			{/snippet}
			{#each rates.toSorted( (a, b) => name(a.currency_from).localeCompare(name(b.currency_from)) ) as rate, index (rate.id)}
				<tr data-testid="rate-{index}">
					<td>
						<div class="pair">
							<span class="side">
								{rate.amount_from}
								<CurrencyLink
									currency={{ id: rate.currency_from, name: name(rate.currency_from) }}
								/>
							</span>
							<span class="side">
								<Text path={(l) => l.page.currencyExchange.rates.buys} />
								{rate.amount_to}
								<CurrencyLink currency={{ id: rate.currency_to, name: name(rate.currency_to) }} />
							</span>
						</div>
					</td>
					<td>
						{#if rate.decided_at}<DateView time={rate.decided_at} />{/if}
					</td>
				</tr>
			{/each}
		</Table>
	{/if}

	<!-- Last, and only when there are some: a merged currency is history. -->
	{#if merged.length > 0}
		<Subheader icon={TokenLabel} id="merged" text={(l) => l.page.currencies.header.merged} />
		<ul>
			{#each merged as currency, index (currency.id)}
				<li data-testid="merged-{index}">
					<CurrencyLink {currency} />
					<Text path={(l) => l.page.currencies.mergedInto} />
					{#if currency.merged_into}
						<CurrencyLink
							currency={{ id: currency.merged_into, name: name(currency.merged_into) }}
						/>
					{/if}
				</li>
			{/each}
		</ul>
	{/if}
</Page>

<style>
	.number {
		font-variant-numeric: tabular-nums;
		text-align: end;
	}

	/* Each amount stays on one line with its currency, as on a currency's Exchange page. */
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

	/* A currency's name stays on one line with its star; the table scrolls if it must. */
	.name :global(*),
	.side :global(*) {
		white-space: nowrap;
	}
</style>
