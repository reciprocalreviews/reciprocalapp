import { VenueEmailEvents } from './templates';

/**
 * The SQL that seeds `public.email_templates` from VenueEmails, so the database can tell which
 * emails a venue has a wording for. Generated and tested for the reason notificationSeeds.ts
 * gives: a copy that drifts fails silently, here by sending our wording instead of a venue's.
 *
 * Run `node scripts/wording-seeds.js`, then paste it over the seed in
 * supabase/schemas/venue_email_templates.sql and into a new migration.
 */
export function wordingSeedSQL(): string {
	const rows = [...VenueEmailEvents].sort((a, b) => a.event.localeCompare(b.event));
	return [
		'insert into public.email_templates (event, template) values',
		rows.map(({ event, template }) => `\t('${event}', '${template}')`).join(',\n'),
		'on conflict (event) do update set template = excluded.template;',
		'',
		`delete from public.email_templates where event not in (${rows.map(({ event }) => `'${event}'`).join(', ')});`
	].join('\n');
}
