<script lang="ts">
	import type LocaleText from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';

	/**
	 * Navigation for a page that shows one of its steps at a time: where the reader is, the
	 * steps either side, and every step by name.
	 *
	 * These are links, not buttons, so Back, bookmarks and opening in a new tab all work. No
	 * step is locked or marked complete: the page decides what each hash shows.
	 */
	let {
		steps,
		current,
		end = false
	}: {
		steps: { id: string; href: string; label: (l: LocaleText) => string }[];
		/** The id of the step being shown. */
		current: string;
		/** Only the way onward, for the foot of a step, so finishing one that is longer than
		 * the screen doesn't mean scrolling back up to leave it. */
		end?: boolean;
	} = $props();

	const locale = getLocaleContext();

	const index = $derived(steps.findIndex((step) => step.id === current));
	const previous = $derived(index > 0 ? steps[index - 1] : undefined);
	const next = $derived(index < steps.length - 1 ? steps[index + 1] : undefined);
</script>

{#snippet onward(testid: string)}
	{#if next}
		<a class="move next" href={next.href} data-testid={testid}>
			<span>
				<Text path={(l) => l.widget.steps.next} /><span class="name">
					: <Text path={next.label} />
				</span>
			</span>
			<span aria-hidden="true">→</span>
		</a>
	{/if}
{/snippet}

{#if end}
	<div class="end">{@render onward('step-next-end')}</div>
{:else}
	<nav class="steps" aria-label={locale().widget.steps.label} data-testid="steps">
		<div class="row">
			<div class="side">
				{#if previous}
					<a class="move" href={previous.href} data-testid="step-previous">
						<span aria-hidden="true">←</span>
						<span>
							<Text path={(l) => l.widget.steps.previous} /><span class="name">
								: <Text path={previous.label} />
							</span>
						</span>
					</a>
				{/if}
			</div>
			<span class="position" data-testid="step-position">
				<Text
					path={(l) => l.widget.steps.position}
					inputs={{ step: (index + 1).toString(), total: steps.length.toString() }}
				/>
			</span>
			<div class="side">{@render onward('step-next')}</div>
		</div>
		<ol>
			{#each steps as step, number (step.id)}
				<li>
					<a
						class="tab"
						href={step.href}
						aria-current={step.id === current ? 'step' : undefined}
						data-testid="step-{step.id}"
					>
						<span class="number">{number + 1}</span>
						<Text path={step.label} />
					</a>
				</li>
			{/each}
		</ol>
	</nav>
{/if}

<style>
	.steps {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
		font-size: var(--small-font-size);
	}

	/* Equal sides, so the counter stays centered and neither button moves as their labels
	   change or one is missing. */
	.row {
		display: grid;
		grid-template-columns: 1fr auto 1fr;
		align-items: center;
		gap: var(--spacing-half);
	}

	.side:last-child,
	.end {
		display: flex;
		justify-content: flex-end;
	}

	.position {
		white-space: nowrap;
	}

	a {
		color: var(--text-color);
		text-decoration: none;
		border-radius: var(--roundedness);
	}

	.move {
		display: inline-flex;
		gap: var(--spacing-half);
		padding: var(--spacing-half);
		font-size: var(--small-font-size);
		white-space: nowrap;
		border: var(--border-width) solid var(--salient-color);
	}

	.next {
		background: var(--salient-color);
		color: var(--background-color);
	}

	ol {
		display: flex;
		flex-wrap: wrap;
		margin: 0;
		padding: 0;
		list-style: none;
		border-bottom: var(--border-width) solid var(--border-color);
	}

	.tab {
		display: flex;
		align-items: baseline;
		gap: 0.35em;
		padding: var(--spacing-half);
		white-space: nowrap;
		border-bottom: var(--thick-border-width) solid transparent;
		border-end-start-radius: 0;
		border-end-end-radius: 0;
	}

	.tab .number {
		color: var(--salient-color);
	}

	.tab:hover {
		background: var(--alternating-color);
	}

	.tab[aria-current] {
		font-weight: bold;
		border-bottom-color: var(--salient-color);
	}

	a:focus-visible {
		outline: var(--thick-border-width) solid var(--focus-color);
	}

	/* The tabs below still name every step. */
	@media (max-width: 40rem) {
		.row .name {
			display: none;
		}
	}
</style>
