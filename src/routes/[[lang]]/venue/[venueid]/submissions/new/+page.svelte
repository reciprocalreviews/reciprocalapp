<script lang="ts">
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import Button from '#lib/components/Button.svelte';
	import { SubmissionLabel } from '#lib/components/Labels.js';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import Subheader from '#lib/components/Subheader.svelte';
	import SubmissionDrafts from '#lib/components/SubmissionDrafts.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { venuePath } from '#lib/data/venuePath.js';
	import { addError } from '#routes/feedback.svelte.js';
	import NewSubmission from '../NewSubmission.svelte';
	import Page from '#lib/components/Page.svelte';
	import { venueBarName } from '#lib/data/venueBarLinks.js';
	import { type PageData } from './$types';
	import Feedback from '#lib/components/Feedback.svelte';
	import type { LocaleText } from '#lib/locales/Locale.js';

	let { data }: { data: PageData } = $props();

	const db = getDB();

	let venue = $derived(data.venue);
	let submissionTypes = $derived(data.submissionTypes);
	let priorSubmissions = $derived(data.priorSubmissions);
	let scholarORCID = $derived(data.scholarORCID);
	/** Deep-link pre-fill from a reviewing-platform email (#113). */
	let initialManuscript = $derived(page.url.searchParams.get('manuscript') ?? '');
	/** Named as the buttons that lead here name it: the paper was already submitted to the
	 * venue's own system, so what happens here is paying for its review, or, where nobody
	 * pays, registering it. */
	const title = (l: LocaleText) =>
		venue?.payment_free ? l.page.newSubmission.titleFree : l.page.newSubmission.title;
</script>

{#if venue === null || submissionTypes === null}
	<Page {title}>
		<Feedback error text={(l) => l.page.newSubmission.feedback.notLoaded}></Feedback>
	</Page>
{:else if venue.inactive !== null}
	<!-- An inactive venue takes no new submissions (#42). The landing page no longer links
	     here while it is inactive, so this is for a saved link or a stale page. -->
	<Page {title} context={venueBarName(venue)}>
		<Feedback
			text={(l) => l.page.venue.feedback.closedToSubmissions}
			testid="venue-closed-to-submissions"
		/>
	</Page>
{:else if venue.hosts_reviews}
	<!-- Papers reviewed here are written up here, as drafts, not recorded from another system. -->
	<Page title={(l) => l.page.submissionDraft.title} context={venueBarName(venue)}>
		{#if !data.scholar}
			<Feedback text={(l) => l.page.submissionDraft.feedback.notLoggedIn} />
		{:else}
			<Paragraph text={(l) => l.page.submissionDraft.intro} />
			<Button
				strings={(l) => l.page.submissionDraft.button.start}
				testid="start-draft"
				action={async () => {
					const { data: id, error } = await db().createSubmissionDraft(venue.id);
					if (error) addError(error);
					else if (id) await goto(`/venue/${venuePath(venue)}/submissions/draft/${id}`);
				}}
			/>
			{#if data.drafts === null}
				<Feedback error text={(l) => l.page.submissionDraft.feedback.notLoaded} />
			{:else if data.drafts.length > 0}
				<Subheader
					id="drafts"
					icon={SubmissionLabel}
					text={(l) => l.page.submissionDraft.header.drafts}
				/>
				<SubmissionDrafts drafts={data.drafts} />
			{/if}
		{/if}
	</Page>
{:else}
	<Page {title} context={venueBarName(venue)}>
		<NewSubmission
			{venue}
			{submissionTypes}
			{priorSubmissions}
			{initialManuscript}
			{scholarORCID}
			conversions={data.conversions}
			currencyName={data.currencyName}
		></NewSubmission>
	</Page>
{/if}
