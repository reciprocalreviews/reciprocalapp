<script lang="ts">
	import type { CheckItemRow, VenueRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import EditableText from '#lib/components/EditableText.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import { DeleteLabel } from '#lib/components/Labels.js';
	import TextField from '#lib/components/TextField.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import type LocaleText from '#lib/locales/Locale.js';
	import { handle } from '#routes/feedback.svelte.js';

	let { venue, items }: { venue: VenueRow; items: CheckItemRow[] } = $props();

	const db = getDB();
	let item = $state('');
	let sorted = $derived([...items].sort((a, b) => a.rank - b.rank));

	/** The database's rule, venue_check_items_item_check. */
	const good = (text: string) => text.trim().length > 0 && text.trim().length <= 500;
	const valid = (text: string) =>
		good(text) ? undefined : (l: LocaleText) => l.view.checkItems.field.item.invalid;
</script>

{#if sorted.length === 0}
	<Feedback text={(l) => l.view.checkItems.none} />
{:else}
	<ol data-testid="check-items">
		{#each sorted as check, index (check.id)}
			<li data-testid="check-item-{index}">
				<div class="item">
					<div class="text">
						<EditableText
							testid="check-item-text-{index}"
							text={check.item}
							strings={(l) => l.view.checkItems.field.item}
							{valid}
							edit={(text) => db().editCheckItem(check.id, text.trim())}
						/>
					</div>
					<Button
						testid="check-item-up-{index}"
						active={index > 0}
						strings={(l) => l.view.checkItems.button.up}
						action={() => handle(db().reorderCheckItem(check, $state.snapshot(sorted), -1))}
					>
						↑
					</Button>
					<Button
						testid="check-item-down-{index}"
						active={index < sorted.length - 1}
						strings={(l) => l.view.checkItems.button.down}
						action={() => handle(db().reorderCheckItem(check, $state.snapshot(sorted), 1))}
					>
						↓
					</Button>
					<Button
						testid="check-item-delete-{index}"
						strings={(l) => l.view.checkItems.button.delete}
						action={() => handle(db().deleteCheckItem(check.id))}
					>
						{DeleteLabel}
					</Button>
				</div>
			</li>
		{/each}
	</ol>
{/if}

<Form>
	<!-- Forms shrink a field to its content; a sentence needs the width. -->
	<div class="wide">
		<TextField
			testid="new-check-item"
			strings={(l) => l.view.checkItems.field.newItem}
			bind:text={item}
			stretch
			{valid}
		/>
	</div>
	<Button
		testid="add-check-item"
		strings={(l) => l.view.checkItems.button.add}
		active={good(item)}
		action={async () => {
			// Cleared before the await and restored on failure, as DeclineReasons.svelte does.
			const text = item;
			item = '';
			const added = await handle(db().createCheckItem(venue.id, text.trim()));
			if (typeof added === 'boolean') item = text;
		}}
	/>
</Form>

<style>
	ol {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
	}

	.item {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: var(--spacing);
	}

	.text {
		flex: 1;
		min-width: min(100%, 15em);
	}

	.wide {
		width: 100%;
	}
</style>
