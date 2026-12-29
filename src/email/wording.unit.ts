import { readFileSync } from 'node:fs';
import { describe, expect, test } from 'vitest';
import en from '../../static/locales/en.json';
import { htmlToText, renderBrandedEmail } from './emailShell';
import {
	defaultWording,
	Emails,
	isFixed,
	isVenueEmail,
	namesIn,
	renderEmail,
	unknownNames,
	VenueEmailEvents,
	VenueEmailGroups,
	VenueEmails,
	type Email,
	type VenueEmailType
} from './templates';
import { renderWording } from './wording';
import { wordingSeedSQL } from './wordingSeeds';

const TEMPLATES = Object.keys(VenueEmails).filter(isVenueEmail);
const LINK = `https://reciprocal.reviews/invitation/${'a'.repeat(64)}`;

/** A distinct value for each argument, and a real link where one goes. */
const sample = (event: keyof typeof Emails) => {
	const { urlArgs = [] }: Email = Emails[event];
	return Array.from({ length: 8 }, (_, i) => (urlArgs.includes(i + 1) ? LINK : `value${i + 1}`));
};
const text = (html: string) => htmlToText(html).split('\n').filter(Boolean);
const invite = (body: string, args = sample('ReviewInvited'), subject = 'Hello') =>
	renderWording('ReviewInvited', args, { subject, body });

describe('the emails a venue can reword', () => {
	test.each(VenueEmailEvents)('$event says the same in our own wording', ({ event, template }) => {
		const args = sample(event);
		const ours = renderEmail(event, args);
		const theirs = renderWording(event, args, defaultWording(template));
		expect(theirs.subject).toBe(ours.subject);
		const body = renderBrandedEmail(ours.subject, ours.message);
		const reworded = renderBrandedEmail(theirs.subject, { html: theirs.bodyHtml });
		// The fixed lines follow the rest, so the order may differ and nothing else.
		expect(text(reworded.html).sort()).toEqual(text(body.html).sort());
	});

	test.each(TEMPLATES)('%s names every value its wording uses', (template) => {
		const { subject, body } = defaultWording(template);
		expect(body.trim()).not.toBe('');
		expect(unknownNames(template, `${subject}\n${body}`)).toEqual([]);
		expect(new Set(namesIn(template)).size).toBe(namesIn(template).length);
	});

	test.each(VenueEmailEvents)('$event keeps its button and its facts', ({ event }) => {
		const { paragraphs, omitWhenBlank = [] }: Email = Emails[event];
		for (const paragraph of paragraphs)
			if (
				paragraph.startsWith('<rr-button') ||
				omitWhenBlank.some((n) => paragraph.includes(`$${n}`))
			)
				expect(isFixed(event, paragraph)).toBe(true);
	});

	test('someone without an account is always told how to answer', () => {
		const { bodyHtml } = renderWording('ReviewInvitedByEmail', sample('ReviewInvitedByEmail'), {
			subject: 'Hi',
			body: 'Please help.'
		});
		const said = htmlToText(bodyHtml);
		expect(said).toContain('Please help.');
		expect(said).toContain('You can decline without an account');
		expect(said).toContain("please don't forward it");
		expect(bodyHtml).toContain(`href="${LINK}"`);
	});

	test('each has a name and says when it is sent', () => {
		const described: Record<string, { name: string; when: string }> = en.view.venueEmails.email;
		expect(Object.keys(described).sort()).toEqual([...TEMPLATES].sort());
		for (const group of VenueEmailGroups)
			expect(TEMPLATES.some((t: VenueEmailType) => VenueEmails[t].to === group)).toBe(true);
	});

	test('only those can be reworded', () => {
		expect(() => renderWording('VerifyEmail', [], { subject: '', body: '' })).toThrow();
	});
});

describe('a venue’s wording', () => {
	test('can be formatted, and puts values where it names them', () => {
		const { bodyHtml, subject } = invite(
			'Dear colleague,\n\n**{paper}** needs:\n\n1. rigor\n2. *care*',
			undefined,
			'{venue}: {paper}'
		);
		expect(subject).toBe('value2: value1');
		expect(bodyHtml).toContain('<strong>value1</strong>');
		expect(bodyHtml).toMatch(/<ol style="[^"]+">/);
	});

	test('gives no formatting, markup or link to a value', () => {
		const args = sample('ReviewInvited');
		args[0] = '**Bold** <img src=x> https://evil.example/a [x](https://evil.example)';
		const { bodyHtml } = invite('About {paper}, `{paper}`', args);
		expect(bodyHtml).not.toContain('<strong>');
		expect(bodyHtml).not.toContain('<img');
		expect(bodyHtml).not.toContain('evil.example"');
		expect(bodyHtml).not.toContain('https://evil.example');
	});

	test('cannot carry markup of its own, or our button', () => {
		const { bodyHtml } = invite(
			'<script>x</script>\n\n<rr-button href="https://evil.example">Go</rr-button>'
		);
		expect(bodyHtml).not.toContain('<script');
		expect(bodyHtml).not.toContain('<rr-button');
	});

	test('says where each link goes', () => {
		const said = (body: string) => invite(body).bodyHtml;
		expect(said('[our guidelines](https://example.org/a?b=1)')).toContain(
			'our guidelines</a> (example.org)'
		);
		expect(said('[https://good.example](https://evil.example)')).toContain('</a> (evil.example)');
		expect(said('[write](mailto:ed@example.org)')).toContain('</a> (ed@example.org)');
		// It already says so.
		expect(said('See https://example.org/a')).not.toContain('</a> (');
		// A look-alike letter shows as what it is.
		expect(said('[x](https://ex\u0430mple.org)')).toContain('(xn--');
	});

	test('keeps a name nobody defined, and its subject to one line', () => {
		expect(unknownNames('ReviewInvited', '{paper} {title} {title} {due date}')).toEqual(['title']);
		const { subject, bodyHtml } = invite('{title}', undefined, 'A\r\nBcc: x {title}');
		expect(subject).toBe('A Bcc: x {title}');
		expect(bodyHtml).toContain('{title}');
	});

	test('has the blank facts left out', () => {
		const args = ['P', 'V', 'v', 'id', '', '', '12'];
		const { bodyHtml } = renderWording('PaperRejected', args, { subject: 's', body: 'Sorry.' });
		expect(htmlToText(bodyHtml)).toContain('kept 12 of the tokens');
		expect(htmlToText(bodyHtml)).not.toContain('We returned');
	});
});

// If this fails, run `node scripts/wording-seeds.js`, paste it over the seed in the schema file,
// and put the same block in a new migration, since only migrations run on reset.
test.each([
	'supabase/schemas/venue_email_templates.sql',
	'supabase/migrations/20270113000000_more_time_and_attention.sql'
])('%s lists the emails that can be reworded', (file) => {
	// The rows, not the text, because Prettier reformats the committed copy.
	const rows = (sql: string) =>
		[
			...sql
				.slice(sql.search(/insert into\s+public\.email_templates/))
				.matchAll(/\(\s*'(\w+)'\s*,\s*'(\w+)'\s*\)/g)
		].map(([, event, template]) => `${event}=${template}`);
	expect(rows(wordingSeedSQL())).toHaveLength(VenueEmailEvents.length);
	expect(rows(readFileSync(file, 'utf8'))).toEqual(rows(wordingSeedSQL()));
});
