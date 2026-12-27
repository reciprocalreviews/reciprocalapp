<script lang="ts">
	import type Locale from '#lib/locales/Locale.js';
	import type { LocaleText, NotedTextFieldText, TextFieldText } from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { tick } from 'svelte';
	import Tip from './Tip.svelte';

	type Props = {
		/** The current text in the field */
		text: string;
		/** The localization strings for the field */
		strings: (l: Locale) => TextFieldText | NotedTextFieldText;
		size?: number | undefined;
		active?: boolean;
		name?: string | undefined;
		/** Given a string, return a message describing invalidity, or nothing */
		valid?: undefined | ((text: string) => ((l: LocaleText) => string) | undefined);
		inline?: boolean;
		/** Makes the input fill its container width instead of auto-sizing to content */
		stretch?: boolean;
		password?: boolean;
		view?: HTMLInputElement | HTMLTextAreaElement | undefined;
		/** Called on blur (with the blur event, so callers can see where focus went)
		 * and on Enter (with nothing). */
		done?: (((event?: FocusEvent) => void) | undefined) | undefined;
		/** Called on every keystroke with the current text. `done` only fires on
		 * blur/Enter, which is too late for search-as-you-type. */
		change?: ((text: string) => void) | undefined;
		/** Given pasted text, return what to insert instead, or undefined to paste it as is.
		 * Lets a field show how it read a paste, such as a list put one entry per line. */
		paste?: ((pasted: string) => string | undefined) | undefined;
		/** For a multi-line field: the most lines it grows to before it scrolls instead. */
		maxLines?: number | undefined;
		testid?: string;
	};

	let {
		text = $bindable(''),
		strings,
		size = undefined,
		active = true,
		name = undefined,
		valid = undefined,
		inline = true,
		stretch = false,
		password = false,
		view = $bindable(undefined),
		done = undefined,
		change = undefined,
		paste = undefined,
		maxLines = undefined,
		testid = undefined
	}: Props = $props();

	let error = $derived(valid ? valid(text) : undefined);
	let measure = $state<HTMLSpanElement | undefined>(undefined);
	let width = $state(0);
	let height = $state(0);
	let inputWidth = $state(0);
	/** Whether a multi-line field has reached `maxLines` and scrolls. */
	let capped = $state(false);

	let locale = getLocaleContext();
	let labels = $derived(strings(locale()));
	let note = $derived('note' in labels ? labels.note : undefined);
	let label = $derived(labels.label);
	let placeholder = $derived(labels.placeholder);

	/** Whether anyone has typed in this field yet. Validation stays silent until they
	 * have: a required field that is empty because nobody has filled it in yet isn't a
	 * mistake, it's a field waiting its turn. */
	let touched = $state(false);

	/** The last value this field itself produced, so the effect below can tell a
	 * keystroke from an assignment made somewhere else. `oninput` records the new value
	 * during the event, before effects flush, so typing never looks external. Plain
	 * `let` rather than `$state`, so writing it from the effect can't re-trigger it. */
	let typed = text;

	/** Anything that changes `text` from outside — a form clearing the field after a
	 * successful submit, `EditableText` re-syncing from its prop — returns the field to
	 * its untouched state. Without this, a field cleared on submit keeps showing the
	 * "must not be empty" error it earned while the user was filling it in. */
	$effect(() => {
		if (text !== typed) {
			typed = text;
			touched = false;
		}
	});

	/** Only complain once there's something to complain about that the user did. */
	let invalid = $derived(error !== undefined && touched);

	function input(value: string) {
		typed = value;
		touched = true;
		change?.(value);
	}

	let labelView = $state<HTMLLabelElement | undefined>(undefined);

	function resize() {
		if (view === undefined) return;
		width = measure?.clientWidth ?? 0;

		if (inline) height = measure?.clientHeight ?? 0;
		// Reset the textarea height before measuring scroll height.
		else {
			view.style.height = '0';
			let grown = view.scrollHeight;
			capped = false;
			if (maxLines !== undefined) {
				const style = getComputedStyle(view);
				const line = parseFloat(style.lineHeight) || parseFloat(style.fontSize) * 1.2;
				const limit =
					line * maxLines + parseFloat(style.paddingTop) + parseFloat(style.paddingBottom);
				capped = grown > limit;
				grown = Math.min(grown, limit);
			}
			height = grown;
			view.style.height = height + 'px';
		}
	}

	$effect(() => {
		text;
		active;
		tick().then(async () => {
			resize();
			await tick();
			if (view) inputWidth = view.offsetWidth;
		});
	});

	/** Measure again when the field is first shown. One mounted inside something hidden, such as a
	 * settings step that isn't open, measures zero, and nothing else would correct it. */
	$effect(() => {
		if (labelView === undefined) return;
		let shown = labelView.offsetWidth > 0;
		const observer = new ResizeObserver(([entry]) => {
			const visible = entry.contentRect.width > 0;
			if (visible && !shown) {
				resize();
				tick().then(() => {
					if (view) inputWidth = view.offsetWidth;
				});
			}
			shown = visible;
		});
		observer.observe(labelView);
		return () => observer.disconnect();
	});

	/** Insert what `paste` makes of the clipboard at the selection, in place of the paste. */
	function pasted(
		event: ClipboardEvent & { currentTarget: HTMLInputElement | HTMLTextAreaElement }
	) {
		if (paste === undefined) return;
		const clip = event.clipboardData?.getData('text');
		if (clip === undefined) return;
		const replacement = paste(clip);
		if (replacement === undefined) return;
		event.preventDefault();
		const field = event.currentTarget;
		const start = field.selectionStart ?? text.length;
		const end = field.selectionEnd ?? text.length;
		const next = text.slice(0, start) + replacement + text.slice(end);
		// Recorded as typed before it is assigned, so the effect above doesn't take it for an
		// outside change and reset the field.
		input(next);
		text = next;
	}

	function edit(event: Event) {
		if (done) {
			done();
			if (labelView) labelView.scrollLeft = 0;
			event.preventDefault();
		}
	}
