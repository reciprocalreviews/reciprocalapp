<script lang="ts">
	import type {
		AttentionRow,
		CurrencyRow,
		ExchangeTask,
		PendingInvitation,
		ScholarID,
		TransactionRow
	} from '#data/types.js';
	import type {
		AssignmentAwaitingCompensation,
		AssignmentForApproval,
		ScholarTask
	} from '#lib/data/SupabaseCRUD.svelte.js';
	import Button from '#lib/components/Button.svelte';
	import CurrencyLink from '#lib/components/CurrencyLink.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import { EmptyLabel, TaskLabel } from '#lib/components/Labels.js';
	import Link from '#lib/components/Link.svelte';
	import Subheader from '#lib/components/Subheader.svelte';
	import SubmissionLink from '#lib/components/SubmissionLink.svelte';
	import Table from '#lib/components/Table.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import VenueLink from '#lib/components/VenueLink.svelte';
	import { describeNeed, needsByPaper } from '#lib/data/attention.js';
	import { getDB } from '#lib/data/CRUD.js';
	import { showDay } from '#lib/data/invitation.js';
	import { venuePath } from '#lib/data/venuePath.js';
	import { goto } from '$app/navigation';
	import Text from '#lib/locales/Text.svelte';
	import { getAuth } from '#routes/Auth.svelte.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	let {
		commitments,
		pending,
		outgoingPending,
		exchangeTasks,
		minting,
		scholar,
		tasks,
		attention,
		invitations,
		approvals,
		compensating
	}: {
		commitments: {
			id: string;
			invited: boolean;
			name: string;
			venue: string;
			venueid: string;
			venueSlug: string | null;
		}[];
		minting: CurrencyRow[] | null;
		pending: TransactionRow[] | null;
		outgoingPending: TransactionRow[] | null;
		/** Exchange proposals waiting on this minter's approval (#34). */
		exchangeTasks: ExchangeTask[];
		scholar: ScholarID;
		tasks: ScholarTask[] | null;
		/** What papers reviewed here need from them, as an editor or whoever assigns a role */
		attention: AttentionRow[];
		/** Papers they have been invited to review, soonest answer wanted first. */
		invitations: PendingInvitation[];
		approvals: AssignmentForApproval[] | null;
		compensating: AssignmentAwaitingCompensation[] | null;
	} = $props();

	const db = getDB();
	const auth = getAuth();
	const locale = getLocaleContext();

	let userid = $derived(auth().getUserID());

	const invitedCommitments = $derived(commitments.filter((c) => c.invited));
</script>

<Subheader icon={TaskLabel} text={(l) => l.page.scholar.header.tasks}></Subheader>

