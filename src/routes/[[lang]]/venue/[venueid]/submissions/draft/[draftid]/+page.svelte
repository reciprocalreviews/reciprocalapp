<script lang="ts">
	import Feedback from '#lib/components/Feedback.svelte';
	import Page from '#lib/components/Page.svelte';
	import { venueBarName } from '#lib/data/venueBarLinks.js';
	import type { PageData } from './$types';
	import DraftForm from './DraftForm.svelte';

	let { data }: { data: PageData } = $props();
</script>

{#if data.venue === null || data.draft === null || data.scholar === null}
	<Page title={(l) => l.page.submissionDraft.title}>
		<Feedback
			error
			text={(l) =>
				data.scholar
					? l.page.submissionDraft.feedback.notFound
					: l.page.submissionDraft.feedback.notLoggedIn}
			testid="draft-not-found"
		/>
	</Page>
{:else}
	<Page title={(l) => l.page.submissionDraft.title} context={venueBarName(data.venue)}>
		<!-- Keyed, because the form keeps its own copy of the draft it opened with. -->
		{#key data.draft.id}
			<DraftForm
				venue={data.venue}
				draft={data.draft}
				submissionTypes={data.submissionTypes}
				priorSubmissions={data.priorSubmissions}
				questions={data.questions}
				kinds={data.kinds}
				files={data.files}
				submitter={data.scholar.id}
				funds={data.funds}
			/>
		{/key}
	</Page>
{/if}
