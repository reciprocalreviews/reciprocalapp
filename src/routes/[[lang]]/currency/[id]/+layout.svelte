<script lang="ts">
	import { page } from '$app/state';
	import ContextBar from '#lib/components/ContextBar.svelte';
	import { currencyBar } from '#lib/data/contextBar.js';
	import { reloadOnChanges } from '#lib/data/SupabaseRealtime.js';
	import { getLocaleContext } from '#routes/Contexts.js';

	let { data, children } = $props();

	const locale = getLocaleContext();

	const currencyID = page.params.id;

	// Invalidate this page when the currency or its transactions change
	reloadOnChanges('currency_changes', [
		{ table: 'currencies', filter: `id=eq.${currencyID}` },
		{ table: 'transactions', filter: `currency=eq.${currencyID}` }
	]);
</script>

{#if data.currency}
	{@const state =
		data.currency.merged_into !== null
			? locale().page.currency.bar.merged
			: data.currency.merging
				? locale().page.currency.bar.merging
				: undefined}
	<ContextBar
		bar={currencyBar(data.currency, locale())}
		menu={(l) => l.header.context.menu}
		chip={state
			? {
					label: state.label,
					tip: state.tip,
					href: `/currency/${data.currency.id}/exchange`,
					testid: 'currency-bar-state'
				}
			: undefined}
	/>
{/if}
{@render children()}
