<script lang="ts">
	import type { SubmissionQuestionRow, VenueRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import EditableText from '#lib/components/EditableText.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import { DeleteLabel } from '#lib/components/Labels.js';
	import Options from '#lib/components/Options.svelte';
	import Tag from '#lib/components/Tag.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { parseChoices, validChoices } from '#lib/data/submissionDraft.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	let { venue, questions }: { venue: VenueRow; questions: SubmissionQuestionRow[] } = $props();

	const db = getDB();
	const locale = getLocaleContext();
	const strings = $derived(locale().view.submissionQuestions);

	const KINDS = ['text', 'choice', 'statement'] as const;
	const AUDIENCES = ['editors', 'assigned'] as const;
	const kindOf = (value: string | undefined) => KINDS.find((kind) => kind === value);
	const audienceOf = (value: string | undefined) => AUDIENCES.find((a) => a === value);

	let kind = $state<string | undefined>('text');
	let prompt = $state('');
	let choices = $state('');

	let sorted = $derived([...questions].sort((a, b) => a.rank - b.rank));
	const audiences = $derived(AUDIENCES.map((value) => ({ value, label: strings.audience[value] })));

	/** The database's rule, submission_questions_prompt_check. */
	const validPrompt = (text: string) => text.trim().length > 0 && text.trim().length <= 1000;
</script>

{#if sorted.length === 0}
	<Feedback text={(l) => l.view.submissionQuestions.none} />
{:else}
	<ol data-testid="submission-questions">
		{#each sorted as question, index (question.id)}
			<li data-testid="submission-question-{index}">
				<EditableText
					testid="submission-question-prompt-{index}"
					text={question.prompt}
					inline={false}
					strings={(l) => ({
						...l.view.submissionQuestions.field.prompt,
						label: l.view.submissionQuestions.kind[question.kind]
					})}
					valid={(text) =>
						validPrompt(text) ? undefined : (l) => l.view.submissionQuestions.field.prompt.invalid}
					edit={(text) => db().editSubmissionQuestion(question.id, { prompt: text.trim() })}
				/>
				{#if question.kind === 'choice'}
					<EditableText
						testid="submission-question-choices-{index}"
						text={question.options.join('\n')}
						inline={false}
						strings={(l) => l.view.submissionQuestions.field.choices}
						valid={(text) =>
							validChoices(text)
								? undefined
								: (l) => l.view.submissionQuestions.field.choices.invalid}
						edit={(text) =>
							db().editSubmissionQuestion(question.id, { options: parseChoices(text) })}
					/>
				{/if}
				<div class="settings">
					<Options
						testid="submission-question-audience-{index}"
						strings={(l) => l.view.submissionQuestions.options.audience}
						options={audiences}
						value={question.audience}
						onChange={(value) => {
							const audience = audienceOf(value);
							if (audience) handle(db().editSubmissionQuestion(question.id, { audience }));
						}}
					/>
					{#if question.kind === 'statement'}
						<Tag><Text path={(l) => l.view.submissionQuestions.alwaysRequired} /></Tag>
					{:else}
						<Checkbox
							testid="submission-question-required-{index}"
							on={question.required}
							change={(required) => db().editSubmissionQuestion(question.id, { required })}
							label={(l) => l.view.submissionQuestions.required}
						/>
					{/if}
					<Button
						testid="submission-question-up-{index}"
						active={index > 0}
						strings={(l) => l.view.submissionQuestions.button.up}
						action={() =>
							handle(db().reorderSubmissionQuestion(question, $state.snapshot(sorted), -1))}
					>
						↑
					</Button>
					<Button
						testid="submission-question-down-{index}"
						active={index < sorted.length - 1}
						strings={(l) => l.view.submissionQuestions.button.down}
						action={() =>
							handle(db().reorderSubmissionQuestion(question, $state.snapshot(sorted), 1))}
					>
						↓
					</Button>
					<Button
						testid="submission-question-delete-{index}"
						strings={(l) => l.view.submissionQuestions.button.delete}
						action={() => handle(db().deleteSubmissionQuestion(question.id))}
					>
						{DeleteLabel}
					</Button>
				</div>
				{#if question.audience === 'assigned'}
					<div data-testid="submission-question-reveals-{index}">
						<Tip border={false}><Text path={(l) => l.view.submissionQuestions.reveals} /></Tip>
					</div>
				{/if}
			</li>
		{/each}
	</ol>
{/if}

<Form>
	<Options
		testid="new-submission-question-kind"
		strings={(l) => l.view.submissionQuestions.options.kind}
		options={KINDS.map((value) => ({ value, label: strings.kind[value] }))}
		bind:value={kind}
	/>
	<!-- Forms shrink a field to its content; a sentence needs the width. -->
	<div class="wide">
		<TextField
			testid="new-submission-question-prompt"
			strings={(l) => l.view.submissionQuestions.field.newPrompt}
			bind:text={prompt}
			inline={false}
			stretch
			valid={(text) =>
				validPrompt(text) ? undefined : (l) => l.view.submissionQuestions.field.prompt.invalid}
		/>
	</div>
	{#if kind === 'choice'}
		<div class="wide">
			<TextField
				testid="new-submission-question-choices"
				strings={(l) => l.view.submissionQuestions.field.choices}
				bind:text={choices}
				inline={false}
				stretch
				valid={(text) =>
					validChoices(text) ? undefined : (l) => l.view.submissionQuestions.field.choices.invalid}
			/>
		</div>
	{/if}
	<Button
		testid="add-submission-question"
		strings={(l) => l.view.submissionQuestions.button.add}
		active={validPrompt(prompt) && (kind !== 'choice' || validChoices(choices))}
		action={async () => {
			const chosen = kindOf(kind);
			if (chosen === undefined) return;
			// Cleared before the await and restored on failure, as DeclineReasons.svelte does.
			const text = prompt;
			const listed = choices;
			prompt = '';
			choices = '';
			const added = await handle(
				db().createSubmissionQuestion(
					venue.id,
					chosen,
					text.trim(),
					chosen === 'choice' ? parseChoices(listed) : []
				)
			);
			if (typeof added === 'boolean') {
				prompt = text;
				choices = listed;
			}
		}}
	/>
</Form>

<style>
	ol {
		display: flex;
		flex-direction: column;
		gap: calc(2 * var(--spacing));
	}

	li > :global(*) {
		margin-block-end: var(--spacing);
	}

	/* Choices are typed one per line, so they read that way once saved too. */
	li :global(.ruler.active) {
		white-space: pre-line;
	}

	.settings {
		display: flex;
		flex-direction: row;
		flex-wrap: wrap;
		/* The last line of each, so that everything sits level with the chosen audience rather
		   than with the label above it. */
		align-items: last baseline;
		gap: var(--spacing);
	}

	/* Checkboxes align themselves to the top of whatever holds them. */
	.settings > :global(label) {
		align-self: last baseline;
	}

	.wide {
		width: 100%;
	}
</style>
