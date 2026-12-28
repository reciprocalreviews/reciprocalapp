<script lang="ts">
	import { beforeNavigate } from '$app/navigation';
	import type {
		FileKindRow,
		PaperFile,
		SubmissionAnswerRow,
		SubmissionQuestionRow,
		SubmissionRow
	} from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Form from '#lib/components/Form.svelte';
	import QuestionAnswers from '#lib/components/QuestionAnswers.svelte';
	import Row from '#lib/components/Row.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { correctionProblems, DRAFT_LIMITS, type Corrections } from '#lib/data/submissionDraft.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	/** Where any author corrects a paper its editor returned, and sends it back. */
	let {
		submission,
		revision,
		answers,
		questions,
		kinds,
		files
	}: {
		submission: SubmissionRow;
		/** How often its corrections had been saved when the page last loaded */
		revision: number;
		answers: SubmissionAnswerRow[];
		questions: SubmissionQuestionRow[];
		kinds: FileKindRow[];
		files: PaperFile[];
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();

	const stored = (): Corrections => ({
		title: submission.title,
		abstract: submission.abstract ?? '',
		expertise: submission.expertise ?? '',
		note: submission.note ?? '',
		answers: Object.fromEntries(
			answers.flatMap(({ question, answer }) => (question === null ? [] : [[question, answer]]))
		)
	});
	const textOf = (from: Corrections) =>
		JSON.stringify([
			from.title,
			from.abstract,
			from.expertise,
			from.note,
			Object.entries(from.answers).sort(([a], [b]) => (a < b ? -1 : 1))
		]);

	/** The form's own copy, which a reload of the page's data must not replace. */
	let fields = $state<Corrections>(stored());
	/** What was last saved from here, and the revision the next save is made from. */
	let kept = $state(textOf(stored()));
	// svelte-ignore state_referenced_locally
	let base = $state(revision);

	const dirty = $derived(textOf(fields) !== kept);
	/** Another author saved since. With nothing typed here, take what they wrote. */
	const stale = $derived(revision > base);
	$effect(() => {
		if (!stale || dirty) return;
		fields = stored();
		kept = textOf(stored());
		base = revision;
	});

	const problems = $derived(correctionProblems(fields, { questions, kinds, files }));
	const savable = $derived(
		!stale && !problems.some((p) => p === 'title' || p === 'abstract' || p === 'length')
	);

	let saving = $state(false);

	/** Save, and say whether everything written here is now stored. */
	async function save(message?: string): Promise<boolean> {
		if (!dirty) return true;
		const written = $state.snapshot(fields);
		saving = true;
		const { data, error } = await db().saveCorrections(submission.id, base, written);
		if (data !== undefined) {
			// Before the page's data reloads with this revision, which would look like another's.
			base = data;
			kept = textOf(written);
		}
		await handle(Promise.resolve(error ? { error } : {}), message);
		saving = false;
		return data !== undefined;
	}

	const tooLongFor = (limit: number) => (text: string) =>
		text.length <= limit
			? undefined
			: () => locale().page.submissionDraft.tooLong.replace('{limit}', limit.toLocaleString());

	beforeNavigate(({ cancel, willUnload }) => {
		if (dirty && (willUnload || !confirm(locale().page.submission.corrections.leave))) cancel();
	});
</script>

<p><Text path={(l) => l.page.submission.corrections.intro} /></p>
<Form>
	<div class="wide">
		<TextField
			strings={(l) => l.page.submissionDraft.field.title}
			bind:text={fields.title}
			stretch
			valid={tooLongFor(DRAFT_LIMITS.title)}
			testid="correct-title"
		/>
	</div>
	<div class="wide">
		<TextField
			strings={(l) => l.page.submissionDraft.field.abstract}
			bind:text={fields.abstract}
			inline={false}
			stretch
			valid={tooLongFor(DRAFT_LIMITS.abstract)}
			testid="correct-abstract"
		/>
	</div>
	<div class="wide">
		<TextField
			strings={(l) => l.page.submissionDraft.field.expertise}
			bind:text={fields.expertise}
			stretch
			valid={tooLongFor(DRAFT_LIMITS.expertise)}
			testid="correct-expertise"
		/>
	</div>
	<div class="wide">
		<TextField
			strings={(l) => l.page.submissionDraft.field.note}
			bind:text={fields.note}
			inline={false}
			stretch
			valid={tooLongFor(DRAFT_LIMITS.note)}
			testid="correct-note"
		/>
	</div>
	<QuestionAnswers {questions} bind:answers={fields.answers} {tooLongFor} />
	{#if problems.length > 0}
		<div data-testid="correct-problems">
			<Text path={(l) => l.page.submission.corrections.remaining} />
			<ul>
				{#each problems as problem (problem)}
					<li><Text path={(l) => l.page.submissionDraft.problem[problem]} /></li>
				{/each}
			</ul>
		</div>
	{/if}
	<p role="status" data-testid="correct-status">
		{#if stale && dirty}
			<Text path={(l) => l.page.submission.corrections.stale} />
		{:else if dirty}
			<Text path={(l) => l.page.submission.corrections.unsaved} />
		{/if}
	</p>
	<Row>
		{#if stale && dirty}
			<Button
				strings={(l) => l.page.submission.corrections.reload}
				testid="correct-reload"
				action={() => {
					fields = stored();
					kept = textOf(stored());
					base = revision;
				}}
			/>
		{:else}
			<Button
				strings={(l) => l.page.submission.corrections.save}
				active={dirty && savable && !saving}
				testid="correct-save"
				action={async () => {
					await save(locale().page.submission.corrections.saved);
				}}
			/>
			<Button
				strings={(l) => l.page.submission.corrections.send}
				active={savable && problems.length === 0 && !saving}
				testid="correct-send"
				action={async () => {
					if (await save())
						await handle(
							db().sendBack(submission.id, base),
							locale().page.submission.corrections.sent
						);
				}}
			/>
		{/if}
	</Row>
</Form>

<style>
	.wide {
		width: 100%;
	}

	p {
		margin: 0;
	}
</style>
