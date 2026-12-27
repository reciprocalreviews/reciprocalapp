<script lang="ts">
	import type {
		FileKindRow,
		PaperFile,
		PaperFilesStatus,
		PDFReportSetting,
		SubmissionID
	} from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import FileUpload from '#lib/components/FileUpload.svelte';
	import Note from '#lib/components/Note.svelte';
	import PDFReport from '#lib/components/PDFReport.svelte';
	import Row from '#lib/components/Row.svelte';
	import Status from '#lib/components/Status.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { fileSize, formatOf } from '#lib/data/fileKinds.js';
	import { fetchFile } from '#lib/data/fileTransfer.js';
	import { PDFCheck } from '#lib/data/PDFCheck.svelte.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { addError, handle } from '#routes/feedback.svelte.js';

	/** A submitted paper's files: every version the viewer may open, its authors' controls to add
	 * one, and its editors' to let them once the files have locked. */
	let {
		submission,
		files,
		status,
		kinds,
		isAuthor,
		decides,
		authors,
		reports
	}: {
		submission: SubmissionID;
		/** Latest first within each kind */
		files: PaperFile[];
		/** Whether files can be added, or null for a viewer who isn't told */
		status: PaperFilesStatus | null;
		/** What the venue takes now, which an author may add */
		kinds: FileKindRow[];
		isAuthor: boolean;
		/** Whether the viewer edits this paper */
		decides: boolean;
		/** The names of who wrote the paper, for a check of a PDF */
		authors: string[];
		/** What the venue makes of the reports on authors' PDFs */
		reports: PDFReportSetting;
	} = $props();

	const db = getDB();
	const locale = getLocaleContext();
	const text = $derived(locale().page.submission.files);

	/** Its reports can name the authors, so they are only for people who may know them. */
	const checking = $derived(isAuthor || decides);
	const adding = $derived(isAuthor && (status === 'open' || status === 'allowed'));

	/** Each kind there is a file of, then those an author could still add. */
	const groups = $derived.by(() => {
		const groups: { id: string; name: string; versions: PaperFile[]; kind?: FileKindRow }[] = [];
		for (const file of files) {
			const group = groups.find(({ id }) => id === file.kind);
			if (group) group.versions.push(file);
			else
				groups.push({
					id: file.kind,
					name: file.kind_name,
					versions: [file],
					kind: kinds.find(({ id }) => id === file.kind)
				});
		}
		if (adding)
			for (const kind of kinds)
				if (!groups.some(({ id }) => id === kind.id))
					groups.push({ id: kind.id, name: kind.name, versions: [], kind });
		return groups;
	});

	/** What was found in the latest PDF of each kind, since this page was opened. */
	let checks = $state<Record<string, PDFCheck | undefined>>({});

	async function send(kind: FileKindRow, file: File, onProgress: (sent: number) => void) {
		const before = checks[kind.id];
		const check = formatOf(file.name) === 'pdf' ? new PDFCheck(file) : undefined;
		checks[kind.id] = check;
		const result = await db().uploadPaperFile(submission, kind.id, file, onProgress);
		// The latest version is still the one it was.
		if (result.error && checks[kind.id] === check) checks[kind.id] = before;
		return result;
	}

	async function inspect(file: PaperFile) {
		const { data, error } = await db().getFileAddress(file.id);
		if (error) return addError(error);
		if (data) checks[file.kind] = new PDFCheck(fetchFile(data));
	}

	async function download(file: PaperFile) {
		const { data, error } = await db().getFileAddress(file.id);
		if (error) return addError(error);
		// Sent as an attachment, so the page stays where it is.
		if (data) location.assign(data);
	}
</script>

{#snippet uploader(kind: FileKindRow, index: number, replacing: boolean)}
	<FileUpload
		{kind}
		label={(l) => (replacing ? l.page.submission.files.replace : l.page.submission.files.choose)}
		labelledby="paper-file-{kind.id}"
		send={(file, onProgress) => send(kind, file, onProgress)}
		done={text.uploaded}
		testid="paper-file"
		{index}
	/>
{/snippet}

{#snippet version(file: PaperFile, latest: boolean, kind?: FileKindRow, index = 0)}
	<div class="row" data-testid="paper-file-version">
		<span class="name">{file.original_name ?? file.name}</span>
		<span>
			{text.version
				.replace('{version}', file.version.toString())
				.replace('{date}', new Date(file.ready_at).toLocaleDateString())}
		</span>
		<span>{fileSize(file.size)}</span>
		{#if file.since_assigned}
			<Status neutral label={(l) => l.page.submission.files.isNew} />
		{/if}
		<Button
			small
			strings={(l) => l.page.submission.files.download}
			action={() => download(file)}
			testid="paper-file-download"
		/>
		{#if latest && checking && file.format === 'pdf' && !checks[file.kind]}
			<Button
				small
				strings={(l) => l.page.submission.files.check}
				action={() => inspect(file)}
				testid="paper-file-check"
			/>
		{/if}
		{#if adding && kind}{@render uploader(kind, index, true)}{/if}
	</div>
{/snippet}

{#if files.length > 0}
	<Note path={(l) => l.page.submission.files.recorded} />
{/if}
{#each groups as group, index (group.id)}
	{@const [latest, ...earlier] = group.versions}
	<div
		class="file"
		role="group"
		aria-labelledby="paper-file-{group.id}"
		data-testid="paper-file-{index}"
	>
		<div>
			<strong id="paper-file-{group.id}">{group.name}</strong>
			<!-- Anyone who can open every file should know who else opens each. -->
			{#if latest && (isAuthor || decides)}
				<small>{locale().page.submission.answers.audience[latest.audience]}</small>
			{/if}
		</div>
		{#if latest}
			{@render version(latest, true, group.kind, index)}
			{#if latest.format === 'zip'}<Note path={(l) => l.page.submission.files.zip} />{/if}
		{/if}
		{#if checking && checks[group.id]}
			{@const check = checks[group.id]}
			{#if check}<PDFReport
					{check}
					authors={(latest?.audience ?? group.kind?.audience) === 'assigned' ? authors : null}
					testid="paper-file-report-{index}"
					about={isAuthor && reports === 'off' ? 'names' : 'all'}
				/>{/if}
		{/if}
		{#if earlier.length > 0}
			<details data-testid="paper-file-earlier">
				<summary>{text.earlier.replace('{count}', earlier.length.toString())}</summary>
				{#each earlier as file (file.id)}{@render version(file, false)}{/each}
			</details>
		{/if}
		{#if !latest && group.kind}
			<div class="row">{@render uploader(group.kind, index, false)}</div>
		{/if}
	</div>
{/each}

{#if status !== null && status !== 'closed'}
	{#if isAuthor}
		<div data-testid="files-status">
			<Note path={(l) => l.page.submission.files.author[status]} />
		</div>
	{:else if decides && status !== 'open'}
		<Row>
			<span data-testid="files-status">
				<Text path={(l) => l.page.submission.files.editor[status]} />
			</span>
			<Button
				small
				strings={(l) =>
					status === 'locked' ? l.page.submission.files.allow : l.page.submission.files.stop}
				testid="allow-new-files"
				action={async () => {
					await handle(db().allowNewFiles(submission, status === 'locked'));
				}}
			/>
		</Row>
	{/if}
{/if}

<style>
	.file {
		width: 100%;
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
	}

	.row {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: var(--spacing-half) var(--spacing);
	}

	.name {
		overflow-wrap: anywhere;
	}

	summary {
		cursor: pointer;
	}

	details .row {
		margin-top: var(--spacing-half);
	}
</style>
