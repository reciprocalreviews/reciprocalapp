<script lang="ts">
	import Feedback from '#lib/components/Feedback.svelte';
	import type { PDFCheck } from '#lib/data/PDFCheck.svelte.js';
	import { pageList, pdfReport, type Found } from '#lib/data/pdfReport.js';
	import type { PDFFix } from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';

	/** What a check of a PDF found, how to fix it, and what is left for a person to check. Only
	 * for people who may know the paper's authors, since it can name them. */
	let {
		check,
		authors,
		about = 'all',
		testid
	}: {
		check: PDFCheck;
		/** The names of everyone who wrote the paper, or null if only people who may know them can
		 * open this file */
		authors: string[] | null;
		/** Whether to report on everything, or only on names reviewers could see */
		about?: 'all' | 'names';
		testid: string;
	} = $props();

	const locale = getLocaleContext();
	const text = $derived(locale().view.pdfReport);

	const facts = $derived(typeof check.result === 'object' ? check.result : undefined);
	const report = $derived(facts && pdfReport(facts, authors, about));
	const count = $derived(report ? report.reading.length + report.names.length : 0);
	const summary = $derived(
		check.result === undefined
			? text.checking
			: typeof check.result === 'string'
				? text.failed[check.result]
				: count === 0
					? about === 'all'
						? text.none
						: text.noNames
					: count === 1
						? text.one
						: text.some.replace('{count}', count.toString())
	);
</script>

{#snippet found<Problem extends string>(
	header: string,
	problems: Found<Problem>[],
	fixes: Record<Problem, PDFFix>
)}
	{#if problems.length > 0}
		<strong>{header}</strong>
		<ul>
			{#each problems as { problem, pages, names } (problem)}
				{@const fix = fixes[problem]}
				<li data-testid="{testid}-{problem}">
					{fix.found
						.replace('{pages}', () => pageList(pages ?? []))
						.replace('{names}', () => (names ?? []).join(', '))}
					<details>
						<summary>{text.fix}</summary>
						<dl>
							{#each [[text.word, fix.word], [text.latex, fix.latex], [text.other, fix.other]] as [tool, how] (tool)}
								{#if how}
									<dt>{tool}</dt>
									<dd><Text markdown path={() => how} /></dd>
								{/if}
							{/each}
						</dl>
					</details>
				</li>
			{/each}
		</ul>
	{/if}
{/snippet}

<div class="report" data-testid={testid}>
	<div role="status">
		<Feedback
			warning={count > 0 || check.result === 'locked'}
			inline={false}
			text={() => summary}
			testid="{testid}-summary"
		/>
	</div>
	{#if facts && report}
		{#if facts.read < facts.pages}
			<div>
				{text.partial
					.replace('{read}', facts.read.toString())
					.replace('{pages}', facts.pages.toString())}
			</div>
		{/if}
		{@render found(text.header.names, report.names, text.names)}
		{@render found(text.header.reading, report.reading, text.reading)}
	{/if}
	{#if check.result !== undefined}
		<details data-testid="{testid}-manual">
			<summary>{text.header.manual}</summary>
			<ul>
				{#each about === 'all' ? [...text.manual.reading, ...text.manual.names] : text.manual.names as item (item)}<li>
						{item}
					</li>{/each}
			</ul>
		</details>
	{/if}
</div>

<style>
	.report {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
		font-size: var(--small-font-size);
	}

	ul,
	dl,
	dd {
		margin: 0;
	}

	ul {
		padding-inline-start: calc(2 * var(--spacing));
	}

	li {
		overflow-wrap: anywhere;
	}

	dt {
		font-weight: bold;
	}

	dd {
		margin-bottom: var(--spacing-half);
	}

	dl {
		padding: var(--spacing-half) var(--spacing);
	}

	summary {
		cursor: pointer;
	}
</style>
