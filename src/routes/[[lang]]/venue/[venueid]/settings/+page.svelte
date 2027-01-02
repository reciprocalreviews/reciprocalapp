<script lang="ts">
	import { afterNavigate } from '$app/navigation';
	import { page } from '$app/state';
	import { tick } from 'svelte';
	import { venuePath } from '#lib/data/venuePath.js';
	import Action from '#lib/components/Action.svelte';
	import Alert from '#lib/components/Alert.svelte';
	import Card from '#lib/components/Card.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import CopyButton from '#lib/components/CopyButton.svelte';
	import EditableProse from '#lib/components/EditableProse.svelte';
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
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import Steps from '#lib/components/Steps.svelte';
	import Slider from '#lib/components/Slider.svelte';
	import Subheader from '#lib/components/Subheader.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { PLATFORMS } from '#lib/data/reviewingPlatforms.js';
	import {
		hashForStep,
		SETUP_STEPS,
		setupSteps,
		stepForHash,
		type SetupStep
	} from '#lib/data/setupSteps.js';
	import { parseRelevantVenues, previewRelevantVenues } from '#lib/data/trackRecord.js';
	import type LocaleText from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { parseAddresses } from '#lib/data/addresses.js';
	import {
		isntEmpty,
		validInteger,
		validManuscriptIDPattern,
		validReplyEmails,
		validReviewSystemURL,
		validURL
	} from '#lib/validation.js';
	import { venueBarName } from '#lib/data/venueBarLinks.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { DISCUSSION_OPENINGS } from '#lib/data/messages.js';
	import { DECISION_PARTS, DECISION_SHARING } from '#lib/data/venueDecisions.js';
	import Decisions from './Decisions.svelte';
	import { REVIEWER_LABEL_SETS } from '#lib/data/reviewerLabels.js';
	import { DESK_REJECT_REFUNDS } from '#lib/data/rejection.js';
	import { PDF_REPORT_SETTINGS } from '#lib/data/fileKinds.js';
	import { handle } from '#routes/feedback.svelte.js';
	import PreferenceLevels from '../PreferenceLevels.svelte';
	import WebAddress from './WebAddress.svelte';
	import TokenPlanner from './TokenPlanner.svelte';
	import DeclineReasons from './DeclineReasons.svelte';
	import CheckItems from './CheckItems.svelte';
	import VenueEmails from './VenueEmails.svelte';
	import FileKinds from './FileKinds.svelte';
	import ReviewForms from './ReviewForms.svelte';
	import SubmissionQuestions from './SubmissionQuestions.svelte';
	import Roles from '../Roles.svelte';
	import VenueSend from '#lib/components/VenueSend.svelte';
	import { statusNotice } from '#lib/data/venueMail.js';

	let { data } = $props();
	let {
		venue,
		scholar,
		roles,
		volunteers,
		editors,
		cover,
		questions,
		reviewQuestions,
		decisions,
		checkItems,
		emailTemplates,
		replyTo,
		fileKinds,
		formerDefaultEditor,
		currency,
		types,
		compensation,
		preferenceLevels,
		declineReasons
	} = $derived(data);

	/** Whoever runs the venue: its editors and admins, who hear when it changes */
	const staff = $derived([
		...new Set([...editors.map((editor) => editor.id), ...(venue?.admins ?? [])])
	]);
	/** Whether the box asks for the venue to be inactive, while the email about it is showing */
	let wantsInactive = $state<boolean>();
	const inactiveMessage = $derived(wantsInactive ? 'This venue is not active.' : null);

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

	const steps = $derived(
		setupSteps(venue?.hosting_enabled ?? false).map(({ id }) => ({
			id,
			href: hashForStep(id),
			label: (l: LocaleText) => l.page.settings.step[id]
		}))
	);
	const anchorFor = (id: SetupStep) => hashForStep(id).slice(1);
	const numberOf = (id: SetupStep) => steps.findIndex((s) => s.id === id) + 1;

	/** The step being shown. Starts at the first and follows the hash once mounted: the server
	 * never sees a hash, so reading it any sooner would hydrate a different page than was sent. */
	let step = $state<SetupStep>(SETUP_STEPS[0].id);
	let navigation = $state<HTMLDivElement | undefined>(undefined);

	/** Show the step the hash asks for. Focus moves to its heading, since the link that was
	 * clicked may have just been hidden with the step it ended. */
	async function followHash(moveFocus: boolean) {
		const asked = stepForHash(location.hash);
		// A link to a step this venue doesn't have, from when it could review papers here.
		const next = steps.some(({ id }) => id === asked) ? asked : 'reviewing';
		if (next === step) return;
		step = next;
		await tick();
		if (!moveFocus) return;
		const heading = document.getElementById(anchorFor(next));
		if (heading) {
			heading.tabIndex = -1;
			heading.focus({ preventScroll: true });
		}
		// A heading inside the step is where the reader asked to be; otherwise, start at the
		// top of the step, moving only if its navigation is out of sight.
		const target = document.getElementById(location.hash.slice(1));
		if (target && target !== heading) target.scrollIntoView({ block: 'start' });
		else navigation?.scrollIntoView({ block: 'nearest' });
	}

	// Arriving here, including from this page's own link in the venue bar, which drops the hash.
	afterNavigate(({ type }) => followHash(type !== 'enter'));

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

	/** Reviewing here takes two people who could each handle a paper the other can't. */
	const covered = $derived(cover.length >= 2);

	const hasOfferTakingRole = $derived((roles ?? []).some((r) => r.takes_offers));
