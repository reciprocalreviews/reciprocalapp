<script lang="ts">
	import { decidedOn, type Recommendation } from '#lib/data/paperDecisions.js';
	import Text from '#lib/locales/Text.svelte';
	import type { Snippet } from 'svelte';
	import Prose from './Prose.svelte';
	import ScholarLink from './ScholarLink.svelte';

	/** What someone recommended to a paper's editors, closed until it is opened. */
	let {
		recommendation,
		open = false,
		under,
		action
	}: {
		recommendation: Recommendation;
		open?: boolean;
		under: number;
		/** What its reader can do with it */
		action?: Snippet;
	} = $props();
</script>

<details {open} data-testid="recommendation">
	<summary>
		<Text
			markdown
			path={(l) => l.page.submission.decision.recommended}
			inputs={{
				role: recommendation.role_name,
				decision: recommendation.name,
				date: decidedOn(recommendation.created_at)
			}}
		/>
	</summary>
	<div>
		<small>
			{#if recommendation.writer !== null}<ScholarLink id={recommendation.writer} />
			{:else}<Text path={(l) => l.page.submission.decision.erased} />{/if}
		</small>
		<Prose text={recommendation.letter} {under} />
		{#if recommendation.note.trim() !== ''}
			<div class="note" data-testid="recommendation-note">
				<strong><Text path={(l) => l.page.submission.decision.note} /></strong>
				<Prose text={recommendation.note} {under} />
			</div>
		{/if}
		{@render action?.()}
	</div>
</details>

<style>
	details {
		box-sizing: border-box;
		width: 100%;
		padding: var(--spacing);
		border: var(--border-width) solid var(--border-color);
		border-radius: var(--roundedness);
	}

	details > div {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
		margin-block-start: var(--spacing);
	}

	.note {
		padding-inline-start: var(--spacing);
		border-inline-start: var(--border-width) solid var(--border-color);
	}

	summary {
		cursor: pointer;
	}

	summary :global(p) {
		display: inline;
	}
</style>
