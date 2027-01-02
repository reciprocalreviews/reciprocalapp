<script lang="ts">
	import { beforeNavigate, goto } from '$app/navigation';
	import type { SubmissionRow, VenueRow } from '#data/types.js';
	import Alert from '#lib/components/Alert.svelte';
	import Button from '#lib/components/Button.svelte';
	import Form from '#lib/components/Form.svelte';
	import Link from '#lib/components/Link.svelte';
	import Note from '#lib/components/Note.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import Prose from '#lib/components/Prose.svelte';
	import ReviewAnswers from '#lib/components/ReviewAnswers.svelte';
	import ReviewQuestions from '#lib/components/ReviewQuestions.svelte';
	import Row from '#lib/components/Row.svelte';
	import SaveStatus from '#lib/components/SaveStatus.svelte';
	import { Autosave, type AutosaveStatus } from '#lib/data/autosave.js';
	import { getDB } from '#lib/data/CRUD.js';
	import { isPast, showDay } from '#lib/data/invitation.js';
	import {
		answersGiven,
		reviewProblems,
		sameAnswers,
		type MyReview,
		type SubmittedReview
	} from '#lib/data/review.js';
	import { reviewerName } from '#lib/data/reviewerLabels.js';
	import { venuePath } from '#lib/data/venuePath.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { addError, handle } from '#routes/feedback.svelte.js';
	import { onDestroy, tick, untrack } from 'svelte';

	/** A reviewer writing, or revising, their review. */
	let {
		venue,
		submission,
		review,
		submitted,
		due
	}: {
		venue: VenueRow;
		submission: SubmissionRow;
		review: MyReview;
		/** As they last submitted it, if they have */
		submitted: SubmittedReview | null;
		due: string | null;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();
	const paper = $derived(`/venue/${venuePath(venue)}/submission/${submission.id}`);

	/** The form's own copy. The page's data is fetched again by any write or live change, and must
	 * not replace what is being typed. The page remounts this for a different review. */
	let answers = $state<Record<string, string>>(untrack(() => ({ ...review.draft })));
	/** The revision the next save is made from. */
	let revision = untrack(() => review.revision);
	let savedAt = $state(untrack(() => review.updated_at));
	let status = $state<AutosaveStatus>('saved');
	/** Set once leaving is deliberate, so nothing asks about unsaved words. */
	let leaving = false;
	/** Whether they are reading the whole review through before submitting it. */
	let checking = $state(false);
	let checkView = $state<HTMLElement>();

	const text = (value: Record<string, string>) => JSON.stringify(Object.entries(value).sort());

	const autosave = new Autosave<Record<string, string>>(
		async (value) => {
			const { data, error } = await db().saveReview(review.id, revision, value);
			if (error || data === undefined) return 'failed';
			if (data !== 'stale') {
				revision = data.revision;
				savedAt = data.updated_at;
				return 'saved';
			}
			// A save whose reply was lost looks stale when it is retried. If the review already
			// says this, the other save was ours.
			const { data: mine } = await db().getMyReviews(submission.id);
			const current = mine?.find(({ id }) => id === review.id);
			if (current === undefined || text(current.draft) !== text(value)) return 'stale';
			revision = current.revision;
			savedAt = current.updated_at;
			return 'saved';
		},
		(next) => (status = next)
	);

	/** The answers as last noticed, so that only a real change is saved. */
	let noticed = untrack(() => text($state.snapshot(answers)));
	$effect(() => {
		const now = $state.snapshot(answers);
		const written = text(now);
		if (written === noticed) return;
		noticed = written;
		autosave.change(now);
	});

	const given = $derived(answersGiven(review.form, answers));
	const problems = $derived(reviewProblems(review.form, answers));
	const unchanged = $derived(submitted !== null && sameAnswers(given, submitted.answers));
	const ready = $derived(problems.length === 0 && given.length > 0 && !unchanged);

	async function check() {
		await autosave.flush();
		// The line at the bottom of the page says what went wrong.
		if (status !== 'saved') return;
		checking = true;
		await tick();
		checkView?.focus();
	}

	async function submit() {
		await autosave.flush();
		if (status !== 'saved') return;
		const { data, error } = await db().submitReview(review.id, revision);
		if (error || data === undefined) {
			if (error) addError(error);
			return;
		}
		leaving = true;
		autosave.stop();
		await goto(paper);
		await handle(
			Promise.resolve({ data }),
			locale().page.review.feedback[data === 1 ? 'submitted' : 'revised']
		);
	}

	beforeNavigate(({ cancel, willUnload }) => {
		if (leaving || status === 'saved') return;
		// Closing the tab: the browser asks. Moving within the site: finish saving on the way, and
		// ask only when that has already failed.
		if (willUnload) cancel();
		else if (status === 'waiting' || status === 'saving') autosave.flush();
		else if (!confirm(locale().page.review.leave)) cancel();
	});

	onDestroy(() => {
		// Whatever is waiting still goes; the save outlives the form.
		autosave.flush();
	});
</script>

<svelte:document
	onvisibilitychange={() => {
		if (document.visibilityState === 'hidden') autosave.flush();
	}}
/>

{#if checking}
	<div class="check" tabindex="-1" bind:this={checkView} data-testid="review-check">
		<h2><Text path={(l) => l.page.review.check.header} /></h2>
		<Note path={(l) => l.page.review.check.note} />
		<ReviewAnswers
			answers={given}
			own
			separate={review.separate}
			under={2}
			testid="review-check-answers"
		/>
		<Row>
			<Button
				strings={(l) => l.page.review.button[submitted === null ? 'submit' : 'resubmit']}
				active={ready && status !== 'stale'}
				testid="review-submit"
				action={submit}
			/>
			<Button
				strings={(l) => l.page.review.button.back}
				testid="review-back"
				action={() => {
					checking = false;
				}}
			/>
		</Row>
	</div>
{:else}
	{#if submitted !== null}
		<Alert
			tone={unchanged ? 'info' : 'attention'}
			text={(l) => l.page.review[unchanged ? 'submitted' : 'changed']}
			inputs={{ date: showDay(submitted.submitted_at) }}
			testid="review-submitted"
		/>
	{/if}
	<Paragraph
		text={(l) => l.page.review[submitted === null ? 'intro' : 'revising']}
		inputs={{ title: submission.title }}
	/>
	<div>
		<Text markdown path={(l) => l.page.review.asRole} inputs={{ role: review.role_name }} />
		{#if due !== null && (submitted === null || review.outcome === 'returned')}
			<span data-testid="review-due">
				<Text
					markdown
					path={(l) => l.page.review[isPast(due) ? 'pastDue' : 'due']}
					inputs={{ date: showDay(due) }}
				/>
			</span>
		{/if}
		<span data-testid="review-seen-as">
			<Text
				markdown
				path={(l) => l.page.review.seen[review.named ? 'named' : 'label']}
				inputs={{ label: reviewerName(locale(), review) }}
			/>
			<Text
				markdown
				path={(l) => l.page.review.authors[review.named_to_authors ? 'named' : 'label']}
				inputs={{ label: reviewerName(locale(), review) }}
			/>
			<Text path={(l) => l.page.review.when[review.separate ? 'separate' : 'submitted']} />
			{#if !review.separate && venue.discussion_opens !== 'never'}
				{' '}<Text path={(l) => l.page.review.when.discuss} />
			{/if}
		</span>
		<!-- In a new tab, to read alongside. -->
		<p><Link to={paper} newTab><Text path={(l) => l.page.review.paper} /></Link></p>
	</div>
	{#if venue.reviewing_policies.trim()}
		<details data-testid="review-policies">
			<summary><Text path={(l) => l.page.review.policies} /></summary>
			<Prose text={venue.reviewing_policies} under={2} />
		</details>
	{/if}

	<!-- Leaving a field saves it, so a link clicked next finds nothing waiting. -->
	<div onfocusout={() => autosave.flush()}>
		<Form>
			<ReviewQuestions questions={review.form} bind:answers separate={review.separate} under={2} />
			{#if problems.length > 0}
				<div data-testid="review-problems">
					<Text path={(l) => l.page.review.remaining} />
					<ul>
						{#each problems as { question, problem } (question.id)}
							<li>
								<Text
									path={(l) => l.page.review.problem[problem]}
									inputs={{ question: question.prompt }}
								/>
							</li>
						{/each}
					</ul>
				</div>
			{:else if given.length === 0}
				<Note path={(l) => l.page.review.empty} />
			{:else if unchanged}
				<Note path={(l) => l.page.review.unchanged} />
			{/if}
		</Form>
	</div>
	<Row>
		<Button
			strings={(l) => l.page.review.button.check}
			active={ready && status !== 'stale'}
			testid="review-check-open"
			action={check}
		/>
	</Row>
{/if}

<SaveStatus
	{status}
	{savedAt}
	retry={() => autosave.flush()}
	reload={() => {
		leaving = true;
		location.reload();
	}}
	testid="review"
/>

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

	ul {
		margin-block-start: var(--spacing-half);
	}
</style>
