<script lang="ts">
	import type { Result } from '#lib/data/CRUD.js';
	import type LocaleText from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '../../routes/feedback.svelte';

	let {
		on = $bindable(),
		change = undefined,
		active = true,
		label,
		hideLabel = false,
		plain = false,
		toggle = undefined,
		testid = undefined
	}: {
		/** Whether the box is selected */
		on: boolean;
		/** Whether the checkbox is enabled */
		active?: boolean;
		change?: undefined | ((on: boolean) => Promise<Result>);
		label: (l: LocaleText) => string;
		/** Give the label to screen readers only, as the box's accessible name, and drop the
		 * chip around it: for a checkbox whose meaning its place already shows, such as
		 * selecting a table row. */
		hideLabel?: boolean;
		/** Show the label as written, not as markdown: for one somebody typed. */
		plain?: boolean;
		/** Told the new state on every click, for a box that reflects state kept elsewhere. */
		toggle?: undefined | ((on: boolean) => void);
		testid?: string | undefined;
	} = $props();

	const locale = getLocaleContext();
</script>

<label class:bare={hideLabel}>
	<input
		type="checkbox"
		data-testid={testid}
		aria-label={hideLabel ? label(locale()) : undefined}
		aria-checked={on}
		aria-disabled={!active}
		disabled={!active}
		checked={on}
		onclick={async () => {
			on = !on;
			toggle?.(on);
			if (change) {
				await handle(change(on));
			}
		}}
	/>{#if !hideLabel}<span class="text"><Text path={label} markdown={!plain} /></span>{/if}
</label>

<style>
	label {
		display: inline-flex;
		flex-direction: row;
		align-self: flex-start;
		gap: var(--spacing);
		align-items: baseline;
		font-size: var(--small-font-size);
		font-style: italic;
		padding: 2px 4px;
		border: none;
		border-radius: var(--roundedness);
		box-shadow: 2px 3px 0 rgba(0, 0, 0, 0.2);
		background: var(--background-color);
		transition:
			box-shadow 150ms ease-out,
			transform 150ms ease-out;
	}

	label:hover {
		cursor: pointer;
		box-shadow: 3px 4px 0 rgba(0, 0, 0, 0.25);
		transform: translate(-1px, -1.5px);
	}

	label:has(input:active),
	label:has(input:focus) {
		box-shadow: none;
		accent-color: var(--salient-color);
		transform: translate(2px, 3px);
		transition-duration: 60ms;
	}

	/* A bare box: the input's own styling, none of the chip around it. */
	label.bare,
	label.bare:hover,
	label.bare:has(input:active),
	label.bare:has(input:focus) {
		box-shadow: none;
		transform: none;
		background: none;
		padding: var(--spacing-half);
	}

	/* Read by screen readers, not drawn. */

	input {
		display: inline;
		accent-color: var(--salient-color);
		transform: scale(1.5);
		border-radius: var(--roundedness);
		outline: none;
	}

	input:focus {
		accent-color: var(--focus-color);
	}
</style>
