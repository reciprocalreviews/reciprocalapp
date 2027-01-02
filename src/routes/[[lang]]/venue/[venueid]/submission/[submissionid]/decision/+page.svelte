<script lang="ts">
	import Feedback from '#lib/components/Feedback.svelte';
	import Link from '#lib/components/Link.svelte';
	import Page from '#lib/components/Page.svelte';
	import { awaitsAnswer } from '#lib/data/review.js';
	import { venueBarName } from '#lib/data/venueBarLinks.js';
	import { venuePath } from '#lib/data/venuePath.js';
	import Text from '#lib/locales/Text.svelte';
	import type { PageData } from './$types';
	import DecisionForm from './DecisionForm.svelte';

	let { data }: { data: PageData } = $props();

	/** Whether someone other than the viewer edits this paper, and so closes it out. */
	const editors = $derived(
		data.assignments.filter(
			(a) => a.approved && data.roles.some((r) => r.id === a.role && r.priority === 0)
		)
	);
	const othersClose = $derived.by(() => {
		const handles =
			(data.scholar !== null && data.venue?.admins.includes(data.scholar.id)) ||
			editors.some((a) => a.scholar === data.scholar?.id);
		return !handles || editors.some((a) => a.scholar !== data.scholar?.id);
	});
</script>

{#if data.submission === null || data.written === null || data.venue === null}
	<Page title={(l) => l.page.decision.title.decides}>
		<Feedback
			error
			text={(l) => (data.scholar ? l.page.decision.notFound : l.page.decision.notLoggedIn)}
			testid="decision-not-found"
		/>
	</Page>
{:else}
	<Page
		title={(l) =>
			l.page.decision.title[
				data.submission.stage === 'decided' && data.written.open ? 'corrects' : data.written.part
			]}
		context={venueBarName(data.venue)}
	>
		{#if !data.written.open}
			<Feedback text={(l) => l.page.decision.closed} testid="decision-closed" />
			<Link to="/venue/{venuePath(data.venue)}/submission/{data.submission.id}">
				<Text path={(l) => l.page.decision.paper} />
			</Link>
		{:else}
			<!-- Keyed, because the form keeps its own copy of what it opened with. -->
			{#key data.submission.id}
				<DecisionForm
					venue={data.venue}
					submission={data.submission}
					written={data.written}
					recommendations={data.recommendations}
					previous={data.released[0] ?? null}
					decisions={data.decisions}
					types={data.types}
					mail={data.mail}
					viewer={data.scholar?.id ?? null}
					by={{ name: data.scholar?.name ?? '', email: data.scholar?.email ?? '' }}
					unanswered={data.reviews.filter(awaitsAnswer).length}
					{othersClose}
					editors={editors
						.filter((a) => !a.completed)
						.map((a) => ({
							scholar: a.scholar,
							role: data.roles.find((r) => r.id === a.role)?.name ?? ''
						}))}
					reviewers={new Set(
						data.reviews.flatMap(({ scholar }) =>
							scholar === null || scholar === data.scholar?.id ? [] : [scholar]
						)
					).size}
				/>
			{/key}
		{/if}
	</Page>
{/if}
