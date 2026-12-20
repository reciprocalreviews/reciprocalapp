<script lang="ts">
	import type { CurrencyFlow, CurrencyHealth } from '#lib/data/currencyHealth.js';
	import Table from '#lib/components/Table.svelte';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';

	/**
	 * Circulation over the last year, in two panels on one time axis: what scholars held at
	 * each month's end, and what moved into and out of their hands that month. Two panels
	 * rather than one chart with two scales, because a year's holdings and a month's flows
	 * differ by an order of magnitude. Mints are not drawn: they land in reserves, not with
	 * scholars, so they are in the tooltip and the table instead.
	 */
	let { flows, health }: { flows: CurrencyFlow[]; health: CurrencyHealth } = $props();

	const locale = getLocaleContext();

	let width = $state(640);
	/** Conversions get their own figures only once a currency has had one: most never will. */
	const converts = $derived(flows.some((f) => f.converted_in + f.converted_out > 0));
	let hovered = $state<number | undefined>(undefined);

	const LineHeight = 96;
	const BarHeight = 150;
	const Gap = 16;
	const AxisHeight = 20;
	const Left = 8;
	const Right = 56;

	const monthName = new Intl.DateTimeFormat('en', { month: 'short', timeZone: 'UTC' });
	const monthYear = new Intl.DateTimeFormat('en', {
		month: 'long',
		year: 'numeric',
		timeZone: 'UTC'
	});
	const date = (month: string) => new Date(`${month}T00:00:00Z`);

	const plotWidth = $derived(Math.max(120, width - Left - Right));
	const band = $derived(plotWidth / Math.max(1, flows.length));
	const barWidth = $derived(Math.min(28, band * 0.6));
	const x = (i: number) => Left + band * i + band / 2;

	const heldMax = $derived(Math.max(1, ...flows.map((f) => f.circulating_end)));
	const heldY = (n: number) => 8 + (LineHeight - 16) * (1 - n / heldMax);
	const line = $derived(
		flows.map((f, i) => `${i === 0 ? 'M' : 'L'}${x(i)},${heldY(f.circulating_end)}`).join(' ')
	);

	const upMax = $derived(Math.max(0, ...flows.map((f) => f.paid_out + f.welcomed)));
	const downMax = $derived(Math.max(0, ...flows.map((f) => f.charged)));
	const scale = $derived((BarHeight - 8) / Math.max(1, upMax + downMax));
	const barsTop = LineHeight + Gap;
	const zero = $derived(barsTop + 4 + upMax * scale);

	const change = $derived(health.circulating - health.circulating_90d);
	const signed = $derived(
		change > 0
			? `+${change.toLocaleString()}`
			: change < 0
				? `−${(-change).toLocaleString()}`
				: '±0'
	);

	// Every other month label once they would crowd, counting back from the latest.
	const labelEvery = $derived(band < 40 ? 2 : 1);

	/** A bar segment with its data end rounded: up from `y0` when `up`, else down. */
	function segment(cx: number, y0: number, h: number, up: boolean, round: boolean) {
		const w = barWidth;
		const left = cx - w / 2;
		const r = round ? Math.min(4, h, w / 2) : 0;
		if (h <= 0) return '';
		if (up) {
			const top = y0 - h;
			return `M${left},${y0} V${top + r} Q${left},${top} ${left + r},${top} H${left + w - r} Q${left + w},${top} ${left + w},${top + r} V${y0} Z`;
		}
		const bottom = y0 + h;
		return `M${left},${y0} V${bottom - r} Q${left},${bottom} ${left + r},${bottom} H${left + w - r} Q${left + w},${bottom} ${left + w},${bottom - r} V${y0} Z`;
	}

	const tip = $derived(hovered === undefined ? undefined : flows[hovered]);
	const tipLeft = $derived(
		hovered === undefined ? 0 : Math.min(Math.max(x(hovered) - 90, 0), width - 180)
	);
</script>

