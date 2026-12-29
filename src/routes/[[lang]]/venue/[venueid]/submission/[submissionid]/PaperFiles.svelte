<script lang="ts">
	import type {
		AccessibilityRequest,
		FileKindRow,
		PaperFile,
		PaperFilesStatus,
		PDFReportSetting,
		SubmissionID
	} from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import Feedback from '#lib/components/Feedback.svelte';
	import FileUpload from '#lib/components/FileUpload.svelte';
	import Note from '#lib/components/Note.svelte';
	import { opens } from '#lib/components/opens.js';
	import PDFReport from '#lib/components/PDFReport.svelte';
	import Row from '#lib/components/Row.svelte';
	import SendEmail from '#lib/components/SendEmail.svelte';
	import Status from '#lib/components/Status.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import { accessibleLimits, fileSize, formatOf } from '#lib/data/fileKinds.js';
	import { fetchFile } from '#lib/data/fileTransfer.js';
	import {
		authorsNotice,
		type EmailVenue,
		type PaperMail,
		type PaperNames
	} from '#lib/data/paperMail.js';
	import { PDFCheck } from '#lib/data/PDFCheck.svelte.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { addError, handle } from '#routes/feedback.svelte.js';
	import type { Snippet } from 'svelte';

	/** A submitted paper's files: every version the viewer may open, its authors' controls to add
	 * one, and its editors' to let them once the files have locked. */
	let {
		submission,
		files,
		status,
		kinds,
		request,
		canAsk,
		isAuthor,
		decides,
		authors,
		reports,
		mail,
		venue,
		names
	}: {
		submission: SubmissionID;
		/** Latest first within each kind */
		files: PaperFile[];
		/** Whether files can be added, or null for a viewer who isn't told */
		status: PaperFilesStatus | null;
		/** What the venue takes now, which an author may add */
		kinds: FileKindRow[];
		/** The latest request for an accessible version, if the viewer is told of one */
		request: AccessibilityRequest | null;
		/** Whether the viewer is assigned, and so may ask for one */
		canAsk: boolean;
		isAuthor: boolean;
		/** Whether the viewer edits this paper */
		decides: boolean;
		/** The names of who wrote the paper, for a check of a PDF */
		authors: string[];
		/** What the venue makes of the reports on authors' PDFs */
		reports: PDFReportSetting;
		/** What the emails about it say */
		mail: PaperMail | null;
		venue: EmailVenue;
		names: PaperNames;
	} = $props();

	/** Whether an editor is seeing the email that allowing a new file sends. */
	let allowing = $state(false);

	const db = getDB();
	const locale = getLocaleContext();
	const text = $derived(locale().page.submission.files);

	/** Its reports can name the authors, so they are only for people who may know them. */
	const checking = $derived(isAuthor || decides);
	const adding = $derived(isAuthor && (status === 'open' || status === 'allowed'));

	const asked = $derived(request?.state === 'open' ? request : null);

	/** Each kind there is a file of, then those an author could still add. */
	const groups = $derived.by(() => {
		const groups: {
			id: string;
			name: string;
			versions: PaperFile[];
			/** Accessible versions of its PDF */
			accessible: PaperFile[];
			kind?: FileKindRow;
		}[] = [];
		for (const file of files) {
			let group = groups.find(({ id }) => id === file.kind);
			if (!group) {
				group = {
					id: file.kind,
					name: file.kind_name,
					versions: [],
					accessible: [],
					kind: kinds.find(({ id }) => id === file.kind)
				};
				groups.push(group);
			}
			(file.alternative ? group.accessible : group.versions).push(file);
		}
		if (adding)
			for (const kind of kinds)
				if (!groups.some(({ id }) => id === kind.id))
					groups.push({ id: kind.id, name: kind.name, versions: [], accessible: [], kind });
		return groups;
	});
	type Group = (typeof groups)[number];

	/** One place for a file: a kind's own, or the accessible version of its PDF. */
	const place = (kind: string, alternative: boolean) => (alternative ? `${kind}-accessible` : kind);

	/** What was found in the latest PDF in each place, since this page was opened. */
	let checks = $state<Record<string, PDFCheck | undefined>>({});

	async function send(
		kind: string,
		alternative: boolean,
		file: File,
		onProgress: (sent: number) => void
	) {
		const at = place(kind, alternative);
		const before = checks[at];
		const check = formatOf(file.name) === 'pdf' ? new PDFCheck(file) : undefined;
		checks[at] = check;
		const result = await db().uploadPaperFile(submission, kind, alternative, file, onProgress);
		// The latest version is still the one it was.
		if (result.error && checks[at] === check) checks[at] = before;
		return result;
	}

	async function inspect(file: PaperFile) {
		const { data, error } = await db().getFileAddress(file.id);
		if (error) return addError(error);
		if (data) checks[place(file.kind, file.alternative)] = new PDFCheck(fetchFile(data));
	}

	async function download(file: PaperFile) {
		const { data, error } = await db().getFileAddress(file.id);
		if (error) return addError(error);
		// Sent as an attachment, so the page stays where it is.
		if (data) location.assign(data);
	}
</script>

