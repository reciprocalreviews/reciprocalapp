<script lang="ts">
	import type { FileDownload, VenueID } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import Row from '#lib/components/Row.svelte';
	import ScholarLink from '#lib/components/ScholarLink.svelte';
	import Table from '#lib/components/Table.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { addError } from '#routes/feedback.svelte.js';

	/** For a steward tracing a leak: everyone who opened a paper's files. */
	let { venue }: { venue: VenueID } = $props();

	const db = getDB();
	const locale = getLocaleContext();
	const text = $derived(locale().page.venue.downloads);

	let manuscript = $state('');
	let downloads = $state<FileDownload[]>();

	async function find() {
		downloads = undefined;
		const { data, error } = await db().getFileDownloads(venue, manuscript);
		if (error) return addError(error);
		downloads = data;
	}
</script>

<Row>
	<TextField
		strings={(l) => l.page.venue.downloads.manuscript}
		bind:text={manuscript}
		testid="downloads-manuscript"
	/>
	<Button
		strings={(l) => l.page.venue.downloads.find}
		active={manuscript.trim() !== ''}
		action={find}
		testid="downloads-find"
	/>
</Row>
{#if downloads?.length === 0}
	<Feedback inline={false} text={(l) => l.page.venue.downloads.none} testid="downloads-none" />
{:else if downloads}
	<div data-testid="downloads">
		<Table>
			{#snippet header()}
				<th>{text.headers.at}</th>
				<th>{text.headers.scholar}</th>
				<th>{text.headers.file}</th>
			{/snippet}
			{#each downloads as download (download.id)}
				<tr>
					<td>{new Date(download.at).toLocaleString()}</td>
					<td>
						{#if download.scholar}<ScholarLink id={download.scholar} />{:else}{text.erased}{/if}
					</td>
					<td>{download.file}</td>
				</tr>
			{/each}
		</Table>
	</div>
{/if}
