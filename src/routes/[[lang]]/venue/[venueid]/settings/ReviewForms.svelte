<script lang="ts">
	import type { ReviewQuestionRow, RoleRow, SubmissionType } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import EditableText from '#lib/components/EditableText.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import { DeleteLabel } from '#lib/components/Labels.js';
	import Options from '#lib/components/Options.svelte';
	import ReviewQuestions from '#lib/components/ReviewQuestions.svelte';
	import Row from '#lib/components/Row.svelte';
	import Tag from '#lib/components/Tag.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import {
		formFor,
		hasOptions,
		parseOptions,
		parseWordLimit,
		REVIEW_AUDIENCES,
		REVIEW_KINDS,
		REVIEW_LIMITS,
		starterForm,
		toggleType,
		validOptions,
		validPrompt
	} from '#lib/data/reviewForm.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	let {
		roles,
		questions,
		types,
		separate
	}: {
		roles: RoleRow[];
		questions: ReviewQuestionRow[];
		types: SubmissionType[];
		/** Whether the venue keeps reviews separate until a decision */
		separate: boolean;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();
	const strings = $derived(locale().view.reviewForms);

	/** Editors read reviews rather than write them. */
	const reviewing = $derived(
		roles.filter((role) => role.priority > 0).sort((a, b) => a.priority - b.priority)
	);
	const formOf = (role: RoleRow) =>
		questions.filter((question) => question.roleid === role.id).sort((a, b) => a.rank - b.rank);
	const allTypes = $derived(types.map((type) => type.id));

	/** Which roles someone has opened or closed. With only one, there's nothing to choose. */
	let opened = $state<Record<string, boolean>>({});

	type Draft = { kind: string | undefined; prompt: string; options: string };
	const blank = (): Draft => ({ kind: 'text', prompt: '', options: '' });
	/** A question being written for each role */
	let drafts = $state<Record<string, Draft>>({});
	const draftOf = (role: RoleRow) => drafts[role.id] ?? blank();
	const write = (role: RoleRow, change: Partial<Draft>) =>
		(drafts[role.id] = { ...draftOf(role), ...change });
	const kindOf = (draft: Draft) => REVIEW_KINDS.find((kind) => kind === draft.kind) ?? 'text';
	const optionStrings = (kind: 'scale' | 'choice') =>
		kind === 'scale' ? strings.field.scale : strings.field.choices;

	/** The role whose form is being tried out, the type of paper, and what's been entered */
	let trying = $state<{ role: string; type: string; answers: Record<string, string> }>();
</script>

{#if reviewing.length === 0}
	<Feedback text={(l) => l.view.reviewForms.noRoles} />
{/if}

{#each reviewing as role, r (role.id)}
	{@const form = formOf(role)}
	{@const draft = draftOf(role)}
	{@const kind = kindOf(draft)}
	<details
		bind:open={() => opened[role.id] ?? reviewing.length === 1, (open) => (opened[role.id] = open)}
		data-testid="review-form-{r}"
	>
		<summary>
			<h3>{role.name}</h3>
			<Tag testid="review-form-count-{r}">
				{form.length === 0
					? strings.count.none
					: (form.length === 1 ? strings.count.one : strings.count.many).replace(
							'{count}',
							`${form.length}`
						)}
			</Tag>
		</summary>

		{#if form.length === 0}
			<Feedback text={(l) => l.view.reviewForms.none} />
			<Button
				testid="review-form-starter-{r}"
				strings={(l) => l.view.reviewForms.button.starter}
				action={() => handle(db().createReviewQuestions(role, starterForm(locale())))}
			/>
		{:else}
			<ol>
				{#each form as question, index (question.id)}
					{@render edit(form, question, `${r}-${index}`, index)}
				{/each}
			</ol>
		{/if}

		<Form>
			<Options
				testid="new-review-question-kind-{r}"
				strings={(l) => l.view.reviewForms.options.kind}
				options={REVIEW_KINDS.map((value) => ({ value, label: strings.kind[value] }))}
				bind:value={() => draft.kind, (value) => write(role, { kind: value })}
			/>
			<div class="wide">
				<TextField
					testid="new-review-question-prompt-{r}"
					strings={(l) => l.view.reviewForms.field.newPrompt}
					bind:text={() => draft.prompt, (prompt) => write(role, { prompt })}
					inline={false}
					stretch
					valid={(text) =>
						validPrompt(text) ? undefined : (l) => l.view.reviewForms.field.prompt.invalid}
				/>
			</div>
			{#if kind === 'scale' || kind === 'choice'}
				<div class="wide">
					<TextField
						testid="new-review-question-options-{r}"
						strings={() => optionStrings(kind)}
						bind:text={() => draft.options, (options) => write(role, { options })}
						inline={false}
						stretch
						valid={(text) =>
							validOptions(kind, text) ? undefined : () => optionStrings(kind).invalid}
					/>
					{#if kind === 'scale'}
						<Tip border={false}><Text path={(l) => l.view.reviewForms.order} /></Tip>
					{/if}
				</div>
			{/if}
			<Button
				testid="add-review-question-{r}"
				strings={(l) => l.view.reviewForms.button.add}
				active={validPrompt(draft.prompt) &&
					(!hasOptions(kind) || validOptions(kind, draft.options))}
				action={async () => {
					// Cleared before the await and restored on failure, as SubmissionQuestions does.
					// The kind is read first too, since clearing the draft puts it back to a written answer.
					const written = $state.snapshot(draft);
					const asked = kindOf(written);
					delete drafts[role.id];
					const added = await handle(
						db().createReviewQuestions(role, [
							{
								kind: asked,
								prompt: written.prompt.trim(),
								help: '',
								options: hasOptions(asked) ? parseOptions(written.options) : [],
								// A rank is only worth asking for from someone who has one in mind.
								required: asked !== 'scale',
								audience: 'editors'
							}
						])
					);
					if (added === false) drafts[role.id] = written;
				}}
			/>
		</Form>

		{#if form.length > 0 && types.length > 0}
			{#if trying?.role === role.id}
				{@const asked = formFor(form, trying.type)}
				<section class="preview" data-testid="review-preview">
					<h4>{strings.preview.header}</h4>
					<Tip border={false}><Text path={(l) => l.view.reviewForms.preview.note} /></Tip>
					{#if types.length > 1}
						<Options
							testid="review-preview-type"
							strings={(l) => l.view.reviewForms.options.type}
							options={types.map((type) => ({ value: type.id, label: type.name }))}
							value={trying.type}
							onChange={(value) => {
								if (trying && value) trying.type = value;
							}}
						/>
					{/if}
					{#if asked.length === 0}
						<Feedback text={(l) => l.view.reviewForms.preview.none} />
					{/if}
					<ReviewQuestions questions={asked} bind:answers={trying.answers} {separate} under={4} />
				</section>
			{/if}
			<Row>
				<Button
					testid="review-form-preview-{r}"
					strings={(l) =>
						l.view.reviewForms.button[trying?.role === role.id ? 'closePreview' : 'preview']}
					action={() => {
						trying =
							trying?.role === role.id
								? undefined
								: { role: role.id, type: types[0].id, answers: {} };
					}}
				/>
			</Row>
		{/if}
	</details>
{/each}

{#snippet edit(form: ReviewQuestionRow[], question: ReviewQuestionRow, at: string, index: number)}
	{@const kind = question.kind}
	<li data-testid="review-form-question-{at}">
		<EditableText
			testid="review-prompt-{at}"
			text={question.prompt}
			inline={false}
			strings={(l) => ({
				...l.view.reviewForms.field.prompt,
				label: l.view.reviewForms.kind[kind]
			})}
			valid={(text) =>
				validPrompt(text) ? undefined : (l) => l.view.reviewForms.field.prompt.invalid}
			edit={(text) => db().editReviewQuestion(question.id, { prompt: text.trim() })}
		/>
		<EditableText
			testid="review-help-{at}"
			text={question.help}
			inline={false}
			strings={(l) => l.view.reviewForms.field.help}
			valid={(text) =>
				text.trim().length <= REVIEW_LIMITS.help
					? undefined
					: (l) => l.view.reviewForms.field.help.invalid}
			edit={(text) => db().editReviewQuestion(question.id, { help: text.trim() })}
		/>
		{#if kind === 'scale' || kind === 'choice'}
			<div class="listed">
				<EditableText
					testid="review-options-{at}"
					text={question.options.join('\n')}
					inline={false}
					strings={() => optionStrings(kind)}
					valid={(text) =>
						validOptions(kind, text) ? undefined : () => optionStrings(kind).invalid}
					edit={(text) => db().editReviewQuestion(question.id, { options: parseOptions(text) })}
				/>
			</div>
		{:else if kind === 'text'}
			<EditableText
				testid="review-word-limit-{at}"
				text={question.word_limit === null ? '' : `${question.word_limit}`}
				strings={(l) => l.view.reviewForms.field.wordLimit}
				valid={(text) =>
					parseWordLimit(text) === undefined
						? (l) => l.view.reviewForms.field.wordLimit.invalid
						: undefined}
				edit={(text) =>
					db().editReviewQuestion(question.id, { word_limit: parseWordLimit(text) ?? null })}
			/>
		{/if}
		{#if types.length > 1}
			<div class="settings" role="group" aria-label={strings.types}>
				<span class="label">{strings.types}</span>
				{#each types as type, t (type.id)}
					{@const on =
						question.submission_types.length === 0 || question.submission_types.includes(type.id)}
					{@const next = toggleType(question.submission_types, type.id, allTypes)}
					<Checkbox
						testid="review-type-{at}-{t}"
						{on}
						active={next !== undefined}
						plain
						label={() => type.name}
						change={async () =>
							next === undefined
								? {}
								: db().editReviewQuestion(question.id, { submission_types: next })}
					/>
				{/each}
			</div>
		{/if}
		<div class="settings">
			<Options
				testid="review-audience-{at}"
				strings={(l) => l.view.reviewForms.options.audience}
				options={REVIEW_AUDIENCES.map((value) => ({ value, label: strings.audience[value] }))}
				value={question.audience}
				onChange={(value) => {
					const audience = REVIEW_AUDIENCES.find((a) => a === value);
					if (audience) handle(db().editReviewQuestion(question.id, { audience }));
				}}
			/>
			<Checkbox
				testid="review-required-{at}"
				on={question.required}
				change={(required) => db().editReviewQuestion(question.id, { required })}
				label={(l) => l.view.reviewForms.required}
			/>
			<Button
				testid="review-up-{at}"
				active={index > 0}
				strings={(l) => l.view.reviewForms.button.up}
				action={() => handle(db().reorderReviewQuestion(question, $state.snapshot(form), -1))}
			>
				↑
			</Button>
			<Button
				testid="review-down-{at}"
				active={index < form.length - 1}
				strings={(l) => l.view.reviewForms.button.down}
				action={() => handle(db().reorderReviewQuestion(question, $state.snapshot(form), 1))}
			>
				↓
			</Button>
			<Button
				testid="review-delete-{at}"
				strings={(l) => l.view.reviewForms.button.delete}
				action={() => handle(db().deleteReviewQuestion(question.id))}
			>
				{DeleteLabel}
			</Button>
		</div>
	</li>
{/snippet}

<style>
	details,
	.preview {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
	}

	details > :global(* + *) {
		margin-block-start: var(--spacing);
	}

	summary {
		cursor: pointer;
	}

	summary h3 {
		display: inline;
	}

	h3,
	h4 {
		margin: 0;
	}

	ol {
		display: flex;
		flex-direction: column;
		gap: calc(2 * var(--spacing));
	}

	li > :global(*) {
		margin-block-end: var(--spacing);
	}

	/* Labels are typed one per line, so they read that way once saved too. */
	.listed :global(.ruler.active) {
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

	.label {
		font-size: var(--small-font-size);
		font-style: italic;
	}

	.wide {
		width: 100%;
	}

	.preview {
		border-inline-start: var(--border-width) solid var(--border-color);
		padding-inline-start: calc(2 * var(--spacing));
	}
</style>
