<script lang="ts">
	import type { DraftSummary } from '#lib/data/SupabaseCRUD.svelte.js';
	import { venuePath } from '#lib/data/venuePath.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import Date from './Date.svelte';
	import { SubmissionLabel } from './Labels';
	import Link from './Link.svelte';

	let {
		drafts,
		showVenue = false
	}: {
		drafts: DraftSummary[];
		/** Name each draft's venue, where the list isn't already inside one. */
		showVenue?: boolean;
	} = $props();

	const locale = getLocaleContext();
</script>

<ul data-testid="submission-drafts">
	{#each drafts as draft (draft.id)}
		<li>
			<Link
				to="/venue/{draft.venues
					? venuePath(draft.venues)
					: draft.venue}/submissions/draft/{draft.id}"
				icon={SubmissionLabel}
			>
				{draft.title.trim() || locale().page.submissionDraft.untitled}
			</Link>{#if showVenue && draft.venues}{' '}({draft.venues.title}){/if}{' '}<Text
				path={(l) => l.page.submissionDraft.edited}
			/>{' '}<Date time={draft.updated_at} />
		</li>
	{/each}
</ul>
