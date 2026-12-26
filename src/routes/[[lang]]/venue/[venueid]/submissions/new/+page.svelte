<script lang="ts">
	import { page } from '$app/state';
	import NewSubmission from '../NewSubmission.svelte';
	import Page from '#lib/components/Page.svelte';
	import { venueBarName } from '#lib/data/venueBarLinks.js';
	import { type PageData } from './$types';
	import Feedback from '#lib/components/Feedback.svelte';
	import type { LocaleText } from '#lib/locales/Locale.js';

	let { data }: { data: PageData } = $props();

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
	<!-- Papers reviewed here are submitted through a form of their own (#291), not recorded
	     from another system with this one. -->
	<Page {title} context={venueBarName(venue)}>
		<Feedback
			text={(l) => l.page.venue.feedback.hostsReviews}
			testid="venue-hosts-reviews-notice"
		/>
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
