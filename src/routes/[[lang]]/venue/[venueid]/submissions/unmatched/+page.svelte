<script lang="ts">
	import type { RoleRow, UnmatchedAssignmentRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Note from '#lib/components/Note.svelte';
	import Page from '#lib/components/Page.svelte';
	import { venueBarName } from '#lib/data/venueBarLinks.js';
	import Row from '#lib/components/Row.svelte';
	import Table from '#lib/components/Table.svelte';
	import VolunteerPicker from '#lib/components/VolunteerPicker.svelte';
	import { getDB, type MatchAssignmentsResult, type Result } from '#lib/data/CRUD.js';
	import AddAndMatch from './AddAndMatch.svelte';
	import { matchPersonName, volunteersFor, type Volunteer } from '#lib/data/matchPersonName.js';
	import Text from '#lib/locales/Text.svelte';
	import { addFeedback, handle } from '#routes/feedback.svelte.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { getAuth } from '#routes/Auth.svelte.js';
	import { type PageData } from './$types';

	/** Assignments an import could not match to a scholar, grouped by the name and role the
	 * file gave them, so all of one person's assignments are matched at once. Matching is
	 * by hand on purpose: a name is not an identity, and the wrong person in an editor role
	 * can approve and pay for work on the paper. Each viewer sees only the rows they could
	 * approve, which RLS decides. */
	let { data }: { data: PageData } = $props();
	const { venue, staffable, unmatched, roles, commitments } = $derived(data);

	const db = getDB();
	const locale = getLocaleContext();

	type Group = { key: string; name: string; role: RoleRow; rows: UnmatchedAssignmentRow[] };

	const groups = $derived.by(() => {
		const byKey = new Map<string, Group>();
		for (const row of unmatched ?? []) {
			const role = roles.find((r) => r.id === row.role);
			if (role === undefined) continue;
			const key = `${row.role}\u0000${row.name}`;
			const group = byKey.get(key) ?? { key, name: row.name, role, rows: [] };
			group.rows.push(row);
			byKey.set(key, group);
		}
		return [...byKey.values()].sort(
			(a, b) => a.role.priority - b.role.priority || a.name.localeCompare(b.name)
		);
	});

	/** Who may be matched in each role: its accepted, active volunteers, the rule the
	 * database enforces. Built once per role rather than per row, since a large venue's
	 * role can have thousands of them. */
	const volunteersByRole = $derived(
		new Map(roles.map((role) => [role.id, volunteersFor(commitments, role.id)]))
	);
	function candidatesFor(role: RoleRow): Volunteer[] {
		return volunteersByRole.get(role.id) ?? [];
	}

	/** The viewer's pick per group, defaulting to a confident name match. */
	let choices = $state<Record<string, string | undefined>>({});
	function choiceFor(group: Group): string | undefined {
		if (group.key in choices) return choices[group.key];
		const match = matchPersonName(group.name, candidatesFor(group.role));
		return match.status === 'resolved' ? match.id : undefined;
	}

	const auth = getAuth();

	async function match(group: Group, scholar: string) {
		if (venue === null) return;
		const who = candidatesFor(group.role).find((c) => c.id === scholar)?.name ?? group.name;
		await report(
			db().matchAssignments(venue.id, group.name, group.role.id, scholar, auth().getUserID()),
			who
		);
	}

	/** Seat someone not yet in the role, whom the viewer has confirmed agreed, and match them. */
	async function addAndMatch(group: Group, scholar: { id: string; name: string | null }) {
		if (venue === null) return;
		await report(
			db().addToRoleAndMatch(venue.id, group.name, group.role.id, scholar.id, auth().getUserID()),
			scholar.name ?? group.name
		);
	}

	async function report(request: Promise<Result<MatchAssignmentsResult>>, who: string) {
		const result = await handle(request);
		if (typeof result !== 'object') return;
		const text = locale().page.unmatched.feedback;
		const matched = (result.matched.length === 1 ? text.matchedOne : text.matchedMany)
			.replaceAll('{name}', who)
			.replaceAll('{count}', result.matched.length.toString());
		addFeedback(
			result.skipped > 0
				? `${matched} ${text.skipped.replaceAll('{skipped}', result.skipped.toString())}`
				: matched,
			'success'
		);
	}

	async function dismiss(group: Group) {
		for (const row of group.rows) await handle(db().dismissUnmatchedAssignment(row.id));
	}
</script>

<Page title={(l) => l.page.unmatched.title} context={venue ? venueBarName(venue) : undefined}>
	<Note path={(l) => l.page.unmatched.note} />
	{#if groups.length === 0}
		<Feedback testid="unmatched-empty" text={(l) => l.page.unmatched.empty} />
	{:else}
		<Table full>
			{#snippet header()}
				<th><Text path={(l) => l.page.unmatched.headers.name} /></th>
				<th><Text path={(l) => l.page.unmatched.headers.role} /></th>
				<th><Text path={(l) => l.page.unmatched.headers.count} /></th>
				<th class="cell"><Text path={(l) => l.page.unmatched.headers.scholar} /></th>
			{/snippet}
			{#each groups as group, index (group.key)}
				{@const candidates = candidatesFor(group.role)}
				{@const chosen = choiceFor(group)}
				<tr class="group" data-testid="unmatched-{index}">
					<td class="name">{group.name}</td>
					<td class="name">{group.role.name}</td>
					<td>{group.rows.length}</td>
					<td class="cell">
						<div class="match">
							{#if candidates.length === 0}
								<Feedback
									text={(l) => l.page.unmatched.noCandidates.replaceAll('{role}', group.role.name)}
								/>
							{:else}
								<VolunteerPicker
									testid="unmatched-{index}-scholar"
									name={group.name}
									role={group.role.name}
									{candidates}
									{chosen}
									choose={(id) => (choices[group.key] = id)}
									clear={() => (choices[group.key] = undefined)}
								/>
							{/if}
							<Row>
								{#if candidates.length > 0}
									<Button
										testid="unmatched-{index}-match"
										strings={(l) => l.page.unmatched.button.match}
										active={chosen !== undefined}
										action={() => (chosen === undefined ? undefined : match(group, chosen))}
									/>
								{/if}
								<Button
									testid="unmatched-{index}-dismiss"
									strings={(l) => l.page.unmatched.button.dismiss}
									action={() => dismiss(group)}
								/>
							</Row>
							{#if venue && staffable.includes(group.role.id)}
								<AddAndMatch
									testid="unmatched-{index}-add"
									venue={venue.id}
									name={group.name}
									role={group.role}
									exclude={new Set(candidates.map((c) => c.id))}
									add={(scholar) => addAndMatch(group, scholar)}
								/>
							{/if}
						</div>
					</td>
				</tr>
			{/each}
		</Table>
	{/if}
</Page>

<style>
	/* A name or a role wrapping onto two lines reads as two different people. */
	.name {
		white-space: nowrap;
	}

	.match {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
	}

	/* On a phone the four columns do not fit, and the table scrolled the one that
	   matters off-screen. The matching cell moves under the name instead. */
	@media (max-width: 40rem) {
		:global(table:has(.group)),
		:global(tbody:has(.group)) {
			display: block;
		}

		/* The headings only label columns, and there are no columns here; each row
		   says its role, and its count reads as the number of submissions beside it. */
		:global(thead:has(th.cell)) {
			display: none;
		}

		.group {
			display: grid;
			grid-template-columns: 1fr auto auto;
		}

		.group .cell {
			grid-column: 1 / -1;
		}
	}
</style>
