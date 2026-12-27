<script lang="ts">
	import { page } from '$app/state';
	import { venuePath } from '#lib/data/venuePath.js';
	import Action from '#lib/components/Action.svelte';
	import Alert from '#lib/components/Alert.svelte';
	import Button from '#lib/components/Button.svelte';
	import Card from '#lib/components/Card.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import CurrencyLink from '#lib/components/CurrencyLink.svelte';
	import Dashboard, { type Stat } from '#lib/components/Dashboard.svelte';
	import EditableText from '#lib/components/EditableText.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Form from '#lib/components/Form.svelte';
	import {
		ScholarLabel,
		SettingsLabel,
		SubmissionLabel,
		TokenLabel
	} from '#lib/components/Labels.js';
	import Link from '#lib/components/Link.svelte';
	import Options from '#lib/components/Options.svelte';
	import Page from '#lib/components/Page.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import Prose from '#lib/components/Prose.svelte';
	import Subheader from '#lib/components/Subheader.svelte';
	import Table from '#lib/components/Table.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import Text from '#lib/locales/Text.svelte';
	import { validInteger } from '#lib/validation.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';
	import type { PageData } from './$types';
	import FileDownloads from './FileDownloads.svelte';
	import Roles from './Roles.svelte';
	import VenueContact from './VenueContact.svelte';

	let { data }: { data: PageData } = $props();
	const {
		venue,
		currency,
		scholar,
		roles,
		volunteers,
		volunteerCounts,
		tokens,
		submissionCount,
		types,
		compensation,
		myActive
	} = $derived(data);

	const db = getDB();
	const locale = getLocaleContext();

	/** The venue's real volunteer total. Not `volunteers.length`: those rows are
	 * filtered by each role's volunteer_visibility, so a signed-out reader would
	 * otherwise be told a venue with a hidden roster has no volunteers. */
	let volunteerTotal = $derived(
		volunteerCounts === null
			? undefined
			: volunteerCounts.reduce((total, row) => total + row.volunteer_count, 0)
	);

	let isAdmin = $derived(scholar !== null && venue !== null && venue.admins.includes(scholar.id));
	// When false, the venue is payment-free: hide all token/currency/cost/compensation UI.
	let showPayment = $derived(venue ? !venue.payment_free : true);
	let isMinter = $derived(scholar && currency ? currency.minters.includes(scholar.id) : false);
	/** True when someone both administers this venue and mints its currency.
	 *
	 * The platform permits this — a small community's organizer is often its only minter —
	 * and discloses it instead, to everyone who is neither of those two things. Naming the
	 * arrangement in public is what replaced forbidding it, so the check on self-dealing is
	 * the community rather than the database. */
	let adminMints = $derived(
		venue !== null && currency !== null && currency.minters.some((m) => venue.admins.includes(m))
	);
	let isVolunteer = $derived(
		scholar && venue && volunteers && volunteers.some((v) => v.scholarid === scholar.id)
	);

	// svelte-ignore state_referenced_locally
	let compensationManuscript = $state(page.url.searchParams.get('compensate') ?? '');
	let compensationRole = $state('');
	let compensationNote = $state('');
</script>

