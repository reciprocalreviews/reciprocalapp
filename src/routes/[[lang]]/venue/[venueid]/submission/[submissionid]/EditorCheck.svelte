<script lang="ts">
	import type { CheckItemRow, DeskRejectRefund, PaperCheck, SubmissionRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import EmailNotice from '#lib/components/EmailNotice.svelte';
	import Options from '#lib/components/Options.svelte';
	import RichTextField from '#lib/components/RichTextField.svelte';
	import Row from '#lib/components/Row.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import { getDB, type RejectionShare } from '#lib/data/CRUD.js';
	import {
		authorsNotice,
		changedMessages,
		messagesReady,
		type EmailMessages,
		type EmailVenue,
		type PaperMail,
		type PaperNames
	} from '#lib/data/paperMail.js';
	import { DESK_REJECT_REFUNDS, returnedTo } from '#lib/data/rejection.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { invalidateAll } from '$app/navigation';
	import { addError, addFeedback, handle } from '#routes/feedback.svelte.js';
	import { tick } from 'svelte';

	/** Where a paper's editor checks it, passes it, or returns or rejects it with a letter to its authors. */
	let {
		submission,
		check,
		items,
		refund,
		template,
		returnable,
		invited,
		mail,
		venue,
		names
	}: {
		submission: Pick<SubmissionRow, 'id' | 'stage'>;
		check: PaperCheck;
		items: CheckItemRow[];
		/** What the venue returns to authors of a paper it rejects without review. */
		refund: DeskRejectRefund;
		/** What the venue starts the letter rejecting one from. */
		template: string;
		/** Whether it can still go back or be rejected: nobody below its editor is assigned. */
		returnable: boolean;
		/** How many people haven't answered an invitation, which returning or rejecting it cancels. */
		invited: number;
		/** What the emails about it say */
		mail: PaperMail | null;
		venue: EmailVenue;
		names: PaperNames;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();

	const ticked = $derived(check.ticked ?? []);
	const complete = $derived(items.every((item) => ticked.includes(item.id)));

	/** The letter being written, kept through any reload of the page's data, and what it does. */
	let letter = $state<string>();
	let purpose = $state<'return' | 'reject'>('return');
	/** The email that says there is a letter, if it was changed. */
	let messages = $state<EmailMessages>({});
	const changed = $derived(mail === null ? {} : changedMessages(mail, messages));

	/** Who gets what if the paper is rejected, loaded when the editor starts to, and what the
	 * editor chose in place of the venue's refund. */
	let shares = $state<RejectionShare[]>([]);
	let chosen = $state<DeskRejectRefund>();
	const payback = $derived(chosen ?? refund);
	const payers = $derived(shares.filter((share) => !share.is_editor));
	const editors = $derived(shares.filter((share) => share.is_editor));

	async function write(what: 'return' | 'reject') {
		if (what === 'reject') {
			const { data, error } = await db().getRejectionShares(submission.id);
			if (error) return addError(error);
			shares = data ?? [];
			chosen = undefined;
		}
		purpose = what;
		messages = {};
		letter = what === 'reject' ? template : '';
		await tick();
		field?.focus();
	}

	/** Send the letter. On failure it stays, to try again. */
	async function send() {
		if (letter === undefined) return;
		if (purpose === 'return') {
			if (
				await handle(
					db().returnSubmission(submission.id, letter, changed),
					locale().page.submission.check.sent
				)
			)
				letter = undefined;
			return;
		}
		// Not through handle(): it says who was emailed in place of what became of the tokens.
		const { data, error } = await db().rejectSubmission(submission.id, letter, payback, changed);
		if (error) return addError(error);
		letter = undefined;
		if (data) {
			const text = locale().page.submission.check;
			addFeedback(text.rejected[data.tokens], 'success');
			if (data.unpaid) addFeedback(text.rejectedUnpaid, 'warning');
		}
		await invalidateAll();
	}

	/** Whether closing it would lose anything the editor wrote. */
	const written = $derived(
		letter !== undefined && letter.trim() !== '' && !(purpose === 'reject' && letter === template)
	);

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

	{#if letter !== undefined && (purpose === 'reject' || submission.stage !== 'returned')}
		<RichTextField
			bind:this={field}
			bind:text={letter}
			strings={(l) => l.page.submission.check[purpose === 'reject' ? 'rejectLetter' : 'letter']}
			under={3}
			valid={(text) =>
				goodLetter(text) ? undefined : (l) => l.page.submission.check.letter.invalid}
			testid="{purpose}-letter"
		/>
		<EmailNotice
			notices={[authorsNotice(purpose === 'return' ? 'PaperReturned' : 'PaperRejected', names)]}
			{mail}
			{venue}
			bind:messages
		/>
		{#if invited > 0}
			<p data-testid="check-cancels">
				<Text
					path={(l) => l.page.submission.check.cancels}
					inputs={{ count: invited.toString() }}
				/>
			</p>
		{/if}
		{#if purpose === 'reject'}
			{#if payers.length > 0}
				<Options
					strings={(l) => l.page.submission.check.refund}
					options={DESK_REJECT_REFUNDS.map((value) => ({
						value,
						label: locale().view.checkItems.refund.option[value]
					}))}
					value={payback}
					onChange={(value) => {
						chosen = DESK_REJECT_REFUNDS.find((choice) => choice === value);
					}}
					testid="reject-refund"
				/>
			{/if}
			<div data-testid="reject-shares">
				<p>
					<Text
						path={(l) =>
							payers.length > 0
								? l.page.submission.check.shares
								: l.page.submission.check.noneHavePaid}
					/>
				</p>
				<ul class="shares">
					{#each payers as share, index (index)}
						<li>
							{#if share.scholar}<ScholarLink id={share.scholar} />{:else}<Text
									path={(l) => l.page.submission.check.anAuthor}
								/>{/if}
							{locale()
								.page.submission.check.getsBack.replace('{back}', `${returnedTo(share, payback)}`)
								.replace('{paid}', `${share.amount}`)}
						</li>
					{/each}
					{#each editors as share, index (index)}
						<li>
							{#if share.scholar}<ScholarLink id={share.scholar} />{/if}
							{share.amount === null
								? locale().page.submission.check.payUnset
								: locale().page.submission.check.isPaid.replace('{amount}', `${share.amount}`)}
						</li>
					{/each}
				</ul>
			</div>
		{/if}
		<Row>
			<Button
				strings={(l) => l.page.submission.check[purpose === 'reject' ? 'rejectSend' : 'send']}
				active={returnable &&
					goodLetter(letter) &&
					messagesReady(messages) &&
					(purpose === 'return' || editors.every((share) => share.amount !== null))}
				testid="{purpose}-send"
				action={send}
			/>
			<Button
				strings={(l) => (written ? l.page.submission.check.discard : l.page.submission.check.close)}
				background={written}
				testid="{purpose}-cancel"
				action={() => {
					letter = undefined;
				}}
			/>
		</Row>
	{:else}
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
				{#if submission.stage !== 'returned'}
					<Button
						strings={(l) => l.page.submission.check.return}
						testid="return-paper"
						action={() => write('return')}
					/>
				{/if}
				<Button
					strings={(l) => l.page.submission.check.reject}
					testid="reject-paper"
					action={() => write('reject')}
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

	.shares {
		margin-block-start: var(--spacing-half);
	}
</style>
