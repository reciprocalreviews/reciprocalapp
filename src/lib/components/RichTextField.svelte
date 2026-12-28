<script lang="ts">
	import type Locale from '#lib/locales/Locale.js';
	import type { LocaleText, NotedTextFieldText, TextFieldText } from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import type { RichTextEditor } from '#lib/markdown/editor.js';
	import '#lib/markdown/prose.css';
	import { readAddress, TOOLS, type ToolName, type ToolStates } from '#lib/markdown/tools.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { onMount, tick } from 'svelte';
	import Button from './Button.svelte';
	import TextField from './TextField.svelte';
	import Tip from './Tip.svelte';

	type Props = {
		/** The text, as Markdown */
		text: string;
		strings: (l: Locale) => TextFieldText | NotedTextFieldText;
		/** The level of the heading the text will sit beneath; see Prose.svelte. */
		under: number;
		/** Given a string, return a message describing invalidity, or nothing */
		valid?: undefined | ((text: string) => ((l: LocaleText) => string) | undefined);
		/** Called on every change with the current text */
		change?: ((text: string) => void) | undefined;
		testid?: string | undefined;
	};

	let {
		text = $bindable(''),
		strings,
		under,
		valid = undefined,
		change = undefined,
		testid = undefined
	}: Props = $props();

	/** Remembered on this device, since it's a habit rather than a setting. */
	const MODE_KEY = 'writing-mode';

	const id = $props.id();
	const locale = getLocaleContext();
	const labels = $derived(strings(locale()));
	const note = $derived('note' in labels ? labels.note : undefined);
	const words = $derived(locale().component.richText);

	/** The mode someone chose. Until the editor has loaded, or if it can't, they can write in the
	 * Markdown box whichever they chose. */
	let mode = $state<'rich' | 'markdown'>('rich');
	let editor = $state.raw<RichTextEditor>();
	let failed = $state(false);
	let tools = $state.raw<ToolStates>();
	/** The Markdown the editor last produced or was given, so a change made elsewhere, such as a
	 * form being cleared, can be told from typing. */
	let known: string | undefined;

	let field = $state<HTMLDivElement>();
	let box = $state<HTMLTextAreaElement | HTMLInputElement>();
	let toolbar = $state<HTMLDivElement>();
	/** The one toolbar button that Tab reaches */
	let current = $state<ToolName>('bold');

	let linking = $state(false);
	let address = $state('');
	let refused = $state(false);

	let touched = $state(false);
	const error = $derived(valid?.(text));
	const invalid = $derived(error !== undefined && touched);

	/** Mac keyboards use ⌘ where others use Ctrl. */
	let modifier = $state('**Ctrl**');

	onMount(() => {
		if (/Mac|iP(hone|ad|od)/.test(navigator.platform)) modifier = '**⌘**';
		try {
			if (localStorage.getItem(MODE_KEY) === 'markdown') mode = 'markdown';
		} catch {
			// Storage can be blocked; the choice just isn't remembered.
		}
	});

	/** Show the editor for as long as rich text is chosen. */
	function mount(node: HTMLElement) {
		let gone = false;
		let made: RichTextEditor | undefined;
		load()
			.then(async (Editor) => {
				if (gone) return;
				const typing = document.activeElement === box;
				known = text;
				made = new Editor(node, {
					markdown: text,
					under,
					attributes: {
						'aria-labelledby': `${id}-label`,
						'aria-describedby': `${id}-help ${id}-note ${id}-error`,
						'data-placeholder': strings(locale()).placeholder,
						...(testid ? { 'data-testid': testid } : {})
					},
					onchange: (markdown) => {
						known = markdown;
						text = markdown;
						touched = true;
						change?.(markdown);
					},
					ontools: (states) => (tools = states),
					ontoolbar: () => focusTool(current),
					onlink: startLink
				});
				editor = made;
				await tick();
				if (typing) made.focusEnd();
			})
			.catch(() => {
				failed = true;
				mode = 'markdown';
			});
		return () => {
			gone = true;
			made?.destroy();
			editor = undefined;
			linking = false;
		};
	}

	/** The editor is large, so it loads only when someone starts writing. */
	async function load() {
		// Known when building, so that none of it is packed into the server.
		if (import.meta.env.SSR) throw new Error('The editor only runs in a browser');
		return (await import('#lib/markdown/editor.js')).RichTextEditor;
	}

	$effect(() => {
		if (editor && text !== known) {
			known = text;
			touched = false;
			editor.load(text);
		}
	});

	function choose(chosen: 'rich' | 'markdown') {
		failed = false;
		mode = chosen;
		try {
			localStorage.setItem(MODE_KEY, chosen);
		} catch {
			// Not remembered.
		}
	}

	/** Put the cursor in the text, whichever way it's being written. */
	export function focus() {
		if (editor) editor.focus();
		else box?.focus();
	}

	/** Type this where the cursor is, whichever way it's being written. */
	export async function insert(added: string) {
		if (editor) editor.insert(added);
		else if (box) {
			const at = box.selectionStart ?? text.length;
			text = text.slice(0, at) + added + text.slice(box.selectionEnd ?? at);
			change?.(text);
			await tick();
			box.setSelectionRange(at + added.length, at + added.length);
		}
		focus();
	}

	// ---- The toolbar: one stop for Tab, with arrows inside ----

	const order: readonly ToolName[] = TOOLS.flat();

	function focusTool(name: ToolName) {
		current = name;
		toolbar?.querySelector<HTMLElement>(`[data-tool=${name}]`)?.focus();
	}

	function toolbarKey(event: KeyboardEvent) {
		const at = order.indexOf(current);
		const to = {
			ArrowRight: (at + 1) % order.length,
			ArrowLeft: (at + order.length - 1) % order.length,
			Home: 0,
			End: order.length - 1
		}[event.key];
		if (to !== undefined) focusTool(order[to]);
		else if (event.key === 'Escape') editor?.focus();
		else return;
		event.preventDefault();
		event.stopPropagation();
	}

	function use(name: ToolName) {
		current = name;
		if (!tools?.[name].can) return;
		if (name === 'link') startLink();
		else {
			editor?.run(name);
			editor?.focus();
		}
	}

	// ---- Links ----

	async function startLink() {
		if (!tools?.link.can) return;
		address = editor?.address ?? '';
		refused = false;
		linking = true;
		await tick();
		field?.querySelector<HTMLElement>('.linking input')?.focus();
	}

	function applyLink() {
		const read = readAddress(address);
		if (read === undefined) {
			refused = true;
			return;
		}
		editor?.link(read);
		endLink();
	}

	function endLink() {
		linking = false;
		editor?.focus();
	}

	function linkKey(event: KeyboardEvent) {
		if (event.key === 'Escape') endLink();
		else if (event.key === 'Enter' && event.target instanceof HTMLInputElement) applyLink();
		else return;
		// Neither key should also submit or close whatever this field is part of.
		event.preventDefault();
		event.stopPropagation();
	}