{#snippet version(file: PaperFile, latest: boolean, upload?: Snippet)}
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
		{#if latest && checking && file.format === 'pdf' && !checks[place(file.kind, file.alternative)]}
			<Button
				small
				strings={(l) => l.page.submission.files.check}
				action={() => inspect(file)}
				testid="paper-file-check"
			/>
		{/if}
		{@render upload?.()}
	</div>
{/snippet}

{#snippet versions(group: Group, index: number, alternative: boolean, canAdd: boolean)}
	{@const [latest, ...earlier] = alternative ? group.accessible : group.versions}
	{@const at = place(group.id, alternative)}
	{@const limits = alternative ? accessibleLimits(group.kind) : group.kind}
	{@const testid = alternative ? 'paper-accessible' : 'paper-file'}
	{@const check = checks[at]}
	{#snippet uploader()}
		{#if canAdd && limits}
			<FileUpload
				kind={limits}
				label={(l) => (latest ? l.page.submission.files.replace : l.page.submission.files.choose)}
				labelledby="paper-file-{at}"
				send={(file, onProgress) => send(group.id, alternative, file, onProgress)}
				done={text.uploaded}
				{testid}
				{index}
			/>
		{/if}
	{/snippet}
	{#if latest}
		{@render version(latest, true, uploader)}
		{#if latest.format === 'zip'}<Note path={(l) => l.page.submission.files.zip} />{/if}
	{:else}
		<div class="row">{@render uploader()}</div>
	{/if}
	{#if checking && check}
		<PDFReport
			{check}
			authors={(group.versions[0]?.audience ?? group.kind?.audience) === 'assigned'
				? authors
				: null}
			testid="{testid}-report-{index}"
			about={isAuthor && reports === 'off' ? 'names' : 'all'}
		/>
	{/if}
	{#if earlier.length > 0}
		<details data-testid="{testid}-earlier">
			<summary>{text.earlier.replace('{count}', earlier.length.toString())}</summary>
			{#each earlier as file (file.id)}{@render version(file, false)}{/each}
		</details>
	{/if}
{/snippet}

{#if files.length > 0}
	<Note path={(l) => l.page.submission.files.recorded} />
{/if}
{#each groups as group, index (group.id)}
	{@const latest = group.versions[0]}
	{@const isPDF = group.versions.some((file) => file.format === 'pdf')}
	{@const wanted = asked?.kind === group.id}
	{@const canAddAccessible = isAuthor && isPDF && (adding || wanted)}
	{@const at = place(group.id, true)}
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
		{@render versions(group, index, false, adding)}
		{#if group.accessible.length > 0 || canAddAccessible || wanted}
			<div
				class="file accessible"
				role="group"
				aria-labelledby="paper-file-{at}"
				data-testid="paper-accessible-{index}"
			>
				<strong id="paper-file-{at}">
					{text.accessible.header.replace('{name}', () => group.name)}
				</strong>
				{#if wanted && asked}
					<div data-testid="accessible-asked">
						<Feedback
							inline={false}
							text={(l) =>
								l.page.submission.files.accessible.asked[
									isAuthor ? 'author' : decides ? 'editor' : 'assigned'
								].replace('{date}', new Date(`${asked.asked_on}T00:00`).toLocaleDateString())}
						/>
					</div>
				{/if}
				{#if group.accessible.length > 0 || canAddAccessible}
					{@render versions(group, index, true, canAddAccessible)}
				{/if}
				{#if canAddAccessible}
					<Note path={(l) => l.page.submission.files.accessible.adding} />
				{/if}
				{#if wanted && decides}
					<Row>
						<Button
							small
							strings={(l) => l.page.submission.files.accessible.close}
							testid="accessible-close"
							action={async () => {
								await handle(db().closeAccessibilityRequest(submission));
							}}
						/>
					</Row>
				{/if}
			</div>
		{/if}
		{#if canAsk && isPDF && !asked}
			{#if request?.state === 'closed' && request.kind === group.id}
				<div data-testid="accessible-closed">
					<Note path={(l) => l.page.submission.files.accessible.closed} />
				</div>
			{/if}
			<details data-testid="accessible-ask-{index}">
				<summary>{text.accessible.cannot}</summary>
				<Note path={(l) => l.page.submission.files.accessible.sharing} />
				<Button
					small
					strings={(l) => l.page.submission.files.accessible.ask}
					testid="accessible-ask-button-{index}"
					action={async () => {
						await handle(db().requestAccessibleVersion(submission, group.id));
					}}
				/>
			</details>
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
				strings={status === 'locked'
					? opens((l) => l.page.submission.files.allow)
					: (l) => l.page.submission.files.stop}
				active={!allowing}
				testid="allow-new-files"
				action={async () => {
					if (status === 'locked') allowing = true;
					else await handle(db().allowNewFiles(submission, false));
				}}
			/>
		</Row>
		{#if allowing}
			<SendEmail
				notices={[authorsNotice('NewFilesAllowed', names)]}
				{mail}
				{venue}
				strings={(l) => l.page.submission.files.allow}
				action={(messages) => handle(db().allowNewFiles(submission, true, messages))}
				close={() => {
					allowing = false;
				}}
				testid="allow-new-files"
			/>
		{/if}
	{/if}
{/if}

<style>
	.file {
		width: 100%;
		display: flex;
		flex-direction: column;
		gap: var(--spacing-half);
	}

	.accessible {
		/* Its indent comes out of its width. */
		box-sizing: border-box;
		margin-top: var(--spacing-half);
		padding-inline-start: var(--spacing);
		border-inline-start: var(--border-width) solid var(--border-color);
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
