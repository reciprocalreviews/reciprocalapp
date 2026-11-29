<script lang="ts">
	import BarChart, { type Bar } from '#lib/components/BarChart.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import { ReciprocityKeys, type Reciprocity } from '#lib/data/currencyHealth.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { scholarCount } from './scholarCount';

	/** Active scholars by whether they earn by reviewing what they spend on submitting. Null
	 * below the privacy floor, which `floor` names. */
	let { reciprocity, floor }: { reciprocity: Reciprocity | null; floor: number } = $props();

	const locale = getLocaleContext();

	const bars: Bar[] = $derived(
		reciprocity === null
			? []
			: ReciprocityKeys.map((key) => ({
					key,
					label: (l) => l.page.currency.health.reciprocity.bucket[key],
					value: reciprocity[key],
					highlight: key === 'balanced'
				}))
	);
</script>

<div data-testid="currency-reciprocity">
	{#if reciprocity === null}
		<Feedback text={(l) => l.page.currency.health.floor} inputs={{ floor: floor.toString() }} />
	{:else}
		<BarChart {bars} unit={(count) => scholarCount(locale(), count)} />
	{/if}
</div>