</script>

<div class="field">
	<label bind:this={labelView}>
		{#if label}
			<span class="label"><Text path={label} /></span>
		{/if}
		<div
			class="input-wrap"
			class:inline
			class:stretch
			style:width={!stretch && inline && inputWidth > 0 && !(invalid && error !== undefined)
				? inputWidth + 'px'
				: undefined}
		>
			{#if inline}
				<input
					bind:value={text}
					bind:this={view}
					class:active
					data-testid={testid}
					{name}
					disabled={!active}
					{size}
					onblur={(event) => {
						done?.(event);
					}}
					oninput={(event) => input(event.currentTarget.value)}
					onpaste={pasted}
					style:width={!stretch && size === undefined
						? width === 0
							? 'auto'
							: width + 'px'
						: undefined}
					class:invalid
					{placeholder}
					type={password ? 'password' : 'text'}
					onkeydown={(event) => (event.key === 'Enter' && done ? edit(event) : undefined)}
				/>
			{:else}
				<textarea
					class:invalid
					class:active
					disabled={!active}
					{placeholder}
					data-testid={testid}
					onblur={(event) => {
						done?.(event);
					}}
					oninput={(event) => input(event.currentTarget.value)}
					onpaste={pasted}
					bind:value={text}
					bind:this={view}
					cols={size}
					style:width={size ? undefined : 'auth'}
					style:height={size ? undefined : height + 'px'}
					style:overflow-y={capped ? 'auto' : undefined}
					onkeydown={(event) =>
						event.key === 'Enter' && event.metaKey && done ? edit(event) : undefined}></textarea>
			{/if}
			{#if invalid && error !== undefined}
				<span class="field-error"><Text path={error} /></span>
			{/if}
		</div>
		<span
			class="ruler"
			class:inline
			class:active={!active}
			class:placeholder={text.length === 0}
			bind:this={measure}
		>
			{text.length === 0 ? placeholder : text + (inline ? '' : '\xa0\n')}
		</span>
	</label>
	{#if note}
		<Tip border={false}>{note}</Tip>
	{/if}
</div>

<style>
	.field {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
		flex-grow: 1;
	}

	.input-wrap {
		display: flex;
		flex-direction: column;
		flex-grow: 1;
	}

	.input-wrap.inline {
		display: inline-flex;
		vertical-align: top;
		flex-grow: 0;
	}

	.input-wrap.stretch {
		display: flex;
		width: 100%;
	}

	.input-wrap.stretch input,
	.input-wrap.stretch textarea {
		max-width: 100%;
		width: 100%;
		box-sizing: border-box;
	}

	input {
		border: var(--border-width) solid var(--border-color);
		border-bottom: var(--thick-border-width) solid var(--salient-color);
		padding: var(--spacing-half);
		border-top-right-radius: var(--roundedness);
		border-top-left-radius: var(--roundedness);
		font-family: inherit;
		line-height: inherit;
		font-size: inherit;
		font-weight: inherit;
		font-style: inherit;
		background: var(--background-color);
		overflow: visible !important;
		min-width: 2em;
		flex-grow: 1;
		max-width: fit-content;
		display: none;
		box-shadow: 2px 3px 0 rgba(0, 0, 0, 0.15);
		transition:
			box-shadow 150ms ease-out,
			transform 150ms ease-out;
	}

	input::placeholder {
		font-style: italic;
	}

	input.active {
		display: inline;
	}

	textarea.active {
		display: block;
	}

	textarea {
		border: var(--border-width) solid var(--border-color);
		padding: var(--spacing-half);
		border-top-right-radius: var(--roundedness);
		border-bottom-right-radius: var(--roundedness);
		border-left: var(--thick-border-width) solid var(--text-color);
		font-family: inherit;
		line-height: inherit;
		font-size: inherit;
		font-weight: inherit;
		font-style: inherit;
		background: var(--background-color);
		resize: none;
		min-width: 1em;
		min-height: 1em;
		flex-grow: 1;
		overflow: hidden;
		display: none;
		box-shadow: 2px 3px 0 rgba(0, 0, 0, 0.15);
		transition:
			box-shadow 150ms ease-out,
			transform 150ms ease-out;
	}

	input.active:not(:focus):hover,
	textarea.active:not(:focus):hover {
		box-shadow: 3px 4px 0 rgba(0, 0, 0, 0.2);
		transform: translate(-1px, -1.5px);
	}

	.field-error {
		/* An inline field is only as wide as its value, so a message held to that width
		   wrapped word by word under a two-digit number. While the message shows, the
		   wrapper above lets go of the input's width (the input keeps its own), and the
		   message takes a readable measure instead. */
		max-width: 18em;
		font-size: var(--small-font-size);
		color: var(--error-color);
		background: var(--error-color-faded);
		padding: var(--spacing-half);
		border: var(--border-width) solid var(--error-color);
		border-top: none;
		border-bottom-left-radius: var(--roundedness);
		border-bottom-right-radius: var(--roundedness);
	}

	.ruler {
		position: absolute;
		top: var(--spacing-half);
		left: var(--spacing-half);
		width: fit-content;
		display: inline-block;
		white-space: pre;
		visibility: hidden;
		flex-grow: 1;
	}

	.ruler.active {
		position: static;
		visibility: visible;
		white-space: wrap;
		word-break: break-word;
	}

	/* Only a single-line field is sized by it. Unwrapped, a long answer would widen the page. */
	.ruler:not(.inline, .active) {
		display: none;
	}

	.ruler.placeholder {
		font-style: italic;
	}

	input[disabled],
	textarea[disabled] {
		border-color: var(--inactive-color);
	}

	input[disabled] {
		border-bottom-style: dotted;
	}
	textarea[disabled] {
		border-left-style: dotted;
	}

	input.invalid,
	textarea.invalid {
		color: var(--error-color);
	}

	input.invalid {
		border-bottom-color: var(--error-color);
	}

	textarea.invalid {
		border-left-color: var(--error-color);
	}

	input:focus,
	textarea:focus {
		outline: none;
		box-shadow: inset 1px 2px 4px rgba(0, 0, 0, 0.15);
		transform: translate(1px, 1px);
		transition-duration: 60ms;
	}

	input:not(.invalid):focus {
		border-bottom-color: var(--focus-color);
	}

	textarea:not(.invalid):focus {
		border-color: var(--focus-color);
	}

	.label {
		font-style: italic;
		font-size: var(--small-font-size);
	}
</style>
