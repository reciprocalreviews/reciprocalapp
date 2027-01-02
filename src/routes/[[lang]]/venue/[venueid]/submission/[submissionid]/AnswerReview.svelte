<script lang="ts">
	import Alert from '#lib/components/Alert.svelte';
	import Button from '#lib/components/Button.svelte';
	import DateField from '#lib/components/DateField.svelte';
	import Radio from '#lib/components/Radio.svelte';
	import ReviewAnswers from '#lib/components/ReviewAnswers.svelte';
	import ReviewOutcome from '#lib/components/ReviewOutcome.svelte';
	import RichTextField from '#lib/components/RichTextField.svelte';
	import Row from '#lib/components/Row.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import SendEmail from '#lib/components/SendEmail.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { dayIn, endOfDay, showDay, validDueDay } from '#lib/data/invitation.js';
	import {
		paidNotice,
		returnedReviewNotice,
		withheldReviewNotice,
		type EmailVenue,
		type PaperMail,
		type PaperNames,
		type PaperWork,
		type Payment
	} from '#lib/data/paperMail.js';
	import { goodReviewMessage, type ReviewVersion, type SubmittedReview } from '#lib/data/review.js';
	import Text from '#lib/locales/Text.svelte';
	import type LocaleText from '#lib/locales/Locale.js';
	import type { ButtonText, ConfirmButtonText } from '#lib/locales/Locale.js';
	import { addError, handle } from '#routes/feedback.svelte.js';

	/** Where whoever answers for a reviewer's role accepts their review, asks for improvements, or
	 * withholds it from the paper's authors. */
	let {
		review,
		owed,
		pays,
		open,
		decided,
		withdrawn,
		mail,
		venue,
		names,
		work
	}: {
		review: SubmittedReview;
		/** What its writer is paid, unless they already were */
		owed: Payment | undefined;
		/** Whether the venue pays its reviewers */
		pays: boolean;
		/** Whether the paper is still being reviewed */
		open: boolean;
		/** Whether its authors have been sent it with a decision, so that all that is left is to accept
		 * one that is waiting, which pays for it */
		decided: boolean;
		/** Whether its authors withdrew it, so that nobody is asked to improve a review */
		withdrawn: boolean;
		/** What the emails about it say */
		mail: PaperMail | null;
		venue: EmailVenue;
		names: PaperNames;
		work: PaperWork;
	} = $props();

	const db = getDB();

	/** What is being written, kept through any reload of the page's data. */
	let doing = $state<'accept' | 'return' | 'withhold'>();
	let message = $state('');
	let due = $state('');
	/** Whether a withheld review is paid for. A string, for its radio buttons; asked, not assumed. */
	let pay = $state('');
	const asksPay = $derived(pays && owed !== undefined);

	function start(what: NonNullable<typeof doing>) {
		message = '';
		due = dayIn(7);
		pay = '';
		doing = what;
	}
	const stop = () => (doing = undefined);

	const accepting = (l: LocaleText) =>
		asksPay ? l.page.submission.reviews.acceptAndPay : l.page.submission.reviews.accept;
	/** A button that opens a form, which does its asking. */
	const opens =
		(strings: (l: LocaleText) => ConfirmButtonText) =>
		(l: LocaleText): ButtonText => {
			const { label, tip } = strings(l);
			return { label, tip };
		};

	const invalid = (field: 'message' | 'reason') => (text: string) =>
		goodReviewMessage(text)
			? undefined
			: (l: LocaleText) => l.page.submission.reviews[field].invalid;

	let versions = $state<ReviewVersion[]>();
	async function showHistory() {
		const { data, error } = await db().getReviewHistory(review.id);
		if (error) return addError(error);
		versions = data ?? [];
	}
	/** Everything but what is already shown above: the latest version, and the answer that stands. */
	const earlier = $derived(
		(versions ?? []).map((version) => ({
			...version,
			latest: version.version === review.version,
			decisions: version.decisions.filter((d) => d.decided_at !== review.decided_at)
		}))
	);
</script>

