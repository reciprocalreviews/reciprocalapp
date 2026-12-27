<script lang="ts">
	import { beforeNavigate, goto, invalidateAll } from '$app/navigation';
	import type {
		DraftFile,
		FileKindRow,
		ScholarID,
		SubmissionDraftRow,
		SubmissionQuestionRow,
		SubmissionRow,
		SubmissionType,
		VenueRow
	} from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import Options from '#lib/components/Options.svelte';
	import Note from '#lib/components/Note.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import Slider from '#lib/components/Slider.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import { Autosave, type AutosaveStatus } from '#lib/data/autosave.js';
	import { getDB } from '#lib/data/CRUD.js';
	import type { SubmitterFunds } from '#lib/data/conversions.js';
	import {
		AGREED,
		DRAFT_LIMITS,
		draftFields,
		MOST_AUTHORS,
		draftProblems,
		linkedPerson,
		sameDraft,
		settledPeople,
		withinLimits,
		type DraftFields
	} from '#lib/data/submissionDraft.js';
	import { venuePath } from '#lib/data/venuePath.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { addError, handle } from '#routes/feedback.svelte.js';
	import { onDestroy } from 'svelte';
	import EarnTokens from '../../EarnTokens.svelte';
	import AuthorList from '#lib/components/AuthorList.svelte';
	import DraftFiles from './DraftFiles.svelte';

	let {
		venue,
		draft,
		submissionTypes,
		priorSubmissions,
		questions,
		kinds,
		files,
		submitter,
		funds
	}: {
		venue: VenueRow;
		draft: SubmissionDraftRow;
		submissionTypes: SubmissionType[];
		priorSubmissions: Pick<SubmissionRow, 'id' | 'externalid' | 'title' | 'submission_type'>[];
		questions: SubmissionQuestionRow[];
		kinds: FileKindRow[];
		files: DraftFile[];
		submitter: ScholarID;
		funds: SubmitterFunds;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();

	/** The form's own copy. The page's data is fetched again by any write or live change, and
	 * must not replace what is being typed. The page remounts this for a different draft. */
	// svelte-ignore state_referenced_locally
	let fields = $state<DraftFields>(draftFields(draft));
	// Whoever writes a draft is one of its authors, since only an author can submit it.
	// svelte-ignore state_referenced_locally
	if (fields.people.length === 0) fields.people = [linkedPerson(submitter)];
	/** The revision the next save is made from. */
	// svelte-ignore state_referenced_locally
	let revision = draft.revision;
	// svelte-ignore state_referenced_locally
	let savedAt = $state(draft.updated_at);
	let status = $state<AutosaveStatus>('saved');

	const chosenType = $derived(submissionTypes.find((type) => type.id === fields.submissionType));
	const cost = $derived(chosenType?.submission_cost ?? 0);

	/** Set once leaving is deliberate, so nothing asks about unsaved words. */
	let leaving = false;

	const autosave = new Autosave<DraftFields>(
		async (value) => {
			const { data, error } = await db().saveSubmissionDraft(draft.id, revision, value);
			if (error || data === undefined) return 'failed';
			if (data !== 'stale') {
				revision = data.revision;
				savedAt = data.updated_at;
				return 'saved';
			}
			// A save whose reply was lost looks stale when it is retried. If the draft already
			// says this, the other save was ours.
			const { data: current } = await db().getSubmissionDraft(draft.id);
			if (current === null || !sameDraft(draftFields(current), value)) return 'stale';
			revision = current.revision;
			savedAt = current.updated_at;
			return 'saved';
		},
		(next) => (status = next)
	);

	/** Too long for the database, so held back until it is shortened. */
	const tooLong = $derived(!withinLimits(fields));

	/** The fields as last noticed, so that only a real change is saved. */
	let noticed = JSON.stringify($state.snapshot(fields));
	$effect(() => {
		const now = $state.snapshot(fields);
		const text = JSON.stringify(now);
		if (text === noticed) return;
		noticed = text;
		if (withinLimits(now)) autosave.change(settled(now));
	});

	/** The fields with each author's payment as it will be charged. */
	function settled(from: DraftFields): DraftFields {
		return { ...from, people: settledPeople(from.people, cost) };
	}

	const people = $derived(settledPeople(fields.people, cost));
	const payers = $derived(people.filter((person) => person.scholar !== null));
	const paid = $derived(people.reduce((sum, person) => sum + person.payment, 0));
	const ownPayment = $derived(people.find((person) => person.scholar === submitter)?.payment ?? 0);
	/** How many files are on their way. */
	let uploading = $state(0);
	const problems = $derived([
		...draftProblems(fields, {
			questions,
			kinds,
			files,
			reportsRead: venue.pdf_reports === 'acknowledge',
			cost,
			submitter,
			balance: funds.balance
		}),
		...(uploading > 0 ? (['uploading'] as const) : [])
	]);

	/** Give a sole payer's share a number of its own once there is somebody to split it with. */
	$effect(() => {
		if (payers.length !== 1) return;
		const payer = fields.people.find((person) => person.scholar !== null);
		if (payer && payer.payment !== cost) payer.payment = cost;
	});

	async function submit() {
		// An answer is recorded with the question's wording, so it has to be the wording on screen.
		const { data: latest, error: loadError } = await db().getVenueSubmissionQuestions(venue.id);
		if (loadError) return addError(loadError);
		if (JSON.stringify(latest) !== JSON.stringify(questions)) {
			await invalidateAll();
			return addError({ message: locale().page.submissionDraft.feedback.questionsChanged });
		}

		const final = settled($state.snapshot(fields));
		autosave.change(final);
		await autosave.flush();
		// The line at the bottom of the page says what went wrong.
		if (status !== 'saved') return;

		// Before handle() reloads this page's data, which no longer has a draft.
		leaving = true;
		const { data, error, notified } = await db().submitDraft(
			draft.id,
			revision,
			final,
			venue.id,
			submitter
		);
		if (error || data === undefined) {
			leaving = false;
			if (error) addError(error);
			return;
		}
		autosave.stop();
		await goto(`/venue/${venuePath(venue)}/submission/${data}`);
		await handle(Promise.resolve({ data, notified }));
	}

	const unsaved = $derived(status !== 'saved' || tooLong);

	beforeNavigate(({ cancel, willUnload }) => {
		if (leaving) return;
		if (uploading > 0) {
			if (willUnload || !confirm(locale().page.submissionDraft.files.leave)) return cancel();
		}
		if (!unsaved) return;
		// Closing the tab: the browser asks. Moving within the site: finish saving on the way,
		// and ask only when that has already failed.
		if (willUnload) cancel();
		else if (!tooLong && (status === 'waiting' || status === 'saving')) autosave.flush();
		else if (!confirm(locale().page.submissionDraft.leave)) cancel();
	});

	onDestroy(() => {
		// Whatever is waiting still goes; the save outlives the form.
		autosave.flush();
	});

	const tooLongFor = (limit: number) => (text: string) =>
		text.length <= limit ? undefined : () => tooLongText(limit);
	const tooLongText = (limit: number) =>
		locale().page.submissionDraft.tooLong.replace('{limit}', limit.toLocaleString());

	const audienceNote = (question: SubmissionQuestionRow) =>
		locale().page.submissionDraft.audience[question.audience];
	const promptOf = (question: SubmissionQuestionRow) =>
		question.required
			? question.prompt
			: `${question.prompt} ${locale().page.submissionDraft.optional}`;

	const savedTime = $derived(
		new Date(savedAt).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })
	);
