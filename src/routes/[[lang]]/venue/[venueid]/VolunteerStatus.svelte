<script lang="ts">
	import type { RoleRow, ScholarID, VolunteerRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import EditableText from '#lib/components/EditableText.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import { getDB, type RoleAnswers as Answers } from '#lib/data/CRUD.js';
	import { missingRoleAnswers, roleQuestion } from '#lib/data/expertisePrompts.js';
	import RoleAnswers from './RoleAnswers.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';

	let {
		role,
		scholar,
		volunteer,
		prompt,
		active = undefined
	}: {
		role: RoleRow;
		scholar: ScholarID;
		volunteer: VolunteerRow | undefined;
		/** The venue's wording of the expertise question, or null for the default. */
		prompt: string | null;
		/** The volunteer's active assignments in this role, as editors count them; omitted
		 * where the count was not loaded. */
		active?: number | undefined;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();

	/** Whether the scholar is answering the two questions joining asks, before joining an open
	 * role or accepting an invitation. Local, so a realtime refetch cannot close the form. */
	let answering = $state(false);

	async function join(answers: Answers) {
		if (
			await handle(
				db().createVolunteer(
					scholar,
					scholar,
					role.id,
					true,
					true,
					answers.papers,
					answers.expertise
				)
			)
		)
			answering = false;
	}

	async function accept(id: string, answers: Answers) {
		if (await handle(db().acceptRoleInvite(scholar, id, 'accepted', answers))) answering = false;
	}
</script>

{#if !role.invited && volunteer === undefined}
	{#if answering}
		<RoleAnswers {role} {prompt} submit={join} cancel={() => (answering = false)} />
	{:else}
		<Button
			testid="volunteer-for-role"
			strings={(l) => l.view.roles.button.volunteer}
			action={() => (answering = true)}
		>
			Volunteer …
		</Button>
	{/if}
{/if}
{#if volunteer !== undefined}
	{#if volunteer.accepted === 'declined'}
		{#if answering}
			<RoleAnswers
				{role}
				{prompt}
				accept
				submit={(answers) => accept(volunteer.id, answers)}
				cancel={() => (answering = false)}
			/>
		{:else}
			<p>
				{locale().view.roles.paragraph.declined}
				<Button strings={(l) => l.view.roles.button.accept} action={() => (answering = true)}>
					Accept
				</Button>
			</p>
		{/if}
	{:else if volunteer.accepted === 'invited' && !volunteer.active}
		<Paragraph text={(l) => l.view.roles.paragraph.invited} />
		{#if answering}
			<RoleAnswers
				{role}
				{prompt}
				accept
				submit={(answers) => accept(volunteer.id, answers)}
				cancel={() => (answering = false)}
			/>
		{:else}
			<Button
				testid="volunteer-accept-invite"
				strings={(l) => l.view.roles.button.acceptInvite}
				action={() => (answering = true)}
			>
				Accept
			</Button>
		{/if}
		<Button
			testid="volunteer-decline-invite"
			strings={(l) => l.view.roles.button.decline}
			action={() => handle(db().acceptRoleInvite(volunteer.scholarid, volunteer.id, 'declined'))}
		>
			Decline
		</Button>
	{:else if volunteer.active}
		<p>
			{locale().view.roles.paragraph.volunteering}
			<Button
				testid="volunteered-for-role"
				strings={(l) => l.view.roles.button.stop}
				action={() => handle(db().updateVolunteerActive(volunteer.id, false))}
			>
				Stop...
			</Button>
		</p>
		<!-- Seated by someone else, or from before joining asked: say what editors are missing. -->
		{@const missing = missingRoleAnswers(volunteer)}
		{#if missing}
			<Feedback
				warning
				testid="volunteer-answers-missing"
				text={(l) => l.view.expertisePrompts.role.nudge[missing]}
			/>
		{/if}
		<EditableText
			text={volunteer.expertise}
			strings={(l) => ({
				label: roleQuestion(prompt, l, role.name),
				placeholder: l.view.roles.field.expertise.placeholder
			})}
			valid={(text) =>
				text.trim().length > 0 ? undefined : (l) => l.view.expertisePrompts.role.expertise.invalid}
			edit={(text) => db().updateVolunteerExpertise(volunteer.id, text.trim())}
			testid="volunteer-expertise"
		/>
		<EditableText
			text={volunteer.papers === null ? '' : volunteer.papers.toString()}
			strings={(l) => ({
				label: l.view.expertisePrompts.role.papers.label.replaceAll('{role}', role.name),
				placeholder: l.view.roles.field.papers.placeholder
			})}
			valid={(text) =>
				/^\s*\d+\s*$/.test(text) && parseInt(text, 10) >= 1
					? undefined
					: (l) => l.view.roles.field.papers.invalid}
			edit={(text) => db().updateVolunteerPapers(volunteer.id, parseInt(text, 10))}
			testid="volunteer-papers"
		/>
		<!-- What editors see when they choose reviewers, and the one thing RR cannot know on
		     its own: invitations accepted in the venue's reviewing system but never recorded
		     here. Only the volunteer can correct for those, so this asks them to. -->
		{#if active !== undefined}
			<div class="load" data-testid="volunteer-load">
				{#if volunteer.papers === null}
					<Paragraph
						text={(l) => l.view.roles.paragraph.loadNoCap}
						inputs={{ used: active.toString() }}
					/>
				{:else if active >= volunteer.papers}
					<!-- The same warning, styled the same way, as the one editors see about this
					     volunteer: being at the cap means the same thing on both sides. -->
					<Feedback
						warning
						testid="volunteer-at-cap"
						text={(l) => `${l.view.roles.paragraph.loadAtCap} ${l.view.roles.paragraph.loadNote}`}
						inputs={{ used: active.toString(), cap: volunteer.papers.toString() }}
					/>
				{:else}
					<Paragraph
						text={(l) => l.view.roles.paragraph.load}
						inputs={{ used: active.toString(), cap: volunteer.papers.toString() }}
					/>
				{/if}
				{#if volunteer.papers === null || active < volunteer.papers}
					<Paragraph text={(l) => l.view.roles.paragraph.loadNote} />
				{/if}
			</div>
		{/if}
	{:else}
		<p>
			{locale().view.roles.paragraph.stopped}
			<Button
				strings={(l) => l.view.roles.button.resume}
				testid="volunteer-resume"
				action={() => handle(db().updateVolunteerActive(volunteer.id, true))}
			>
				Resume...
			</Button>
		</p>
	{/if}
{/if}
