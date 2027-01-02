<script lang="ts">
	import type { PaperLetter } from '#data/types.js';
	import Prose from '#lib/components/Prose.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';

	/** What a paper's editors wrote to its authors, the latest in full. */
	let { letters }: { letters: PaperLetter[] } = $props();

	const locale = getLocaleContext();
</script>

{#snippet show(letter: PaperLetter)}
	<article data-testid="paper-letter">
		<p>
			<strong>
				{(letter.name === null
					? locale().page.submission.letters[letter.kind]
					: locale().page.submission.letters.decision.replace('{decision}', letter.name)
				).replace('{date}', new Date(letter.created_at).toLocaleDateString())}
			</strong>
			{#if letter.writer}
				<small>
					<Text path={(l) => l.page.submission.letters.by} />
					<ScholarLink id={letter.writer} />
				</small>
			{/if}
		</p>
		<Prose text={letter.body} under={2} />
	</article>
{/snippet}

{@render show(letters[0])}
{#if letters.length > 1}
	<details data-testid="earlier-letters">
		<summary>
			{locale().page.submission.letters.earlier.replace('{count}', (letters.length - 1).toString())}
		</summary>
		{#each letters.slice(1) as letter (letter.id)}{@render show(letter)}{/each}
	</details>
{/if}

<style>
	article {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
		box-sizing: border-box;
		padding: var(--spacing);
		border: var(--border-width) solid var(--border-color);
		border-radius: var(--roundedness);
	}

	details article {
		margin-top: var(--spacing);
	}

	p {
		margin: 0;
	}

	summary {
		cursor: pointer;
	}
</style>