</script>

<svelte:document
	onvisibilitychange={() => {
		if (document.visibilityState === 'hidden') autosave.flush();
	}}
/>

<Paragraph text={(l) => l.page.submissionDraft.intro} />
{#if !venue.hosts_reviews}
	<Feedback warning inline={false} text={(l) => l.page.submissionDraft.feedback.notHosting} />
{/if}

<!-- Leaving a field saves it, so a link clicked next finds nothing waiting. -->
<div onfocusout={() => autosave.flush()}>
	<Form>
		<h3><Text path={(l) => l.page.submissionDraft.header.details} /></h3>
		{#if priorSubmissions.length > 0}
			<Options
				strings={(l) => l.page.newSubmission.options.previous}
				options={[
					{ label: locale().shorthand.empty, value: undefined },
					...priorSubmissions.map((s) => ({
						label: s.title.trim().length > 0 ? `${s.externalid} — ${s.title}` : s.externalid,
						value: s.id
					}))
				]}
				value={fields.previous ?? undefined}
				onChange={(value) => {
					fields.previous = value ?? null;
					// The type that revises the earlier paper's type carries the right cost.
					const chosen = priorSubmissions.find((s) => s.id === value);
					const revision = submissionTypes.find((t) => t.revision_of === chosen?.submission_type);
					if (chosen && revision) fields.submissionType = revision.id;
				}}
				testid="draft-previous"
			/>
		{/if}
		<Options
			strings={(l) => l.page.newSubmission.options.submissionType}
			options={[
				{ label: locale().page.submissionDraft.choose, value: undefined },
				...submissionTypes.map((type) => ({ value: type.id, label: type.name }))
			]}
			value={fields.submissionType ?? undefined}
			onChange={(value) => (fields.submissionType = value ?? null)}
			testid="draft-type"
		/>
		<div class="wide">
			<TextField
				strings={(l) => l.page.submissionDraft.field.title}
				bind:text={fields.title}
				stretch
				valid={tooLongFor(DRAFT_LIMITS.title)}
				testid="draft-title"
			/>
		</div>
		<div class="wide">
			<TextField
				strings={(l) => l.page.submissionDraft.field.abstract}
				bind:text={fields.abstract}
				inline={false}
				stretch
				valid={tooLongFor(DRAFT_LIMITS.abstract)}
				testid="draft-abstract"
			/>
		</div>
		<div class="wide">
			<TextField
				strings={(l) => l.page.submissionDraft.field.expertise}
				bind:text={fields.expertise}
				stretch
				valid={tooLongFor(DRAFT_LIMITS.expertise)}
				testid="draft-expertise"
			/>
		</div>
		<div class="wide">
			<TextField
				strings={(l) => l.page.submissionDraft.field.note}
				bind:text={fields.note}
				inline={false}
				stretch
				valid={tooLongFor(DRAFT_LIMITS.note)}
				testid="draft-note"
			/>
		</div>

		<h3><Text path={(l) => l.page.submissionDraft.header.authors} /></h3>
		<Note path={(l) => l.page.submissionDraft.authors.note} />
		<AuthorList bind:people={fields.people} viewer={submitter} fixed={[submitter]} {tooLongFor} />

		{#if kinds.length > 0}
			<h3><Text path={(l) => l.page.submissionDraft.header.files} /></h3>
			<Note path={(l) => l.page.submissionDraft.files.kept} />
			<DraftFiles
				draft={draft.id}
				{kinds}
				{files}
				people={fields.people}
				reports={venue.pdf_reports}
				bind:uploading
			/>
		{/if}

		{#if questions.length > 0}
			<h3><Text path={(l) => l.page.submissionDraft.header.questions} /></h3>
			{#each questions as question, index (question.id)}
				<div class="wide question" data-testid="draft-question-{index}">
					{#if question.kind === 'text'}
						<TextField
							strings={() => ({
								label: promptOf(question),
								placeholder: '',
								note: audienceNote(question)
							})}
							bind:text={
								() => fields.answers[question.id] ?? '',
								(text) => (fields.answers[question.id] = text)
							}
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
							value={question.options.find((option) => option === fields.answers[question.id])}
							onChange={(value) => {
								if (value === undefined) delete fields.answers[question.id];
								else fields.answers[question.id] = value;
							}}
							testid="draft-answer-{index}"
						/>
					{:else}
						<Checkbox
							on={fields.answers[question.id] === AGREED}
							plain
							label={() => question.prompt}
							toggle={(on) => {
								if (on) fields.answers[question.id] = AGREED;
								else delete fields.answers[question.id];
							}}
							testid="draft-answer-{index}"
						/>
						<Tip border={false}>{audienceNote(question)}</Tip>
					{/if}
				</div>
			{/each}
		{/if}

		{#if chosenType !== undefined && cost > 0}
			<h3><Text path={(l) => l.page.submissionDraft.header.payment} /></h3>
			<div data-testid="draft-cost">
				<Paragraph
					text={(l) => l.page.submissionDraft.payment.cost}
					inputs={{ type: chosenType.name, cost: cost.toString() }}
				/>
			</div>
			{#if payers.length === 1}
				<Note path={(l) => l.page.submissionDraft.payment.sole} />
			{:else}
				{#each fields.people as person, index (person)}
					{#if person.scholar !== null}
						<div class="share">
							<ScholarLink id={person.scholar} />
							<Slider
								strings={(l) => ({ ...l.page.newSubmission.slider.payment, label: undefined })}
								bind:value={person.payment}
								min={0}
								max={cost}
								step={1}
								testid="draft-payment-{index}"
							/>
						</div>
					{/if}
				{/each}
				<!-- Shown whatever co-authors hold: saying who is short would reveal their balance. -->
				{#if paid > ownPayment}
					<Note path={(l) => l.page.newSubmission.note.othersShort} />
				{/if}
			{/if}
			{#if ownPayment > 0}
				<div data-testid="draft-balance">
					<Paragraph
						text={(l) => l.page.submissionDraft.payment.balance}
						inputs={{ count: funds.balance.toLocaleString() }}
					/>
				</div>
				{#if ownPayment > funds.balance}
					<EarnTokens {venue} conversions={funds.conversions} currencyName={funds.currencyName} />
				{/if}
			{/if}
		{/if}

		<h3><Text path={(l) => l.page.submissionDraft.header.submit} /></h3>
		{#if problems.length > 0}
			<div class="problems" data-testid="draft-problems">
				<Text path={(l) => l.page.submissionDraft.feedback.remaining} />
				<ul>
					{#each problems as problem (problem)}
						<li data-testid="draft-problem-{problem}">
							<Text
								path={(l) => l.page.submissionDraft.problem[problem]}
								inputs={{
									sum: paid.toString(),
									cost: cost.toString(),
									count: MOST_AUTHORS.toString()
								}}
							/>
						</li>
					{/each}
				</ul>
			</div>
		{:else}
			<Note path={(l) => l.page.submissionDraft.feedback.ready} />
			{#if paid > ownPayment}
				<Note
					path={(l) =>
						venue.review_waits_for_payment
							? l.page.submissionDraft.feedback.waits
							: l.page.newSubmission.note.approve}
				/>
			{/if}
		{/if}
	</Form>
</div>

<div class="actions">
	<Button
		strings={(l) =>
			ownPayment > 0
				? {
						...l.page.submissionDraft.button.submit,
						warn: l.page.submissionDraft.button.submit.warn.replace(
							'{payment}',
							ownPayment.toString()
						)
					}
				: l.page.submissionDraft.button.submitFree}
		active={problems.length === 0 && venue.hosts_reviews && status !== 'stale'}
		testid="draft-submit"
		action={submit}
	/>
	<Button
		strings={(l) => l.page.submissionDraft.button.delete}
		testid="draft-delete"
		action={async () => {
			// Let a save under way finish, so it can't arrive after the draft is gone. Not through
			// handle(), which would reload this page's data and show the draft as missing first.
			await autosave.flush();
			const { error } = await db().deleteSubmissionDraft(draft.id);
			if (error) return addError(error);
			leaving = true;
			autosave.stop();
			await goto(`/venue/${venuePath(venue)}/submissions/new`);
		}}
	/>
</div>

<!-- Follows the form down the page, since the change being saved is wherever the author is. -->
<div
	class="status"
	role="status"
	data-testid="draft-status"
	data-status={tooLong ? 'long' : status}
>
	{#if status === 'stale'}
		<Text path={(l) => l.page.submissionDraft.status.stale} />
		<Button
			strings={(l) => l.page.submissionDraft.button.reload}
			testid="draft-reload"
			action={() => {
				leaving = true;
				location.reload();
			}}
		/>
	{:else if tooLong}
		<Text path={(l) => l.page.submissionDraft.status.tooLong} />
	{:else if status === 'failed'}
		<Text path={(l) => l.page.submissionDraft.status.failed} />
		<Button
			strings={(l) => l.page.submissionDraft.button.retry}
			testid="draft-retry"
			action={() => autosave.flush()}
		/>
	{:else if status === 'saved'}
		<Text path={(l) => l.page.submissionDraft.status.saved} inputs={{ time: savedTime }} />
	{:else}
		<Text path={(l) => l.page.submissionDraft.status.saving} />
	{/if}
</div>

<style>
	.wide {
		width: 100%;
	}

	.question {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
	}

	.share,
	.actions {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: var(--spacing);
	}

	.problems ul {
		margin-block-start: var(--spacing-half);
	}

	.status {
		position: sticky;
		bottom: 0;
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: var(--spacing);
		padding: var(--spacing);
		background: var(--background-color);
		border-top: var(--border-width) solid var(--border-color);
		font-size: var(--small-font-size);
	}
</style>
