<script lang="ts">
	import Slider from '#lib/components/Slider.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import type { CurrencyID } from '#data/types.js';
	import { getDB } from '#lib/data/CRUD.js';
	import {
		clampTargets,
		TargetMaximum,
		TargetMinimum,
		type Targets
	} from '#lib/data/currencyHealth.js';
	import Text from '#lib/locales/Text.svelte';
	import { handle } from '#routes/feedback.svelte.js';

	/** The minters' target band: two sliders for them, a sentence for everyone. */
	let {
		currency,
		targets,
		editable
	}: { currency: CurrencyID; targets: Targets; editable: boolean } = $props();

	const db = getDB();

	// Local copies, so a refetch mid-drag does not snap the thumb back; overwritten whenever
	// the saved target changes.
	let min = $derived(targets.min);
	let max = $derived(targets.max);

	/** Keep the low end below the high end by moving whichever end was not dragged. */
	function save(end: 'min' | 'max', value: number) {
		const next = clampTargets(end, value, { min, max });
		min = next.min;
		max = next.max;
		if (min !== targets.min || max !== targets.max)
			handle(db().updateCurrencyTargets(currency, min, max));
	}
</script>

<div class="target" data-testid="currency-target">
	<p>
		<Text
			markdown
			path={(l) => l.page.currency.health.target.label}
			inputs={{ min: min.toString(), max: max.toString() }}
		/>
	</p>
	{#if editable}
		<div class="edit">
			<Slider
				min={TargetMinimum}
				max={TargetMaximum}
				step={1}
				value={min}
				immediately={false}
				strings={(l) => l.page.currency.health.target.min}
				change={(value) => save('min', value)}
				testid="currency-target-min"
			/>
			<Slider
				min={TargetMinimum}
				max={TargetMaximum}
				step={1}
				value={max}
				immediately={false}
				strings={(l) => l.page.currency.health.target.max}
				change={(value) => save('max', value)}
				testid="currency-target-max"
			/>
		</div>
	{/if}
	<Tip><Text path={(l) => l.page.currency.health.target.tip} /></Tip>
</div>

<style>
	.target {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
	}

	.edit {
		display: flex;
		flex-wrap: wrap;
		gap: var(--spacing);
	}

	p {
		margin: 0;
	}
</style>
