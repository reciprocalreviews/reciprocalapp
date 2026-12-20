<script lang="ts">
	import Action from '#lib/components/Action.svelte';
	import Alert from '#lib/components/Alert.svelte';
	import { oneDecimal, type CurrencyAlert } from '#lib/data/currencyHealth.js';
	import type LocaleText from '#lib/locales/Locale.js';

	/** A currency's alerts, worst first, for its minters. Each is worded from the locale with
	 * its own figures; the digest email words the same alerts in English. */
	let {
		alerts,
		currency,
		proposals = 0
	}: {
		alerts: CurrencyAlert[];
		currency: string;
		/** How many exchange proposals wait on this minter's answer. */
		proposals?: number;
	} = $props();

	function view(alert: CurrencyAlert): {
		text: (l: LocaleText) => string;
		inputs: Record<string, string>;
	} {
		switch (alert.kind) {
			case 'scarce':
				return {
					text: (l) => l.page.currency.alert.scarce,
					inputs: { perScholar: oneDecimal(alert.perScholar), min: oneDecimal(alert.min) }
				};
			case 'abundant':
				return {
					text: (l) => l.page.currency.alert.abundant,
					inputs: { perScholar: oneDecimal(alert.perScholar), max: oneDecimal(alert.max) }
				};
			case 'trending':
				return {
					text: (l) => l.page.currency.alert.trending,
					inputs: { projected: oneDecimal(alert.projected), max: oneDecimal(alert.max) }
				};
			case 'lockout':
				return {
					text: (l) => l.page.currency.alert.lockout,
					inputs: { count: alert.count.toLocaleString(), active: alert.active.toLocaleString() }
				};
			case 'hoarding':
				return {
					text: (l) => l.page.currency.alert.hoarding,
					inputs: { share: `${Math.round(alert.share * 100)}%` }
				};
			case 'underfunded':
				return {
					text: (l) => l.page.currency.alert.underfunded,
					inputs: {
						venue: alert.title,
						owed: alert.owed.toLocaleString(),
						reserve: alert.reserve.toLocaleString()
					}
				};
			case 'runway':
				return {
					text: (l) => l.page.currency.alert.runway,
					inputs: { venue: alert.title, weeks: Math.max(1, Math.round(alert.weeks)).toString() }
				};
			case 'pendingMints':
				return {
					text: (l) => l.page.currency.alert.pendingMints,
					inputs: { count: alert.count.toLocaleString(), tokens: alert.tokens.toLocaleString() }
				};
		}
	}
</script>

{#if proposals > 0}
	<Alert
		tone="attention"
		text={(l) => l.page.currency.alert.proposals}
		inputs={{ count: proposals.toLocaleString() }}
		testid="currency-alert-proposals"
	>
		{#snippet action()}
			<Action
				to="/currency/{currency}/exchange#proposals"
				label={(l) => l.page.currency.alert.reviewProposals}
				group="minter"
			/>
		{/snippet}
	</Alert>
{/if}
{#each alerts as alert, index (index)}
	{@const { text, inputs } = view(alert)}
	{#if alert.kind === 'pendingMints'}
		<Alert tone={alert.tone} {text} {inputs} testid="currency-alert-{alert.kind}">
			{#snippet action()}
				<Action
					to="/currency/{currency}/transactions"
					label={(l) => l.page.currency.alert.review}
					group="minter"
				/>
			{/snippet}
		</Alert>
	{:else}
		<Alert tone={alert.tone} {text} {inputs} testid="currency-alert-{alert.kind}" />
	{/if}
{/each}
