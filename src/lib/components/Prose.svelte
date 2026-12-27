<script lang="ts">
	import { renderMarkdown } from '#lib/markdown/format.js';
	import '#lib/markdown/prose.css';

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
