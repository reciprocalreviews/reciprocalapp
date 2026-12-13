<script lang="ts">
	import { page } from '$app/state';
	import { venuePath } from '#lib/data/venuePath.js';
	import Action from '#lib/components/Action.svelte';
	import Alert from '#lib/components/Alert.svelte';
	import Card from '#lib/components/Card.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import CopyButton from '#lib/components/CopyButton.svelte';
	import EditableText from '#lib/components/EditableText.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Note from '#lib/components/Note.svelte';
	import {
		MinterLabel,
		ScholarLabel,
		SettingsLabel,
		TaskLabel,
		TokenLabel,
		VenueLabel
	} from '#lib/components/Labels.js';
	import Options from '#lib/components/Options.svelte';
	import Page from '#lib/components/Page.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import Subheader from '#lib/components/Subheader.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { PLATFORMS } from '#lib/data/reviewingPlatforms.js';
	import { parseRelevantVenues, previewRelevantVenues } from '#lib/data/trackRecord.js';
	import Text from '#lib/locales/Text.svelte';
	import { isntEmpty, validInteger, validReviewSystemURL, validURL } from '#lib/validation.js';
	import { venueBarName } from '#lib/data/venueBarLinks.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';
	import PreferenceLevels from '../PreferenceLevels.svelte';
	import WebAddress from './WebAddress.svelte';
	import TokenPlanner from './TokenPlanner.svelte';
	import DeclineReasons from './DeclineReasons.svelte';
	import Roles from '../Roles.svelte';

	let { data } = $props();
	let {
		venue,
		scholar,
		roles,
		volunteers,
		editors,
		formerDefaultEditor,
		currency,
		types,
		compensation,
		preferenceLevels,
		declineReasons
	} = $derived(data);

	const db = getDB();
	const locale = getLocaleContext();

	/** Selected reviewing-platform id for the email-templates section (#113).
	 * Local state only — not persisted to the venue yet. */
	let platformId = $state<string | undefined>('hotcrp');
	const selectedPlatform = $derived(PLATFORMS.find((p) => p.id === platformId) ?? PLATFORMS[0]);

	/** Substitute the template body's placeholders. `{role}` is deliberately
	 * left in place for the editor to fill — see the tip above the snippets, and
	 * the note on the locale type. `{origin}` resolves to the environment the
	 * editor is looking at, so a snippet copied from a local or staging venue
	 * links back to that venue rather than to production. */
	function renderTemplate(body: string, venueTitle: string, path: string): string {
		return body
			.replaceAll('{origin}', page.url.origin)
			.replaceAll('{venue}', venueTitle)
			.replaceAll('{venuepath}', path)
			.replaceAll('{manuscriptVar}', selectedPlatform.submissionVar);
	}

	/** Section ids declared once; reused throughout so typos at use sites are
	 * caught at compile time. */
	const ADDRESS = 'address';
	const POLICIES = 'policies';
	const COMPENSATION = 'compensation';
	const ROLES = 'roles';
	const VISIBILITY = 'visibility';
	const PREFERENCE_LEVELS = 'preferenceLevels';
	const DECLINE_REASONS = 'declineReasons';
	const TEMPLATES = 'templates';
	const BULK_IMPORT = 'bulkImport';
	const STATUS = 'status';
	/** Display order. Numbering is derived from this list filtered by
	 * `visibleSteps` so hiding a section (e.g. preference levels when nothing
	 * takes offers) renumbers the rest. */
	const STEPS_IN_ORDER = [
		// First, because every step below it renders links and copy-paste snippets built
		// from the address, and because a venue cannot be activated without one.
		ADDRESS,
		POLICIES,
		COMPENSATION,
		ROLES,
		VISIBILITY,
		PREFERENCE_LEVELS,
		// Not hidden with preference levels: claims are declined too, roles that take offers or not.
		DECLINE_REASONS,
		TEMPLATES,
		BULK_IMPORT,
		STATUS
	] as const;
	type StepId = (typeof STEPS_IN_ORDER)[number];

	/** True when someone both administers this venue and mints its currency.
	 *
	 * Permitted, and nothing here blocks on it: a small community's organizer is often its
	 * only minter, and refusing the arrangement stopped such a venue going live at all. It
	 * is disclosed instead — every visitor who is neither an admin nor a minter sees a notice
	 * on the venue page — so the admin is told the same thing, and told where to hand the
	 * currency over if someone else will hold it. */
	const adminMints = $derived(
		!venue?.payment_free &&
			(venue?.admins ?? []).some((admin) => (currency?.minters ?? []).includes(admin))
	);

	const hasOfferTakingRole = $derived((roles ?? []).some((r) => r.takes_offers));
	const visibleSteps = $derived(
		STEPS_IN_ORDER.filter((s) => s !== PREFERENCE_LEVELS || hasOfferTakingRole)
	);
	function stepNumber(id: StepId): number {
		return visibleSteps.indexOf(id) + 1;
	}
