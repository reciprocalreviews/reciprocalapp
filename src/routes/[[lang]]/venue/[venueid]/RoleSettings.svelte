<script lang="ts">
	import type { RoleID, RoleRow, ScholarID, VenueRow, VolunteerVisibility } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Card from '#lib/components/Card.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import EditableText from '#lib/components/EditableText.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import { DeleteLabel, SettingsLabel } from '#lib/components/Labels.js';
	import { opens } from '#lib/components/opens.js';
	import Options from '#lib/components/Options.svelte';
	import Slider from '#lib/components/Slider.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import VenueSend from '#lib/components/VenueSend.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { roleNotice } from '#lib/data/venueMail.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';
	import { isntEmpty } from '#lib/validation.js';

	let {
		venue,
		role,
		roles,
		holders,
		volunteerCount,
		hosts
	}: {
		venue: VenueRow;
		role: RoleRow;
		roles: RoleRow[];
		/** Everyone who has the role, who are told if it is deleted */
		holders: ScholarID[];
		volunteerCount: number;
		/** Whether the venue reviews papers here, where work has due dates */
		hosts: boolean;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();

	/** Whether the email about deleting this role is showing, before it is sent */
	let deleting = $state(false);

	/** What turning the offer limit back on restores; the column's default. */
	const DEFAULT_MAX_OFFERS = 5;

	/** Whether the visibility setting below currently decides anything. Invite-only
	 * roles and the venue's editor role are exempt in the database, so the control
	 * would otherwise sit there looking as though it worked. The stored value is
	 * kept either way — it applies again the moment the role stops being either. */
	const visibilityInert = $derived(role.invited || role.priority === 0);
</script>

<Card
	icon={SettingsLabel}
	strings={(l) => l.view.roles.card.settings}
	subheader
	group="admin"
	testid="role-settings-{role.name}"
>
	{#if volunteerCount > 0}
		<Feedback
			error
			text={(l) => l.view.roles.feedback.consult.replace('{count}', volunteerCount.toString())}
		/>
	{/if}

	<EditableText
		text={role.name}
		strings={(l) => l.view.roles.field.roleName}
		valid={(text) =>
			isntEmpty(text) ? undefined : (l) => l.view.roles.field.roleName.invalid ?? ''}
		edit={(text) => db().editRoleName(role.id, text)}
	/>
	<EditableText
		text={role.description}
		strings={(l) => l.view.roles.field.roleDescription}
		edit={(text) => db().editRoleDescription(role.id, text)}
		testid="role-description-{role.name}"
	/>
	<Checkbox
		on={role.invited}
		change={(on) => db().editRoleInvited(role.id, on)}
		label={(l) => l.view.roles.checkbox.invited}
	/>
	{#if role.invited && role.priority !== 0 && role.volunteer_visibility !== 'all'}
		<Tip>{locale().view.roles.tip.invitedHidesRoster}</Tip>
	{/if}

	<Checkbox
		on={role.anonymous_authors}
		change={(on) => db().editRoleAnonymousAuthors(role.id, on)}
		label={(l) => l.view.roles.checkbox.anonymousAuthors}
	/>

	<!-- Guest editors who split one editorial duty share its pay rather than each earning it. -->
	<Checkbox
		on={role.shares_compensation}
		change={(on) => db().editRoleSharesCompensation(role.id, on)}
		label={(l) => l.view.roles.checkbox.sharesCompensation}
		testid="role-shares-compensation-{role.name}"
	/>

	<Checkbox
		on={role.takes_offers}
		change={(on) => db().editRoleTakesOffers(role.id, on)}
		label={(l) => l.view.roles.checkbox.takesOffers}
		testid="role-takes-offers-{role.name}"
	/>

	<Slider
		min={1}
		max={10}
		value={role.desired_assignments}
		step={1}
		strings={(l) => l.view.roles.slider.desiredAssignments}
		immediately={false}
		change={(value) => handle(db().editRoleDesiredAssignments(role.id, value))}
	/>

	<!-- The top role has none: it sees a paper through. -->
	{#if hosts && role.priority > 0}
		<Slider
			min={1}
			max={180}
			value={role.due_days}
			step={1}
			strings={(l) => l.view.roles.slider.dueDays}
			immediately={false}
			change={(value) => handle(db().editRoleDueDays(role.id, value))}
			testid="role-due-days-{role.name}"
		/>
		<Slider
			min={0}
			max={10}
			value={role.people_needed}
			step={1}
			strings={(l) => l.view.roles.slider.peopleNeeded}
			immediately={false}
			change={(value) => handle(db().editRolePeopleNeeded(role.id, value))}
			testid="role-people-needed-{role.name}"
		/>
	{/if}

	{#if role.takes_offers}
		<Checkbox
			on={role.max_offers !== null}
			change={(on) => db().editRoleMaxOffers(role.id, on ? DEFAULT_MAX_OFFERS : null)}
			label={(l) => l.view.roles.checkbox.offerLimit}
			testid="role-offer-limit-{role.name}"
		/>
		{#if role.max_offers !== null}
			<Slider
				min={1}
				max={50}
				value={role.max_offers}
				step={1}
				strings={(l) => l.view.roles.slider.maxOffers}
				immediately={false}
				change={(value) => handle(db().editRoleMaxOffers(role.id, value))}
				testid="role-max-offers-{role.name}"
			/>
			<Tip>{locale().view.roles.tip.offerLimit}</Tip>
		{/if}
	{/if}

	<Options
		strings={(l) => l.view.roles.options.volunteerVisibility}
		value={role.volunteer_visibility}
		testid="role-volunteer-visibility-{role.name}"
		options={[
			{ label: locale().view.roles.optionLabels.volunteerVisibility.all, value: 'all' },
			{
				label: locale().view.roles.optionLabels.volunteerVisibility.completed,
				value: 'completed'
			},
			{ label: locale().view.roles.optionLabels.volunteerVisibility.none, value: 'none' }
		]}
		onChange={(value) =>
			handle(
				db().editRoleVolunteerVisibility(
					role.id,
					// The column is NOT NULL and the three options are never empty, so the
					// undefined Options reserves for its empty choice cannot arrive here.
					(value ?? 'all') as VolunteerVisibility
				)
			)}
	/>
	{#if visibilityInert}
		<Tip>{locale().view.roles.tip.volunteerVisibilityInert}</Tip>
	{/if}

	<Options
		strings={(l) => l.view.roles.options.approver}
		value={role.approver ?? undefined}
		options={[
			{ label: locale().shorthand.empty, value: undefined },
			...roles.filter((r) => r.id !== role.id).map((r) => ({ label: r.name, value: r.id }))
		]}
		onChange={(value) => db().editRoleApprover(role.id, value === null ? null : (value as RoleID))}
	/>

	<Button
		strings={opens((l) => l.view.roles.button.deleteRole)}
		testid="role-delete-{role.name}"
		active={roles.length > 1 && !deleting}
		action={() => (deleting = true)}
	>
		{#if roles.length > 1}Delete {DeleteLabel} …{:else}Can't delete the last role{/if}
	</Button>
	{#if deleting && roles.length > 1}
		<VenueSend
			{venue}
			notices={(names) => roleNotice('RoleDeleted', names, role, holders)}
			strings={(l) => l.view.roles.button.deleteRole}
			action={(messages) => handle(db().deleteRole(role.id, messages))}
			close={() => (deleting = false)}
			testid="role-delete"
		/>
	{/if}
</Card>
