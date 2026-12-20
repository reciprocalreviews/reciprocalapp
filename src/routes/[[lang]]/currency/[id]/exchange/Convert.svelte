<script lang="ts">
	import type { CurrencyID, ExchangeRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Card from '#lib/components/Card.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import { ExchangeLabel } from '#lib/components/Labels.js';
	import Options from '#lib/components/Options.svelte';
	import Slider from '#lib/components/Slider.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { ConversionMaximum, converted, maxBundles } from '#lib/data/exchange.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	/** Convert the signed-in scholar's own tokens at one of a currency's active rates. */
	let {
		rates,
		names,
		balances,
		initial
	}: {
		/** The active rates this currency is part of, in either direction. */
		rates: ExchangeRow[];
		/** Currency names by id. */
		names: Record<CurrencyID, string>;
		/** What the viewer holds, by currency id. */
		balances: Record<CurrencyID, number>;
		/** The rate to start on, from a link elsewhere. */
		initial: string | undefined;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();

	const held = (currency: CurrencyID) => balances[currency] ?? 0;

	/** Start on the rate a link asked for, else the first the viewer could use, else the first. */
	let chosen = $state<string | undefined>(
		(
			rates.find((r) => r.id === initial) ??
			rates.find((r) => held(r.currency_from) >= r.amount_from) ??
			rates[0]
		)?.id
	);
	let bundles = $state(1);
	let converting = $state(false);

	const rate = $derived(rates.find((r) => r.id === chosen));
	const most = $derived(rate ? maxBundles(rate, held(rate.currency_from)) : 0);
	const count = $derived(Math.min(Math.max(bundles, 1), Math.max(most, 1)));
	const moved = $derived(rate ? converted(rate, count) : { give: 0, get: 0 });
	/** The 100-token bound, not the balance, is what stops the slider. */
	const bounded = $derived(
		rate !== undefined &&
			most > 0 &&
			most < Math.floor(held(rate.currency_from) / rate.amount_from) &&
			(most + 1) * Math.max(rate.amount_from, rate.amount_to) > ConversionMaximum
	);
</script>

<Card
	subheader
	icon={ExchangeLabel}
	strings={(l) => l.page.currencyExchange.convert.card}
	testid="convert-card"
>
	<Form>
		<Options
			strings={(l) => l.page.currencyExchange.convert.rate}
			options={rates.map((r) => ({
				value: r.id,
				label: locale()
					.page.currencyExchange.convert.option.replace('{fromName}', names[r.currency_from] ?? '')
					.replace('{toName}', names[r.currency_to] ?? '')
					.replace('{from}', r.amount_from.toString())
					.replace('{to}', r.amount_to.toString())
			}))}
			bind:value={chosen}
			onChange={() => (bundles = 1)}
			testid="convert-rate"
		/>
		{#if rate}
			{@const fromName = names[rate.currency_from] ?? ''}
			{@const toName = names[rate.currency_to] ?? ''}
			<p data-testid="convert-balance">
				<Text
					markdown
					path={(l) => l.page.currencyExchange.convert.balance}
					inputs={{ balance: held(rate.currency_from).toLocaleString(), currency: fromName }}
				/>
			</p>
			{#if most === 0}
				<Feedback
					warning
					text={(l) => l.page.currencyExchange.convert.tooFew}
					inputs={{
						from: rate.amount_from.toString(),
						currency: fromName,
						balance: held(rate.currency_from).toLocaleString()
					}}
					testid="convert-too-few"
				/>
			{:else}
				{#if most > 1}
					<Slider
						min={1}
						max={most}
						value={count}
						step={1}
						strings={(l) => ({
							label: (l.page.currencyExchange.convert.bundles.label ?? '')
								.replace('{from}', rate.amount_from.toString())
								.replace('{to}', rate.amount_to.toString())
						})}
						change={(value) => (bundles = value)}
						testid="convert-bundles"
					/>
				{/if}
				<p data-testid="convert-summary">
					<Text
						markdown
						path={(l) => l.page.currencyExchange.convert.summary}
						inputs={{
							give: moved.give.toLocaleString(),
							get: moved.get.toLocaleString(),
							fromName,
							toName,
							leftFrom: (held(rate.currency_from) - moved.give).toLocaleString(),
							afterTo: (held(rate.currency_to) + moved.get).toLocaleString()
						}}
					/>
				</p>
				{#if bounded}
					<p class="limit"><Text path={(l) => l.page.currencyExchange.convert.limit} /></p>
				{/if}
				<Button
					strings={(l) => l.page.currencyExchange.convert.button}
					active={!converting}
					testid="convert-submit"
					action={async () => {
						converting = true;
						await handle(db().convertTokens(rate.id, count));
						bundles = 1;
						converting = false;
					}}
				/>
			{/if}
		{/if}
	</Form>
</Card>

<style>
	p {
		margin: 0;
	}

	.limit {
		font-size: var(--small-font-size);
	}
</style>
