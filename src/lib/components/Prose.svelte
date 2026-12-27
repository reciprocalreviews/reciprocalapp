<script lang="ts">
	import { renderMarkdown } from '#lib/markdown/format.js';

	interface Props {
		/** Markdown a person wrote */
		text: string;
		/** The level of the heading this text sits beneath. Its own headings start one lower. */
		under: number;
		testid?: string | undefined;
	}

	const { text, under, testid = undefined }: Props = $props();
</script>

<!-- What someone wrote, with its formatting. For the site's own wording, use Text or Paragraph.
     Only markup renderMarkdown writes itself can reach the page; see format.unit.ts. -->
<div class="prose" data-testid={testid}>{@html renderMarkdown(text, under)}</div>

<style>
	.prose {
		overflow-wrap: anywhere;
	}
	.prose :global(:is(p, ul, ol, pre, blockquote, h2, h3, h4, h5, h6, hr)) {
		margin: 0 0 0.75em;
	}
	.prose :global(li p) {
		margin-bottom: 0.25em;
	}
	.prose > :global(:last-child),
	.prose :global(:is(li, blockquote) > :last-child) {
		margin-bottom: 0;
	}
	.prose :global(:is(ul, ol)) {
		padding-left: 1.5em;
	}
	/* Quieter than the page's own headings, which separate its sections. */
	.prose :global(:is(h2, h3, h4, h5, h6)) {
		border-bottom: none;
		font-size: 1em;
		font-style: normal;
		font-weight: 700;
	}
	.prose :global(h2) {
		font-size: var(--subsubheader-font-size);
	}
	.prose :global(blockquote) {
		padding-left: 1em;
		border-left: 3px solid var(--border-color);
	}
	/* Wrapped rather than scrolled, since a scrolling box can't be read by keyboard alone. */
	.prose :global(pre) {
		white-space: pre-wrap;
	}
</style>
