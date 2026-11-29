<script lang="ts">
	import Button from '#lib/components/Button.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import {
		mintPlan,
		oneDecimal,
		type CurrencyHealth,
		type CurrencyReserve,
		type Targets
	} from '#lib/data/currencyHealth.js';
	import Text from '#lib/locales/Text.svelte';

	/** What a mint would do, under the mint card's slider: advice, never a refusal. */
	let {
		health,
		reserves,
		targets,
		amount,
		venue,
		suggest
	}: {
		health: CurrencyHealth;
		reserves: CurrencyReserve[];
		targets: Targets;
		amount: number;
		venue: string | undefined;
		suggest: (amount: number) => void;
	} = $props();

	const plan = $derived(mintPlan(health, reserves, targets, amount, venue));
	const title = $derived(reserves.find((r) => r.venue === venue)?.title);
	const weeks = (w: number) => Math.max(1, Math.round(w)).toString();
</script>

<div class="planner" data-testid="mint-planner">
	{#if plan.before !== undefined && plan.after !== undefined}
		<p data-testid="mint-planner-supply">
			<Text
				markdown
				path={(l) => l.page.currency.planner.supply}
				inputs={{ before: oneDecimal(plan.before), after: oneDecimal(plan.after) }}
			/>
		</p>
	{/if}
	{#if title !== undefined}
		<p>
			{#if plan.runwayBefore !== undefined && plan.runwayAfter !== undefined}
				<Text
					path={(l) => l.page.currency.planner.runway}
					inputs={{
						venue: title,
						before: weeks(plan.runwayBefore),
						after: weeks(plan.runwayAfter)
					}}
				/>
			{:else}
				<Text path={(l) => l.page.currency.planner.steady} inputs={{ venue: title }} />
			{/if}
		</p>
	{/if}
	{#if plan.suggested > 0 && plan.suggested !== amount}
		<Button
			strings={(l) => ({
				...l.page.currency.planner.suggest,
				label: l.page.currency.planner.suggest.label.replace('{amount}', plan.suggested.toString())
			})}
			action={() => suggest(plan.suggested)}
			testid="mint-suggest"
		/>
	{/if}
	{#if plan.exceeds}
		<Feedback
			warning
			text={(l) => l.page.currency.planner.exceeds}
			inputs={{ max: oneDecimal(targets.max) }}
			testid="mint-exceeds"
		/>
	{/if}
</div>

<style>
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
