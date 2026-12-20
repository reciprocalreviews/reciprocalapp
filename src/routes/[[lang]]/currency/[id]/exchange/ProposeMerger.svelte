<script lang="ts">
	import type { CurrencyRow, ExchangeRow, ScholarID } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Card from '#lib/components/Card.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import { ExchangeLabel } from '#lib/components/Labels.js';
	import Options from '#lib/components/Options.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import Table from '#lib/components/Table.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { isValidRate, outstandingApprovers, type MergerPreview } from '#lib/data/exchange.js';
	import type LocaleText from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	/** A minter proposes that this currency and another become one. The card's weight is in
	 * its preview: a merger cannot be undone, so what it would do is shown in full, from the
	 * database's own arithmetic, before anyone is asked to agree to it. */
	let {
		currency,
		others,
		exchanges,
		user
	}: {
		currency: CurrencyRow;
		/** Every other currency still in use. */
		others: CurrencyRow[];
		/** This currency's rates, proposals and mergers. */
		exchanges: ExchangeRow[];
		user: ScholarID;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();

	let otherID = $state<string | undefined>(undefined);
	/** 'out' retires this currency into the other; 'in' retires the other into this one. */
	let direction = $state<string | undefined>('out');
	let amountFrom = $state('');
	let amountTo = $state('');
	let note = $state('');
	let proposing = $state(false);

	const other = $derived(others.find((c) => c.id === otherID));
	const from = $derived(direction === 'in' ? other : currency);
	const to = $derived(direction === 'in' ? currency : other);

	/** The rate scholars already convert at, in the merger's direction: the ratio the two
	 * communities have agreed their tokens are worth. */
	const activeRate = $derived(
		exchanges.find(
			(x) =>
				x.kind === 'rate' &&
				x.status === 'active' &&
				x.currency_from === from?.id &&
				x.currency_to === to?.id
		)
	);
	/** Start from the agreed rate whenever the pair or its direction changes. */
	function prefill() {
		amountFrom = activeRate?.amount_from.toString() ?? '';
		amountTo = activeRate?.amount_to.toString() ?? '';
	}
	const usesRate = $derived(
		activeRate !== undefined &&
			amountFrom === activeRate.amount_from.toString() &&
			amountTo === activeRate.amount_to.toString()
	);

	const amounts = $derived({ amount_from: Number(amountFrom), amount_to: Number(amountTo) });
	const valid = $derived(
		/^\d+$/.test(amountFrom) && /^\d+$/.test(amountTo) && isValidRate(amounts)
	);
	const amountInvalid = (text: string) =>
		/^\d+$/.test(text) && isValidRate({ amount_from: Number(text), amount_to: 1 })
			? undefined
			: (l: LocaleText) => l.page.currencyExchange.propose.invalidAmount;

	/** One merger at a time: a second on either currency would be refused. */
	const busy = $derived(
		exchanges.some(
			(x) => x.kind === 'merger' && (x.status === 'proposed' || x.status === 'merging')
		)
	);
	/** Everyone else who must approve. */
	const needed = $derived(
		other ? outstandingApprovers([user], [...currency.minters, ...other.minters]) : []
	);

	/** What the merger would do, as the database works it out, for the terms now entered. */
	let preview = $state<{ key: string; data: MergerPreview | null; loading: boolean } | undefined>(
		undefined
	);
	$effect(() => {
		if (from === undefined || to === undefined || !valid) return;
		const key = `${from.id}:${to.id}:${amounts.amount_from}:${amounts.amount_to}`;
		if (preview?.key === key) return;
		preview = { key, data: preview?.data ?? null, loading: true };
		db()
			.getMergerPreview(from.id, to.id, amounts.amount_from, amounts.amount_to)
			.then(({ data }) => {
				if (preview?.key === key) preview = { key, data, loading: false };
			});
	});
	const shown = $derived(from && to && valid ? preview : undefined);

	const priceLabel = (price: MergerPreview['venues'][number]['prices'][number]) => {
		const text = locale().page.currencyExchange.merge.preview;
		return price.kind === 'cost'
			? text.cost.replace('{type}', price.label)
			: price.kind === 'pay'
				? text.pay.replace('{role}', price.label).replace('{type}', price.type ?? '')
				: text.welcome;
	};
</script>

<Card
	subheader
	icon={ExchangeLabel}
	group="minter"
	strings={(l) => l.page.currencyExchange.merge.card}
	testid="propose-merger-card"
>
	{#if others.length === 0}
		<Feedback text={(l) => l.page.currencyExchange.merge.noOthers} />
	{:else if busy}
		<Feedback warning text={(l) => l.page.currencyExchange.merge.open} />
	{:else}
		<Form>
			<Options
				strings={(l) => l.page.currencyExchange.merge.other}
				options={others.map((c) => ({ label: c.name, value: c.id }))}
				bind:value={otherID}
				onChange={prefill}
				testid="merge-other"
			/>
			{#if other}
				<Options
					strings={(l) => l.page.currencyExchange.merge.direction}
					options={[
						{ value: 'out', from: currency.name, to: other.name },
						{ value: 'in', from: other.name, to: currency.name }
					].map((option) => ({
						value: option.value,
						label: locale()
							.page.currencyExchange.merge.directionOption.replace('{from}', option.from)
							.replace('{to}', option.to)
					}))}
					bind:value={direction}
					onChange={prefill}
					testid="merge-direction"
				/>
				<TextField
					strings={(l) => l.page.currencyExchange.merge.amountFrom}
					bind:text={amountFrom}
					size={4}
					valid={amountInvalid}
					testid="merge-amount-from"
				/>
				<TextField
					strings={(l) => l.page.currencyExchange.merge.amountTo}
					bind:text={amountTo}
					size={4}
					valid={amountInvalid}
					testid="merge-amount-to"
				/>
				{#if usesRate && activeRate}
					<p class="small">
						<Text
							path={(l) => l.page.currencyExchange.merge.fromRate}
							inputs={{
								from: activeRate.amount_from.toString(),
								to: activeRate.amount_to.toString()
							}}
						/>
					</p>
				{/if}
				<div class="wide">
					<TextField
						strings={(l) => l.page.currencyExchange.merge.note}
						bind:text={note}
						inline={false}
						stretch
						maxLines={4}
						testid="merge-note"
					/>
				</div>
				{#if from && to && shown}
					{@const names = { fromName: from.name, toName: to.name }}
					<section class="wide preview" data-testid="merger-preview" aria-busy={shown.loading}>
						<h4><Text path={(l) => l.page.currencyExchange.merge.preview.header} /></h4>
						{#if shown.data}
							{@const data = shown.data}
							<p data-testid="merger-preview-tokens">
								<Text
									markdown
									path={(l) => l.page.currencyExchange.merge.preview.tokens}
									inputs={{
										...names,
										supply: data.supplyFrom.toLocaleString(),
										holders: data.holders.toLocaleString(),
										created: data.created.toLocaleString()
									}}
								/>
								<Text
									markdown
									path={(l) => l.page.currencyExchange.merge.preview.supply}
									inputs={{
										...names,
										before: data.supplyTo.toLocaleString(),
										after: (data.supplyTo + data.created).toLocaleString()
									}}
								/>
							</p>
							{#if data.venues.length === 0}
								<p>
									<Text
										path={(l) => l.page.currencyExchange.merge.preview.noVenues}
										inputs={names}
									/>
								</p>
							{:else}
								<p>
									<Text path={(l) => l.page.currencyExchange.merge.preview.venues} inputs={names} />
								</p>
								{#each data.venues as venue, v (venue.id)}
									<h5>{venue.title}</h5>
									{#if venue.prices.length === 0}
										<p><Text path={(l) => l.page.currencyExchange.merge.preview.noPrices} /></p>
									{:else}
										<Table>
											{#snippet header()}
												<th>
													<Text path={(l) => l.page.currencyExchange.merge.preview.headers.price} />
												</th>
												<th>
													<Text
														path={(l) => l.page.currencyExchange.merge.preview.headers.before}
														inputs={names}
													/>
												</th>
												<th>
													<Text
														path={(l) => l.page.currencyExchange.merge.preview.headers.after}
														inputs={names}
													/>
												</th>
											{/snippet}
											{#each venue.prices as price, p (p)}
												<tr data-testid="merger-preview-{v}-price-{p}">
													<td>{priceLabel(price)}</td>
													<td class="number">{price.before}</td>
													<td class="number"><strong>{price.after}</strong></td>
												</tr>
											{/each}
										</Table>
									{/if}
								{/each}
							{/if}
							{#if data.openTransactions > 0}
								<p>
									<Text
										markdown
										path={(l) => l.page.currencyExchange.merge.preview.open}
										inputs={{ count: data.openTransactions.toLocaleString() }}
									/>
								</p>
							{/if}
							<p>
								<Text path={(l) => l.page.currencyExchange.merge.preview.minters} inputs={names} />
								{#each data.minters as minter, i (minter)}{#if i > 0},{/if}
									<ScholarLink id={minter} />{/each}.
							</p>
							<p>
								<Text
									markdown
									path={(l) => l.page.currencyExchange.merge.preview.irreversible}
									inputs={names}
								/>
							</p>
						{:else if shown.loading}
							<p><Text path={(l) => l.page.currencyExchange.merge.preview.loading} /></p>
						{:else}
							<Feedback error text={(l) => l.page.currencyExchange.merge.preview.failed} />
						{/if}
					</section>
					<p data-testid="merge-needs">
						{#if needed.length === 0}
							<Text path={(l) => l.page.currencyExchange.merge.sole} />
						{:else}
							<Text
								path={(l) =>
									needed.length === 1
										? l.page.currencyExchange.merge.needsOne
										: l.page.currencyExchange.merge.needs}
								inputs={{ count: needed.length.toString() }}
							/>
						{/if}
					</p>
				{/if}
				<Button
					strings={(l) =>
						needed.length === 0
							? l.page.currencyExchange.merge.buttonSole
							: l.page.currencyExchange.merge.button}
					active={!proposing &&
						valid &&
						from !== undefined &&
						to !== undefined &&
						shown?.data !== null &&
						shown?.data !== undefined}
					testid="merge-submit"
					action={async () => {
						if (from === undefined || to === undefined) return;
						proposing = true;
						if (
							(await handle(
								db().proposeMerger(from.id, to.id, amounts.amount_from, amounts.amount_to, note)
							)) !== false
						) {
							amountFrom = '';
							amountTo = '';
							note = '';
							otherID = undefined;
						}
						proposing = false;
					}}
				/>
			{/if}
		</Form>
	{/if}
</Card>

<style>
	/* A form shrinks its fields to their content; prose and tables take the width. */
	.wide {
		align-self: stretch;
	}

	.preview {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
		padding: var(--spacing);
		border: var(--border-width) solid var(--border-color);
		border-radius: var(--roundedness);
	}

	.preview[aria-busy='true'] {
		opacity: 0.6;
	}

	h4,
	h5,
	p {
		margin: 0;
	}

	.small {
		font-size: var(--small-font-size);
	}

	.number {
		font-variant-numeric: tabular-nums;
		white-space: nowrap;
	}
</style>
