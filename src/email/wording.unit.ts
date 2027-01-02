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
	venueEmailFor,
	VenueEmailEvents,
	VenueEmailGroups,
	VenueEmails,
	type Email,
	type EmailType,
	type VenueEmail,
	type VenueEmailType
} from './templates';
import { renderWording } from './wording';
import { wordingSeedSQL } from './wordingSeeds';

const TEMPLATES = Object.keys(VenueEmails).filter(isVenueEmail);
const LINK = `https://reciprocal.reviews/invitation/${'a'.repeat(64)}`;

const LIST = JSON.stringify({
	path: 'v',
	more: 1,
	items: [
		{
			id: '11111111-1111-4111-8111-111111111111',
			externalid: 'X-1',
			title: 'T',
			requests: [{ scholar: 'S', role: 'R' }]
		}
	]
});

/** A distinct value for each argument, and a real link where one goes. */
const sample = (event: keyof typeof Emails) => {
	const { urlArgs = [], compensationListArgs = [] }: Email = Emails[event];
	const template = venueEmailFor(event);
	const { links = {} }: Partial<VenueEmail> = template ? VenueEmails[template] : {};
	return Array.from({ length: 8 }, (_, i) => {
		if (urlArgs.includes(i + 1)) return LINK;
		if (compensationListArgs.includes(i + 1)) return LIST;
		const link = Object.values(links).find(({ arg }) => arg === i + 1);
		return link?.to === 'mail' ? `person${i + 1}@example.org` : `value${i + 1}`;
	});
};
const text = (html: string) => htmlToText(html).split('\n').filter(Boolean);
const invite = (body: string, args = sample('ReviewInvited'), subject = 'Hello') =>
	renderWording('ReviewInvited', args, { subject, body });

describe('the emails a venue can reword', () => {
	test.each(
		VenueEmailEvents.flatMap((row) => [
			{ ...row, paymentFree: false },
			{ ...row, paymentFree: true }
		])
	)(
		'$event says the same in our own wording (pays nothing: $paymentFree)',
		({ event, template, paymentFree }) => {
			const args = sample(event);
			const context = { venue: 'A Venue', reviewSystemURL: 'https://system.example', paymentFree };
			const ours = renderEmail(event, args, undefined, context);
			const wording = defaultWording(template, paymentFree);
			const theirs = renderWording(event, args, wording, undefined, context);
			expect(theirs.subject).toBe(ours.subject);
			const body = renderBrandedEmail(ours.subject, ours.message);
			const reworded = renderBrandedEmail(theirs.subject, { html: theirs.bodyHtml });
			// A fixed line in the middle moves to the end, so the order may differ and nothing else.
			expect(text(reworded.html).sort()).toEqual(text(body.html).sort());
			// Including where each link goes.
			const links = (html: string) => [...html.matchAll(/href="([^"]+)"/g)].map((m) => m[1]).sort();
			expect(links(reworded.html)).toEqual(links(body.html));
		}
	);

	test.each(TEMPLATES)('%s names every value its wording uses', (template) => {
		for (const paymentFree of [false, true]) {
			const { subject, body } = defaultWording(template, paymentFree);
			expect(body.trim()).not.toBe('');
			expect(unknownNames(template, `${subject}\n${body}`)).toEqual([]);
			expect(`${subject}\n${body}`).not.toMatch(/[<>$]|\{null\}/);
		}
		expect(new Set(namesIn(template)).size).toBe(namesIn(template).length);
	});

	test.each(VenueEmailEvents)('$event keeps its button and its facts', ({ event, template }) => {
		const { paragraphs, omitWhenBlank = [] }: Email = Emails[event];
		const { keep = {} }: VenueEmail = VenueEmails[template];
		for (const paragraph of paragraphs)
			// Those a venue can move are added back if its wording leaves them out.
			if (Object.values(keep).includes(paragraph)) expect(isFixed(event, paragraph)).toBe(false);
			else if (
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
	const says = (event: EmailType, body: string, args = sample(event)) =>
		renderWording(event, args, { subject: 's', body }, undefined, { venue: 'A Venue' }).bodyHtml;

	test('links a person to the address the email gives, and to nothing else', () => {
		const said = (address: string) =>
			says('AssignmentApproved', 'From {assigner}.', ['Ada', address, 'R', 'v', 'id', 'P']);
		expect(said('ada@example.org')).toContain('From <a href="mailto:ada@example.org"');
		for (const address of [
			'',
			'Ada',
			'a@b.org?bcc=x@y.org',
			'a@b.org,x@y.org',
			'https://evil.example'
		])
			expect(said(address)).toContain('From Ada.');
		// Inside a link somebody typed, a name is only text, and the link still says where it goes.
		const inside = says('AssignmentApproved', '[{assigner}](https://evil.example)');
		expect(inside.match(/<a /g)).toHaveLength(1 + 2);
		expect(inside).toContain('</a> (evil.example)');
	});

	test('can name its venue in any email', () => {
		expect(namesIn('ThanksShared')).toEqual(['venue']);
		expect(says('ThanksShared', 'Thanks from {venue}.')).toContain('Thanks from A Venue.');
	});

	test('keeps what opens an email above its own message', () => {
		const said = text(says('ThanksReceived', 'We agree.', ['You were kind', 'v', 'id']));
		expect(said.indexOf('We agree.')).toBeGreaterThan(said.indexOf('"You were kind"'));
	});

	test('names the paper once, wherever the venue puts it', () => {
		const args = ['Ada', 'ada@uni.edu', 'Reviewer', 'tok', 'id', 'T-1: On Reviewing'];
		const times = (body: string) =>
			renderWording('AssignmentApproved', args, { subject: 's', body }).bodyHtml.split(
				'T-1: On Reviewing'
			).length - 1;
		expect(times('Please review {paper}.')).toBe(1);
		expect(times('Please review.')).toBe(1);
		expect(defaultWording('AssignmentApproved').body).toMatch(/\*\*\{paper\}\*\*$/);
	});

	test('says an amount that it left out, and only then', () => {
		expect(says('WorkCompensated', 'Thanks!')).toContain('You were paid value2 tokens.');
		expect(says('WorkCompensated', 'Enjoy your {tokens}!')).not.toContain('You were paid');
	});

	test.each(VenueEmailEvents)('$event has a line for every name it must say', ({ template }) => {
		const { keep = {}, names, links = {} }: VenueEmail = VenueEmails[template];
		for (const name of [...Object.keys(keep), ...Object.keys(links)]) expect(names).toContain(name);
		for (const name of Object.keys(keep))
			expect(keep[name]).toContain(`$${names.indexOf(name) + 1}`);
	});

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
	'supabase/migrations/20270127000000_pay_and_correct_decisions.sql'
])('%s lists the emails that can be reworded', (file) => {
	// The rows, not the text, because Prettier reformats the committed copy.
	const rows = (sql: string) =>
		[
			...sql
				.slice(sql.search(/insert into\s+public\.email_templates/))
				// Up to the end of the statement: a migration can go on to list other things in pairs.
				.split(';')[0]
				.matchAll(/\(\s*'(\w+)'\s*,\s*'(\w+)'\s*\)/g)
		].map(([, event, template]) => `${event}=${template}`);
	expect(rows(wordingSeedSQL())).toHaveLength(VenueEmailEvents.length);
	expect(rows(readFileSync(file, 'utf8'))).toEqual(rows(wordingSeedSQL()));
});