{#if review.conflicted}
	<Alert
		tone="attention"
		text={(l) => l.page.submission.reviews.conflicted}
		testid="review-conflicted"
	/>
{/if}

{#if open}
	{#if doing === 'accept' && owed !== undefined}
		<SendEmail
			notices={paidNotice(work, [owed])}
			{mail}
			{venue}
			strings={accepting}
			action={(messages) => handle(db().acceptReview(review.id, review.version, messages))}
			close={stop}
			testid="accept-review"
		/>
	{:else if doing === 'return'}
		<SendEmail
			notices={validDueDay(due) ? [returnedReviewNotice(names, endOfDay(due))] : []}
			{mail}
			{venue}
			strings={(l) => l.page.submission.reviews.return}
			ready={goodReviewMessage(message) && validDueDay(due)}
			action={(messages) =>
				handle(db().returnReview(review.id, review.version, message, endOfDay(due), messages))}
			close={stop}
			testid="return-review"
		>
			<RichTextField
				bind:text={message}
				strings={(l) => l.page.submission.reviews.message}
				under={3}
				valid={invalid('message')}
				testid="return-review-message"
			/>
			<DateField
				bind:day={due}
				strings={(l) => l.page.submission.reviews.due}
				valid={validDueDay}
				min={dayIn(1)}
				max={dayIn(365)}
				testid="return-review-due"
			/>
		</SendEmail>
	{:else if doing === 'withhold'}
		<SendEmail
			notices={asksPay && pay === ''
				? []
				: [
						withheldReviewNotice(
							names,
							review.conflicted ? '' : review.id,
							!pays ? null : owed === undefined ? 'already' : pay === 'yes' ? owed.amount : 'unpaid'
						)
					]}
			{mail}
			{venue}
			strings={(l) => l.page.submission.reviews.withhold}
			ready={goodReviewMessage(message) && (!asksPay || pay !== '')}
			action={(messages) =>
				handle(
					db().withholdReview(
						review.id,
						review.version,
						message,
						asksPay ? pay === 'yes' : null,
						messages
					)
				)}
			close={stop}
			testid="withhold-review"
		>
			<RichTextField
				bind:text={message}
				strings={(l) => l.page.submission.reviews.reason}
				under={3}
				valid={invalid('reason')}
				testid="withhold-review-reason"
			/>
			{#if asksPay}
				<fieldset data-testid="withhold-review-pay">
					<legend><Text path={(l) => l.page.submission.reviews.payQuestion} /></legend>
					<Radio
						bind:group={pay}
						value="yes"
						label={(l) =>
							l.page.submission.reviews.payYes.replace('{amount}', `${owed?.amount ?? 0}`)}
						testid="withhold-pay"
					/>
					<Radio
						bind:group={pay}
						value="no"
						label={(l) => l.page.submission.reviews.payNo}
						testid="withhold-no-pay"
					/>
				</fieldset>
			{/if}
		</SendEmail>
	{:else}
		<Row>
			{#if decided ? review.outcome === null : review.outcome !== 'accepted'}
				<Button
					strings={owed === undefined ? accepting : opens(accepting)}
					testid="accept-review"
					action={async () => {
						if (owed !== undefined) start('accept');
						else await handle(db().acceptReview(review.id, review.version));
					}}
				/>
			{/if}
			{#if !decided && !withdrawn && review.outcome === null && owed !== undefined && !review.conflicted}
				<Button
					strings={opens((l) => l.page.submission.reviews.return)}
					testid="return-review"
					action={() => start('return')}
				/>
			{/if}
			{#if !decided && review.outcome !== 'withheld'}
				<Button
					strings={opens((l) => l.page.submission.reviews.withhold)}
					testid="withhold-review"
					action={() => start('withhold')}
				/>
			{/if}
		</Row>
	{/if}
{/if}

{#if versions !== undefined}
	<div class="history" data-testid="review-history">
		{#each earlier as { version, submitted_at, answers, decisions, latest } (version)}
			{#if !latest || decisions.length > 0}
				<section>
					<h4>
						<Text
							path={(l) => l.page.submission.reviews.version}
							inputs={{ version: version.toString(), date: showDay(submitted_at) }}
						/>
					</h4>
					{#each decisions as decision, index (index)}
						<div>
							<ReviewOutcome {...decision} submitted_at={null} own={false} {pays} under={4} />
							{#if decision.decider !== null}<small>
									<ScholarLink id={decision.decider} />
								</small>{/if}
						</div>
					{/each}
					{#if !latest}
						<ReviewAnswers {answers} own={false} under={4} testid="earlier-review-answers" />
					{/if}
				</section>
			{/if}
		{/each}
		<Row>
			<Button
				small
				strings={(l) => l.page.submission.reviews.hideHistory}
				testid="review-history-close"
				action={() => (versions = undefined)}
			/>
		</Row>
	</div>
{:else if review.version > 1}
	<Row>
		<Button
			small
			background={false}
			strings={(l) => l.page.submission.reviews.history}
			testid="review-history-open"
			action={showHistory}
		/>
	</Row>
{/if}

<style>
	fieldset {
		display: flex;
		flex-wrap: wrap;
		gap: var(--spacing);
		align-items: baseline;
		margin: 0;
		padding: 0;
		border: none;
	}

	legend {
		margin-block-end: var(--spacing-half);
	}

	.history,
	section {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
	}

	.history {
		padding-inline-start: var(--spacing);
		border-inline-start: var(--border-width) solid var(--border-color);
	}

	h4 {
		margin: 0;
	}
</style>
