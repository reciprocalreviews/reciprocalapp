<script lang="ts">
	import { applyTheme, nextTheme, readTheme, type Theme } from '#lib/theme.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { onMount } from 'svelte';

	/**
	 * The emoji at the end of the nav row that cycles the colour theme: light, dark, and
	 * following the device.
	 *
	 * Which emoji shows is decided by CSS in `src/app.html` from the `data-theme` attribute,
	 * not by this component, because the server renders the page without knowing what this
	 * browser stored. Rendering one emoji from state would draw 🌓 on the server and swap it
	 * at hydration for everyone who had chosen. All three are drawn, and the attribute that
	 * the head script set before the first paint picks one.
	 */

	const locale = getLocaleContext();

	/** For the label only. "auto" until mounted, which is also what the server assumes. */
	let theme = $state<Theme>('auto');
	onMount(() => (theme = readTheme()));

	function cycle() {
		theme = nextTheme(theme);
		applyTheme(theme);
	}
</script>

<button
	type="button"
	class="theme"
	data-testid="theme-switch"
	title={locale().header.theme[theme]}
	aria-label={locale().header.theme[theme]}
	onclick={cycle}
>
	<!-- U+FE0E, not U+FE0F: the sun is a text character first, and asking for emoji
	     presentation pulls it from the system's colour font instead of the monochrome Noto
	     Emoji every other emoji here is drawn in. -->
	<span class="theme-icon light" aria-hidden="true">☀︎</span>
	<span class="theme-icon dark" aria-hidden="true">🌙</span>
	<span class="theme-icon auto" aria-hidden="true">🌓</span>
</button>

<style>
	.theme {
		flex: none;
		background: none;
		border: none;
		padding: var(--spacing-half);
		margin: 0;
		font: inherit;
		font-size: var(--small-font-size);
		line-height: 1;
		color: var(--text-color);
		cursor: pointer;
		border-radius: var(--roundedness);
	}

	.theme:hover {
		background: var(--salient-color-faded);
	}

	.theme:focus-visible {
		outline: var(--thick-border-width) solid var(--focus-color);
	}
</style>
