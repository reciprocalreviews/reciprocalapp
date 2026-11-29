<script lang="ts">
	import Button from '#lib/components/Button.svelte';
	import Card from '#lib/components/Card.svelte';
	import DateView from '#lib/components/Date.svelte';
	import Dialog from '#lib/components/Dialog.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import { MinterLabel } from '#lib/components/Labels.js';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import Status from '#lib/components/Status.svelte';
	import Table from '#lib/components/Table.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import type { CurrencyID, ScholarID } from '#data/types.js';
	import { getDB } from '#lib/data/CRUD.js';
	import {
		isDormant,
		oneDecimal,
		returnRequest,
		type LargestHolder
	} from '#lib/data/currencyHealth.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	/** The minters' list of the largest holders, with a way to ask each to give tokens back (#70). */
	let {
		currency,
		holders,
		unit,
		minter
	}: {
		currency: CurrencyID;
		holders: LargestHolder[];
		/** The median submission cost, for showing balances in submissions' worth. */
		unit: number | null;
		minter: ScholarID;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();
	const now = new Date();

	let asking = $state<LargestHolder | undefined>(undefined);
	let show = $state(false);
	let note = $state('');

	/** A holder's name, or a label for one who has not set it: never their raw id. */
	function nameOf(holder: LargestHolder) {
		return holder.name === '' ? locale().page.currency.holders.unnamed : holder.name;
	}

	function ask(holder: LargestHolder) {
		asking = holder;
		note = '';
		show = true;
	}
</script>

<Card
	subheader
	icon={MinterLabel}
	group="minter"
	full
	strings={(l) => l.page.currency.holders.card}
	testid="largest-holders-card"
>
	<Tip><Text markdown path={(l) => l.page.currency.holders.tip} /></Tip>
	{#if holders.length === 0}
		<Feedback text={(l) => l.page.currency.holders.empty} />
	{:else}
		<Table>
			{#snippet header()}
				<th><Text path={(l) => l.page.currency.holders.headers.scholar} /></th>
				<th><Text path={(l) => l.page.currency.holders.headers.balance} /></th>
				<th><Text path={(l) => l.page.currency.holders.headers.activity} /></th>
				<th><Text path={(l) => l.page.currency.holders.headers.action} /></th>
			{/snippet}
			{#each holders as holder, index (holder.scholar)}
				{@const request = returnRequest(holder, minter, now)}
				<tr data-testid="holder-{index}">
					<td>
						{#if holder.erased}
							<Text path={(l) => l.page.currency.holders.erasedName} />
							<Status good={false} label={(l) => l.page.currency.holders.erased} />
						{:else}
							<ScholarLink id={{ id: holder.scholar, name: nameOf(holder) }} />
							{#if isDormant(holder, now)}
								<Status neutral label={(l) => l.page.currency.holders.dormant} />
							{/if}
						{/if}
					</td>
					<td>
						<span class="number">{holder.balance.toLocaleString()}</span>
						{#if unit !== null && unit > 0}
							<div class="worth">
								<Text
									path={(l) => l.page.currency.holders.worth}
									inputs={{ worth: oneDecimal(holder.balance / unit) }}
								/>
							</div>
						{/if}
					</td>
					<td>
						{#if holder.last_activity}<DateView time={holder.last_activity} />{/if}
					</td>
					<td>
						{#if request.ok}
							<Button
								strings={(l) => l.page.currency.holders.ask}
								action={() => ask(holder)}
								testid="holder-{index}-ask"
							/>
						{:else if request.reason === 'asked'}
							<span class="why" data-testid="holder-{index}-asked">
								{#if request.days === 0}
									<Text path={(l) => l.page.currency.holders.askedToday} />
								{:else}
									<Text
										path={(l) => l.page.currency.holders.asked}
										inputs={{ days: (request.days ?? 0).toString() }}
									/>
								{/if}
							</span>
						{:else if request.reason === 'self'}
							<span class="why"><Text path={(l) => l.page.currency.holders.self} /></span>
						{/if}
					</td>
				</tr>
			{/each}
		</Table>
	{/if}
</Card>

<Dialog bind:show>
	{#if asking}
		{@const holder = asking}
		<Paragraph
			text={(l) => l.page.currency.holders.dialog.intro}
			inputs={{ name: nameOf(holder), balance: holder.balance.toLocaleString() }}
		/>
		<TextField
			strings={(l) => l.page.currency.holders.dialog.note}
			bind:text={note}
			inline={false}
			stretch
			valid={(text) =>
				text.length > 1000 ? (l) => l.page.currency.holders.dialog.note.invalid ?? '' : undefined}
			testid="holder-note"
		/>
		<div class="buttons">
			<Button
				strings={(l) => l.page.currency.holders.dialog.send}
				active={note.length <= 1000}
				action={async () => {
					// Stays open on failure, so the note isn't lost and can be sent again.
					if (
						(await handle(
							db().requestTokenReturn(currency, holder.scholar, nameOf(holder), note)
						)) !== false
					)
						show = false;
				}}
				testid="holder-send"
			/>
			<Button
				strings={(l) => l.page.currency.holders.dialog.cancel}
				action={() => (show = false)}
				testid="holder-cancel"
			/>
		</div>
	{/if}
</Dialog>

<style>
	.number {
		font-variant-numeric: tabular-nums;
	}

	.worth,
	.why {
		font-size: var(--small-font-size);
		color: var(--inactive-color);
	}

	.buttons {
		display: flex;
		gap: var(--spacing-half);
	}
</style>
