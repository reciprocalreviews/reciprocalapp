<script lang="ts">
	import type { FormQuestion } from '#lib/data/review.js';
	import { asButtons, countWords } from '#lib/data/reviewForm.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import Options from './Options.svelte';
	import RichTextField from './RichTextField.svelte';
	import Tip from './Tip.svelte';

	/** A review form, with a reviewer's answers to it. */
	let {
		questions,
		answers = $bindable(),
		separate,
		under
	}: {
		/** The ones asked about this paper, in order */
		questions: FormQuestion[];
		/** By question id. Nothing is chosen until the reviewer does, and an answer taken back is gone. */
		answers: Record<string, string>;
		/** Whether other reviewers read the answers only after a decision */
		separate: boolean;
		/** The level of the heading the form sits beneath */
		under: number;
	} = $props();

	const id = $props.id();
	const locale = getLocaleContext();
	const text = $derived(locale().view.reviewForms.answer);

	const promptOf = (question: FormQuestion) =>
		question.required ? question.prompt : `${question.prompt} ${text.optional}`;
	/** The guidance and who will read the answer, which every question says. */
	const noteOf = (question: FormQuestion) =>
		[question.help, text[separate ? 'audienceSeparate' : 'audience'][question.audience]]
			.filter((part) => part !== '')
			.join(' ');

	function answer(question: FormQuestion, value: string | undefined) {
		if (value === undefined) delete answers[question.id];
		else answers[question.id] = value;
	}

	/** What there is to pick from in one question */
	const picks = (question: FormQuestion) =>
		question.options.map((option) => ({ value: option, label: option }));
</script>

{#each questions as question, index (question.id)}
	<div class="question" data-testid="review-question-{index}">
		{#if question.kind === 'text'}
			<RichTextField
				strings={() => ({ label: promptOf(question), placeholder: '', note: noteOf(question) })}
				bind:text={
					() => answers[question.id] ?? '', (written) => answer(question, written || undefined)
				}
				{under}
				testid="review-answer-{index}"
			/>
			{#if question.word_limit !== null}
				{@const count = countWords(answers[question.id] ?? '')}
				<div
					class="words"
					class:over={count > question.word_limit}
					data-testid="review-words-{index}"
				>
					{text.words.replace('{count}', `${count}`).replace('{limit}', `${question.word_limit}`)}
					{#if count > question.word_limit}<strong>{text.tooLong}</strong>{/if}
				</div>
			{/if}
		{:else if !asButtons(question)}
			<Options
				strings={() => ({ label: promptOf(question), note: noteOf(question) })}
				options={[
					{ label: question.required ? text.choose : text.skip, value: undefined },
					...picks(question)
				]}
				value={question.options.find((option) => option === answers[question.id])}
				onChange={(value) => answer(question, value)}
				testid="review-answer-{index}"
			/>
		{:else}
			<!-- Side by side in order, as words only, with nothing chosen to begin with. -->
			<fieldset aria-describedby="{id}-{index}" data-testid="review-answer-{index}">
				<legend>{promptOf(question)}</legend>
				{#each [...picks(question), ...(question.required ? [] : [{ value: undefined, label: text.skip }])] as pick (pick.value)}
					<label>
						<input
							type="radio"
							name="{id}-{question.id}"
							checked={pick.value !== undefined && answers[question.id] === pick.value}
							onchange={() => answer(question, pick.value)}
						/>
						<span>{pick.label}</span>
					</label>
				{/each}
			</fieldset>
			<div id="{id}-{index}"><Tip border={false}>{noteOf(question)}</Tip></div>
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

	/* Each question's toolbar and notes belong to it rather than to the next one. */
	.question + .question {
		margin-block-start: calc(2 * var(--spacing));
	}

	fieldset {
		display: flex;
		flex-direction: row;
		flex-wrap: wrap;
		gap: var(--spacing-half) calc(2 * var(--spacing));
		border: none;
		margin: 0;
		padding: 0;
		min-width: 0;
	}

	legend {
		padding: 0;
		margin-block-end: var(--spacing-half);
		font-size: var(--small-font-size);
		font-style: italic;
	}

	label {
		display: inline-flex;
		flex-direction: row;
		align-items: baseline;
		gap: var(--spacing-half);
		cursor: pointer;
	}

	.words {
		font-size: var(--small-font-size);
	}

	.over {
		color: var(--error-color);
	}
</style>
