<script lang="ts">
	import type {
		PublicORCIDProfile,
		CurrencyID,
		CurrencyRow,
		ExchangeRow,
		ExchangeTask,
		NotificationSettingRow,
		AttentionRow,
		PendingInvitation,
		SubmissionRow,
		TransactionRow,
		VenueRow
	} from '#data/types.js';
	import type {
		AssignmentAwaitingCompensation,
		AssignmentForApproval,
		ScholarTask
	} from '#lib/data/SupabaseCRUD.svelte.js';
	import {
		NotificationPreferences,
		defaultFor,
		type NotificationSection
	} from '../../../../email/templates';
	import Alert from '#lib/components/Alert.svelte';
	import Button from '#lib/components/Button.svelte';
	import Card from '#lib/components/Card.svelte';
	import Cards from '#lib/components/Cards.svelte';
	import Checkbox from '#lib/components/Checkbox.svelte';
	import Dashboard from '#lib/components/Dashboard.svelte';
	import EditableText from '#lib/components/EditableText.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Gift from '#lib/components/Gift.svelte';
	import ORCIDProfile from '#lib/components/ORCIDProfile.svelte';
	import { shouldReportProblem } from '#lib/data/orcidProfileView.js';
	import ORCIDiD from '#lib/components/ORCIDiD.svelte';
	import {
		SettingsLabel,
		SubmissionLabel,
		ThanksLabel,
		TokenLabel,
		VenueLabel
	} from '#lib/components/Labels.js';
	import Page from '#lib/components/Page.svelte';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import Status from '#lib/components/Status.svelte';
	import Subheader from '#lib/components/Subheader.svelte';
	import SubmissionDrafts from '#lib/components/SubmissionDrafts.svelte';
	import SubmissionLink from '#lib/components/SubmissionLink.svelte';
	import type { DraftSummary } from '#lib/data/SupabaseCRUD.svelte.js';
	import Tip from '#lib/components/Tip.svelte';
	import Tokens from '#lib/components/Tokens.svelte';
	import VerifyEmail from '#lib/components/VerifyEmail.svelte';
	import { getDB, type PendingEmailVerification } from '#lib/data/CRUD.js';
	import { handle } from '#routes/feedback.svelte.js';
	import type Scholar from '#lib/data/Scholar.svelte.js';
	import Link from '#lib/components/Link.svelte';
	import Text from '#lib/locales/Text.svelte';
	import { getAuth } from '#routes/Auth.svelte.js';
	import { page } from '$app/state';
	import { getLocaleContext } from '#routes/Contexts.js';
	import Commitments from './Commitments.svelte';
	import Tasks from './Tasks.svelte';

	let {
		scholar,
		commitments,
		admins,
		minting,
		balances,
		transactions,
		submissions,
		drafts,
		currencies,
		pending,
		outgoingPending,
		rates,
		exchangeTasks,
		giftVenues,
		tasks,
		attention,
		invitations,
		approvals,
		compensating,
		notifications,
		pendingEmail,
		orcid
	}: {
		scholar: Scholar;
		commitments: {
			id: string;
			invited: boolean;
			name: string;
			venue: string;
			venueid: string;
			venueSlug: string | null;
		}[];
		admins: { id: string; title: string; slug: string | null }[] | null;
		/** How many tokens this scholar holds, keyed by currency id. Counted in the
		 * database: this used to be the token rows themselves, re-filtered once per
		 * currency below, and silently truncated at `max_rows`. */
		balances: Record<string, number>;
		transactions: number | null;
		submissions: SubmissionRow[] | null;
		drafts: DraftSummary[];
		currencies: CurrencyRow[] | null;
		minting: CurrencyRow[] | null;
		pending: TransactionRow[] | null;
		outgoingPending: TransactionRow[] | null;
		/** Every active exchange rate, for the Convert link beside a balance (#34). */
		rates: ExchangeRow[];
		/** Exchange proposals waiting on this scholar's approval as a minter. */
		exchangeTasks: ExchangeTask[];
		/** The venues that take a currency this scholar holds, for the gift form. */
		giftVenues: VenueRow[] | null;
		tasks: ScholarTask[] | null;
		/** What papers they edit are waiting on them for */
		attention: AttentionRow[];
		invitations: PendingInvitation[];
		approvals: AssignmentForApproval[] | null;
		compensating: AssignmentAwaitingCompensation[] | null;
		/** This scholar's own notification preferences. Only ever populated for the scholar
		 * themselves — the RLS policy hides everyone else's — and only deviations from the
		 * default are stored, so an absent row means the notice is on. */
		notifications: NotificationSettingRow[] | null;
		/** What this scholar is waiting to verify, if anything (#27). Like `notifications`,
		 * only ever populated for the scholar themselves: the RPC answers for auth.uid(). */
		pendingEmail: PendingEmailVerification | null;
		/** The mirrored slice of this scholar's public ORCID record, or null when RR has
		 * not read it. Null is the common case on a cold cache and renders as nothing. */
		orcid: PublicORCIDProfile | null;
	} = $props();

	const db = getDB();
	const auth = getAuth();
	const locale = getLocaleContext();

	// Editable if the user is the scholar being viewed.
	let editable = $derived(auth().getUserID() === scholar.getID());

	/** Still under review, and finished. Split here rather than queried twice: the load
	 * already holds every one of the scholar's submissions, newest first. */
	let activeSubmissions = $derived(submissions?.filter((s) => s.status === 'reviewing') ?? []);
	let pastSubmissions = $derived(submissions?.filter((s) => s.status === 'done') ?? []);

	/** An icon per notification group. Keyed by the registry's own section names, so a section
	 * added there without one here is a type error rather than a blank heading. */
	const NotificationSectionLabels: Record<NotificationSection, string> = {
		tokens: TokenLabel,
		reviewing: SubmissionLabel,
		venues: VenueLabel,
		community: ThanksLabel
	};

	/** One control per preference the email registry marks `optional`, so a notice becomes
	 * silenceable by carrying the flag rather than by anyone remembering to add a checkbox.
	 * Grouped because a scholar holds several unrelated relationships to the platform at once
	 * — they are paid, they review, they run venues — and two dozen controls in one column
	 * would be unscannable.
	 *
	 * Absence of a row means "no opinion", not "on": the default is the registry's, so that a
	 * notice too frequent to impose can ship off and wait to be asked for. Empty sections are
	 * dropped rather than rendered as a header with nothing under it. */
	let notificationControls = $derived(
		NotificationPreferences.map((group) => ({
			section: group.section,
			controls: group.preferences
				.map((event) => ({
					event,
					on:
						notifications?.find((setting) => setting.event === event)?.enabled ?? defaultFor(event)
				}))
				// Sorted by what the row actually says, not by the registry's declaration order,
				// which is the order the notices happened to be written and means nothing to
				// someone scanning the list for the one they want to turn off.
				.sort((a, b) =>
					locale().page.scholar.notifications.label[a.event].localeCompare(
						locale().page.scholar.notifications.label[b.event]
					)
				)
		})).filter((group) => group.controls.length > 0)
	);
	let anonymous = $derived(editable && scholar.getName() === null);

	// Ask for a refresh if the mirror is stale, and never wait for it: this render shows
	// whatever the cache already holds, and the answer lands for the next reader. In an
	// effect rather than in `load` because a server load on Vercel can be frozen before a
	// floating promise resolves, and awaiting it would put ORCID's availability on the
	// critical path of a page that already runs a dozen queries. The database decides what
	// "stale" means and rate-limits the asking.
	$effect(() => {
		db().requestORCIDRefresh([scholar.getID()]);
	});

	// The footer of an optional email links to one group of these controls
	// (/scholar/{id}#notifications-reviewing), and the link arrives before the group does: the
	// controls render only once the page knows this is the reader's own profile, so the
	// browser's own jump to the fragment finds nothing. Scroll once, when the target first
	// exists.
	let scrolledTo = '';
	$effect(() => {
		// Re-run when anything that decides whether the controls render changes.
		void editable;
		void notifications;
		const hash = page.url.hash;
		if (!hash.startsWith('#notifications-') || hash === scrolledTo) return;
		const target = document.getElementById(hash.slice(1));
		if (target === null) return;
		scrolledTo = hash;
		target.scrollIntoView({ block: 'start' });
	});
