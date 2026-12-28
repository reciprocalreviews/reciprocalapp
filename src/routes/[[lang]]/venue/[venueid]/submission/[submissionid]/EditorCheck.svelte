<script lang="ts">
	import type { CheckItemRow, PaperCheck, SubmissionRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import RichTextField from '#lib/components/RichTextField.svelte';
	import Row from '#lib/components/Row.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';
	import { tick } from 'svelte';

	/** Where a paper's editor checks it, passes it, or returns it to its authors with a letter. */
	let {
		submission,
		check,
		items,
		returnable
	}: {
		submission: Pick<SubmissionRow, 'id' | 'stage'>;
		check: PaperCheck;
		items: CheckItemRow[];
		/** Whether it can still go back: nobody below its editor is assigned. */
		returnable: boolean;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();

	const ticked = $derived(check.ticked ?? []);
	const complete = $derived(items.every((item) => ticked.includes(item.id)));

	/** The letter being written, kept through any reload of the page's data. */
	let letter = $state<string>();
	let field = $state<RichTextField>();
	const goodLetter = (text: string) => text.trim() !== '' && text.trim().length <= 20000;
</script>

<div class="check" data-testid="editor-check" data-stage={submission.stage}>
	{#if submission.stage === 'returned'}
		<p><Text path={(l) => l.page.submission.check.returned} /></p>
	{:else if submission.stage === 'submitted'}
		<p><Text path={(l) => l.page.submission.check.intro} /></p>
		{#if items.length === 0}
			<p><em><Text path={(l) => l.page.submission.check.noItems} /></em></p>
		{:else}
			<ul>
				{#each items as item, index (item.id)}
					<li>
						<Checkbox
							on={ticked.includes(item.id)}
							plain
							label={() => item.item}
							change={(on) => db().tickCheckItem(submission.id, item.id, on)}
							testid="check-tick-{index}"
						/>
					</li>
				{/each}
			</ul>
		{/if}
	{:else if check.checked_at !== null}
		<p data-testid="check-passed">
			{locale().page.submission.check.passed.replace(
				'{date}',
				new Date(check.checked_at).toLocaleDateString()
			)}
			{#if check.checker}<ScholarLink id={check.checker} />{/if}
		</p>
	{/if}

	{#if letter !== undefined && submission.stage !== 'returned'}
		<RichTextField
			bind:this={field}
			bind:text={letter}
			strings={(l) => l.page.submission.check.letter}
			under={3}
			valid={(text) =>
				goodLetter(text) ? undefined : (l) => l.page.submission.check.letter.invalid}
			testid="return-letter"
		/>
		<Row>
			<Button
				strings={(l) => l.page.submission.check.send}
				active={returnable && goodLetter(letter)}
				testid="return-send"
				action={async () => {
					if (letter === undefined) return;
					const sent = await handle(
						db().returnSubmission(submission.id, letter),
						locale().page.submission.check.sent
					);
					// On failure the letter stays, to try again.
					if (sent) letter = undefined;
				}}
			/>
			<Button
				strings={(l) =>
					letter?.trim() ? l.page.submission.check.discard : l.page.submission.check.close}
				background={!!letter?.trim()}
				testid="return-cancel"
				action={() => {
					letter = undefined;
				}}
			/>
		</Row>
	{:else if submission.stage !== 'returned'}
		<Row>
			{#if submission.stage === 'submitted'}
				<Button
					strings={(l) =>
						complete ? l.page.submission.check.pass : l.page.submission.check.passAnyway}
					testid="pass-check"
					action={async () => {
						await handle(db().passCheck(submission.id));
					}}
				/>
			{/if}
			{#if returnable}
				<Button
					strings={(l) => l.page.submission.check.return}
					testid="return-paper"
					action={async () => {
						letter = '';
						await tick();
						field?.focus();
					}}
				/>
			{/if}
		</Row>
	{/if}
</div>

<style>
	.check {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
	}

	p {
		margin: 0;
	}

	ul {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
		margin: 0;
		padding: 0;
		list-style: none;
	}
</style>
