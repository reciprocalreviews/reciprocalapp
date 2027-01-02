<script lang="ts">
	import type { SubmissionType, VenueDecisionRow, VenueRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import EditableProse from '#lib/components/EditableProse.svelte';
	import EditableText from '#lib/components/EditableText.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import { DeleteLabel } from '#lib/components/Labels.js';
	import Options from '#lib/components/Options.svelte';
	import Tag from '#lib/components/Tag.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import {
		choices,
		DECISION_OUTCOMES,
		LONGEST_LETTER,
		parseDueDays,
		usable,
		validDecisionName
	} from '#lib/data/venueDecisions.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	/** What a venue's editors can decide about a paper, and the letter each decision starts from. */
	let {
		venue,
		decisions,
		types
	}: { venue: VenueRow; decisions: VenueDecisionRow[]; types: SubmissionType[] } = $props();

	const db = getDB();
	const locale = getLocaleContext();
	const strings = $derived(locale().view.decisions);

	const sorted = $derived(choices(decisions));
	const unreviewed = $derived(decisions.find(({ outcome }) => outcome === 'desk_reject'));
	const revisions = $derived(types.filter((type) => type.revision_of !== null));

	let name = $state('');
	let outcome = $state<string | undefined>('accept');
</script>

{#snippet words(decision: VenueDecisionRow, at: string)}
	<EditableText
		testid="decision-name-{at}"
		text={decision.name}
		strings={(l) => l.view.decisions.field.name}
		valid={(text) =>
			validDecisionName(
				text,
				decisions.filter((other) => other.id !== decision.id)
			)
				? undefined
				: (l) => l.view.decisions.field.name.invalid}
		edit={(text) => db().editVenueDecision(decision.id, { name: text.trim() })}
	/>
{/snippet}

{#snippet letter(decision: VenueDecisionRow, at: string)}
	<EditableProse
		testid="decision-letter-{at}"
		text={decision.letter}
		strings={(l) => l.view.decisions.field.letter}
		under={3}
		valid={(text) =>
			text.length <= LONGEST_LETTER ? undefined : (l) => l.view.decisions.field.letter.invalid}
		edit={(text) => db().editVenueDecision(decision.id, { letter: text })}
	>
		{#snippet empty()}<em><Text path={(l) => l.view.decisions.noLetter} /></em>{/snippet}
	</EditableProse>
{/snippet}

{#if sorted.length === 0}
	<Feedback warning inline={false} text={(l) => l.view.decisions.none} />
{:else}
	<ol data-testid="decisions">
		{#each sorted as decision, index (decision.id)}
			<li data-testid="decision-{index}">
				<div class="settings">
					{@render words(decision, `${index}`)}
					<Tag testid="decision-outcome-{index}">{strings.outcome[decision.outcome]}</Tag>
					<Button
						testid="decision-up-{index}"
						active={index > 0}
						strings={(l) => l.view.decisions.button.up}
						action={() => handle(db().reorderVenueDecision(decision, $state.snapshot(sorted), -1))}
					>
						↑
					</Button>
					<Button
						testid="decision-down-{index}"
						active={index < sorted.length - 1}
						strings={(l) => l.view.decisions.button.down}
						action={() => handle(db().reorderVenueDecision(decision, $state.snapshot(sorted), 1))}
					>
						↓
					</Button>
					<Button
						testid="decision-delete-{index}"
						strings={(l) => l.view.decisions.button.delete}
						action={() => handle(db().deleteVenueDecision(decision.id))}
					>
						{DeleteLabel}
					</Button>
				</div>
				{#if decision.outcome === 'revise'}
					{#if !usable(decision)}
						<Feedback
							warning
							inline={false}
							testid="decision-unusable-{index}"
							text={(l) =>
								revisions.length === 0 ? l.view.decisions.noTypes : l.view.decisions.noType}
						/>
					{/if}
					<div class="settings">
						{#if revisions.length > 0 || decision.revision_type !== null}
							<Options
								testid="decision-type-{index}"
								strings={(l) => l.view.decisions.options.type}
								options={[
									{ value: undefined, label: strings.options.type.none },
									...types
										.filter(
											(type) => type.revision_of !== null || type.id === decision.revision_type
										)
										.map((type) => ({ value: type.id, label: type.name }))
								]}
								value={decision.revision_type ?? undefined}
								onChange={(type) =>
									handle(db().editVenueDecision(decision.id, { revision_type: type ?? null }))}
							/>
						{/if}
						<EditableText
							testid="decision-days-{index}"
							text={decision.due_days === null ? '' : `${decision.due_days}`}
							strings={(l) => l.view.decisions.field.days}
							valid={(text) =>
								parseDueDays(text) === undefined
									? (l) => l.view.decisions.field.days.invalid
									: undefined}
							edit={(text) =>
								db().editVenueDecision(decision.id, { due_days: parseDueDays(text) ?? null })}
						/>
					</div>
				{/if}
				{@render letter(decision, `${index}`)}
			</li>
		{/each}
	</ol>
{/if}

<Form>
	<!-- Forms shrink a field to its content; an example needs the width. -->
	<div class="wide">
		<TextField
			testid="new-decision-name"
			strings={(l) => l.view.decisions.field.newName}
			bind:text={name}
			stretch
			valid={(text) =>
				text === '' || validDecisionName(text, decisions)
					? undefined
					: (l) => l.view.decisions.field.name.invalid}
		/>
	</div>
	<Options
		testid="new-decision-outcome"
		strings={(l) => l.view.decisions.options.outcome}
		options={DECISION_OUTCOMES.map((value) => ({ value, label: strings.outcome[value] }))}
		bind:value={outcome}
	/>
	<Button
		testid="add-decision"
		strings={(l) => l.view.decisions.button.add}
		active={validDecisionName(name, decisions)}
		action={async () => {
			// Cleared before the await and restored on failure, as DeclineReasons.svelte does.
			const text = name;
			const chosen = DECISION_OUTCOMES.find((value) => value === outcome) ?? 'accept';
			name = '';
			const added = await handle(
				db().createVenueDecision(venue.id, {
					name: text.trim(),
					outcome: chosen,
					// With one type of revision, there's nothing to choose.
					revision_type: chosen === 'revise' && revisions.length === 1 ? revisions[0].id : null
				})
			);
			if (added === false) name = text;
		}}
	/>
</Form>

{#if unreviewed}
	<section data-testid="decision-unreviewed">
		<h3>{strings.unreviewed.header}</h3>
		<p><Text path={(l) => l.view.decisions.unreviewed.tip} /></p>
		{@render words(unreviewed, 'unreviewed')}
		{@render letter(unreviewed, 'unreviewed')}
	</section>
{/if}

<style>
	ol,
	section {
		display: flex;
		flex-direction: column;
		gap: calc(2 * var(--spacing));
	}

	section {
		gap: var(--spacing);
	}

	li > :global(*) {
		margin-block-end: var(--spacing);
	}

	h3,
	p {
		margin: 0;
	}

	.settings {
		display: flex;
		flex-direction: row;
		flex-wrap: wrap;
		align-items: last baseline;
		gap: var(--spacing);
	}

	.wide {
		width: 100%;
	}
</style>
