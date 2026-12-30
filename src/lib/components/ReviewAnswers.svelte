<script lang="ts">
	import type { ReviewAnswer } from '#lib/data/review.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import Prose from './Prose.svelte';

	/** What a reviewer answered, with who reads each answer. */
	let {
		answers,
		own,
		under,
		testid
	}: {
		answers: ReviewAnswer[];
		/** Whether the viewer wrote them */
		own: boolean;
		/** The level of the heading these sit beneath */
		under: number;
		testid: string;
	} = $props();

	const locale = getLocaleContext();
	const audience = $derived(
		own ? locale().view.reviewForms.answer.audience : locale().view.reviewForms.audience
	);
</script>

<dl data-testid={testid}>
	{#each answers as answer (answer.question)}
		<div>
			<dt>{answer.prompt}</dt>
			<dd>
				{#if answer.kind === 'text'}
					<Prose text={answer.answer} {under} />
				{:else}{answer.answer}{/if}
				<small>{audience[answer.audience]}</small>
			</dd>
		</div>
	{/each}
</dl>

<style>
	dl {
		display: flex;
		flex-direction: column;
		gap: calc(1.5 * var(--spacing));
		margin: 0;
		width: 100%;
	}

	dt {
		font-weight: bold;
	}

	dd {
		margin: 0;
		overflow-wrap: anywhere;
	}

	small {
		display: block;
		margin-block-start: var(--spacing-half);
		font-size: var(--small-font-size);
		font-style: italic;
	}
</style>