</script>

<Page
	title={(l) => scholar.getName() ?? l.page.scholar.title}
	edit={editable
		? {
				placeholder: (l) => l.page.scholar.field.name.placeholder,
				valid: (name: string) =>
					name.trim().length === 0 ? (l) => l.page.scholar.field.name.invalid : undefined,
				update: (text) => db().updateScholarName(scholar.getID(), text)
			}
		: undefined}
>
	{#snippet subtitle()}<Text path={(l) => l.page.scholar.subtitle} />{/snippet}
	{#snippet alerts()}
		{#if anonymous}
			<Alert
				tone="attention"
				testid="scholar-no-name"
				text={(l) => l.page.scholar.feedback.noName}
			/>
		{/if}
		<!-- The form to add an address goes inside the alert asking for one, so the request
		     and the way to answer it are one thing rather than two boxes apart. -->
		{#if editable && scholar.getEmail() === null}
			<Alert
				tone="attention"
				testid="email-onboarding"
				text={(l) => l.page.scholar.feedback.addEmail}
			>
				<VerifyEmail pending={pendingEmail} />
			</Alert>
		{/if}
		<!-- Reported only to the scholar it is about: to them it is news, to anyone else an
		     accusation. -->
		<!-- Editors choose reviewers partly by what a profile says they can evaluate; a blank
		     one tells them nothing. -->
		{#if editable && scholar.getTopics().trim() === '' && scholar.getMethods().trim() === ''}
			<Alert
				tone="attention"
				testid="expertise-onboarding"
				text={(l) => l.view.expertisePrompts.profile.prompt}
			/>
		{/if}
		{#if editable && shouldReportProblem(orcid)}
			<Alert tone="info" testid="orcid-problem" text={(l) => l.view.orcid.problem} />
		{/if}
	{/snippet}
	{#snippet details()}
		{@const orcidID = scholar.getORCID()}
		<!-- The iD is this scholar's identity here, and the way out to the parts of an ORCID
		     record RR does not mirror. RR now reproduces a narrow, review-relevant slice of
		     it below -- affiliation, keywords, recent works -- so that an editor choosing a
		     reviewer need not leave the page; everything else still lives at the other end
		     of this link. Absent for a seeded account and for an erased tombstone, both of
		     which have no profile to point at.

		     Rendered as the full https URI behind the green iD icon, which is what ORCID's
		     display guidelines ask for. -->
		{#if orcidID}
			<ORCIDiD id={orcidID} testid="scholar-orcid" />
		{/if}
		<Status
			good={scholar.isAvailable()}
			label={(l) =>
				scholar.isAvailable() ? l.page.scholar.status.available : l.page.scholar.status.unavailable}
		/>
	{/snippet}

	<!-- Topics and methods, kept apart because a reviewer often knows one well and not the
	     other, and an editor wants both. -->
	{#if editable}
		<EditableText
			inline={false}
			text={scholar.getTopics()}
			strings={(l) => l.view.expertisePrompts.profile.topics}
			edit={(text) => db().updateScholarExpertise(scholar.getID(), 'topics', text.trim())}
			testid="scholar-topics"
		/>
		<EditableText
			inline={false}
			text={scholar.getMethods()}
			strings={(l) => l.view.expertisePrompts.profile.methods}
			edit={(text) => db().updateScholarExpertise(scholar.getID(), 'methods', text.trim())}
			testid="scholar-methods"
		/>
	{:else}
		{#each [{ text: scholar.getTopics(), testid: 'scholar-topics', topics: true }, { text: scholar.getMethods(), testid: 'scholar-methods', topics: false }] as field (field.testid)}
			<p data-testid={field.testid}>
				<strong>
					<Text
						path={(l) =>
							field.topics
								? l.view.expertisePrompts.profile.topicsHeader
								: l.view.expertisePrompts.profile.methodsHeader}
					/>
				</strong>:
				{#if field.text.trim() === ''}<em>
						<Text
							path={(l) =>
								field.topics
									? l.view.expertisePrompts.profile.noTopics
									: l.view.expertisePrompts.profile.noMethods}
						/>
					</em>{:else}{field.text}{/if}
			</p>
		{/each}
	{/if}

	{#if editable}
		{@const time = scholar.getStatusTime()}
		<Tip>
			{locale().page.scholar.tip.status}
			{#if time}{new Date(Date.parse(time)).toLocaleString()}{/if}
		</Tip>
		<Checkbox
			on={scholar.isAvailable()}
			change={(on) => db().updateScholarAvailability(scholar.getID(), on)}
			label={(l) => l.page.scholar.checkbox.available}
			testid="available-checkbox"
		/>

		<EditableText
			inline={false}
			text={scholar.getStatus()}
			strings={(l) => l.page.scholar.field.status}
			edit={(text) => db().updateScholarStatus(scholar.getID(), text)}
			testid="status"
		/>
	{:else if scholar.getStatus().trim().length === 0}
		<Feedback text={(l) => l.page.scholar.feedback.noStatus}></Feedback>
	{:else}
		<Paragraph text={() => scholar.getStatus()} />
	{/if}

	<!-- Deliberately outside the `editable` gate that hides Dashboard and Tasks: this
	     section is for whoever is READING the profile, which is usually not its owner.
	     `own` governs one thing only -- whether a record RR could not read is reported,
	     which is news to the scholar and an accusation to anyone else. -->
	<ORCIDProfile profile={orcid} own={editable} />

	{#if editable}
		<Dashboard
			stats={[
				{
					number: submissions?.length,
					title: locale().page.scholar.stat.submissions,
					link: `#submissions`
				},
				{
					number: Object.values(balances).reduce((sum, n) => sum + n, 0),
					title: (currencies?.length === 1
						? locale().page.scholar.stat.tokensOne
						: locale().page.scholar.stat.tokens
					).replace('{count}', `${currencies?.length ?? 0}`),
					link: `#tokens`
				},
				{
					number: transactions ?? undefined,
					title: locale().page.scholar.stat.transactions,
					link: `/scholar/${scholar.getID()}/transactions`
				}
			]}
		/>
	{/if}

	{#if editable}
		<Tasks
			scholar={scholar.getID()}
			{commitments}
			{minting}
			{pending}
			{outgoingPending}
			{exchangeTasks}
			{tasks}
			{attention}
			{invitations}
			{approvals}
			{compensating}
		></Tasks>
	{/if}

	<Commitments {commitments} {admins} {minting} self={editable}></Commitments>

	<!-- Only ever your own (#254). Who wrote a submission is what anonymous review hides, and
	     a venue's reviewers can read its submissions, so listing them here told every reviewer
	     who opened an author's profile which papers were theirs. The load does not even ask on
	     someone else's profile; this gate is the second line. -->
	{#if editable}
		<Subheader
			icon={SubmissionLabel}
			id="submissions"
			text={(l) => l.page.scholar.header.submissions}
		></Subheader>
		<Tip>{locale().page.scholar.tip.submissions}</Tip>
		{#if drafts.length > 0}
			<Subheader
				sub
				icon={SubmissionLabel}
				id="submissions-drafts"
				text={(l) => l.page.submissionDraft.header.drafts}
			></Subheader>
			<SubmissionDrafts {drafts} showVenue />
		{/if}
		{#if submissions === null}
			<Feedback text={(l) => l.page.scholar.feedback.submissionsNotLoaded}></Feedback>
		{:else}
			<Subheader
				sub
				icon={SubmissionLabel}
				id="submissions-active"
				text={(l) => l.page.scholar.header.activeSubmissions}
			></Subheader>
			{#if activeSubmissions.length === 0}
				<Feedback text={(l) => l.page.scholar.feedback.noActiveSubmissions}></Feedback>
			{:else}
				<ul data-testid="active-submissions">
					{#each activeSubmissions as submission (submission.id)}
						<li><SubmissionLink {submission}></SubmissionLink></li>
					{/each}
				</ul>
			{/if}
			<Subheader
				sub
				icon={SubmissionLabel}
				id="submissions-past"
				text={(l) => l.page.scholar.header.pastSubmissions}
			></Subheader>
			{#if pastSubmissions.length === 0}
				<Feedback text={(l) => l.page.scholar.feedback.noPastSubmissions}></Feedback>
			{:else}
				<ul data-testid="past-submissions">
					{#each pastSubmissions as submission (submission.id)}
						<li><SubmissionLink {submission}></SubmissionLink></li>
					{/each}
				</ul>
			{/if}
		{/if}
	{/if}

	<!-- Only ever your own. Balances are private (#109): the RLS policy admits a
	scholar to their own token rows and nobody else's, so this section rendered
	someone else's holdings as a confident "0 tokens" rather than as unknown. It is
	hidden instead of zeroed, because a wrong number is worse than no number. -->
	{#if editable}
		<Subheader icon={TokenLabel} id="tokens" text={(l) => l.page.scholar.header.tokens}></Subheader>

		{#if currencies === null}
			<Feedback text={(l) => l.page.scholar.feedback.tokensNotLoaded}></Feedback>
		{:else}
			<Paragraph text={(l) => l.page.scholar.paragraph.youHave} />
			<ul>
				{#each currencies as currency, index}
					<li data-testid={'currency-' + index}>
						<Tokens amount={balances[currency.id] ?? 0} {currency}></Tokens>
						<!-- Offered when a rate leaves this currency, whatever the balance: the
						     exchange page says how many it takes. -->
						{#if rates.some((rate) => rate.currency_from === currency.id)}
							<Link to="/currency/{currency.id}/exchange#convert" testid="convert-{index}">
								<Text path={(l) => l.page.scholar.paragraph.convert} />
							</Link>
						{/if}
					</li>
				{:else}
					<Tokens amount={0}></Tokens>
				{/each}
			</ul>
		{/if}
	{/if}

	{#if editable}
		<Cards>
			{#if currencies !== null}
				<Card
					subheader
					icon={TokenLabel}
					strings={(l) => l.page.scholar.card.gift}
					testid="scholar-gift-card"
				>
					<Gift
						{balances}
						purpose={locale().page.scholar.card.gift.purpose}
						success={locale().page.scholar.card.gift.success}
						{currencies}
						venues={(giftVenues ?? []).filter((venue) => venue.inactive === null)}
						transfer={(
							currency: CurrencyID,
							kind: 'venue' | 'scholar',
							giftRecipient: string,
							giftAmount: number,
							purpose: string
						) =>
							scholar
								? db().transferTokens(
										scholar.getID(),
										currency,
										scholar.getID(),
										'scholarid',
										giftRecipient,
										kind === 'venue' ? 'venueid' : 'emailorcid',
										giftAmount,
										purpose,
										undefined
									)
								: undefined}
					/>
				</Card>
			{/if}
		</Cards>

		{#if scholar.getEmail() !== null}
			<Subheader icon={SettingsLabel} text={(l) => l.page.scholar.header.settings}></Subheader>
			<VerifyEmail current={scholar.getEmail()} pending={pendingEmail} />

			<!-- Only shown once there is a verified address: there is nothing to opt out of
			     before mail can reach you at all. -->
			<Subheader icon={SettingsLabel} text={(l) => l.page.scholar.notifications.header}></Subheader>
			<Paragraph text={(l) => l.page.scholar.notifications.about} />
			{#each notificationControls as group (group.section)}
				<!-- A level below the Notifications heading above, not a sibling of it: these
				     name parts of that section rather than sections of their own, and a screen
				     reader navigating by heading would otherwise be told this page has five
				     unrelated settings sections.
				
				     The id is given rather than derived. Subheader builds one from the heading
				     text, and "Tokens" here would collide with the balances section's own
				     id="tokens" above — two elements with one id, so both anchor links land on
				     the first. -->
				<Subheader
					sub
					id="notifications-{group.section}"
					icon={NotificationSectionLabels[group.section]}
					text={(l) => l.page.scholar.notifications.section[group.section]}
				></Subheader>
				<!-- The labels below are fragments completing this legend ("Email me when…
				     someone transfers tokens to me"), so that the phrase is written once per
				     group rather than twenty-two times.
				
				     A fieldset is what makes that safe rather than merely shorter: a legend is
				     announced along with every control inside it, so someone tabbing onto a
				     checkbox still hears the whole sentence. Factoring the words into a plain
				     paragraph would have read fine down the page and left each checkbox saying
				     half a thing to anyone who arrived at it directly. -->
				<fieldset>
					<legend><Text path={(l) => l.page.scholar.notifications.prompt} /></legend>
					{#each group.controls as control (control.event)}
						<Checkbox
							on={control.on}
							change={(on) => db().updateNotificationSetting(scholar.getID(), control.event, on)}
							label={(l) => l.page.scholar.notifications.label[control.event]}
							testid="notify-{control.event}"
						/>
					{/each}
				</fieldset>
			{/each}
		{/if}

		{#if editable}
			<!-- The data rights the terms page promises (page.terms.paragraph.rights),
			     shown only to the scholar themselves. Erasure is deliberately placed
			     below everything else and behind the Button's confirm step: it cannot
			     be undone, and the ORCID identity behind the account goes with it. -->
			<Subheader icon={SettingsLabel} text={(l) => l.page.scholar.privacy.header}></Subheader>
			<Paragraph text={(l) => l.page.scholar.privacy.about}></Paragraph>
			<div class="privacy">
				<Button
					strings={(l) => l.page.scholar.privacy.export}
					action={() => {
						// A plain navigation rather than a fetch: the endpoint answers with
						// Content-Disposition: attachment, so the browser saves the file
						// without this page having to hold a copy of it in memory.
						window.location.href = `/scholar/${scholar.getID()}/export`;
					}}
				/>
				<Button
					strings={(l) => l.page.scholar.privacy.erase}
					action={async () => {
						// handle() returns false when the action failed, having already
						// posted the error to the feedback bus.
						const erased = await handle(db().eraseScholar(scholar.getID()));
						// The session outlives the identity behind it, so sign out rather
						// than leaving them on a page for an account that no longer exists.
						if (erased !== false) await auth().signOut();
					}}
				/>
			</div>
		{/if}
	{/if}
</Page>

<style>
	/* The fieldset is here for its legend, not for a box: the legend is what a screen reader
	   announces alongside each checkbox inside it, which is what lets the labels be fragments.
	   So the browser's default border and inset padding are removed and the legend is styled
	   as the quiet lead-in line it reads as. */
	fieldset {
		display: flex;
		flex-direction: column;
		align-items: flex-start;
		gap: var(--spacing);
		border: none;
		margin: 0;
		padding: 0;
	}

	legend {
		padding: 0;
		font-size: var(--small-font-size);
		color: var(--inactive-color);
	}

	.privacy {
		display: flex;
		flex-wrap: wrap;
		gap: var(--spacing);
		align-items: center;
	}
</style>
