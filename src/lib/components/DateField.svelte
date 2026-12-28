<script lang="ts">
	import type { LocaleText, TextFieldText } from '#lib/locales/Locale.js';
	import { getLocaleContext } from '#routes/Contexts.js';

	/** A day, chosen with the browser's own date picker. */
	let {
		day = $bindable(),
		strings,
		valid,
		min,
		max,
		testid
	}: {
		/** `YYYY-MM-DD`, or empty */
		day: string;
		strings: (l: LocaleText) => TextFieldText;
		/** Whether the day can be chosen; `strings.invalid` shows when it can't. */
		valid: (day: string) => boolean;
		min?: string;
		max?: string;
		testid?: string;
	} = $props();

	const locale = getLocaleContext();
	const text = $derived(strings(locale()));
	const good = $derived(valid(day));
	const id = $props.id();
</script>

<label>
	<span class="label">{text.label}</span>
	<input
		type="date"
		bind:value={day}
		{min}
		{max}
		aria-invalid={!good}
		aria-describedby={good ? undefined : `${id}-error`}
		data-testid={testid}
	/>
	{#if !good && text.invalid}<span class="error" id="{id}-error">{text.invalid}</span>{/if}
</label>

<style>
	label {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
		font-size: var(--small-font-size);
		font-style: italic;
	}

	input {
		width: fit-content;
		font-family: inherit;
		font-size: var(--paragraph-font-size);
		color: inherit;
		background: var(--background-color);
		padding: var(--spacing-half);
		border: var(--border-width) solid var(--border-color);
		border-radius: var(--roundedness);
	}

	input:focus {
		outline: none;
		border-color: var(--focus-color);
	}

	.error {
		color: var(--error-color);
	}
</style>