</script>

<div class="rich-text" bind:this={field}>
	{#if editor}
		<!-- The Markdown box brings its own label. -->
		<span class="label" id="{id}-label">{labels.label ?? labels.placeholder}</span>
	{/if}

	{#if editor && tools}
		<div
			class="toolbar"
			role="toolbar"
			tabindex="-1"
			aria-label={words.toolbar}
			bind:this={toolbar}
			onkeydown={toolbarKey}
		>
			{#each TOOLS as group (group[0])}
				<div class="group">
					{#each group as name (name)}
						<!-- aria-disabled rather than disabled, so the arrow keys can still pass over it.
						     Pressing one mustn't take the selection out of the text. -->
						<button
							type="button"
							data-tool={name}
							data-testid={testid ? `${testid}-tool-${name}` : undefined}
							tabindex={name === current ? 0 : -1}
							title={words.tools[name].tip}
							aria-label={words.tools[name].tip}
							aria-pressed={tools[name].on}
							aria-disabled={!tools[name].can}
							onmousedown={(event) => event.preventDefault()}
							onfocus={() => (current = name)}
							onclick={() => use(name)}
						>
							{words.tools[name].label}
						</button>
					{/each}
				</div>
			{/each}
		</div>
		{#if linking}
			<!-- svelte-ignore a11y_no_static_element_interactions -->
			<div class="linking" onkeydown={linkKey}>
				<TextField
					bind:text={address}
					strings={(l) => l.component.richText.link.address}
					size={30}
					change={() => (refused = false)}
					testid={testid ? `${testid}-address` : undefined}
				/>
				<Button
					strings={(l) => l.component.richText.link.apply}
					action={applyLink}
					testid={testid ? `${testid}-link` : undefined}
				/>
				{#if tools.link.on}
					<Button
						strings={(l) => l.component.richText.link.remove}
						background={false}
						action={() => {
							editor?.unlink();
							endLink();
						}}
						testid={testid ? `${testid}-unlink` : undefined}
					/>
				{/if}
				<Button
					strings={(l) => l.component.richText.link.cancel}
					background={false}
					action={endLink}
				/>
				<div role="alert" class="error">{refused ? words.link.invalid : ''}</div>
			</div>
		{/if}
	{/if}

	{#if mode === 'rich'}
		<div
			class="writing"
			class:invalid
			class:empty={text === ''}
			hidden={!editor}
			{@attach mount}
		></div>
	{/if}
	{#if mode === 'markdown' || !editor}
		<TextField
			bind:text
			bind:view={box}
			strings={(l) => {
				const { label, placeholder } = strings(l);
				return { label: label ?? placeholder, placeholder };
			}}
			{valid}
			{change}
			inline={false}
			testid={testid ? (mode === 'markdown' ? testid : `${testid}-loading`) : undefined}
		/>
	{:else if invalid && error}
		<span class="error"><Text path={error} /></span>
	{/if}
	<!-- Read out with the text area, which can't hold it. -->
	<span id="{id}-error" hidden>
		{#if invalid && error}<Text path={error} />{/if}
	</span>

	{#if failed}
		<Tip border={false}>{words.failed}</Tip>
	{/if}
	{#if note}
		<div id="{id}-note"><Tip border={false}>{note}</Tip></div>
	{/if}
	<div class="below">
		<fieldset>
			<legend>{words.mode.legend}</legend>
			{#each ['rich', 'markdown'] as const as option (option)}
				<label>
					<input
						type="radio"
						name="{id}-mode"
						checked={mode === option}
						onchange={() => choose(option)}
						data-testid={testid ? `${testid}-${option}` : undefined}
					/>
					{words.mode[option]}
				</label>
			{/each}
		</fieldset>
		<details>
			<summary>{words.help.summary}</summary>
			{#if editor}
				<div id="{id}-help"><Text markdown path={(l) => l.component.richText.help.keys} /></div>
			{/if}
			<Text
				markdown
				path={(l) => l.component.richText.help[editor ? 'rich' : 'markdown']}
				inputs={{ mod: modifier }}
			/>
		</details>
	</div>
</div>

<style>
	.rich-text {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
		flex: 1;
		min-width: 0;
	}

	.below {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: var(--spacing-half) calc(2 * var(--spacing));
	}

	.below label {
		display: inline-flex;
		flex-direction: row;
		align-items: baseline;
		gap: calc(var(--spacing) / 4);
	}

	.label,
	legend,
	fieldset,
	details {
		font-size: var(--small-font-size);
	}

	.label {
		font-style: italic;
	}

	fieldset {
		display: flex;
		flex-wrap: wrap;
		gap: var(--spacing-half) var(--spacing);
		border: none;
		margin: 0;
		padding: 0;
	}

	legend {
		float: left;
		padding: 0;
	}

	.toolbar,
	.group,
	.linking {
		display: flex;
		flex-wrap: wrap;
		gap: calc(var(--spacing) / 4);
	}

	.linking :global(.field) {
		flex-grow: 0;
	}

	.toolbar {
		column-gap: var(--spacing);
	}

	.linking {
		align-items: end;
		gap: var(--spacing-half);
	}

	.toolbar button {
		font-family: var(--font-face);
		font-size: var(--small-font-size);
		color: var(--foreground-color);
		background: var(--background-color);
		border: var(--border-width) solid var(--border-color);
		border-radius: var(--roundedness);
		padding: calc(var(--spacing) / 4) var(--spacing-half);
		min-width: 2em;
		min-height: 2em;
		cursor: pointer;
	}

	.toolbar button[aria-pressed='true'] {
		background: var(--salient-color);
		border-color: var(--salient-color);
		color: var(--background-color);
	}

	.toolbar button[aria-disabled='true'] {
		color: var(--inactive-color);
		cursor: auto;
	}

	.toolbar button:focus-visible {
		outline: var(--thick-border-width) solid var(--focus-color);
		outline-offset: 1px;
	}

	.toolbar [data-tool='bold'] {
		font-weight: 700;
	}

	.toolbar [data-tool='italic'] {
		font-style: italic;
	}

	.writing {
		position: relative;
	}

	.writing :global(.ProseMirror) {
		min-height: 6em;
		padding: var(--spacing-half);
		border: var(--border-width) solid var(--border-color);
		border-radius: var(--roundedness);
		background: var(--background-color);
	}

	.writing :global(.ProseMirror:focus) {
		outline: var(--thick-border-width) solid var(--focus-color);
	}

	.writing.invalid :global(.ProseMirror) {
		border-color: var(--error-color);
	}

	.writing.empty :global(.ProseMirror::before) {
		content: attr(data-placeholder);
		position: absolute;
		font-style: italic;
		color: var(--inactive-color);
		pointer-events: none;
	}

	.error {
		color: var(--error-color);
		font-size: var(--small-font-size);
	}

	.error:empty {
		display: none;
	}
</style>
