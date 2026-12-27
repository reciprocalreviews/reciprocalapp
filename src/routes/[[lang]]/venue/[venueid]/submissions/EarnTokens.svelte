<script lang="ts">
	import type { VenueRow } from '#data/types.js';
	import Paragraph from '#lib/components/Paragraph.svelte';
	import type { Conversion } from '#lib/data/conversions.js';
	import { venuePath } from '#lib/data/venuePath.js';

	/** What a submitter who can't pay their share can do about it. */
	let {
		venue,
		conversions,
		currencyName
	}: { venue: VenueRow; conversions: Conversion[]; currencyName: string } = $props();
</script>

<!-- Being short is a dead end without this: volunteering to review is how a scholar earns the
     tokens to submit. -->
<Paragraph
	text={(l) => l.page.newSubmission.note.earnTokens}
	inputs={{ venue: `/venue/${venuePath(venue)}` }}
/>
<!-- Or they may already hold the tokens, in another community's currency. -->
{#each conversions as conversion, index (conversion.currency)}
	<div data-testid="convert-offer-{index}">
		<Paragraph
			text={(l) => l.page.newSubmission.note.convert}
			inputs={{
				held: conversion.held.toLocaleString(),
				name: conversion.name,
				gets: conversion.gets.toLocaleString(),
				currency: currencyName,
				link: `/currency/${conversion.currency}/exchange#convert`
			}}
		/>
	</div>
{/each}
