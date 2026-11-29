<script lang="ts">
	import BarChart, { type Bar } from '#lib/components/BarChart.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import { BucketKeys, type CurrencyHealth, type Targets } from '#lib/data/currencyHealth.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { scholarCount } from './scholarCount';

	/** How balances are spread across active scholars, in submissions' worth. */
	let { health, targets }: { health: CurrencyHealth; targets: Targets } = $props();

	const locale = getLocaleContext();

	/** Each bucket's range in submission units, to tell which overlap the target band. */
	const Ranges: Record<(typeof BucketKeys)[number], [number, number]> = {
		zero: [0, 0],
		under_one: [0, 1],
		one_to_two: [1, 2],
		two_to_five: [2, 5],
		five_plus: [5, Infinity]
	};

	const distribution = $derived(health.distribution);
	const bars: Bar[] = $derived.by(() => {
		const buckets = distribution?.buckets;
		if (!buckets) return [];
		return BucketKeys.map((key) => {
			const [low, high] = Ranges[key];
			return {
				key,
				label: (l) => l.page.currency.health.distribution.bucket[key],
				value: buckets[key],
				highlight: key !== 'zero' && low < targets.max && high > targets.min
			};
		});
	});
</script>

<div class="distribution" data-testid="currency-distribution">
	{#if distribution === null}
		<Feedback
			text={(l) => l.page.currency.health.floor}
			inputs={{ floor: health.floor.toString() }}
			testid="distribution-floor"
		/>
	{:else}
		{#if bars.length > 0}
			<BarChart
				{bars}
				highlightLabel={(l) => l.page.currency.health.distribution.inTarget}
				unit={(count) => scholarCount(locale(), count)}
			/>
		{:else}
			<Feedback text={(l) => l.page.currency.health.distribution.noUnit} />
		{/if}
		{#if distribution.top10_share !== null && distribution.gini !== null}
			<p>
				<Text
					markdown
					path={(l) => l.page.currency.health.distribution.concentration}
					inputs={{
						share: `${Math.round(distribution.top10_share * 100)}%`,
						gini: distribution.gini.toFixed(2)
					}}
				/>
			</p>
		{/if}
	{/if}
	{#if health.dormant !== null && health.dormant > 0}
		<p>
			<Text
				markdown
				path={(l) => l.page.currency.health.distribution.dormant}
				inputs={{ dormant: health.dormant.toLocaleString() }}
			/>
		</p>
	{/if}
</div>

<style>
	.distribution {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
	}

	p {
		margin: 0;
		font-size: var(--small-font-size);
	}
</style>
