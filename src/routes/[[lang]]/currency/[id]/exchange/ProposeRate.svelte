<script lang="ts" module>
	/** The form's state, held by the page so that a rate's Change button can fill it in. */
	export type RateDraft = {
		other: string | undefined;
		/** 'out' converts this currency to the other; 'in' the other to this. */
		direction: string | undefined;
		from: string;
		to: string;
		note: string;
	};
</script>

<script lang="ts">
	import type { CurrencyRow, ExchangeRow, ScholarID } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Card from '#lib/components/Card.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import { ExchangeLabel } from '#lib/components/Labels.js';
	import Options from '#lib/components/Options.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { oneDecimal, type CurrencyHealth } from '#lib/data/currencyHealth.js';
	import { isValidRate, outstandingApprovers, parityRate } from '#lib/data/exchange.js';
	import type LocaleText from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	/** A minter proposes a rate between this currency and another. */
	let {
		currency,
		others,
		exchanges,
		health,
		user,
		draft = $bindable()
	}: {
		currency: CurrencyRow;
		/** Every other currency still in use. */
		others: CurrencyRow[];
		/** This currency's rates and proposals, to say what a proposal would replace or clash with. */
		exchanges: ExchangeRow[];
		/** This currency's health, for the planner. Null when it could not be read. */
		health: CurrencyHealth | null;
		user: ScholarID;
		draft: RateDraft;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();

	const other = $derived(others.find((c) => c.id === draft.other));
	const from = $derived(draft.direction === 'in' ? other : currency);
	const to = $derived(draft.direction === 'in' ? currency : other);

	/** The other currency's health, read when it is chosen: the planner compares what a
	 * submission costs in each. */
	let otherHealth = $state<{ id: string; health: CurrencyHealth | null } | undefined>(undefined);
	$effect(() => {
		const id = draft.other;
		if (id === undefined || otherHealth?.id === id) return;
		db()
			.getCurrencyHealth(id)
			.then(({ data }) => {
				if (draft.other === id) otherHealth = { id, health: data };
			});
	});
	const fromUnit = $derived(
		(draft.direction === 'in' ? otherHealth?.health?.unit : health?.unit) ?? null
	);
	const toUnit = $derived(
		(draft.direction === 'in' ? health?.unit : otherHealth?.health?.unit) ?? null
	);
	const parity = $derived(parityRate(fromUnit, toUnit));

	const amounts = $derived({ amount_from: Number(draft.from), amount_to: Number(draft.to) });
	const valid = $derived(
		/^\d+$/.test(draft.from) && /^\d+$/.test(draft.to) && isValidRate(amounts)
	);
	/** How far the proposed rate is from parity, as a percentage in the giver's favour. */
	const generosity = $derived(
		valid && parity
			? Math.round(
					((amounts.amount_to / amounts.amount_from) * (parity.amount_from / parity.amount_to) -
						1) *
						100
				)
			: 0
	);

	const active = $derived(
		exchanges.find(
			(x) =>
				x.kind === 'rate' &&
				x.status === 'active' &&
				x.currency_from === from?.id &&
				x.currency_to === to?.id
		)
	);
	const open = $derived(
		exchanges.some(
			(x) =>
				x.kind === 'rate' &&
				x.status === 'proposed' &&
				x.currency_from === from?.id &&
				x.currency_to === to?.id
		)
	);
	/** Everyone else who must approve. */
	const needed = $derived(
		other ? outstandingApprovers([user], [...currency.minters, ...other.minters]) : []
	);

	const amountInvalid = (text: string) =>
		/^\d+$/.test(text) && isValidRate({ amount_from: Number(text), amount_to: 1 })
			? undefined
			: (l: LocaleText) => l.page.currencyExchange.propose.invalidAmount;

	let proposing = $state(false);
</script>

<Card
	subheader
	icon={ExchangeLabel}
	group="minter"
	strings={(l) => l.page.currencyExchange.propose.card}
	testid="propose-rate-card"
>
	{#if others.length === 0}
		<Feedback text={(l) => l.page.currencyExchange.propose.noOthers} />
	{:else}
		<Form>
			<Options
				strings={(l) => l.page.currencyExchange.propose.other}
				options={others.map((c) => ({ label: c.name, value: c.id }))}
				bind:value={draft.other}
				testid="propose-other"
			/>
			{#if other}
				<Options
					strings={(l) => l.page.currencyExchange.propose.direction}
					options={[
						{ value: 'out', from: currency.name, to: other.name },
						{ value: 'in', from: other.name, to: currency.name }
					].map((option) => ({
						value: option.value,
						label: locale()
							.page.currencyExchange.propose.directionOption.replace('{from}', option.from)
							.replace('{to}', option.to)
					}))}
					bind:value={draft.direction}
					testid="propose-direction"
				/>
				<TextField
					strings={(l) => l.page.currencyExchange.propose.amountFrom}
					bind:text={draft.from}
					size={4}
					valid={amountInvalid}
					testid="propose-amount-from"
				/>
				<TextField
					strings={(l) => l.page.currencyExchange.propose.amountTo}
					bind:text={draft.to}
					size={4}
					valid={amountInvalid}
					testid="propose-amount-to"
				/>
				{#if from && to}
					<div class="planner" data-testid="rate-planner">
						{#if fromUnit !== null && toUnit !== null}
							<p>
								<Text
									markdown
									path={(l) => l.page.currencyExchange.planner.units}
									inputs={{
										fromUnit: oneDecimal(fromUnit),
										fromName: from.name,
										toUnit: oneDecimal(toUnit),
										toName: to.name
									}}
								/>
								{#if parity}
									<Text
										path={(l) => l.page.currencyExchange.planner.parity}
										inputs={{
											from: parity.amount_from.toString(),
											to: parity.amount_to.toString()
										}}
									/>
								{/if}
							</p>
							{#if parity && generosity !== 0}
								<p data-testid="rate-planner-difference">
									<Text
										path={(l) =>
											generosity > 0
												? l.page.currencyExchange.planner.generous
												: l.page.currencyExchange.planner.stingy}
										inputs={{ fromName: from.name, percent: Math.abs(generosity).toString() }}
									/>
								</p>
							{/if}
							{#if parity && (!valid || generosity !== 0)}
								<Button
									strings={(l) => ({
										...l.page.currencyExchange.planner.suggest,
										label: l.page.currencyExchange.planner.suggest.label
											.replace('{from}', parity.amount_from.toString())
											.replace('{to}', parity.amount_to.toString())
									})}
									action={() => {
										draft.from = parity.amount_from.toString();
										draft.to = parity.amount_to.toString();
									}}
									testid="rate-suggest"
								/>
							{/if}
						{:else if otherHealth?.id === other.id}
							<p><Text path={(l) => l.page.currencyExchange.planner.noUnits} /></p>
						{/if}
					</div>
				{/if}
				<div class="note">
					<TextField
						strings={(l) => l.page.currencyExchange.propose.note}
						bind:text={draft.note}
						inline={false}
						stretch
						maxLines={4}
						testid="propose-note"
					/>
				</div>
				{#if from && to && valid}
					<p data-testid="propose-preview">
						<Text
							markdown
							path={(l) => l.page.currencyExchange.propose.preview}
							inputs={{ from: draft.from, fromName: from.name, to: draft.to, toName: to.name }}
						/>
						{#if active}
							<Text
								path={(l) => l.page.currencyExchange.propose.replaces}
								inputs={{ from: active.amount_from.toString(), to: active.amount_to.toString() }}
							/>
						{/if}
						{#if needed.length === 0}
							<Text path={(l) => l.page.currencyExchange.propose.sole} />
						{:else}
							<Text
								path={(l) =>
									needed.length === 1
										? l.page.currencyExchange.propose.needsOne
										: l.page.currencyExchange.propose.needs}
								inputs={{ count: needed.length.toString() }}
							/>
						{/if}
					</p>
				{/if}
				{#if open}
					<Feedback warning text={(l) => l.page.currencyExchange.propose.open} />
				{/if}
				<Button
					strings={(l) =>
						needed.length === 0
							? l.page.currencyExchange.propose.buttonSole
							: l.page.currencyExchange.propose.button}
					active={!proposing && valid && !open && from !== undefined && to !== undefined}
					testid="propose-submit"
					action={async () => {
						if (from === undefined || to === undefined) return;
						proposing = true;
						if (
							(await handle(
								db().proposeExchange(
									from.id,
									to.id,
									amounts.amount_from,
									amounts.amount_to,
									draft.note
								)
							)) !== false
						) {
							draft.from = '';
							draft.to = '';
							draft.note = '';
						}
						proposing = false;
					}}
				/>
			{/if}
		</Form>
	{/if}
</Card>

<style>
	/* A form shrinks its fields to their content; a note is prose and takes the width. */
	.note {
		align-self: stretch;
	}

	.planner {
		display: flex;
		flex-direction: column;
		align-items: flex-start;
		gap: var(--spacing-half);
		font-size: var(--small-font-size);
	}

	p {
		margin: 0;
	}
</style>