</script>

{#if venue === null || currency === null}
	<Page title={(l) => l.page.error.title}>
		<Feedback error text={(l) => l.page.settings.feedback.unknownVenue} />
	</Page>
{:else if !scholar}
	<Page title={(l) => l.page.error.title}>
		<!-- A prompt, not an error: nothing has gone wrong, the reader is just signed out. -->
		<Feedback text={(l) => l.page.settings.feedback.logIn} />
	</Page>
{:else if !venue.admins.includes(scholar.id)}
	<Page title={(l) => l.page.settings.title} context={venueBarName(venue)}>
		<Feedback error text={(l) => l.page.settings.feedback.adminsOnly} />
	</Page>
{:else}
	<Page title={(l) => l.page.settings.title} context={venueBarName(venue)}>
		{#snippet alerts()}
			{#if venue.inactive !== null}
				<Alert
					tone="attention"
					text={(l) => l.page.venue.feedback.inactivePrompt}
					testid="venue-inactive-prompt"
				>
					{#snippet action()}
						<Action to="#status" label={(l) => l.page.settings.action.activate} />
					{/snippet}
				</Alert>
			{/if}
		{/snippet}

		<Paragraph text={(l) => l.page.settings.paragraph.welcome} />

		<!-- Step 1: Choose the venue's names and address -->
		<Subheader
			id="web-address"
			icon={VenueLabel}
			number={stepNumber(ADDRESS)}
			text={(l) => l.page.settings.header.webAddress}
		/>

		<Tip><Text path={(l) => l.page.settings.tip.webAddress} /></Tip>

		<!-- The title used to be edited in this page's own header band, and the web address
		     used to be this step on its own. Both are answers to "what is this venue
		     called", so they are one step now — and the band is gone, because the venue bar
		     above names the venue on every route inside it (#176). Deliberately not a new
		     entry in STEPS_IN_ORDER: that would renumber every step below it for no reason a
		     reader could see. -->
		<EditableText
			text={venue.title}
			strings={(l) => l.page.venue.field.name}
			valid={(text) => (isntEmpty(text) ? undefined : (l) => l.page.venue.field.name.invalid)}
			edit={(text) => db().editVenueTitle(venue.id, text)}
			testid="venue-title"
		/>

		<!-- What the venue bar shows in place of a title that will not fit there. -->
		<EditableText
			text={venue.short_title}
			strings={(l) => l.page.settings.field.shortName}
			valid={(text) =>
				text.trim().length <= 20 ? undefined : (l) => l.page.settings.field.shortName.invalid}
			edit={(text) => db().editVenueShortTitle(venue.id, text.trim())}
			testid="venue-short-title"
		/>

		<!-- Moved here from the venue's own page, where it sat in a sub-banner that no
		     longer exists. The address is still SHOWN there, in the body; this is where it
		     is changed, with the rest of the venue's metadata. -->
		<EditableText
			text={venue.url}
			strings={(l) => l.page.venue.field.url}
			valid={(text) => (validURL(text) ? undefined : (l) => l.page.venue.field.url.invalid)}
			edit={(text) => db().editVenueURL(venue.id, text)}
			testid="venue-url"
		/>

		<!-- Where editors assign reviewers outside RR. Linked from the pages where approvers
		     assign, since assigning in RR only records the work for compensation. -->
		<Paragraph text={(l) => l.page.settings.paragraph.reviewSystemURL} />
		<EditableText
			text={venue.review_system_url ?? ''}
			strings={(l) => l.page.settings.field.reviewSystemURL}
			valid={(text) =>
				validReviewSystemURL(text.trim())
					? undefined
					: (l) => l.page.settings.field.reviewSystemURL.invalid}
			edit={(text) =>
				db().editVenueReviewSystemURL(venue.id, text.trim() === '' ? null : text.trim())}
			testid="venue-review-system-url"
		/>

		<!-- Which other venues' authors are likely reviewers here. Ranks the volunteers
		     roster for those who assign; the preview shows what each line matches, with the
		     same rules the roster uses (src/lib/data/trackRecord.ts). -->
		<Paragraph text={(l) => l.page.settings.paragraph.relevantVenues} />
		<EditableText
			text={venue.relevant_venues.join('\n')}
			strings={(l) => l.page.settings.field.relevantVenues}
			inline={false}
			edit={(text) => db().editVenueRelevantVenues(venue.id, parseRelevantVenues(text))}
			testid="venue-relevant-venues"
		/>
		{#if venue.relevant_venues.length > 0}
			<ul class="relevant-preview" data-testid="venue-relevant-preview">
				{#each previewRelevantVenues(venue.relevant_venues, data.journals) as match}
					<li>
						{#if match.scholars > 0}
							<Text
								path={(l) => l.page.settings.paragraph.relevantVenueMatches}
								markdown
								inputs={{ venue: match.line, count: match.scholars.toString() }}
							/>
							<br /><small>
								<Text
									path={(l) => l.page.settings.paragraph.relevantVenueTitles}
									inputs={{ titles: match.titles.join('; ') }}
								/>
							</small>
						{:else}
							<Text
								path={(l) => l.page.settings.paragraph.relevantVenueNone}
								markdown
								inputs={{ venue: match.line }}
							/>
						{/if}
					</li>
				{/each}
			</ul>
		{/if}

		<WebAddress {venue} />

		<!-- Step 2: Decide policies -->
		<Subheader
			id="policies"
			icon={SettingsLabel}
			number={stepNumber(POLICIES)}
			text={(l) => l.page.settings.header.policies}
		/>

		<Tip><Text path={(l) => l.page.settings.tip.policies} /></Tip>

		<Paragraph text={(l) => l.page.settings.paragraph.policies} />

		<!-- Deeper launch-planning guidance for the most consequential
		     decisions (#65), collapsed so the checklist above stays scannable. -->
		<Card icon={TokenLabel} subheader strings={(l) => l.page.settings.card.economics}>
			<Paragraph text={(l) => l.page.settings.paragraph.economics} />
		</Card>
		<Card icon="🎭" subheader strings={(l) => l.page.settings.card.anonymityAssignment}>
			<Paragraph text={(l) => l.page.settings.paragraph.anonymityAssignment} />
		</Card>
		<Card icon={TaskLabel} subheader strings={(l) => l.page.settings.card.reviewQuality}>
			<Paragraph text={(l) => l.page.settings.paragraph.reviewQuality} />
		</Card>
		<Card icon={MinterLabel} subheader strings={(l) => l.page.settings.card.minters}>
			<Paragraph text={(l) => l.page.settings.paragraph.minters} />
		</Card>

		<!-- Step 3: Compensation -->
		<Subheader
			id="compensation"
			icon={SettingsLabel}
			number={stepNumber(COMPENSATION)}
			text={(l) => l.page.settings.header.compensation}
		/>

		<Tip><Text markdown path={(l) => l.page.settings.tip.compensation} /></Tip>

		<Checkbox
			testid="payment-free-checkbox"
			on={!venue.payment_free}
			change={(on) => db().editVenuePaymentFree(venue.id, !on)}
			label={(l) => l.page.settings.checkbox.paymentFree.label}
		/>

		{#if venue.payment_free}
			<Note path={(l) => l.page.settings.checkbox.paymentFree.note} />
		{/if}

		{#if !venue.payment_free}
			<EditableText
				text={venue.welcome_amount.toString()}
				strings={(l) => l.page.settings.field.welcomeTokens}
				valid={(text) =>
					validInteger(text) ? undefined : (l) => l.page.settings.field.welcomeTokens.invalid ?? ''}
				edit={(text) => db().editVenueWelcomeAmount(venue.id, parseInt(text))}
				testid="venue-welcome-amount"
			/>

			<!-- What each submission type pays out against what it costs (#57). -->
			<TokenPlanner roles={roles ?? []} types={types ?? []} compensation={compensation ?? []} />
		{/if}

		<!-- Step 4: Roles -->
		<Subheader
			id="roles"
			icon={ScholarLabel}
			number={stepNumber(ROLES)}
			text={(l) => l.page.settings.header.roles}
		/>

		<Tip><Text markdown path={(l) => l.page.settings.tip.roles} /></Tip>

		<Roles
			{venue}
			scholar={scholar?.id}
			{roles}
			{volunteers}
			isAdmin={true}
			{types}
			{compensation}
			startCollapsed
		/>

		<!-- Who is seated on new submissions when several editors could take them. -->
		<Paragraph text={(l) => l.page.settings.paragraph.defaultEditor} />
		<Options
			strings={(l) => l.page.settings.options.defaultEditor}
			value={venue.default_editor ?? undefined}
			options={[
				{ label: locale().page.settings.options.defaultEditor.none, value: undefined },
				...[...editors, ...(formerDefaultEditor ? [formerDefaultEditor] : [])].map((editor) => ({
					label: editor.name ?? locale().page.settings.options.defaultEditor.unnamed,
					value: editor.id
				}))
			]}
			onChange={(value) => handle(db().editVenueDefaultEditor(venue.id, value ?? null))}
			testid="venue-default-editor"
		/>
		{#if formerDefaultEditor}
			<Feedback
				warning
				inline={false}
				text={(l) => l.page.settings.paragraph.defaultEditorIneligible}
				testid="venue-default-editor-ineligible"
			/>
		{/if}

		<!-- The two questions scholars answer about their expertise: when joining a role, and
		     when offering to review a submission. Blank asks the defaults shown as placeholders. -->
		<Paragraph text={(l) => l.view.expertisePrompts.venue.header} />
		<Tip><Text path={(l) => l.view.expertisePrompts.venue.tip} /></Tip>
		<EditableText
			text={venue.role_expertise_prompt ?? ''}
			strings={(l) => l.view.expertisePrompts.venue.role}
			valid={(text) =>
				text.trim().length <= 300 ? undefined : (l) => l.view.expertisePrompts.venue.invalid}
			edit={(text) => db().editVenueExpertisePrompt(venue.id, 'role', text.trim() || null)}
			testid="venue-role-expertise-prompt"
		/>
		<EditableText
			text={venue.offer_expertise_prompt ?? ''}
			strings={(l) => l.view.expertisePrompts.venue.offer}
			valid={(text) =>
				text.trim().length <= 300 ? undefined : (l) => l.view.expertisePrompts.venue.invalid}
			edit={(text) => db().editVenueExpertisePrompt(venue.id, 'offer', text.trim() || null)}
			testid="venue-offer-expertise-prompt"
		/>

		<!-- Step 5: Visibility -->
		<Subheader
			id="visibility"
			icon={SettingsLabel}
			number={stepNumber(VISIBILITY)}
			text={(l) => l.page.settings.header.visibility}
		/>

		<Checkbox
			on={venue.anonymous_assignments}
			change={(on) => db().editVenueAnonymousAssignments(venue.id, on)}
			label={(l) => l.page.settings.checkbox.anonymousAssignments}
		/>

		<Checkbox
			on={venue.vet_thanks}
			change={(on) => db().editVenueVetThanks(venue.id, on)}
			label={(l) => l.page.settings.checkbox.vetThanks}
		/>

		<!-- Step 6: Interest levels (only when at least one role takes offers) -->
		{#if hasOfferTakingRole}
			<Subheader
				id="preference-levels"
				icon={SettingsLabel}
				number={stepNumber(PREFERENCE_LEVELS)}
				text={(l) => l.page.settings.header.preferenceLevels}
			/>

			<Tip><Text markdown path={(l) => l.page.settings.tip.preferenceLevels} /></Tip>

			<PreferenceLevels {venue} levels={preferenceLevels ?? []} />
		{/if}

		<!-- Step 7: What approvers can say when they decline an offer or claim (#218) -->
		<Subheader
			id="decline-reasons"
			icon={SettingsLabel}
			number={stepNumber(DECLINE_REASONS)}
			text={(l) => l.page.settings.header.declineReasons}
		/>

		<Tip><Text path={(l) => l.page.settings.tip.declineReasons} /></Tip>

		<DeclineReasons {venue} reasons={declineReasons ?? []} />

		<!-- Step 8: Email templates -->
		<Subheader
			id="templates"
			icon={SettingsLabel}
			number={stepNumber(TEMPLATES)}
			text={(l) => l.page.settings.header.templates}
		/>

		<Tip><Text markdown path={(l) => l.page.settings.tip.templates} /></Tip>

		<Options
			strings={(l) => l.page.settings.options.platform}
			value={platformId}
			options={PLATFORMS.map((p) => ({ label: p.name, value: p.id }))}
			onChange={(value) => (platformId = value)}
		/>

		<!-- The decision letter is the editor's own: a payment-free venue still closes its
		     submissions, so it gets that snippet too. -->
		{#each venue.payment_free ? ['acknowledgement', 'decision'] : ['payment', 'acknowledgement', 'compensation', 'decision'] as kind (kind)}
			{@const tpl =
				kind === 'payment'
					? locale().page.settings.template.payment
					: kind === 'acknowledgement'
						? locale().page.settings.template.acknowledgement
						: kind === 'compensation'
							? locale().page.settings.template.compensation
							: locale().page.settings.template.decision}
			{@const rendered = renderTemplate(tpl.body, venue.title, venuePath(venue))}
			<Card
				icon={SettingsLabel}
				subheader
				expand
				strings={(_l) => ({ header: tpl.title, note: '' })}
			>
				<pre data-testid="template-{kind}">{rendered}</pre>
				<CopyButton text={rendered} testid="template-{kind}-copy" />
			</Card>
		{/each}

		<!-- Step 9: Bulk import -->
		<Subheader
			id="bulk-import"
			icon={SettingsLabel}
			number={stepNumber(BULK_IMPORT)}
			text={(l) => l.page.settings.header.bulkImport}
		/>

		<Tip>
			<Text
				markdown
				path={(l) => l.page.settings.tip.bulkImport}
				inputs={{ venue: venuePath(venue) }}
			/>
		</Tip>

		<!-- Step 10: Activate (the last thing you do) -->
		<Subheader
			id="status"
			icon={SettingsLabel}
			number={stepNumber(STATUS)}
			text={(l) => l.page.settings.header.status}
		/>

		<Tip><Text path={(l) => l.page.settings.tip.inactive} /></Tip>

		<!-- Deactivating is always allowed; activating needs an address, so that every link
		     anyone sends about a live venue is one they can read. The database refuses the
		     transition too (venue_needs_address_to_activate) — this is the half that says
		     why, before someone finds out by being refused. -->
		<Checkbox
			testid="inactive-checkbox"
			active={venue.slug !== null || venue.inactive === null}
			on={venue.inactive !== null}
			change={(on) => db().editVenueInactive(venue.id, on ? 'This venue is not active.' : null)}
			label={(l) => l.page.settings.checkbox.inactive}
		/>
		{#if venue.slug === null && venue.inactive !== null}
			<Feedback
				warning
				inline={false}
				text={(l) => l.page.settings.feedback.addressRequiredToActivate}
				testid="venue-address-required"
			/>
		{/if}
		{#if adminMints}
			<Feedback
				warning
				inline={false}
				text={(l) => l.page.settings.feedback.adminMints}
				inputs={{ currency: currency.id }}
				testid="venue-admin-mints"
			/>
		{/if}

		{#if venue.inactive !== null}
			<EditableText
				text={venue.inactive ?? ''}
				strings={(l) => l.page.settings.field.inactiveMessage}
				valid={(text) =>
					text.length > 0 ? undefined : (l) => l.page.settings.field.inactiveMessage.invalid ?? ''}
				edit={(text) => db().editVenueInactive(venue.id, text)}
				testid="venue-inactive-message"
			/>
		{/if}
	</Page>
{/if}

<style>
	.relevant-preview {
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
		margin: 0;
		font-size: var(--small-font-size);
	}

	pre {
		white-space: pre-wrap;
		word-break: break-word;
		background: var(--alternating-color);
		padding: var(--spacing);
		border-radius: var(--roundedness);
		font-family: inherit;
		font-size: var(--small-font-size);
		margin: 0;
	}
</style>
