<script lang="ts">
	import type { Result } from '#lib/data/CRUD.js';
	import type Locale from '#lib/locales/Locale.js';
	import type { LocaleText, NotedTextFieldText, TextFieldText } from '#lib/locales/Locale.js';
	import { handle } from '#routes/feedback.svelte.js';
	import { tick, type Snippet } from 'svelte';
	import Button from './Button.svelte';
	import Prose from './Prose.svelte';
	import RichTextField from './RichTextField.svelte';

	type Props = {
		/** The text as it's stored, as Markdown */
		text: string;
		strings: (l: Locale) => TextFieldText | NotedTextFieldText;
		/** The level of the heading the text sits beneath; see Prose.svelte. */
		under: number;
		valid?: undefined | ((text: string) => ((l: LocaleText) => string) | undefined);
		edit: (text: string) => Promise<Result>;
		/** What to show when there is no text */
		empty: Snippet;
		testid?: string | undefined;
	};

	const {
		text,
		strings,
		under,
		valid = undefined,
		edit,
		empty,
		testid = undefined
	}: Props = $props();

	/** What's being written, apart from `text`, which any live update can replace meanwhile. */
	let draft = $state<string>();
	/** `text` when editing began, to tell whether there is anything to lose. */
	let before = $state('');
	let saving = $state(false);

	let field = $state<RichTextField>();
	let button = $state<HTMLButtonElement>();

	async function start() {
		draft = before = text;
		await tick();
		field?.focus();
	}

	async function stop() {
		draft = undefined;
		await tick();
		button?.focus();
	}

	async function save() {
		if (draft === undefined) return;
		saving = true;
		// On failure, handle() says why, and the text stays here to try again.
		const saved = await handle(edit(draft));
		saving = false;
		if (saved) await stop();
	}
</script>

<!-- Unlike EditableText, leaving the field doesn't save it: using the toolbar leaves it too. -->
{#if draft === undefined}
	<div class="reading">
		<Button
			bind:view={button}
			strings={(l) => l.component.prose.edit}
			action={start}
			testid={testid ? `${testid}-edit` : undefined}
		/>
		<div class="text">
			{#if text.trim() === ''}{@render empty()}{:else}<Prose {text} {under} />{/if}
		</div>
	</div>
{:else}
	<div class="writing">
		<RichTextField bind:this={field} bind:text={draft} {strings} {under} {valid} {testid} />
		<div class="actions">
			<Button
				strings={(l) => l.component.prose.save}
				active={!saving && valid?.(draft) === undefined}
				action={save}
				testid={testid ? `${testid}-save` : undefined}
			/>
			<Button
				strings={(l) => (draft === before ? l.component.prose.cancel : l.component.prose.discard)}
				background={draft !== before}
				active={!saving}
				action={stop}
				testid={testid ? `${testid}-cancel` : undefined}
			/>
		</div>
	</div>
{/if}

<style>
	.reading {
		display: flex;
		align-items: baseline;
		gap: var(--spacing);
	}

	.text {
		flex: 1;
		min-width: 0;
	}

	.writing {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
	}

	.actions {
		display: flex;
		flex-wrap: wrap;
		gap: var(--spacing);
	}
</style>