<div class="flows" data-testid="currency-flows">
	<p class="caption">
		<Text
			markdown
			path={(l) => l.page.currency.health.flows.held}
			inputs={{ now: health.circulating.toLocaleString(), change: signed }}
		/>
	</p>
	<div class="legend" aria-hidden="true">
		<span class="label"><Text path={(l) => l.page.currency.health.flows.monthly} />:</span>
		<span>
			<span class="swatch paid"></span><Text
				path={(l) => l.page.currency.health.flows.legend.paid_out}
			/>
		</span>
		<span>
			<span class="swatch welcome"></span><Text
				path={(l) => l.page.currency.health.flows.legend.welcomed}
			/>
		</span>
		<span>
			<span class="swatch charge"></span><Text
				path={(l) => l.page.currency.health.flows.legend.charged}
			/>
		</span>
	</div>

	<div class="plot" bind:clientWidth={width}>
		<svg
			{width}
			height={LineHeight + Gap + BarHeight + AxisHeight}
			role="img"
			aria-label={locale().page.currency.health.flows.monthly}
			onmouseleave={() => (hovered = undefined)}
		>
			<!-- Held by scholars -->
			<line class="grid" x1={Left} x2={Left + plotWidth} y1={heldY(0)} y2={heldY(0)} />
			{#if hovered !== undefined}
				<line
					class="crosshair"
					x1={x(hovered)}
					x2={x(hovered)}
					y1={4}
					y2={LineHeight + Gap + BarHeight}
				/>
			{/if}
			<path class="held" d={line} />
			{#if flows.length > 0}
				{@const last = flows[flows.length - 1]}
				<circle class="end" cx={x(flows.length - 1)} cy={heldY(last.circulating_end)} r="4" />
				<text class="direct" x={x(flows.length - 1) + 8} y={heldY(last.circulating_end) + 4}>
					{last.circulating_end.toLocaleString()}
				</text>
			{/if}
			{#if hovered !== undefined}
				<circle class="end" cx={x(hovered)} cy={heldY(flows[hovered].circulating_end)} r="4" />
			{/if}

			<!-- Into and out of scholars' hands -->
			{#each flows as f, i (f.month)}
				{@const paid = f.paid_out * scale}
				{@const welcome = f.welcomed * scale}
				{@const charge = f.charged * scale}
				<path class="paid" d={segment(x(i), zero, paid, true, welcome === 0)} />
				<path
					class="welcome"
					d={segment(x(i), zero - paid - (paid > 0 ? 2 : 0), welcome, true, true)}
				/>
				<path class="charge" d={segment(x(i), zero + 1, charge, false, true)} />
				{#if (flows.length - 1 - i) % labelEvery === 0}
					<text class="tick" x={x(i)} y={LineHeight + Gap + BarHeight + 14} text-anchor="middle">
						{monthName.format(date(f.month))}
					</text>
				{/if}
				<!-- The hit target is the whole month column, larger than any mark in it. -->
				<rect
					class="hit"
					x={x(i) - band / 2}
					y="0"
					width={band}
					height={LineHeight + Gap + BarHeight}
					role="presentation"
					onmouseenter={() => (hovered = i)}
				/>
			{/each}
			<line class="axis" x1={Left} x2={Left + plotWidth} y1={zero} y2={zero} />
		</svg>

		{#if tip}
			<div class="tooltip" style:left="{tipLeft}px" role="status">
				<strong>{monthYear.format(date(tip.month))}</strong>
				<span>
					<span class="swatch paid"></span>{tip.paid_out}
					<Text path={(l) => l.page.currency.health.flows.legend.paid_out} />
				</span>
				<span>
					<span class="swatch welcome"></span>{tip.welcomed}
					<Text path={(l) => l.page.currency.health.flows.legend.welcomed} />
				</span>
				<span>
					<span class="swatch charge"></span>{tip.charged}
					<Text path={(l) => l.page.currency.health.flows.legend.charged} />
				</span>
				<span class="aside">
					{tip.minted}
					<Text path={(l) => l.page.currency.health.flows.minted} />
				</span>
				<span class="aside">
					{tip.gifted}
					<Text path={(l) => l.page.currency.health.flows.gifted} />
				</span>
				{#if converts}
					<span class="aside">
						{tip.converted_in}
						<Text path={(l) => l.page.currency.health.flows.convertedIn} />
					</span>
					<span class="aside">
						{tip.converted_out}
						<Text path={(l) => l.page.currency.health.flows.convertedOut} />
					</span>
				{/if}
				<span class="aside">
					{tip.circulating_end.toLocaleString()}
					<Text path={(l) => l.page.currency.health.flows.heldEnd} />
				</span>
			</div>
		{/if}
	</div>

	<details>
		<summary><Text path={(l) => l.page.currency.health.flows.numbers} /></summary>
		<Table>
			{#snippet header()}
				<th><Text path={(l) => l.page.currency.health.flows.month} /></th>
				<th class="number"><Text path={(l) => l.page.currency.health.flows.legend.paid_out} /></th>
				<th class="number"><Text path={(l) => l.page.currency.health.flows.legend.welcomed} /></th>
				<th class="number"><Text path={(l) => l.page.currency.health.flows.legend.charged} /></th>
				<th class="number"><Text path={(l) => l.page.currency.health.flows.minted} /></th>
				<th class="number"><Text path={(l) => l.page.currency.health.flows.gifted} /></th>
				{#if converts}
					<th class="number">
						<Text path={(l) => l.page.currency.health.flows.convertedIn} />
					</th>
					<th class="number">
						<Text path={(l) => l.page.currency.health.flows.convertedOut} />
					</th>
				{/if}
				<th class="number"><Text path={(l) => l.page.currency.health.flows.heldEnd} /></th>
			{/snippet}
			{#each flows as f (f.month)}
				<tr>
					<td>{monthYear.format(date(f.month))}</td>
					<td class="number">{f.paid_out}</td>
					<td class="number">{f.welcomed}</td>
					<td class="number">{f.charged}</td>
					<td class="number">{f.minted}</td>
					<td class="number">{f.gifted}</td>
					{#if converts}
						<td class="number">{f.converted_in}</td>
						<td class="number">{f.converted_out}</td>
					{/if}
					<td class="number">{f.circulating_end}</td>
				</tr>
			{/each}
		</Table>
	</details>
</div>

<style>
	.flows {
		/* The site's own palette, no new colours: pay in the salient teal, welcome grants in its
		   faded tint outlined in the same teal so they still read against white, and charges in
		   the focus orange. Every value is also labelled in the tooltip and the table. */
		--paid: var(--salient-color);
		--welcome: var(--salient-color-faded);
		--charge: var(--focus-color);
		--held: var(--text-color);
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
		font-size: var(--small-font-size);
	}

	.caption {
		margin: 0;
	}

	.legend {
		display: flex;
		flex-wrap: wrap;
		gap: var(--spacing-half) var(--spacing);
		align-items: center;
		color: var(--inactive-color);
	}

	.swatch {
		display: inline-block;
		width: 0.75rem;
		height: 0.75rem;
		border-radius: 2px;
		margin-right: 0.25rem;
		vertical-align: -1px;
	}

	.swatch.paid,
	path.paid {
		background: var(--paid);
		fill: var(--paid);
	}

	.swatch.welcome {
		background: var(--welcome);
		box-shadow: inset 0 0 0 1px var(--paid);
	}

	path.welcome {
		fill: var(--welcome);
		stroke: var(--paid);
		stroke-width: 1;
	}

	.swatch.charge,
	path.charge {
		background: var(--charge);
		fill: var(--charge);
	}

	.plot {
		position: relative;
		width: 100%;
	}

	svg {
		display: block;
		overflow: visible;
	}

	.held {
		fill: none;
		stroke: var(--held);
		stroke-width: 2;
		stroke-linejoin: round;
	}

	.end {
		fill: var(--held);
		stroke: var(--background-color);
		stroke-width: 2;
	}

	.grid {
		stroke: var(--border-color);
		stroke-width: 1;
	}

	.axis {
		stroke: var(--inactive-color);
		stroke-width: 1;
	}

	.crosshair {
		stroke: var(--inactive-color);
		stroke-width: 1;
		stroke-dasharray: 2 2;
	}

	.direct,
	.tick {
		font-size: var(--extra-small-font-size);
		fill: var(--text-color);
	}

	.tick {
		fill: var(--inactive-color);
	}

	.hit {
		fill: transparent;
	}

	.tooltip {
		position: absolute;
		top: 0;
		width: 180px;
		display: flex;
		flex-direction: column;
		gap: 2px;
		padding: var(--spacing-half);
		background: var(--background-color);
		border: var(--border-width) solid var(--border-color);
		border-radius: var(--roundedness);
		box-shadow: 0 2px 6px rgba(0, 0, 0, 0.12);
		pointer-events: none;
		font-size: var(--extra-small-font-size);
	}

	.aside {
		color: var(--inactive-color);
	}

	summary {
		cursor: pointer;
		color: var(--salient-color);
	}

	.number {
		text-align: right;
		font-variant-numeric: tabular-nums;
	}
</style>