<!-- The venue's description, as visitors and admins both see it -->
{#snippet description(text: string)}
	{#if text.trim() === ''}
		<Paragraph text={(l) => l.page.venue.paragraph.noDescription} />
	{:else}
		<Prose {text} under={1} />
	{/if}
{/snippet}

{#if venue === null}
	<Page title={(l) => l.page.venue.unknownTitle}>
		<Paragraph text={(l) => l.page.venue.paragraph.notFound} />
	</Page>
{:else}
	<!-- The venue's full title, in the column rather than in a band. The bar above shows
	     the SHORT name, so this is the one page where the whole name is always spelled
	     out — which is exactly what a landing page is for. -->
	<Page title={venue.title}>
		{#snippet subtitle()}<Text path={(l) => l.page.venue.title} />{/snippet}
		{#snippet details()}
			<!-- Read-only, for everyone. Editing the address moved to settings with the rest
			     of the venue's metadata, but the address itself is worth stating here: it is
			     the first thing someone deciding whether this is the right venue looks for,
			     and the bar's link to it says only "Website". -->
			<Link to={venue.url}>{venue.url}</Link>
			{#if showPayment && currency}
				<CurrencyLink {currency}>{TokenLabel} {currency.name}</CurrencyLink>
			{/if}
		{/snippet}

		{#snippet actions()}
			<!-- An inactive venue takes no new submissions or volunteers (#42), and only its
			     admins get this far, so both are left out rather than offered to fail. The
			     alert below says why. -->
			{#if venue.inactive === null}
				<!-- Starting a submission is the central task here, so it comes first. -->
				<Action
					to="/venue/{venuePath(venue)}/submissions/new"
					label={(l) =>
						venue.hosts_reviews
							? l.page.venue.action.submitPaper
							: showPayment
								? l.page.venue.action.newSubmission
								: l.page.venue.action.newSubmissionFree}
					testid="venue-new-submission"
				/>
				<Action to="#roles" label={(l) => l.page.venue.action.volunteer} />
			{/if}
		{/snippet}

		{#snippet alerts()}
			{#if isAdmin && venue.inactive !== null}
				<Alert
					tone="attention"
					text={(l) => l.page.venue.feedback.inactivePrompt}
					testid="venue-inactive-prompt"
				>
					{#snippet action()}
						<Action
							to="/venue/{venuePath(venue)}/settings#status"
							label={(l) => l.page.venue.action.activate}
							group="admin"
						/>
					{/snippet}
				</Alert>
			{/if}
			<!-- Anyone else here while the venue is inactive has work still under way (#42):
			     say what is still open to them, and pass on the admins' word. -->
			{#if !isAdmin && venue.inactive !== null}
				<Alert
					tone="attention"
					text={(l) => l.page.venue.feedback.inactiveParticipant}
					inputs={{ message: venue.inactive }}
					testid="venue-inactive-participant"
				/>
			{/if}
			<!-- A merger freezes the currency for the minutes it takes, so a payment tried now
			     is refused. Say so before somebody tries one. -->
			{#if showPayment && currency?.merging}
				<Alert
					tone="attention"
					testid="venue-currency-merging"
					text={(l) => l.page.venue.feedback.merging}
				/>
			{/if}
			<!-- Name the admin/minter overlap to everyone who isn't one of them. -->
			{#if showPayment && adminMints && !isAdmin && !isMinter && currency}
				<Alert
					tone="info"
					testid="venue-admin-mints-notice"
					text={(l) => l.page.venue.feedback.adminMints}
				>
					{#snippet action()}
						<Action to="/currency/{currency.id}" label={(l) => l.page.venue.action.currency} />
					{/snippet}
				</Alert>
			{/if}
		{/snippet}

		{#if isAdmin}
			<EditableText
				text={venue.description}
				strings={(l) => l.page.venue.field.description}
				inline={false}
				edit={(text) => db().editVenueDescription(venue.id, text)}
				testid="venue-description"
			>
				{#snippet display()}{@render description(venue.description)}{/snippet}
			</EditableText>
		{:else}
			{@render description(venue.description)}
		{/if}

		<Dashboard
			stats={[
				...(showPayment
					? [
							{
								number: venue.welcome_amount ?? undefined,
								icon: TokenLabel,
								title: locale().page.venue.stat.welcome
							}
						]
					: []),
				{
					number: volunteerTotal,
					title: locale().page.venue.stat.volunteers,
					link: `/venue/${venuePath(venue)}/volunteers`
				},
				{
					number: submissionCount ?? undefined,
					title: locale().page.venue.stat.submissions,
					link: `/venue/${venuePath(venue)}/submissions`
				},
				...(showPayment
					? [
							{
								number: tokens ?? undefined,
								title: locale().page.venue.stat.tokens,
								link: `/venue/${venuePath(venue)}/transactions`
							}
						]
					: [])
			] as [Stat, ...Stat[]]}
		></Dashboard>

		<Subheader icon={ScholarLabel} text={(l) => l.page.venue.header.submissionTypes} />

		<Paragraph text={(l) => l.page.venue.paragraph.submissionTypes} />

		{#if isAdmin}
			<Button
				testid="new-submission-type"
				strings={(l) => l.page.venue.button.newSubmissionType}
				action={() =>
					handle(db().createSubmissionType(venue.id, 'New type', 'New submission type', null))}
			/>
		{/if}

		{#if types === null}
			<Feedback error text={(l) => l.page.venue.feedback.typesNotLoaded}></Feedback>
		{:else}
			<Table full>
				{#snippet header()}
					<th>{locale().page.venue.headers.type}</th>
					<th>{locale().page.venue.headers.description}</th>
					<th>{locale().page.venue.headers.revisionOf}</th>
					{#if showPayment}<th>{locale().page.venue.headers.cost}</th>{/if}
					{#if isAdmin && types.length > 1}<th></th>{/if}
				{/snippet}
				{#each types as type, index}
					<tr data-testid="submission-type-{index}">
						<td>
							{#if isAdmin}
								<EditableText
									text={type.name}
									strings={(l) => l.page.venue.field.typeName}
									edit={(text) => db().editSubmissionType(type.id, text, type.description, null)}
								/>
							{:else}
								<em>{type.name}</em>
							{/if}
						</td>
						<td>
							{#if isAdmin}
								<EditableText
									text={type.description}
									strings={(l) => l.page.venue.field.typeDescription}
									inline={false}
									edit={(text) => db().editSubmissionType(type.id, type.name, text, null)}
								/>
							{:else}
								{type.description}
							{/if}
						</td>
						<td>
							{#if isAdmin}
								<Options
									options={[
										{ label: locale().shorthand.empty, value: undefined },
										...types
											.filter(
												(t) =>
													t.id !== type.id && !types.some((other) => other.revision_of === type.id)
											)
											.map((t) => ({ label: t.name, value: t.id }))
									]}
									value={type.revision_of ?? undefined}
									onChange={(value) =>
										db().editSubmissionType(type.id, type.name, type.description, value ?? null)}
								></Options>
							{:else}
								{types.find((t) => t.id === type.revision_of)?.name ?? '—'}
							{/if}
						</td>
						{#if showPayment}
							<td>
								{#if isAdmin}
									<EditableText
										text={type.submission_cost.toString()}
										strings={(l) => l.page.venue.field.cost}
										valid={(text) =>
											validInteger(text) ? undefined : (l) => l.page.venue.field.cost.invalid ?? ''}
										edit={(text) => db().editSubmissionTypeCost(type.id, parseInt(text))}
										testid="submission-cost-{index}"
									/>
								{:else}
									{type.submission_cost}
								{/if}
							</td>
						{/if}
						{#if isAdmin && types.length > 1}
							<td>
								<Button
									strings={(l) => l.page.venue.button.deleteSubmissionType}
									action={() => handle(db().deleteSubmissionType(type.id))}
								/>
							</td>
						{/if}
					</tr>
				{/each}
			</Table>
		{/if}

		<Subheader id="roles" icon={ScholarLabel} text={(l) => l.page.venue.header.roles} />

		{#if roles === null || currency === null}
			<Feedback error text={(l) => l.page.venue.feedback.rolesNotLoaded}></Feedback>
		{:else}
			<Paragraph
				text={(l) => l.page.venue.paragraph.allVolunteers}
				inputs={{ volunteersLink: `/venue/${venuePath(venue)}/volunteers` }}
			/>

			<Roles
				{venue}
				scholar={scholar?.id}
				{roles}
				{volunteers}
				{volunteerCounts}
				isAdmin={false}
				canInvite={isAdmin}
				{compensation}
				{types}
				{myActive}
			/>

			{#if isVolunteer && scholar && showPayment}
				<Form>
					<Paragraph text={(l) => l.page.venue.paragraph.missingCompensation} />

					<TextField
						strings={(l) => l.page.venue.field.compensationManuscript}
						bind:text={compensationManuscript}
						testid="compensation-manuscript"
					></TextField>
					<Options
						strings={(l) => l.page.venue.options.compensationRole}
						options={[
							// An honest empty choice. Without it a select whose value matches no
							// option shows its first option while holding nothing, and picking that
							// option changes nothing, so the button stayed off with no visible reason.
							{ label: locale().page.venue.options.chooseRole, value: undefined },
							...roles.map((role) => ({
								label: role.name,
								value: role.id
							}))
						]}
						value={compensationRole === '' ? undefined : compensationRole}
						onChange={(value) => (compensationRole = value ?? '')}
						testid="compensation-role"
					/>
					<TextField
						strings={(l) => l.page.venue.field.compensationNote}
						bind:text={compensationNote}
						testid="compensation-note"
					></TextField>
					<Button
						active={compensationManuscript.length > 0 && compensationRole.length > 0}
						strings={(l) => l.page.venue.button.requestCompensation}
						testid="request-compensation"
						action={async () => {
							// The confirmation goes through handle()'s own `success` argument rather
							// than a separate addFeedback. That argument is suppressed whenever the
							// action already named who was told, so a request that emailed its
							// approvers reports the people rather than saying it twice — and the
							// generic line still appears when nobody could be emailed.
							//
							// Awaited rather than chained off .then(), because handle() RESOLVES
							// false on failure instead of rejecting: the old chain announced success
							// on a request that had just errored, and cleared the three fields with
							// it, so a failed submission lost what had been typed into them.
							if (
								await handle(
									db().requestCompensation(
										scholar.id,
										venue.id,
										compensationManuscript,
										compensationRole,
										compensationNote
									),
									locale().page.venue.feedback.compensationRequested
								)
							) {
								// The role stays: a reviewer requesting for several papers is
								// usually requesting in the same role each time.
								compensationManuscript = '';
								compensationNote = '';
							}
						}}
					/>
				</Form>
			{/if}
		{/if}

		<!-- Here rather than in settings, which only the venue's admins can open. -->
		{#if scholar?.steward}
			<Card
				icon={SettingsLabel}
				group="steward"
				strings={(l) => l.page.venue.card.hosting}
				testid="venue-hosting-card"
			>
				<Checkbox
					testid="venue-hosting-enabled"
					on={venue.hosting_enabled}
					change={(on) => db().setVenueHostingEnabled(venue.id, on)}
					label={(l) => l.page.venue.checkbox.hostingEnabled}
				/>
			</Card>
			{#if venue.hosting_enabled}
				<Card
					icon={SubmissionLabel}
					group="steward"
					strings={(l) => l.page.venue.card.downloads}
					testid="venue-downloads-card"
				>
					<FileDownloads venue={venue.id} />
				</Card>
			{/if}
		{/if}

		<!-- Last, as a page's own reference section. Its purpose is that the admins can be
		     found at all, which a heading of its own does better than a paragraph wedged
		     between the description and the calls to action. -->
		<Subheader id="contact" icon={ScholarLabel} text={(l) => l.page.venue.header.contact} />
		<VenueContact {venue} />
	</Page>
{/if}
