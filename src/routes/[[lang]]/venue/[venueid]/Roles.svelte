<script lang="ts">
	import type {
		CompensationRow,
		RoleID,
		RoleRow,
		ScholarID,
		SubmissionType,
		VenueRow,
		VolunteerRow
	} from '#data/types.js';
	import { venuePath } from '#lib/data/venuePath.js';
	import Button from '#lib/components/Button.svelte';
	import Card from '#lib/components/Card.svelte';
	import Cards from '#lib/components/Cards.svelte';
	import EditableText from '#lib/components/EditableText.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import { DeleteLabel, ScholarLabel } from '#lib/components/Labels.js';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import Slider from '#lib/components/Slider.svelte';
	import Table from '#lib/components/Table.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import Tokens from '#lib/components/Tokens.svelte';
	import VenueSend from '#lib/components/VenueSend.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import canStaffRole from '#lib/data/canStaffRole.js';
	import { roleNotice } from '#lib/data/venueMail.js';
	import { isntEmpty } from '#lib/validation.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';
	import AdminsCard from './AdminsCard.svelte';
	import CallForVolunteers from './CallForVolunteers.svelte';
	import RoleInvite from './RoleInvite.svelte';
	import RoleSettings from './RoleSettings.svelte';
	import VolunteerStatus from './VolunteerStatus.svelte';

	let {
		venue,
		roles,
		volunteers,
		volunteerCounts = null,
		scholar,
		isAdmin,
		canInvite = undefined,
		compensation,
		types,
		startCollapsed = false,
		myActive = undefined
	}: {
		venue: VenueRow;
		scholar: ScholarID | undefined;
		roles: RoleRow[] | null;
		volunteers: VolunteerRow[] | null;
		/** How many volunteers each role really has. `volunteers` above is filtered by
		 * each role's volunteer_visibility, so its length is what THIS viewer may see
		 * rather than what is there; every number the cards show comes from here instead.
		 * Null falls back to counting the visible rows, which is right for the settings
		 * page, where the viewer is a venue admin and sees them all. */
		volunteerCounts?: { role: RoleID; volunteer_count: number }[] | null;
		isAdmin: boolean;
		/** Whether the viewer is a venue admin for the purpose of inviting, which lets them
		 * invite to every role. Separate from `isAdmin` because the venue page shows the role
		 * cards read-only — no reordering, no compensation editing, no role settings — but an
		 * admin already looking at the venue should not have to find the roles step of venue
		 * settings to add a person. Defaults to `isAdmin`, so settings, which passes only
		 * that, is unchanged. Holders of the top role and of a role's approving role may
		 * invite too; `mayStaff` below adds them per role. */
		canInvite?: boolean | undefined;
		types: SubmissionType[] | null;
		compensation: CompensationRow[] | null;
		/** When true, per-role cards start collapsed regardless of viewer role.
		 * Pending-invite cards still auto-expand so invitees see them. */
		startCollapsed?: boolean;
		/** The viewer's own active assignments per role, so a volunteer sees the count
		 * editors see beside their cap. Omitted where no volunteer status is shown. */
		myActive?: Record<RoleID, number> | undefined;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();

	// Payment-free venues have no token compensation, so hide the compensation table.
	let showPayment = $derived(!venue.payment_free);

	let mayInvite = $derived(canInvite ?? isAdmin);

	/** Whether the viewer may put people in this role, by invitation or directly. See
	 * canStaffRole; create_volunteer re-derives it, so this only decides what is offered. */
	function mayStaff(role: RoleRow): boolean {
		return canStaffRole(role, roles ?? [], scholar, mayInvite, volunteers ?? []);
	}

	/** Whether the viewer may ask a role's volunteers to volunteer: the venue's admins, and the
	 * holders of its priority-0 role — the same union that vets thank-you notes, and the one
	 * `emailEditorsOf` already computes server-side.
	 *
	 * `accepted` but not `active`, matching public.isPriorityZero: this is a question about
	 * authority, and an editor who has paused their own volunteering is still the venue's
	 * editor. (The recipient query filters `active`, because that is a question about mail.)
	 *
	 * An affordance, not authorization — queue_call_for_volunteers re-derives all of this and
	 * refuses anyone else. */
	let maySolicit = $derived(
		isAdmin ||
			(scholar !== undefined &&
				(roles ?? []).some(
					(r) =>
						r.priority === 0 &&
						(volunteers ?? []).some(
							(v) => v.roleid === r.id && v.scholarid === scholar && v.accepted === 'accepted'
						)
				))
	);

	let newRole: string = $state('');

	/** Whoever holds a role now, who hear about changes to it */
	const holders = (role: RoleID) =>
		(volunteers ?? [])
			.filter((v) => v.roleid === role && v.active && v.accepted === 'accepted')
			.map((v) => v.scholarid);

	/** The venue's name for its top role, if the viewer holds it */
	const myTitle = $derived(
		(roles ?? []).find(
			(r) =>
				r.priority === 0 &&
				(volunteers ?? []).some(
					(v) => v.roleid === r.id && v.scholarid === scholar && v.accepted === 'accepted'
				)
		)?.name
	);

	/** A move that would put a different role on top, whose email is showing before it is sent */
	let moving = $state<{ role: RoleID; direction: -1 | 1 }>();
	function move(role: RoleRow, index: number, direction: -1 | 1) {
		if (index + direction === 0 || index === 0) moving = { role: role.id, direction };
		else return handle(db().reorderRole(role, $state.snapshot(roles ?? []), direction));
	}
</script>

{#if roles === null}
	<Feedback error text={(l) => l.view.roles.feedback.notLoaded}></Feedback>
{:else}
	{#if isAdmin}
		<Form>
			<Paragraph text={(l) => l.view.roles.paragraph.createRole} />
			<TextField
				testid="new-role-name"
				strings={(l) => l.view.roles.field.newRoleName}
				bind:text={newRole}
				size={19}
				valid={(text) =>
					isntEmpty(text) ? undefined : (l) => l.view.roles.field.newRoleName.invalid ?? ''}
			/><Button
				strings={(l) => l.view.roles.button.createRole}
				testid="create-role-button"
				active={isntEmpty(newRole)}
				action={async () => {
					const result = await handle(db().createRole(venue.id, newRole));
					if (typeof result !== 'boolean') newRole = '';
				}}
			/>
		</Form>
	{/if}

	<Cards>
		{#each roles.toSorted((a, b) => a.priority - b.priority) as role, index (role.id)}
			{@const roleVolunteers = volunteers?.filter((v) => v.roleid === role.id) ?? []}
			{@const roleVolunteerCount =
				volunteerCounts?.find((c) => c.role === role.id)?.volunteer_count ?? roleVolunteers.length}
			{@const scholarVolunteer = roleVolunteers.find((v) => v.scholarid === scholar)}
			{@const scholarInvited = scholarVolunteer?.accepted === 'invited' && !scholarVolunteer.active}
			<Card
				full
				subheader
				icon={roleVolunteerCount === 0 ? ScholarLabel : roleVolunteerCount}
				strings={(l) => {
					return {
						header: role.name,
						note: role.description.length === 0 ? l.view.roles.card.unnamed : role.description
					};
				}}
				expand={scholarInvited || (!startCollapsed && (isAdmin || mayStaff(role) || !role.invited))}
				testid="role-{role.name}"
			>
				{#snippet controls()}
					{#if isAdmin}
						<Button
							active={index > 0}
							strings={(l) => l.view.roles.button.priorityUp}
							action={() => move(role, index, -1)}
						>
							↑
						</Button>
						<Button
							active={index < roles.length - 1}
							strings={(l) => l.view.roles.button.priorityDown}
							action={() => move(role, index, 1)}
						>
							↓
						</Button>
					{/if}
				{/snippet}

				{#if isAdmin && moving?.role === role.id}
					{@const { direction } = moving}
					<!-- Whichever is on top afterward: this one, or the one below it. -->
					{@const top =
						direction === -1 ? role : roles.toSorted((a, b) => a.priority - b.priority)[1]}
					{#if top !== undefined}
						<VenueSend
							{venue}
							notices={(names) => roleNotice('RolePriorityChanged', names, top, holders(top.id))}
							strings={(l) => {
								const { label, tip, warn } = l.view.roles.button.makeTop;
								return { label, tip, warn: warn.replaceAll('{role}', top.name) };
							}}
							action={(messages) =>
								handle(db().reorderRole(role, $state.snapshot(roles), direction, messages))}
							close={() => (moving = undefined)}
							testid="role-top"
						/>
					{/if}
				{/if}

				{#if isAdmin && index === 0}
					<Tip>{locale().view.roles.tip.highestPriority}</Tip>
				{/if}

				<Paragraph
					text={role.invited
						? (l) => l.view.roles.paragraph.roleInvited
						: (l) => l.view.roles.paragraph.roleOpen}
				/>

				{#if showPayment}
					<Table>
						{#snippet header()}
							<th style="width: 20%">{locale().view.roles.headers.type}</th>
							<th style="width: 40%">{locale().view.roles.headers.compensation}</th>
							<th style="width: 40%">{locale().view.roles.headers.rationale}</th>
						{/snippet}
						{#each types as type}
							{@const comp = compensation?.find(
								(c) => c.role === role.id && c.submission_type === type.id
							)}
							<tr>
								<td style="width: 20%">{type.name}</td>
								<td style="width: 40%">
									{#if isAdmin}
										{#if comp === undefined || comp.amount === null}
											<Button
												small
												strings={(l) => l.view.roles.button.addCompensation}
												action={async () =>
													handle(db().editCompensation(type.id, role.id, 1, comp?.rationale ?? ''))}
											>
												Add compensation
											</Button>
										{:else}
											<Slider
												min={1}
												max={Math.max(venue.welcome_amount, type.submission_cost, comp.amount)}
												value={comp.amount}
												step={1}
												immediately={false}
												strings={(l) => l.view.roles.slider.compensation}
												change={(value) =>
													handle(db().editCompensation(type.id, role.id, value, comp.rationale))}
												testid="compensation-{role.name}-{type.name}"
											/>
											<Button
												small
												strings={(l) => l.view.roles.button.removeCompensation}
												action={async () =>
													handle(db().editCompensation(type.id, role.id, null, comp.rationale))}
											>
												{DeleteLabel}
											</Button>
										{/if}
									{:else if comp === undefined || comp.amount === null}
										no role
									{:else}
										<Tokens amount={comp.amount} />
									{/if}
								</td>
								<td style="width: 40%">
									{#if comp && comp.amount !== null}
										{#if isAdmin}
											<EditableText
												text={comp.rationale}
												strings={(l) => l.view.roles.field.compensationRationale}
												edit={(text) => db().editCompensation(type.id, role.id, comp.amount, text)}
											/>
										{:else}
											{comp.rationale}
										{/if}
									{:else}—{/if}
								</td>
							</tr>
						{/each}
					</Table>
				{/if}

				<!-- The split rule, stated wherever the role is, so nobody holding it is surprised by a
				     share. Beside the admin's description rather than in it, so it cannot go stale. -->
				{#if role.shares_compensation && showPayment}
					<Feedback testid="role-shared-pay" text={(l) => l.view.roles.feedback.sharedPay} />
				{/if}

				<Paragraph
					text={(l) => l.view.roles.paragraph.volunteersCount}
					inputs={{ count: roleVolunteerCount.toString(), venue: venuePath(venue) }}
				/>

				{#if scholar}
					<VolunteerStatus
						{role}
						{scholar}
						volunteer={scholarVolunteer}
						prompt={venue.role_expertise_prompt}
						active={myActive === undefined ? undefined : (myActive[role.id] ?? 0)}
					/>
				{:else if !role.invited}
					<Feedback error inline text={(l) => l.view.roles.feedback.notInvited}></Feedback>
				{/if}

				{#if mayStaff(role) && scholar}
					<RoleInvite
						{venue}
						{role}
						{scholar}
						already={roleVolunteers.map((v) => v.scholarid)}
						invited={roleVolunteers.filter((v) => v.accepted === 'invited').map((v) => v.scholarid)}
					/>
				{/if}

				<!-- Only on a role that takes offers at an active venue: a nudge to volunteer, sent to people the
				     submissions page will not show offer buttons to, is a message nobody can act on. -->
				{#if role.takes_offers && maySolicit && scholar && venue.inactive === null}
					<CallForVolunteers {venue} {role} title={myTitle} />
				{/if}

				{#if isAdmin}
					<RoleSettings
						{venue}
						holders={roleVolunteers
							.filter((v) => v.accepted === 'accepted')
							.map((v) => v.scholarid)}
						{role}
						{roles}
						volunteerCount={roleVolunteerCount}
						hosts={venue.hosting_enabled && venue.hosts_reviews}
					/>
				{/if}
			</Card>
		{:else}
			<Feedback text={(l) => l.view.roles.feedback.noRoles}></Feedback>
		{/each}
		<AdminsCard {venue} {isAdmin} />
	</Cards>
{/if}
