<script lang="ts">
	import { beforeNavigate, goto } from '$app/navigation';
	import { page } from '$app/state';
	import type { SubmissionRow, SubmissionType, VenueDecisionRow, VenueRow } from '#data/types.js';
	import Alert from '#lib/components/Alert.svelte';
	import Button from '#lib/components/Button.svelte';
	import DecisionLetter from '#lib/components/DecisionLetter.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import Link from '#lib/components/Link.svelte';
	import Note from '#lib/components/Note.svelte';
	import Options from '#lib/components/Options.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import Prose from '#lib/components/Prose.svelte';
	import RecommendationView from '#lib/components/RecommendationView.svelte';
	import RichTextField from '#lib/components/RichTextField.svelte';
	import Row from '#lib/components/Row.svelte';
	import SaveStatus from '#lib/components/SaveStatus.svelte';
	import SendEmail from '#lib/components/SendEmail.svelte';
	import Tokens from '#lib/components/Tokens.svelte';
	import { dayIn, endOfDay } from '#lib/data/invitation.js';
	import { Autosave, type AutosaveStatus } from '#lib/data/autosave.js';
	import { getDB } from '#lib/data/CRUD.js';
	import {
		decisionNotices,
		recommendedNotice,
		type EmailMessages,
		type PaperMail,
		type PaperWork
	} from '#lib/data/paperMail.js';
	import {
		goodLetter,
		letterFor,
		type DecisionPreview,
		type DecisionText,
		type Recommendation,
		type WrittenDecision
	} from '#lib/data/paperDecisions.js';
	import { choices, LONGEST_LETTER, usable } from '#lib/data/venueDecisions.js';
	import { venuePath } from '#lib/data/venuePath.js';
	import type { LocaleText } from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { addError, handle } from '#routes/feedback.svelte.js';
	import { onDestroy, tick, untrack } from 'svelte';
	import { submissionLabel } from '../../../../../../../email/templates';

	/** Writing a decision about a paper: to release to its authors, or to recommend to its editors. */
	let {
		venue,
		submission,
		written,
		recommendations,
		decisions,
		types,
		mail: wording,
		viewer,
		by,
		unanswered,
		othersClose
	}: {
		venue: VenueRow;
		submission: SubmissionRow;
		/** As last saved */
		written: WrittenDecision;
		recommendations: Recommendation[];
		/** The venue's */
		decisions: VenueDecisionRow[];
		types: SubmissionType[];
		/** How the venue words its emails */
		mail: Omit<PaperMail, 'paymentFree'> | null;
		viewer: string | null;
		by: { name: string; email: string };
		/** How many reviews nobody has accepted or withheld */
		unanswered: number;
		/** Whether someone else closes the paper out */
		othersClose: boolean;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();
	const paper = $derived(`/venue/${venuePath(venue)}/submission/${submission.id}`);
	const part = $derived(written.part);

	const offered = $derived(choices(decisions).filter(usable));
	const unusable = $derived(choices(decisions).filter((decision) => !usable(decision)));

	/** The form's own copy. The page's data is fetched again by any write or live change, and must
	 * not replace what is being typed. */
	let chosen = $state<string | undefined>(
		untrack(() => offered.find(({ id }) => id === written.decision)?.id)
	);
	let letter = $state(untrack(() => written.letter));
	let note = $state(untrack(() => written.note));

	/** The revision the next save is made from. */
	let revision = untrack(() => written.revision);
	let savedAt = $state(untrack(() => written.updated_at));
	let status = $state<AutosaveStatus>('saved');
	/** Set once leaving is deliberate, so nothing asks about unsaved words. */
	let leaving = false;

	/** Whether they are reading it through before sending it, and what it would send. */
	let checking = $state(false);
	let preview = $state.raw<DecisionPreview | null>(null);
	let checkView = $state<HTMLElement>();
	let sending = $state(false);

	const decision = $derived(offered.find(({ id }) => id === chosen));
	const type = $derived(
		decision?.outcome === 'revise'
			? types.find(({ id }) => id === decision.revision_type)
			: undefined
	);
	const mine = $derived(recommendations.find(({ writer }) => writer === viewer));
	const others = $derived(recommendations.filter(({ writer }) => writer !== viewer));

	const key = ({ decision, letter, note }: DecisionText) =>
		JSON.stringify([decision, letter, note]);

	const autosave = new Autosave<DecisionText>(
		async (value) => {
			const { data, error } = await db().saveDecision(submission.id, revision, value);
			if (error || data === undefined) {
				if (error) addError(error);
				return 'failed';
			}
			if (data !== 'stale') {
				revision = data.revision;
				savedAt = data.updated_at;
				return 'saved';
			}
			// A save whose reply was lost looks stale when it is retried. If the saved decision
			// already says this, the other save was ours.
			const { data: current } = await db().getMyDecision(submission.id);
			if (current === null || key(current) !== key(value)) return 'stale';
			revision = current.revision;
			savedAt = current.updated_at;
			return 'saved';
		},
		(next) => (status = next)
	);

	const now = $derived<DecisionText>({ decision: chosen ?? null, letter, note });
	/** What was last noticed, so that only a real change is saved. */
	let noticed = untrack(() => key(now));
	$effect(() => {
		const next = key(now);
		if (next === noticed) return;
		noticed = next;
		autosave.change(now);
	});

	/** Start the letter from what the venue starts this decision from, unless they have written one. */
	function choose(id: string | undefined) {
		letter = letterFor(
			letter,
			offered.find((decision) => decision.id === id),
			choices(decisions)
		);
	}

	/** Whether the letter is their own words, which copying a recommendation would replace. */
	const wrote = $derived(
		letter.trim() !== '' && !choices(decisions).some((decision) => decision.letter === letter)
	);
	function use(recommendation: Recommendation) {
		chosen = offered.find(({ id }) => id === recommendation.decision)?.id;
		letter = recommendation.letter;
	}

	const ready = $derived(
		decision !== undefined && goodLetter(letter) && note.length <= LONGEST_LETTER
	);
	const warnings = $derived(preview?.warnings ?? []);
	const notices = $derived.by(() => {
		const work: PaperWork = {
			id: submission.id,
			title: submission.title,
			label: submissionLabel(submission.externalid, submission.title),
			venue: venue.title,
			path: venuePath(venue),
			by
		};
		if (part === 'recommends') return [recommendedNotice(work)];
		return decisionNotices(
			work,
			decision?.name ?? '',
			preview?.reviewers ?? 0,
			warnings.find(({ warning }) => warning === 'unsubmitted')?.count ?? 0,
			!venue.payment_free,
			othersClose
		);
	});
	const mail = $derived<PaperMail | null>(
		wording === null ? null : { ...wording, paymentFree: venue.payment_free }
	);

	async function load(): Promise<boolean> {
		if (part === 'recommends') return true;
		const { data, error } = await db().getDecisionPreview(submission.id);
		if (error) addError(error);
		if (data === null) return false;
		preview = data;
		return true;
	}

	async function check() {
		await autosave.flush();
		// The line at the bottom of the page says what went wrong.
		if (status !== 'saved' || !(await load())) return;
		checking = true;
		await tick();
		checkView?.focus();
	}

	async function send(messages: EmailMessages) {
		const sent =
			part === 'recommends'
				? await db().recommendDecision(submission.id, revision, messages)
				: await db().releaseDecision(submission.id, revision, preview?.versions ?? [], messages);
		if (sent.error) {
			addError(sent.error);
			// What it would send may be what changed.
			await load();
			return false;
		}
		leaving = true;
		autosave.stop();
		await goto(paper);
		await handle(
			Promise.resolve({}),
			locale().page.decision.feedback[part === 'recommends' ? 'recommended' : 'released']
		);
	}

	const tooLong = (path: (l: LocaleText) => string) => (text: string) =>
		text.length > LONGEST_LETTER ? path : undefined;

	beforeNavigate(({ cancel, willUnload }) => {
		if (leaving || status === 'saved') return;
		if (willUnload) cancel();
		else if (status === 'waiting' || status === 'saving') autosave.flush();
		else if (!confirm(locale().page.decision.leave)) cancel();
	});

	onDestroy(() => {
		// Whatever is waiting still goes; the save outlives the form.
		if (!leaving) autosave.flush();
	});
</script>

<svelte:document
	onvisibilitychange={() => {
		if (document.visibilityState === 'hidden') autosave.flush();
	}}
/>

{#if checking && decision !== undefined}
	<div class="check" tabindex="-1" bind:this={checkView} data-testid="decision-check">
		<h2><Text path={(l) => l.page.decision.check.header[part]} /></h2>
		{#if preview !== null && preview.improving > 0}
			<Alert
				tone="problem"
				text={(l) => l.page.decision.check.improving}
				inputs={{ count: `${preview.improving}` }}
				testid="decision-improving"
			/>
		{:else if part === 'decides' && (warnings.length > 0 || unanswered > 0)}
			<Alert
				tone="attention"
				text={(l) => l.page.decision.check.unusual}
				testid="decision-warnings"
			>
				<ul>
					{#each warnings as { warning, count } (warning)}
						<li data-testid="decision-warning-{warning}">
							<Text
								path={(l) => l.page.decision.check.warning[warning]}
								inputs={{ count: `${count}` }}
							/>
						</li>
					{/each}
					{#if unanswered > 0}
						<li data-testid="decision-warning-unanswered">
							<Text
								path={(l) => l.page.decision.check.unanswered}
								inputs={{ count: `${unanswered}` }}
							/>
						</li>
					{/if}
				</ul>
			</Alert>
		{/if}
		<Note path={(l) => l.page.decision.check.note[part]} />
		<DecisionLetter
			name={decision.name}
			{letter}
			revision={type === undefined
				? null
				: {
						due: decision.due_days === null ? null : endOfDay(dayIn(decision.due_days)),
						cost: type.submission_cost
					}}
			reviews={preview?.reviews ?? null}
			under={2}
		/>
		{#if part === 'recommends' && note.trim() !== ''}
			<div class="note">
				<strong><Text path={(l) => l.page.submission.decision.note} /></strong>
				<Prose text={note} under={2} />
			</div>
		{/if}
		{#if sending}
			<SendEmail
				{notices}
				{mail}
				venue={{
					title: venue.short_title || venue.title,
					url: `${page.url.origin}/venue/${venuePath(venue)}`
				}}
				strings={(l) => l.page.decision.button[part === 'recommends' ? 'recommend' : 'release']}
				ready={ready && (preview?.improving ?? 0) === 0}
				action={send}
				close={() => (sending = false)}
				testid="send-decision"
			/>
		{:else}
			<Row>
				<Button
					strings={(l) => {
						const { label, tip } =
							l.page.decision.button[part === 'recommends' ? 'recommend' : 'release'];
						return { label, tip };
					}}
					active={ready && (preview?.improving ?? 0) === 0}
					testid="send-decision"
					action={() => {
						sending = true;
					}}
				/>
				<Button
					strings={(l) => l.page.decision.button.back}
					background={false}
					testid="decision-back"
					action={() => {
						checking = false;
					}}
				/>
			</Row>
		{/if}
	</div>
{:else}
	{#if mine !== undefined}
		<Alert tone="info" text={(l) => l.page.decision.recommended} testid="decision-recommended" />
	{/if}
	<Paragraph text={(l) => l.page.decision.intro[part]} inputs={{ title: submission.title }} />
	<!-- In a new tab, to read alongside. -->
	<p><Link to={paper} newTab><Text path={(l) => l.page.decision.paper} /></Link></p>

	{#each others as recommendation (recommendation.id)}
		<RecommendationView {recommendation} open={others.length === 1} under={2}>
			{#snippet action()}
				<Row>
					<Button
						strings={(l) => {
							const { label, tip, warn } = l.page.submission.decision.button.use;
							return wrote ? { label, tip, warn } : { label, tip };
						}}
						testid="use-recommendation"
						active={letter !== recommendation.letter ||
							(recommendation.decision ?? undefined) !== chosen}
						action={() => use(recommendation)}
					/>
				</Row>
			{/snippet}
		</RecommendationView>
	{/each}

	{#if offered.length === 0}
		<Feedback error text={(l) => l.page.decision.noChoices} testid="decision-none-offered" />
	{/if}
	<!-- Leaving a field saves it, so a link clicked next finds nothing waiting. -->
	<div onfocusout={() => autosave.flush()}>
		<Form>
			<Options
				strings={(l) => l.page.decision.choice}
				bind:value={chosen}
				options={[
					{ label: locale().page.decision.choice.none, value: undefined },
					...offered.map(({ id, name }) => ({ label: name, value: id }))
				]}
				onChange={choose}
				testid="decision-choice"
			/>
			{#if unusable.length > 0}
				<small data-testid="decision-unusable">
					<Text
						path={(l) => l.page.decision.unusable}
						inputs={{ names: unusable.map(({ name }) => name).join(', ') }}
					/>
				</small>
			{/if}
			{#if decision !== undefined && type !== undefined}
				{@const terms = locale().page.decision.terms}
				{@const [before, after] = (decision.due_days === null ? terms.noDays : terms.days)
					.replace('{days}', `${decision.due_days}`)
					.split('{cost}')}
				<p class="terms" data-testid="decision-terms">
					{before}<Tokens amount={type.submission_cost} />{after}
				</p>
			{/if}
			<RichTextField
				bind:text={letter}
				strings={(l) => l.page.decision.field.letter}
				under={2}
				valid={tooLong((l) => l.page.decision.field.letter.invalid)}
				testid="decision-letter-field"
			/>
			{#if part === 'recommends'}
				<RichTextField
					bind:text={note}
					strings={(l) => l.page.decision.field.note}
					under={2}
					valid={tooLong((l) => l.page.decision.field.note.invalid)}
					testid="decision-note-field"
				/>
			{/if}
			{#if decision === undefined || !goodLetter(letter)}
				<div data-testid="decision-remaining">
					<Text path={(l) => l.page.decision.remaining} />
					<ul>
						{#if decision === undefined}
							<li><Text path={(l) => l.page.decision.chooseFirst} /></li>
						{/if}
						{#if !goodLetter(letter)}
							<li><Text path={(l) => l.page.decision.writeFirst} /></li>
						{/if}
					</ul>
				</div>
			{/if}
		</Form>
	</div>
	<Row>
		<Button
			strings={(l) => l.page.decision.button.check[part]}
			active={ready && status !== 'stale'}
			testid="decision-check-open"
			action={check}
		/>
	</Row>
{/if}

<!-- Nothing to say until something has been saved. -->
{#if savedAt !== null || status !== 'saved'}
	<SaveStatus
		{status}
		savedAt={savedAt ?? ''}
		retry={() => autosave.flush()}
		reload={() => {
			leaving = true;
			location.reload();
		}}
		testid="decision"
	/>
{/if}

<style>
	.check {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
		width: 100%;
	}

	.check:focus {
		outline: none;
	}

	.note {
		padding-inline-start: var(--spacing);
		border-inline-start: var(--border-width) solid var(--border-color);
	}

	.terms {
		margin: 0;
	}

	ul {
		margin-block: var(--spacing-half) 0;
	}
</style>
