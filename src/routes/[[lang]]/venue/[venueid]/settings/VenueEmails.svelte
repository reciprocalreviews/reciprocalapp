<script lang="ts">
	import type { VenueEmailTemplateRow, VenueRow } from '#data/types.js';
	import Button from '#lib/components/Button.svelte';
	import EmailPreview from '#lib/components/EmailPreview.svelte';
	import Options from '#lib/components/Options.svelte';
	import RichTextField from '#lib/components/RichTextField.svelte';
	import Row from '#lib/components/Row.svelte';
	import Tag from '#lib/components/Tag.svelte';
	import TextField from '#lib/components/TextField.svelte';
	import Tip from '#lib/components/Tip.svelte';
	import { getDB } from '#lib/data/CRUD.js';
	import type { LocaleText } from '#lib/locales/Locale.js';
	import Text from '#lib/locales/Text.svelte';
	import { getLocaleContext } from '#routes/Contexts.js';
	import { handle } from '#routes/feedback.svelte.js';
	import { tick } from 'svelte';
	import {
		defaultWording,
		Emails,
		isVenueEmail,
		namesIn,
		unknownNames,
		VenueEmailGroups,
		VenueEmails,
		type Email,
		type EmailType,
		type VenueEmail,
		type VenueEmailType,
		type Wording
	} from '../../../../../email/templates';

	interface Props {
		venue: VenueRow;
		templates: VenueEmailTemplateRow[];
		/** Where replies to the venue's emails go */
		replyTo: string[];
	}

	let { venue, templates, replyTo }: Props = $props();

	const db = getDB();
	const locale = getLocaleContext();
	const text = $derived(locale().view.venueEmails);

	const all = Object.keys(VenueEmails).filter(isVenueEmail);
	const about = (template: VenueEmailType): VenueEmail => VenueEmails[template];

	const wordingOf = (template: VenueEmailType): Wording => {
		const row = templates.find((row) => row.template === template);
		return row ? { subject: row.subject, body: row.body } : defaultWording(template);
	};

	/** The email being worded, and its wording so far, apart from `templates`, which any live
	 * update can replace meanwhile. */
	let editing = $state<VenueEmailType>();
	let subject = $state('');
	let body = $state('');
	let before = $state.raw<Wording>({ subject: '', body: '' });
	/** Which version of a shared wording to preview */
	let version = $state<EmailType>();

	let field = $state<RichTextField>();
	let section = $state<HTMLElement>();

	const changed = $derived(subject !== before.subject || body !== before.body);
	const unknown = $derived(editing ? unknownNames(editing, `${subject}\n${body}`) : []);

	/** The database's rules, venue_email_templates_subject_check and _body_check. */
	const fits = (value: string, most: number) =>
		value.trim().length > 0 && value.trim().length <= most;
	const goodSubject = (value: string) =>
		fits(value, 200) ? undefined : (l: LocaleText) => l.view.venueEmails.field.subject.invalid;
	const goodBody = (value: string) =>
		fits(value, 10000) ? undefined : (l: LocaleText) => l.view.venueEmails.field.body.invalid;

	function edit(template: VenueEmailType) {
		before = wordingOf(template);
		({ subject, body } = before);
		version = template;
		editing = template;
	}

	async function close() {
		const closed = editing;
		editing = undefined;
		await tick();
		section?.querySelector<HTMLElement>(`[data-testid="email-edit-${closed}"]`)?.focus();
	}

	/** Details for a preview, in the order the email takes them. */
	function sample(template: VenueEmailType, event: EmailType): string[] {
		const { names, unsaid = [] } = about(template);
		const { urlArgs = [] }: Email = Emails[event];
		const known: Record<string, string> = { ...text.sample, venue: venue.title };
		return Array.from({ length: 8 }, (_, index) => {
			if (unsaid.includes(index + 1)) return '';
			if (urlArgs.includes(index + 1)) return window.location.origin;
			const name = names[index];
			// The rest are the parts of links, and numbers of tokens.
			return name ? (known[name] ?? '') : '10';
		});
	}
</script>

