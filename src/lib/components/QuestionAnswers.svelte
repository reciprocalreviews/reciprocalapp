<script lang="ts">
	import type { SubmissionQuestionRow } from '#data/types.js';
	import { AGREED, DRAFT_LIMITS } from '#lib/data/submissionDraft.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import Checkbox from './Checkbox.svelte';
	import Options from './Options.svelte';
	import TextField from './TextField.svelte';
	import Tip from './Tip.svelte';

	/** A venue's questions, with an author's answers to them. */
	let {
		questions,
		answers = $bindable(),
		tooLongFor
	}: {
		questions: SubmissionQuestionRow[];
		/** By question id; see DraftFields. */
		answers: Record<string, string>;
		tooLongFor: (limit: number) => (text: string) => (() => string) | undefined;
	} = $props();

	const locale = getLocaleContext();

	const audienceNote = (question: SubmissionQuestionRow) =>
		locale().page.submissionDraft.audience[question.audience];
	const promptOf = (question: SubmissionQuestionRow) =>
		question.required
			? question.prompt
			: `${question.prompt} ${locale().page.submissionDraft.optional}`;
</script>

{#each questions as question, index (question.id)}
	<div class="wide question" data-testid="draft-question-{index}">
		{#if question.kind === 'text'}
			<TextField
				strings={() => ({
					label: promptOf(question),
					placeholder: '',
					note: audienceNote(question)
				})}
				bind:text={() => answers[question.id] ?? '', (text) => (answers[question.id] = text)}
				inline={false}
				stretch
				valid={tooLongFor(DRAFT_LIMITS.answer)}
				testid="draft-answer-{index}"
			/>
		{:else if question.kind === 'choice'}
			<Options
				strings={() => ({ label: promptOf(question), note: audienceNote(question) })}
				options={[
					{ label: locale().page.submissionDraft.choose, value: undefined },
					...question.options.map((option) => ({ label: option, value: option }))
				]}
				value={question.options.find((option) => option === answers[question.id])}
				onChange={(value) => {
					if (value === undefined) delete answers[question.id];
					else answers[question.id] = value;
				}}
				testid="draft-answer-{index}"
			/>
		{:else}
			<Checkbox
				on={answers[question.id] === AGREED}
				plain
				label={() => question.prompt}
				toggle={(on) => {
					if (on) answers[question.id] = AGREED;
					else delete answers[question.id];
				}}
				testid="draft-answer-{index}"
			/>
			<Tip border={false}>{audienceNote(question)}</Tip>
		{/if}
	</div>
{/each}

<style>
	.question {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
		width: 100%;
	}
</style>