</script>

<svelte:window onhashchange={() => followHash(true)} />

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

		{#if venue.inactive !== null}
			<Paragraph text={(l) => l.page.settings.paragraph.welcome} />
		{/if}

		<div bind:this={navigation}>
			<Steps {steps} current={step} />
		</div>

		<section class="step" hidden={step !== 'name'} data-testid="setup-name">
			<Subheader
				id={anchorFor('name')}
				icon={VenueLabel}
				number={numberOf('name')}
				text={(l) => l.page.settings.header.webAddress}
			/>
			<Paragraph text={(l) => l.page.settings.tip.webAddress} />

			<!-- The title used to be edited in this page's own header band, and the web address
		     used to be this step on its own. Both are answers to "what is this venue
		     called", so they are one step now — and the band is gone, because the venue bar
		     above names the venue on every route inside it (#176). -->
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
			<!-- Replies to email about the venue, which otherwise go to its first admin. -->
			<EditableText
				text={venue.reply_emails.join(', ')}
				strings={(l) => l.page.settings.field.replyEmails}
				valid={(text) =>
					validReplyEmails(text) ? undefined : (l) => l.page.settings.field.replyEmails.invalid}
				edit={(text) => db().editVenueReplyEmails(venue.id, parseAddresses(text))}
				testid="venue-reply-emails"
			/>
			<Paragraph text={(l) => l.page.settings.paragraph.replyEmails} />

			<WebAddress {venue} {staff} />

			<Card icon={VenueLabel} subheader strings={(l) => l.page.settings.card.webAddress}>
				<Paragraph text={(l) => l.page.settings.paragraph.webAddress} />
			</Card>
		</section>

		<section class="step" hidden={step !== 'plan'} data-testid="setup-plan">
			<Subheader
				id={anchorFor('plan')}
				icon={SettingsLabel}
				number={numberOf('plan')}
				text={(l) => l.page.settings.header.policies}
			/>
			<Paragraph text={(l) => l.page.settings.tip.policies} />
			<Paragraph text={(l) => l.page.settings.paragraph.policies} />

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
		</section>

		<section class="step" hidden={step !== 'roles'} data-testid="setup-roles">
			<Subheader
				id={anchorFor('roles')}
				icon={ScholarLabel}
				number={numberOf('roles')}
				text={(l) => l.page.settings.header.roles}
			/>
			<Paragraph text={(l) => l.page.settings.tip.roles} />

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
			<Subheader
				sub
				id="default-editor"
				icon={ScholarLabel}
				text={(l) => l.page.settings.header.defaultEditor}
			/>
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

			<Card icon={ScholarLabel} subheader strings={(l) => l.page.settings.card.defaultEditor}>
				<Paragraph text={(l) => l.page.settings.paragraph.defaultEditorDetails} />
			</Card>
		</section>

		<section class="step" hidden={step !== 'tokens'} data-testid="setup-tokens">
			<Subheader
				id={anchorFor('tokens')}
				icon={TokenLabel}
				number={numberOf('tokens')}
				text={(l) => l.page.settings.header.compensation}
			/>
			{#if !venue.payment_free}
				<Paragraph text={(l) => l.page.settings.tip.compensation} />
			{/if}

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
						validInteger(text)
							? undefined
							: (l) => l.page.settings.field.welcomeTokens.invalid ?? ''}
					edit={(text) => db().editVenueWelcomeAmount(venue.id, parseInt(text))}
					testid="venue-welcome-amount"
				/>

				<Card icon={TokenLabel} subheader strings={(l) => l.page.settings.card.amounts}>
					<Paragraph text={(l) => l.page.settings.planner.hint} />
					<Paragraph text={(l) => l.page.settings.tip.amounts} />
				</Card>

				<!-- What each submission type pays out against what it costs (#57). -->
				<TokenPlanner roles={roles ?? []} types={types ?? []} compensation={compensation ?? []} />
			{/if}
		</section>

		<section class="step" hidden={step !== 'reviewing'} data-testid="setup-reviewing">
			<Subheader
				id={anchorFor('reviewing')}
				icon={TaskLabel}
				number={numberOf('reviewing')}
				text={(l) => l.page.settings.header.reviewing}
			/>
			<Paragraph text={(l) => l.page.settings.tip.reviewing} />

			<!-- Whether papers are reviewed here or in another system (#59). Absent until a steward
			     enables it, so that no venue is offered a choice it can't make. -->
			{#if venue.hosting_enabled}
				<Subheader
					sub
					id="hosting"
					icon={SettingsLabel}
					text={(l) => l.page.settings.header.hosting}
				/>
				<Paragraph text={(l) => l.page.settings.paragraph.hosting} />
				<EditableText
					text={venue.manuscript_id_pattern ?? ''}
					strings={(l) => l.page.settings.field.manuscriptIDPattern}
					valid={(text) =>
						validManuscriptIDPattern(text.trim()) || (text.trim() === '' && !venue.hosts_reviews)
							? undefined
							: (l) => l.page.settings.field.manuscriptIDPattern.invalid}
					edit={(text) => db().editVenueManuscriptIDPattern(venue.id, text.trim() || null)}
					testid="venue-manuscript-id-pattern"
				/>
				<div data-testid="venue-cover">
					<Paragraph text={(l) => l.page.settings.paragraph.hostingCover} />
					<ul>
						{#each cover as person (person.id)}
							<li><ScholarLink id={person} /></li>
						{/each}
					</ul>
				</div>
				{#if !covered}
					<Feedback
						warning
						inline={false}
						text={(l) =>
							venue.hosts_reviews
								? l.page.settings.feedback.hostingLostCover
								: l.page.settings.feedback.hostingNeedsCover}
						testid="venue-hosting-needs-cover"
					/>
				{/if}
				{#if venue.manuscript_id_pattern === null}
					<Note path={(l) => l.page.settings.feedback.hostingNeedsPattern} />
				{/if}
				<!-- Turning it off never waits on anything. -->
				<Checkbox
					testid="venue-hosts-reviews"
					on={venue.hosts_reviews}
					active={venue.hosts_reviews || (covered && venue.manuscript_id_pattern !== null)}
					change={(on) => db().setVenueHostsReviews(venue.id, on)}
					label={(l) => l.page.settings.checkbox.hostsReviews}
				/>
				{#if venue.hosts_reviews && !venue.payment_free}
					<Checkbox
						testid="venue-review-waits"
						on={venue.review_waits_for_payment}
						change={(on) => db().editVenueReviewWaitsForPayment(venue.id, on)}
						label={(l) => l.page.settings.checkbox.reviewWaitsForPayment}
					/>
				{/if}

				<Subheader sub id="file-kinds" icon={SettingsLabel} text={(l) => l.view.fileKinds.header} />
				<Tip><Text path={(l) => l.view.fileKinds.tip} /></Tip>
				<FileKinds {venue} kinds={fileKinds} />
				<Options
					strings={(l) => l.view.fileKinds.reports}
					options={PDF_REPORT_SETTINGS.map((value) => ({
						value,
						label: locale().view.fileKinds.reports.option[value]
					}))}
					value={venue.pdf_reports}
					onChange={(value) => {
						const reports = PDF_REPORT_SETTINGS.find((setting) => setting === value);
						if (reports) handle(db().editVenuePDFReports(venue.id, reports));
					}}
					testid="venue-pdf-reports"
				/>

				<Subheader
					sub
					id="submission-questions"
					icon={SettingsLabel}
					text={(l) => l.view.submissionQuestions.header}
				/>
				<Tip><Text path={(l) => l.view.submissionQuestions.tip} /></Tip>
				<SubmissionQuestions {venue} {questions} />

				<Subheader
					sub
					id="check-items"
					icon={SettingsLabel}
					text={(l) => l.view.checkItems.header}
				/>
				<Tip><Text path={(l) => l.view.checkItems.tip} /></Tip>
				<CheckItems {venue} items={checkItems} />
				{#if !venue.payment_free}
					<Options
						strings={(l) => l.view.checkItems.refund}
						options={DESK_REJECT_REFUNDS.map((value) => ({
							value,
							label: locale().view.checkItems.refund.option[value]
						}))}
						value={venue.desk_reject_refund}
						onChange={(value) => {
							const refund = DESK_REJECT_REFUNDS.find((choice) => choice === value);
							if (refund) handle(db().editVenueDeskRejectRefund(venue.id, refund));
						}}
						testid="venue-desk-reject-refund"
					/>
				{/if}

				<Subheader
					sub
					id="invitations"
					icon={SettingsLabel}
					text={(l) => l.view.invitations.header}
				/>
				<Tip><Text path={(l) => l.view.invitations.tip} /></Tip>
				<Slider
					min={1}
					max={60}
					step={1}
					value={venue.reply_days}
					strings={(l) => l.view.invitations.replyDays}
					immediately={false}
					change={(days) => handle(db().editVenueReplyDays(venue.id, days))}
					testid="venue-reply-days"
				/>
				<EditableProse
					text={venue.reviewing_policies}
					strings={(l) => l.view.invitations.policies}
					under={3}
					valid={(text) =>
						text.length <= 20000 ? undefined : (l) => l.view.invitations.policies.invalid}
					edit={(text) => db().editVenueReviewingPolicies(venue.id, text)}
					testid="venue-reviewing-policies"
				>
					{#snippet empty()}
						<strong><Text path={(l) => l.view.invitations.policies.label ?? ''} /></strong>:
						<em><Text path={(l) => l.view.invitations.policies.none} /></em>
					{/snippet}
				</EditableProse>
			{/if}

			<Subheader
				sub
				id="visibility"
				icon={SettingsLabel}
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

			<!-- Only when at least one role takes offers. -->
			{#if hasOfferTakingRole}
				<Subheader
					sub
					id="preference-levels"
					icon={SettingsLabel}
					text={(l) => l.page.settings.header.preferenceLevels}
				/>
				<Tip><Text markdown path={(l) => l.page.settings.tip.preferenceLevels} /></Tip>
				<PreferenceLevels {venue} levels={preferenceLevels ?? []} />
			{/if}

			<!-- What approvers can say when they decline an offer or claim (#218). Not hidden with
		     interest levels: claims are declined too, roles that take offers or not. -->
			<Subheader
				sub
				id="decline-reasons"
				icon={SettingsLabel}
				text={(l) => l.page.settings.header.declineReasons}
			/>
			<Tip><Text path={(l) => l.page.settings.tip.declineReasons} /></Tip>
			<DeclineReasons {venue} reasons={declineReasons ?? []} />

			<!-- The two questions scholars answer about their expertise: when joining a role, and
		     when offering to review a submission. Blank asks the defaults shown as placeholders. -->
			<Subheader
				sub
				id="expertise-questions"
				icon={SettingsLabel}
				text={(l) => l.view.expertisePrompts.venue.header}
			/>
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

			<!-- Which other venues' authors are likely reviewers here. Ranks the volunteers
		     roster for those who assign; the preview shows what each line matches, with the
		     same rules the roster uses (src/lib/data/trackRecord.ts). -->
			<Subheader
				sub
				id="relevant-venues"
				icon={VenueLabel}
				text={(l) => l.page.settings.header.relevantVenues}
			/>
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

			<Card icon={VenueLabel} subheader strings={(l) => l.page.settings.card.relevantVenues}>
				<Paragraph text={(l) => l.page.settings.paragraph.relevantVenuesDetails} />
			</Card>
		</section>

		{#if venue.hosting_enabled}
			<section class="step" hidden={step !== 'forms'} data-testid="setup-forms">
				<Subheader
					id={anchorFor('forms')}
					icon={VenueLabel}
					number={numberOf('forms')}
					text={(l) => l.view.reviewForms.header}
				/>
				<Paragraph text={(l) => l.view.reviewForms.tip} />
				<ReviewForms
					roles={roles ?? []}
					questions={reviewQuestions}
					types={types ?? []}
					separate={venue.reviews_separate}
				/>

				<Subheader
					sub
					id="between-reviewers"
					icon={SettingsLabel}
					text={(l) => l.view.betweenReviewers.header}
				/>
				<Tip><Text path={(l) => l.view.betweenReviewers.tip} /></Tip>
				<Options
					strings={(l) => l.view.betweenReviewers.set}
					options={REVIEWER_LABEL_SETS.map((value) => ({
						value,
						label: locale().view.betweenReviewers.set.option[value]
					}))}
					value={venue.reviewer_label_set}
					onChange={(value) => {
						const set = REVIEWER_LABEL_SETS.find((choice) => choice === value);
						if (set) handle(db().editVenueReviewerLabelSet(venue.id, set));
					}}
					testid="venue-reviewer-labels"
				/>
				<Checkbox
					testid="venue-reviewers-named"
					on={venue.reviewers_named}
					change={(on) => db().editVenueReviewersNamed(venue.id, on)}
					label={(l) => l.view.betweenReviewers.named}
				/>
				<Checkbox
					testid="venue-reviews-separate"
					on={venue.reviews_separate}
					change={(on) => db().editVenueReviewsSeparate(venue.id, on)}
					label={(l) => l.view.betweenReviewers.separate}
				/>
				<Options
					strings={(l) => l.view.betweenReviewers.discuss}
					options={DISCUSSION_OPENINGS.map((value) => ({
						value,
						label: locale().view.betweenReviewers.discuss.option[value]
					}))}
					value={venue.discussion_opens}
					onChange={(value) => {
						const opens = DISCUSSION_OPENINGS.find((choice) => choice === value);
						if (opens) handle(db().editVenueDiscussionOpens(venue.id, opens));
					}}
					testid="venue-discussion-opens"
				/>
				{#if venue.reviews_separate && venue.discussion_opens !== 'never'}
					<Note path={(l) => l.view.betweenReviewers.discuss.separate} />
				{/if}
				{#if venue.discussion_opens !== 'never'}
					<Checkbox
						testid="venue-discuss-after-decision"
						on={venue.discuss_after_decision}
						change={(on) => db().editVenueDiscussAfterDecision(venue.id, on)}
						label={(l) => l.view.betweenReviewers.afterDecision}
					/>
				{/if}
			</section>

			<section class="step" hidden={step !== 'decisions'} data-testid="setup-decisions">
				<Subheader
					id={anchorFor('decisions')}
					icon={VenueLabel}
					number={numberOf('decisions')}
					text={(l) => l.view.decisions.header}
				/>
				<Paragraph text={(l) => l.view.decisions.tip} />
				<Decisions {venue} {decisions} types={types ?? []} />

				<Subheader
					sub
					id="who-decides"
					icon={SettingsLabel}
					text={(l) => l.view.decisions.who.header}
				/>
				<Tip><Text path={(l) => l.view.decisions.who.tip} /></Tip>
				{#each (roles ?? [])
					.filter((role) => role.priority > 0)
					.sort((a, b) => a.priority - b.priority) as role, index (role.id)}
					<Options
						strings={() => ({ label: role.name })}
						options={DECISION_PARTS.map((value) => ({
							value,
							label: locale().view.decisions.who.option[value]
						}))}
						value={role.decision_part}
						onChange={(value) => {
							const part = DECISION_PARTS.find((choice) => choice === value);
							if (part) handle(db().editRoleDecisionPart(role.id, part));
						}}
						testid="role-decision-part-{index}"
					/>
				{/each}

				<Subheader
					sub
					id="after-a-decision"
					icon={SettingsLabel}
					text={(l) => l.view.decisions.after.header}
				/>
				<Options
					strings={(l) => l.view.decisions.after}
					options={DECISION_SHARING.map((value) => ({
						value,
						label: locale().view.decisions.after.option[value]
					}))}
					value={venue.reviewers_see}
					onChange={(value) => {
						const sharing = DECISION_SHARING.find((choice) => choice === value);
						if (sharing) handle(db().editVenueReviewersSee(venue.id, sharing));
					}}
					testid="venue-reviewers-see"
				/>
			</section>
		{/if}

		<section class="step" hidden={step !== 'emails'} data-testid="setup-emails">
			<Subheader
				id={anchorFor('emails')}
				icon={SettingsLabel}
				number={numberOf('emails')}
				text={(l) => l.view.venueEmails.header}
			/>
			<Paragraph text={(l) => l.view.venueEmails.tip} />
			<VenueEmails {venue} templates={emailTemplates} {replyTo} />
		</section>

		<section class="step" hidden={step !== 'connect'} data-testid="setup-connect">
			<Subheader
				id={anchorFor('connect')}
				icon={SettingsLabel}
				number={numberOf('connect')}
				text={(l) => l.page.settings.header.connect}
			/>
			<Paragraph text={(l) => l.page.settings.tip.connect} />

			<!-- Where editors assign reviewers outside RR. Linked from the pages where approvers
		     assign, since assigning in RR only records the work for compensation. -->
			<Subheader
				sub
				id="review-system"
				icon={SettingsLabel}
				text={(l) => l.page.settings.header.reviewSystem}
			/>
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

			<Subheader
				sub
				id="templates"
				icon={SettingsLabel}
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
					testid="template-{kind}-card"
					strings={(_l) => ({ header: tpl.title, note: '' })}
				>
					<pre data-testid="template-{kind}">{rendered}</pre>
					<CopyButton text={rendered} testid="template-{kind}-copy" />
				</Card>
			{/each}

			<Subheader
				sub
				id="bulk-import"
				icon={SettingsLabel}
				text={(l) => l.page.settings.header.bulkImport}
			/>
			<Paragraph
				text={(l) => l.page.settings.tip.bulkImport}
				inputs={{ venue: venuePath(venue) }}
			/>
		</section>

		<section class="step" hidden={step !== 'activate'} data-testid="setup-activate">
			<Subheader
				id={anchorFor('activate')}
				icon={SettingsLabel}
				number={numberOf('activate')}
				text={(l) => l.page.settings.header.status}
			/>
			<Paragraph
				text={(l) =>
					venue.inactive !== null ? l.page.settings.tip.inactive : l.page.settings.tip.active}
			/>

			<!-- Deactivating is always allowed; activating needs an address, so that every link
		     anyone sends about a live venue is one they can read. The database refuses the
		     transition too (venue_needs_address_to_activate) — this is the half that says
		     why, before someone finds out by being refused. -->
			<Checkbox
				testid="inactive-checkbox"
				active={venue.slug !== null || venue.inactive === null}
				bind:on={() => wantsInactive ?? venue.inactive !== null, (on) => (wantsInactive = on)}
				label={(l) => l.page.settings.checkbox.inactive}
			/>
			{#if wantsInactive !== undefined && wantsInactive !== (venue.inactive !== null)}
				<VenueSend
					{venue}
					notices={(names) => statusNotice(names, inactiveMessage, staff)}
					strings={(l) =>
						wantsInactive ? l.page.settings.button.deactivate : l.page.settings.button.activate}
					action={(messages) => handle(db().editVenueInactive(venue.id, inactiveMessage, messages))}
					close={() => (wantsInactive = undefined)}
					testid="venue-status"
				/>
			{/if}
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
						text.length > 0
							? undefined
							: (l) => l.page.settings.field.inactiveMessage.invalid ?? ''}
					edit={(text) => db().editVenueInactive(venue.id, text)}
					testid="venue-inactive-message"
				/>
			{/if}
		</section>

		<Steps {steps} current={step} end />
	</Page>
{/if}

<style>
	.step {
		display: flex;
		flex-direction: column;
		gap: calc(2 * var(--spacing));
	}

	/* Hidden rather than unmounted, so an unsaved edit survives a look at another step. */
	.step[hidden] {
		display: none;
	}

	/* A link to a step scrolls to its heading; leave room above it for the step navigation,
	   which wraps to two rows of tabs on a phone. */
	.step > :global(h2) {
		scroll-margin-block-start: 13rem;
	}

	/* Focused only to say where the reader now is, never by hand. */
	.step :global(h2:focus) {
		outline: none;
	}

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