<div class="emails" bind:this={section} data-testid="venue-emails">
	{#each VenueEmailGroups as group (group)}
		<h4><Text path={(l) => l.view.venueEmails.group[group]} /></h4>
		<ul>
			{#each all.filter((template) => about(template).to === group) as template (template)}
				{@const reworded = templates.some((row) => row.template === template)}
				<li data-testid="email-{template}">
					<div class="about">
						<div class="what">
							<strong>{text.email[template].name}</strong>
							{#if reworded}<Tag testid="email-changed-{template}">{text.changed}</Tag>{/if}
							<div class="when">{text.email[template].when}</div>
						</div>
						{#if editing !== template}
							<Button
								strings={(l) => ({
									...l.view.venueEmails.button.edit,
									tip: `${l.view.venueEmails.button.edit.tip}: ${text.email[template].name}`
								})}
								active={editing === undefined || !changed}
								action={() => edit(template)}
								testid="email-edit-{template}"
							/>
						{/if}
					</div>
					{#if editing === template}
						<div class="editor">
							<TextField
								bind:text={subject}
								strings={(l) => l.view.venueEmails.field.subject}
								valid={goodSubject}
								stretch
								testid="email-subject"
							/>
							<RichTextField
								bind:this={field}
								bind:text={body}
								strings={(l) => l.view.venueEmails.field.body}
								under={1}
								valid={goodBody}
								testid="email-body"
							/>
							<div class="names" role="group" aria-label={text.insert.label}>
								<span>{text.insert.label}:</span>
								{#each namesIn(template) as name (name)}
									<Button
										small
										background={false}
										strings={() => ({
											label: `{${name}}`,
											tip: text.insert.tip.replace('{name}', `{${name}}`)
										})}
										action={() => field?.insert(`{${name}}`)}
										testid="email-insert-{name.replace(' ', '-')}"
									/>
								{/each}
								<Tip border={false}>{text.names}</Tip>
							</div>
							<div role="status">
								{#if unknown.length > 0}
									<Tip>
										<span data-testid="email-unknown">
											{text.unknown.replace(
												'{names}',
												unknown.map((name) => `{${name}}`).join(', ')
											)}
										</span>
									</Tip>
								{/if}
							</div>
							<h5>{text.preview.header}</h5>
							<Tip border={false}>{text.preview.note}</Tip>
							{#each about(template).also ?? [] as other (other)}
								<Options
									strings={(l) => l.view.venueEmails.preview.version}
									options={[
										{ value: template, label: text.preview.account },
										{ value: other, label: text.preview.noAccount }
									]}
									value={version}
									onChange={(value) => (version = value === other ? other : template)}
									testid="email-version"
								/>
							{/each}
							<EmailPreview
								event={version ?? template}
								args={sample(template, version ?? template)}
								wording={{ subject, body }}
								venue={{ title: venue.short_title || venue.title, url: window.location.origin }}
								{replyTo}
								testid="email-preview"
							/>
							<Row>
								<Button
									strings={(l) => l.view.venueEmails.button.save}
									active={changed &&
										goodSubject(subject) === undefined &&
										goodBody(body) === undefined}
									action={async () => {
										// On failure, handle() says why, and the wording stays here to try again.
										if (
											await handle(
												db().saveVenueEmailTemplate(venue.id, template, { subject, body })
											)
										)
											await close();
									}}
									testid="email-save"
								/>
								<Button
									strings={(l) => l.view.venueEmails.button[changed ? 'discard' : 'cancel']}
									background={changed}
									action={close}
									testid="email-close"
								/>
								{#if reworded}
									<Button
										strings={(l) => l.view.venueEmails.button.reset}
										action={async () => {
											if (await handle(db().resetVenueEmailTemplate(venue.id, template)))
												await close();
										}}
										testid="email-reset"
									/>
								{/if}
							</Row>
						</div>
					{/if}
				</li>
			{/each}
		</ul>
	{/each}
</div>

<style>
	.emails,
	.editor {
		display: flex;
		flex-direction: column;
		gap: var(--spacing);
	}

	h4,
	h5 {
		margin: 0;
	}

	ul {
		list-style: none;
		margin: 0;
		padding: 0;
	}

	li {
		padding: var(--spacing-half) 0;
		border-bottom: 1px solid var(--border-color);
	}

	.about {
		display: flex;
		align-items: baseline;
		gap: var(--spacing);
	}

	.what {
		flex: 1;
		min-width: 0;
	}

	.when {
		font-size: var(--small-font-size);
	}

	.editor {
		padding: var(--spacing) 0;
	}

	.names {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: var(--spacing-half);
		font-size: var(--small-font-size);
	}
</style>
