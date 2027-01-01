<script lang="ts">
	import type { ScholarID, SubmissionID } from '#data/types.js';
	import AuthorList from '#lib/components/AuthorList.svelte';
	import Button from '#lib/components/Button.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Note from '#lib/components/Note.svelte';
	import { opens } from '#lib/components/opens.js';
	import Row from '#lib/components/Row.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import SendEmail from '#lib/components/SendEmail.svelte';
	import Status from '#lib/components/Status.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import {
		getDB,
		type AuthorChange,
		type ListedAuthor,
		type SubmissionPerson
	} from '#lib/data/CRUD.js';
	import {
		authorInvitedNotice,
		authorsNotice,
		listedNotice,
		type EmailVenue,
		type Notice,
		type PaperMail,
		type PaperNames
	} from '#lib/data/paperMail.js';
	import { listChanges, listProblems } from '#lib/data/submissionDraft.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	/** Changes to who wrote a paper after it was submitted: an author's form to propose one, the
	 * request an editor is deciding, and those already settled. */
	let {
		submission,
		people,
		changes,
		charged,
		viewer,
		isAuthor,
		decides,
		open,
		nameOf,
		mail,
		venue,
		names
	}: {
		submission: SubmissionID;
		people: SubmissionPerson[];
		changes: AuthorChange[];
		/** The authors who were charged, who can't be removed */
		charged: ScholarID[];
		viewer: ScholarID;
		isAuthor: boolean;
		/** Whether the viewer edits this paper */
		decides: boolean;
		/** Whether its authors can still change */
		open: boolean;
		nameOf: (scholar: ScholarID | null) => string;
		/** What the emails about it say */
		mail: PaperMail | null;
		venue: EmailVenue;
		names: PaperNames;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();
	const text = $derived(locale().page.submission.authorChanges);

	const pending = $derived(changes.find((change) => change.status === 'proposed'));
	const settled = $derived(changes.filter((change) => change.status !== 'proposed'));

	/** The list being edited, null while the form is closed, and the list it began as. Copied when
	 * the form opens, so that a reload doesn't undo what the author has changed. */
	let editing = $state<(ListedAuthor & { payment: number })[] | null>(null);
	let started = $state<ListedAuthor[]>([]);
	let reason = $state('');
	let response = $state('');
	/** The answer about to be given, while the editor sees the emails it sends. */
	let deciding = $state<'approve' | 'decline'>();

	/** Who hears of an approved change: the paper's authors, and whoever leaves or joins them. As
	 * public._apply_authors sends them. */
	function approvalNotices(change: AuthorChange): Notice[] {
		const { added, removed } = listChanges(change.previous, change.people);
		const addressed = change.people.filter(
			({ id, email }) =>
				id !== null && change.previous.some((before) => before.id === id && before.email !== email)
		);
		const invited = [...added, ...addressed].some((person) => person.scholar === null);
		return [
			authorsNotice('AuthorChangeApproved', names),
			...(removed.some(({ id }) => !people.some((person) => person.id === id && person.disowned))
				? [authorsNotice('AuthorRemoved', names)]
				: []),
			...(added.some((person) => person.scholar !== null)
				? [listedNotice(names, nameOf(change.proposer))]
				: []),
			...(invited
				? [
						authorInvitedNotice(
							names,
							nameOf(people.find((person) => person.submitted)?.scholar ?? null)
						)
					]
				: [])
		];
	}

	const proposed = $derived(
		(editing ?? []).map(({ payment: _, id, ...person }) => ({ ...person, id: id ?? null }))
	);
	const problems = $derived(listProblems(started, proposed, reason));

	const tooLong = (limit: number) => (written: string) =>
		written.length > limit ? () => locale().page.submissionDraft.problem.length : undefined;

	function edit() {
		started = people.map(({ id, scholar, name, email, affiliation }) => ({
			id,
			scholar,
			name,
			email: email ?? '',
			affiliation
		}));
		editing = started.map((person) => ({ ...person, payment: 0 }));
		reason = '';
	}

	async function propose() {
		const sent = await handle(db().proposeAuthorChange(submission, proposed, reason), text.sent);
		if (sent !== false) editing = null;
	}

	const day = (time: string) => new Date(time).toLocaleDateString();
</script>

{#snippet author(person: ListedAuthor)}
	{#if person.scholar !== null}
		<ScholarLink id={person.scholar} />
	{:else}
		{person.name}{#if person.affiliation}, {person.affiliation}{/if}
		{#if person.email}({person.email}){/if}
	{/if}
{/snippet}

{#snippet request(change: AuthorChange)}
	{@const { added, removed } = listChanges(change.previous, change.people)}
	<p>
		{#if change.proposer === null || !change.reason}
			{text.settled.replace('{date}', day(change.created_at))}
		{:else}
			{text.proposed
				.replace('{name}', nameOf(change.proposer))
				.replace('{date}', day(change.created_at))}
		{/if}
		{#if change.status !== 'proposed'}
			<Status neutral label={(l) => l.page.submission.authorChanges.status[change.status]} />
		{/if}
	</p>
	<ol>
		{#each change.people as person, index (index)}
			<li>
				{@render author(person)}
				{#if added.includes(person)}<strong>{text.added}</strong>{/if}
			</li>
		{/each}
	</ol>
	{#if removed.length > 0}
		<p>
			{text.removed}
			{#each removed as person, index (index)}
				{#if index > 0},{' '}{/if}{@render author(person)}
			{/each}
		</p>
	{/if}
	{#if change.reason}<p class="written"><strong>{text.why}</strong> {change.reason}</p>{/if}
	{#if change.response}<p class="written"><strong>{text.answer}</strong> {change.response}</p>{/if}
{/snippet}

{#if pending && open}
	<div class="request" data-testid="author-change">
		{@render request(pending)}
		{#if decides}
			{#if pending.people.some((person) => person.scholar === viewer)}
				<Feedback text={(l) => l.page.submission.authorChanges.ownAuthorship} />
			{:else}
				<TextField
					strings={(l) => l.page.submission.authorChanges.response}
					bind:text={response}
					inline={false}
					valid={(written) =>
						written.length > 2000
							? (l) => l.page.submission.authorChanges.response.invalid ?? ''
							: undefined}
					testid="author-change-response"
				/>
				{#if deciding === undefined}
					<Row>
						<Button
							strings={opens((l) => l.page.submission.authorChanges.approve)}
							active={response.length <= 2000}
							testid="author-change-approve"
							action={() => {
								deciding = 'approve';
							}}
						/>
						<Button
							strings={opens((l) => l.page.submission.authorChanges.decline)}
							active={response.length <= 2000}
							testid="author-change-decline"
							action={() => {
								deciding = 'decline';
							}}
						/>
					</Row>
				{:else}
					{@const approving = deciding === 'approve'}
					{#if approving}<Note path={(l) => l.page.submission.authorChanges.readers} />{/if}
					<SendEmail
						notices={approving
							? approvalNotices(pending)
							: [authorsNotice('AuthorChangeDeclined', names)]}
						{mail}
						{venue}
						strings={(l) => l.page.submission.authorChanges[approving ? 'approve' : 'decline']}
						action={(messages) =>
							handle(db().decideAuthorChange(pending.id, approving, response, messages))}
						close={() => {
							deciding = undefined;
						}}
						testid="author-change-{deciding}"
					/>
				{/if}
			{/if}
		{:else if isAuthor}
			<Row>
				<em><Text path={(l) => l.page.submission.authorChanges.waiting} /></em>
				<Button
					small
					strings={(l) => l.page.submission.authorChanges.cancel}
					testid="author-change-cancel"
					action={async () => {
						await handle(db().cancelAuthorChange(pending.id));
					}}
				/>
			</Row>
		{/if}
	</div>
{:else if isAuthor && open}
	{#if editing === null}
		<Row>
			<Button
				small
				strings={(l) => l.page.submission.authorChanges.open}
				testid="change-authors"
				action={edit}
			/>
		</Row>
	{:else}
		<div class="request" data-testid="author-change-form">
			<p><Text path={(l) => l.page.submission.authorChanges.note} /></p>
			<Note path={(l) => l.page.submission.authorChanges.readers} />
			<AuthorList bind:people={editing} {viewer} fixed={charged} tooLongFor={tooLong} />
			<TextField
				strings={(l) => l.page.submission.authorChanges.reason}
				bind:text={reason}
				inline={false}
				valid={(written) =>
					written.trim() === '' || written.length > 2000
						? (l) => l.page.submission.authorChanges.reason.invalid ?? ''
						: undefined}
				testid="author-change-reason"
			/>
			{#if problems.length > 0}
				<Feedback text={(l) => l.page.submission.authorChanges.problem[problems[0]]} />
			{/if}
			<Row>
				<Button
					strings={(l) => l.page.submission.authorChanges.propose}
					active={problems.length === 0}
					testid="author-change-send"
					action={propose}
				/>
				<Button
					strings={(l) => l.page.submission.authorChanges.close}
					testid="author-change-close"
					action={() => {
						editing = null;
					}}
				/>
			</Row>
		</div>
	{/if}
{/if}

{#if settled.length > 0}
	<details data-testid="author-change-past">
		<summary>{text.past.replace('{count}', settled.length.toString())}</summary>
		{#each settled as change (change.id)}
			<div class="request">{@render request(change)}</div>
		{/each}
	</details>
{/if}

<style>
	.request {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
		width: 100%;
		box-sizing: border-box;
		padding: var(--spacing);
		border: var(--border-width) solid var(--border-color);
		border-radius: var(--roundedness);
	}

	details .request {
		margin-top: var(--spacing);
	}

	p {
		margin: 0;
	}

	ol {
		margin: 0;
	}

	.written {
		white-space: pre-line;
		overflow-wrap: anywhere;
	}

	summary {
		cursor: pointer;
	}
</style>
