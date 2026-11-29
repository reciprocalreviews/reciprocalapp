<script lang="ts" module>
	import type LocaleText from '#lib/locales/Locale.js';

	export type Bar = {
		key: string;
		label: (l: LocaleText) => string;
		value: number;
		/** Drawn in the emphasis colour, and named in the legend by `highlightLabel`. */
		highlight?: boolean;
	};
</script>

<script lang="ts">
	import { getLocaleContext } from '#routes/Contexts.js';

	/**
	 * Horizontal bars, one per category, each labelled with its name and its count. For
	 * counts of people in ordered buckets, where the label is the category and the length is
	 * the magnitude. Every bar carries its own number, so nothing is read off an axis, and the
	 * numbers are in the DOM as text for screen readers.
	 */
	let {
		bars,
		highlightLabel,
		unit,
		testid
	}: {
		bars: Bar[];
		/** The legend entry for highlighted bars; no legend without one. */
		highlightLabel?: (l: LocaleText) => string;
		/** What each count counts, after the number: "3 scholars". */
		unit: (count: number) => string;
		testid?: string;
	} = $props();

	const locale = getLocaleContext();
	const max = $derived(Math.max(1, ...bars.map((bar) => bar.value)));
	const anyHighlight = $derived(bars.some((bar) => bar.highlight));
</script>

<div class="chart" data-testid={testid}>
	{#if highlightLabel && anyHighlight}
		<div class="legend">
			<span class="swatch highlight"></span>{highlightLabel(locale())}
		</div>
	{/if}
	<ul>
		{#each bars as bar (bar.key)}
			<li title="{bar.label(locale())}: {unit(bar.value)}" data-testid="bar-{bar.key}">
				<span class="label">{bar.label(locale())}</span>
				<span class="track">
					<span
						class="bar"
						class:highlight={bar.highlight}
						style:width={bar.value === 0 ? '2px' : `calc((100% - 6rem) * ${bar.value / max})`}
					></span>
					<span class="value">{unit(bar.value)}</span>
				</span>
			</li>
		{/each}
	</ul>
</div>

<style>
	.chart {
		/* The site's palette: the salient teal for emphasis, the border grey for the rest.
		   Every bar is labelled, so identity is never colour alone. */
		--bar-color: var(--border-color);
		--bar-highlight: var(--salient-color);
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
		font-size: var(--small-font-size);
	}

	.legend {
		display: flex;
		align-items: center;
		gap: var(--spacing-half);
		color: var(--inactive-color);
	}

	.swatch {
		display: inline-block;
		width: 0.75rem;
		height: 0.75rem;
		border-radius: 2px;
		background: var(--bar-highlight);
	}

	ul {
		list-style: none;
		margin: 0;
		padding: 0;
		display: flex;
		flex-direction: column;
		gap: 2px;
	}

	li {
		display: grid;
		grid-template-columns: minmax(6rem, 12rem) 1fr;
		gap: var(--spacing-half);
		align-items: center;
	}

	.label {
		text-align: right;
		color: var(--text-color);
	}

	.track {
		display: flex;
		align-items: center;
		gap: var(--spacing-half);
		min-width: 0;
	}

	.bar {
		height: 1.25rem;
		/* Anchored to the baseline on the left, rounded at the data end. */
		border-radius: 0 4px 4px 0;
		background: var(--bar-color);
		flex-shrink: 0;
	}

	.bar.highlight {
		background: var(--bar-highlight);
	}

	.value {
		white-space: nowrap;
		color: var(--text-color);
	}

	@media (max-width: 30rem) {
		li {
			grid-template-columns: 1fr;
			gap: 0;
		}

		.label {
			text-align: left;
		}
	}
</style>
