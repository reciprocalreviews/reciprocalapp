<script lang="ts">
	import type Locale from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';

	let {
		label,
		accept,
		onChange,
		active = true,
		button = false,
		testid
	}: {
		label: (l: Locale) => string;
		accept?: string;
		onChange: (event: Event) => void;
		active?: boolean;
		/** Look like a small button that says only the label, for a page that shows the chosen file
		 * itself. */
		button?: boolean;
		testid?: string;
	} = $props();
</script>

<label class="file-input" class:button>
	<Text path={label} />
	<input type="file" {accept} disabled={!active} onchange={onChange} data-testid={testid} />
</label>

<style>
	.file-input {
		display: flex;
		flex-direction: column;
		align-items: flex-start;
		gap: var(--spacing-half);
		font-size: var(--small-font-size);
	}

	.file-input.button {
		position: relative;
		display: inline-block;
		font-size: var(--extra-small-font-size);
		line-height: normal;
		font-weight: 600;
		padding: var(--spacing-half);
		border-radius: var(--roundedness);
		background: var(--salient-color);
		color: var(--background-color);
		cursor: pointer;
		box-shadow: 2px 3px 0 rgba(0, 0, 0, 0.2);
	}

	.file-input.button:hover {
		box-shadow: 3px 4px 0 rgba(0, 0, 0, 0.25);
		transform: translate(-1px, -1.5px);
	}

	.file-input.button:focus-within {
		background: var(--focus-color);
	}

	/* Out of sight, but still reached by keyboard and announced. */
	.file-input.button input {
		position: absolute;
		width: 1px;
		height: 1px;
		overflow: hidden;
		clip-path: inset(50%);
	}

	.file-input input[type='file'] {
		font-family: var(--font-face);
		font-size: var(--small-font-size);
	}

	.file-input input[type='file']::file-selector-button {
		font-family: var(--font-face);
		font-size: var(--small-font-size);
		padding: var(--spacing-half);
		border: none;
		border-radius: var(--roundedness);
		background: var(--salient-color);
		color: var(--background-color);
		cursor: pointer;
		margin-right: var(--spacing-half);
		box-shadow: 2px 3px 0 rgba(0, 0, 0, 0.2);
		transition:
			box-shadow 150ms ease-out,
			transform 150ms ease-out;
	}

	.file-input input[type='file']::file-selector-button:hover {
		box-shadow: 3px 4px 0 rgba(0, 0, 0, 0.25);
		transform: translate(-1px, -1.5px);
	}

	.file-input input[type='file']::file-selector-button:active {
		box-shadow: none;
		transform: translate(2px, 3px);
		transition-duration: 60ms;
	}
</style>