{#if invitedCommitments.length === 0 && invitations.length === 0 && attention.length === 0 && (pending === null || pending.length === 0) && (outgoingPending === null || outgoingPending.length === 0) && exchangeTasks.length === 0 && (tasks === null || tasks.length === 0) && (approvals === null || approvals.length === 0) && (compensating === null || compensating.length === 0)}
	<Feedback text={(l) => l.page.scholar.feedback.noTasks}></Feedback>
{:else}
	<Tip><Text path={(l) => l.view.tasks.tip.tasks} /></Tip>

	<Table>
		{#snippet header()}
			<th>{locale().view.tasks.headers.kind}</th>
			<th>{locale().view.tasks.headers.task}</th>
		{/snippet}
		<!-- Show pending invitations -->
		{#each invitedCommitments as invite, index}
			<tr data-testid="invitation-{index}">
				<td>{locale().view.tasks.cell.kind.invitation}</td>
				<td>
					<strong>{invite.name ?? EmptyLabel}</strong>
					<VenueLink id={invite.venueid} name={invite.venue} slug={invite.venueSlug} />
					<Button
						testid="invitation-accept-{index}"
						strings={(l) => l.view.tasks.button.accept}
						action={() =>
							// Accepting asks what joining asks, which needs the role and the venue's
							// wording; the venue page has both, so accepting happens there.
							goto(`/venue/${venuePath({ id: invite.venueid, slug: invite.venueSlug })}#roles`)}
					/>
					<Button
						testid="invitation-decline-{index}"
						strings={(l) => l.view.tasks.button.decline}
						action={() => handle(db().acceptRoleInvite(scholar, invite.id, 'declined'))}
					/>
				</td>
			</tr>
		{/each}

		<!-- Papers they are invited to review, answered on a page that shows the abstract. -->
		{#each invitations as invitation (invitation.id)}
			<tr data-testid="review-invitation">
				<td>{locale().view.tasks.cell.kind.reviewInvitation}</td>
				<td>
					<Link to="/invitation/{invitation.id}">{invitation.title}</Link>
					<Text
						path={(l) => l.view.tasks.cell.answerBy}
						inputs={{ date: showDay(invitation.reply_by) }}
					/>
				</td>
			</tr>
		{/each}

		<!-- Show pending transactions -->
		{#each minting ?? [] as currency, index}
			{@const pendingForCurrency = pending?.filter((t) => t.currency === currency.id) ?? []}
			{#if pendingForCurrency.length > 0}
				<tr data-testid="transaction-{index}">
					<td>{locale().view.tasks.cell.kind.transaction}</td>
					<td>
						{pendingForCurrency.length}
						<CurrencyLink {currency} transactions />
						{locale().view.tasks.cell.pendingTransactionsAfter}
					</td>
				</tr>
			{/if}
		{/each}

		<!-- Exchange proposals a minter has yet to decide. -->
		{#each exchangeTasks as task, index (task.exchange.id)}
			<tr data-testid="exchange-{index}">
				<td>
					{task.exchange.kind === 'merger'
						? locale().view.tasks.cell.kind.merger
						: locale().view.tasks.cell.kind.exchange}
				</td>
				<td>
					<Link to="/currency/{task.currency}/exchange#proposals">
						<Text
							path={(l) =>
								task.exchange.kind === 'merger'
									? l.page.currencyExchange.merger
									: l.page.currencyExchange.rate}
							inputs={{
								from: task.exchange.amount_from.toString(),
								fromName: task.fromName,
								to: task.exchange.amount_to.toString(),
								toName: task.toName
							}}
						/>
					</Link>
					{locale().view.tasks.cell.exchangeAfter}
				</td>
			</tr>
		{/each}

		<!-- Papers reviewed here that are waiting on them, a row for each with everything it needs. -->
		{#each needsByPaper(attention) as [submission, needs] (submission)}
			<tr data-testid="attention">
				<!-- Messages alone are for the viewer to read, and not the paper's to wait on. -->
				<td>
					{locale().view.tasks.cell.kind[
						needs.every(({ need }) => need === 'unread') ? 'messages' : 'attention'
					]}
				</td>
				<td>
					<SubmissionLink
						submission={{ id: submission, title: needs[0].title, venue: needs[0].venue }}
					/>
					{#each needs as need, index (index)}{index > 0
							? '; '
							: ''}{#if need.need === 'unread'}<Link
								to="/venue/{need.venue}/submission/{submission}/messages"
								testid="unread-messages"
							>
								{describeNeed(need, locale())}
							</Link>{:else}{describeNeed(need, locale())}{/if}{/each}
				</td>
			</tr>
		{/each}

		<!-- Show outstanding work. The Kind cell is the venue's own role name rather than a
		     fixed "Review" label: a venue's roles are whatever it says they are, and the row
		     that read "Review" for a venue's editor on every paper it had ever received is
		     the bug this replaces. An editor's seat appears only when the submission is
		     waiting on the editor, which is what the hint says. -->
		{#each tasks ?? [] as task, index}
			<tr data-testid="task-{index}">
				<td>{task.role_name}</td>
				<td>
					<SubmissionLink
						submission={{ id: task.submission, title: task.title, venue: task.venue }}
					/>
					{#if task.state === 'unstaffed'}
						<Text path={(l) => l.view.tasks.cell.editor.unstaffed} />
					{:else if task.state === 'ready'}
						<Text path={(l) => l.view.tasks.cell.editor.ready} />
					{/if}
				</td>
			</tr>
		{/each}

		<!-- Show outgoing transactions awaiting approval -->
		{#each outgoingPending ?? [] as transaction, index}
			<tr data-testid="outgoing-transaction-{index}">
				<td>{locale().view.tasks.cell.kind.outgoingTransaction}</td>
				<td>
					<Link to="/scholar/{scholar}/transactions">{transaction.purpose}</Link>
					{#if userid !== null && transaction.to_scholar !== userid}
						<Button
							strings={(l) => l.view.transactions.button.approve}
							action={() => handle(db().approveTransaction(userid!, transaction.id))}
						/>
					{/if}
				</td>
			</tr>
		{/each}

		<!-- Show pending assignments -->
		{#each approvals ?? [] as approval, index}
			<tr data-testid="assignment-{index}">
				<td>{locale().view.tasks.cell.kind.pendingAssignment}</td>
				<td>
					<SubmissionLink submission={approval.submissions} />
				</td>
			</tr>
		{/each}

		<!-- Show completed work awaiting this approver's compensation decision -->
		{#each compensating ?? [] as assignment, index}
			<tr data-testid="compensation-{index}">
				<td>{locale().view.tasks.cell.kind.pendingCompensation}</td>
				<td>
					<SubmissionLink submission={assignment.submissions} />
				</td>
			</tr>
		{/each}
	</Table>
{/if}
