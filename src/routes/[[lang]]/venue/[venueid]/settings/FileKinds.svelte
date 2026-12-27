<script lang="ts">
	import type { FileKindRow, VenueRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import EditableText from '#lib/components/EditableText.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import { DeleteLabel } from '#lib/components/Labels.js';
	import Options from '#lib/components/Options.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import {
		FILE_FORMATS,
		parseMegabytes,
		toggleFormat,
		validKindName
	} from '#lib/data/fileKinds.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	let { venue, kinds }: { venue: VenueRow; kinds: FileKindRow[] } = $props();

	const db = getDB();
	const locale = getLocaleContext();

	const AUDIENCES = ['editors', 'assigned'] as const;

	let name = $state('');

	let sorted = $derived([...kinds].sort((a, b) => a.rank - b.rank));
	const audiences = $derived(
		AUDIENCES.map((value) => ({ value, label: locale().view.submissionQuestions.audience[value] }))
	);
</script>

{#if sorted.length === 0}
	<Feedback text={(l) => l.view.fileKinds.none} />
{:else}
	<ol data-testid="file-kinds">
		{#each sorted as kind, index (kind.id)}
			<li data-testid="file-kind-{index}">
				<EditableText
					testid="file-kind-name-{index}"
					text={kind.name}
					strings={(l) => l.view.fileKinds.field.name}
					valid={(text) =>
						validKindName(
							text,
							sorted.filter((other) => other.id !== kind.id)
						)
							? undefined
							: (l) => l.view.fileKinds.field.name.invalid}
					edit={(text) => db().editFileKind(kind.id, { name: text.trim() })}
				/>
				<EditableText
					testid="file-kind-guidance-{index}"
					text={kind.guidance}
					inline={false}
					strings={(l) => l.view.fileKinds.field.guidance}
					valid={(text) =>
						text.trim().length <= 1000 ? undefined : (l) => l.view.fileKinds.field.guidance.invalid}
					edit={(text) => db().editFileKind(kind.id, { guidance: text.trim() })}
				/>
				<fieldset>
					<legend><Text path={(l) => l.view.fileKinds.formats} /></legend>
					{#each FILE_FORMATS as format (format)}
						<!-- A kind takes at least one, so the last can't be cleared. -->
						<Checkbox
							testid="file-kind-{index}-{format}"
							on={kind.formats.includes(format)}
							active={!(kind.formats.length === 1 && kind.formats[0] === format)}
							change={(on) =>
								db().editFileKind(kind.id, { formats: toggleFormat(kind.formats, format, on) })}
							label={(l) => l.view.fileKinds.format[format]}
						/>
					{/each}
				</fieldset>
				<EditableText
					testid="file-kind-size-{index}"
					text={kind.max_mb.toString()}
					strings={(l) => l.view.fileKinds.field.size}
					valid={(text) =>
						parseMegabytes(text) !== undefined
							? undefined
							: (l) => l.view.fileKinds.field.size.invalid}
					edit={(text) => db().editFileKind(kind.id, { max_mb: parseMegabytes(text) })}
				/>
				<div class="settings">
					<Options
						testid="file-kind-audience-{index}"
						strings={(l) => l.view.fileKinds.options.audience}
						options={audiences}
						value={kind.audience}
						onChange={(value) => {
							const audience = AUDIENCES.find((a) => a === value);
							if (audience) handle(db().editFileKind(kind.id, { audience }));
						}}
					/>
					<Checkbox
						testid="file-kind-required-{index}"
						on={kind.required}
						change={(required) => db().editFileKind(kind.id, { required })}
						label={(l) => l.view.fileKinds.required}
					/>
					<Button
						testid="file-kind-up-{index}"
						active={index > 0}
						strings={(l) => l.view.fileKinds.button.up}
						action={() => handle(db().reorderFileKind(kind, $state.snapshot(sorted), -1))}
					>
						↑
					</Button>
					<Button
						testid="file-kind-down-{index}"
						active={index < sorted.length - 1}
						strings={(l) => l.view.fileKinds.button.down}
						action={() => handle(db().reorderFileKind(kind, $state.snapshot(sorted), 1))}
					>
						↓
					</Button>
					<Button
						testid="file-kind-delete-{index}"
						strings={(l) => l.view.fileKinds.button.delete}
						action={() => handle(db().deleteFileKind(kind.id))}
					>
						{DeleteLabel}
					</Button>
				</div>
				{#if kind.audience === 'assigned'}
					<Tip border={false}><Text path={(l) => l.view.fileKinds.reveals} /></Tip>
				{/if}
				{#if kind.formats.includes('zip')}
					<Tip border={false}><Text path={(l) => l.view.fileKinds.zip} /></Tip>
				{/if}
			</li>
		{/each}
	</ol>
{/if}

<Form>
	<TextField
		testid="new-file-kind-name"
		strings={(l) => l.view.fileKinds.field.newName}
		bind:text={name}
		valid={(text) =>
			text === '' || validKindName(text, sorted)
				? undefined
				: (l) => l.view.fileKinds.field.name.invalid}
	/>
	<Button
		testid="add-file-kind"
		strings={(l) => l.view.fileKinds.button.add}
		active={validKindName(name, sorted)}
		action={async () => {
			// Cleared before the await and restored on failure, as DeclineReasons.svelte does.
			const text = name;
			name = '';
			const added = await handle(db().createFileKind(venue.id, text.trim(), ['pdf']));
			if (typeof added === 'boolean') name = text;
		}}
	/>
</Form>

<style>
	ol {
		display: flex;
		flex-direction: column;
		gap: calc(2 * var(--spacing));
	}

	li > :global(*) {
		margin-block-end: var(--spacing);
	}

	fieldset {
		display: flex;
		flex-direction: row;
		flex-wrap: wrap;
		gap: var(--spacing-half) var(--spacing);
		margin-inline: 0;
		padding: 0;
		border: none;
	}

	legend {
		padding: 0;
		font-size: var(--small-font-size);
	}

	.settings {
		display: flex;
		flex-direction: row;
		flex-wrap: wrap;
		/* Level with the chosen audience, not the label above it, as in SubmissionQuestions. */
		align-items: last baseline;
		gap: var(--spacing);
	}

	/* Checkboxes align themselves to the top of whatever holds them. */
	.settings > :global(label) {
		align-self: last baseline;
	}
</style>
