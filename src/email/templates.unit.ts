import { describe, expect, it } from 'vitest';
import {
	Emails,
	NotificationSectionKeys,
	OptionalEmails,
	preferenceFor,
	renderEmail,
	signInUrl,
	submissionLabel,
	COMPENSATION_LIST_MAX,
	type CompensationListPayload,
	PUBLIC_PATHS,
	type Email,
	type EmailType
} from './templates';
import { readFileSync } from 'node:fs';
import { seedSQL } from './notificationSeeds';
import en from '../../static/locales/en.json';
import { PUBLIC_PREFIXES, requiresAuth } from '../lib/auth/requiresAuth';

describe('renderEmail', () => {
	it('escapes markup in argument values', () => {
		const { message } = renderEmail('VenueApproved', ['<script>alert(1)</script>', 'venue-id']);
		expect(message).not.toContain('<script>');
		expect(message).toContain('&lt;script&gt;');
	});

	it('defangs URLs in untrusted arguments so they cannot be auto-linked', () => {
		// paragraphsToHtml auto-links bare `https://` text at send time, so an argument
		// carrying a URL would otherwise arrive as a real link in branded mail.
		const { message } = renderEmail('VenueApproved', ['https://example.invalid/steal', 'v']);
		expect(message).toContain('https[:]//example.invalid/steal');
		expect(message).not.toContain('https://example.invalid');
	});

	it('leaves template-owned URLs intact', () => {
		const { message } = renderEmail('VenueApproved', ['A venue', 'venue-id']);
		expect(message).toContain(signInUrl('https://reciprocal.reviews', '/venue/venue-id'));
	});

	it('sends links to the origin it is given', () => {
		// Templates used to hardcode production, so mail from a local stack or
		// staging pointed at reciprocal.reviews — which made every flow that
		// arrives by email untestable anywhere but production.
		const { message } = renderEmail(
			'VenueApproved',
			['A venue', 'venue-id'],
			'http://localhost:5173'
		);
		expect(message).toContain(signInUrl('http://localhost:5173', '/venue/venue-id'));
		expect(message).not.toContain('reciprocal.reviews');
	});

	it('falls back to production when no origin is given', () => {
		// An unconfigured project keeps sending the links it always sent.
		const { message } = renderEmail('VenueApproved', ['A venue', 'venue-id']);
		expect(message).toContain(signInUrl('https://reciprocal.reviews', '/venue/venue-id'));
	});

	it('ignores a trailing slash on the origin', () => {
		const { message } = renderEmail(
			'VenueApproved',
			['A venue', 'venue-id'],
			'http://localhost:5173/'
		);
		expect(message).toContain(signInUrl('http://localhost:5173', '/venue/venue-id'));
		expect(message).not.toContain('5173//venue');
	});

	it('does not expand {origin} appearing inside an argument value', () => {
		// The origin is resolved in the template before arguments are substituted,
		// so a venue title containing the literal token stays literal.
		const { message } = renderEmail('VenueApproved', ['{origin}', 'venue-id'], 'http://local');
		expect(message).toContain('{origin}');
	});

	it('keeps the decline link clickable', () => {
		// TransactionDeclined passes its link as an argument, and arguments are
		// defanged unless the template declares the position trusted — so these
		// emails shipped a visibly mangled, unclickable link.
		const { message } = renderEmail('TransactionDeclined', [
			'purpose',
			'3',
			'Tokens',
			'Decliner',
			'decliner@uni.edu',
			'reason',
			'https://reciprocal.reviews/scholar/abc/transactions'
		]);
		expect(message).toContain(signInUrl('https://reciprocal.reviews', '/scholar/abc/transactions'));
		expect(message).not.toContain('[:]');
	});

	it('keeps a declared URL argument clickable', () => {
		// VerifyEmail declares urlArgs: [1] — the link is built server-side, not by a caller.
		const { message } = renderEmail('VerifyEmail', ['https://reciprocal.reviews/verify/abc123']);
		expect(message).toContain('https://reciprocal.reviews/verify/abc123');
		expect(message).not.toContain('[:]');
	});

	// The lifetime is decided by public.email_verifications.expires_at, but prose cannot read
	// a column default, so the number is stated in this template too. This is the assertion
	// that keeps the two from drifting into telling a scholar the wrong deadline — the SQL
	// half is pinned by supabase/tests/rls/email_verifications_rls.sql.
	it('tells the recipient how long the verification link lasts', () => {
		const { message } = renderEmail('VerifyEmail', ['https://reciprocal.reviews/verify/abc123']);
		expect(message).toContain('24 hours');
	});

	it('substitutes every occurrence of a placeholder, not just the first', () => {
		const { message } = renderEmail('RoleInvite', ['Reviewer', 'venue-id', 'Venue', 'scholar-id']);
		// $2 appears once and $4 once, but $1/$3 are what we can see repeated in prose;
		// assert no unsubstituted placeholder survives anywhere.
		expect(message).not.toMatch(/\$\d/);
	});

	it('leaves an unknown placeholder as written rather than rendering undefined', () => {
		const { message } = renderEmail('VenueApproved', ['Only one arg']);
		expect(message).not.toContain('undefined');
		// In the button's return path, so encoded along with the rest of it.
		expect(message).toContain(signInUrl('https://reciprocal.reviews', '/venue/$2'));
	});
});

describe('NewVolunteer', () => {
	const args = ['Ada Lovelace', 'Reviewer', 'TOCE', 'scholar-id', 'venue-id', 'Area Chair'];

	// The priority-0 role is called whatever the venue calls it — "Editor", "Area Chair",
	// "Associate Editor". Writing a word into the prose would be wrong for most venues, so
	// the name is an argument resolved from the row.
	it("names the venue's own word for its top role", () => {
		const { message } = renderEmail('NewVolunteer', args);
		expect(message).toContain('Area Chair');
		expect(message).not.toContain('Editor');
	});

	it('names the volunteer, the role they took, and the venue', () => {
		const { subject, message } = renderEmail('NewVolunteer', args);
		expect(subject).toContain('TOCE');
		expect(message).toContain('Ada Lovelace');
		expect(message).toContain('Reviewer');
	});

	it('links to the volunteer and to the venue roster', () => {
		const { message } = renderEmail('NewVolunteer', args, 'http://localhost:5173');
		expect(message).toContain(signInUrl('http://localhost:5173', '/scholar/scholar-id'));
		expect(message).toContain(signInUrl('http://localhost:5173', '/venue/venue-id/volunteers'));
	});

	// The name is the one value here a scholar chooses, and it lands in genuinely branded
	// mail from notifications@reciprocal.reviews. A live link in it would be phishing.
	it("defangs a link hiding in the volunteer's name", () => {
		const { message } = renderEmail('NewVolunteer', ['https://evil.example', ...args.slice(1)]);
		expect(message).toContain('https[:]//evil.example');
		expect(message).not.toContain('https://evil.example');
	});

	it('substitutes every placeholder', () => {
		const { subject, message } = renderEmail('NewVolunteer', args);
		expect(subject).not.toMatch(/\$\d/);
		expect(message).not.toMatch(/\$\d/);
	});
});

describe('OfferDeclined', () => {
	const args = [
		'Grace Hopper',
		'grace@example.org',
		'Reviewer',
		'On Compilers',
		'Your record is outside this paper’s area.',
		'toce',
		'submission-id'
	];

	it('names who declined, the role, the submission, and why', () => {
		const { subject, message } = renderEmail('OfferDeclined', args);
		expect(subject).toContain('On Compilers');
		expect(message).toContain('mailto:grace@example.org');
		expect(message).toContain('Grace Hopper');
		expect(message).toContain('Reviewer');
		expect(message).toContain('outside this paper');
	});

	it("quotes the reason, apart from the email's own words", () => {
		const { message } = renderEmail('OfferDeclined', args);
		expect(message).toContain('"Your record is outside this paper’s area."');
	});

	it('links to the submission', () => {
		const { message } = renderEmail('OfferDeclined', args, 'http://localhost:5173');
		expect(message).toContain(
			signInUrl('http://localhost:5173', '/venue/toce/submission/submission-id')
		);
	});

	// The reason is an approver's free text landing in branded mail; it must not carry markup
	// or a live link.
	it('escapes and defangs the reason', () => {
		const reason = '<b>no</b> see https://evil.example';
		const { message } = renderEmail('OfferDeclined', [
			...args.slice(0, 4),
			reason,
			...args.slice(5)
		]);
		expect(message).not.toContain('<b>no</b>');
		expect(message).toContain('https[:]//evil.example');
	});

	it('cannot be silenced', () => {
		expect(preferenceFor('OfferDeclined')).toBeUndefined();
	});

	it('substitutes every placeholder', () => {
		const { subject, message } = renderEmail('OfferDeclined', args);
		expect(subject).not.toMatch(/\$\d/);
		expect(message).not.toMatch(/\$\d/);
	});
});

describe('CompensationRequested', () => {
	const args = (note: string) => [
		'toce',
		'submission-id',
		note,
		'Grace Hopper',
		'Reviewer',
		'TOK-001: On Compilers',
		'Associate Editor'
	];

	it('names who asked, for which role, on which submission', () => {
		const { subject, message } = renderEmail('CompensationRequested', args('Done in March.'));
		expect(subject).toBe('Grace Hopper requested compensation for "TOK-001: On Compilers"');
		expect(message).toContain('Grace Hopper requested compensation for their work as Reviewer');
		expect(message).toContain('TOK-001: On Compilers');
	});

	it('quotes the note when there is one', () => {
		const { message } = renderEmail('CompensationRequested', args('Done in March.'));
		expect(message).toContain('Their note: "Done in March."');
	});

	// The note is optional, and used to arrive as an empty pair of quotation marks.
	it('leaves out the note paragraph when the note is blank', () => {
		for (const note of ['', '   ']) {
			const { message } = renderEmail('CompensationRequested', args(note));
			expect(message).not.toContain('Their note');
			expect(message).toContain('mark the work complete');
		}
	});

	it('links to the submission', () => {
		const { message } = renderEmail('CompensationRequested', args(''), 'http://localhost:5173');
		expect(message).toContain(
			signInUrl('http://localhost:5173', '/venue/toce/submission/submission-id')
		);
	});

	it('substitutes every placeholder', () => {
		const { subject, message } = renderEmail('CompensationRequested', args('A note.'));
		expect(subject).not.toMatch(/\$\d/);
		expect(message).not.toMatch(/\$\d/);
	});
});

// A request goes to the role's seated approver, failing them to the submission's editors,
// and failing them to the venue's admins. Each tier is told which it is, so an editor can
// tell a request that is theirs from one that only fell to them.
describe('CompensationRequested tiers', () => {
	const args = [
		'toce',
		'submission-id',
		'',
		'Grace Hopper',
		'Reviewer',
		'TOK-001: On Compilers',
		'Associate Editor'
	];

	it('tells the approver it is theirs to handle', () => {
		const { message } = renderEmail('CompensationRequested', args);
		expect(message).toContain(
			"You're receiving this as the submission's Associate Editor, the role that approves Reviewer work."
		);
	});

	it('tells an editor it fell to them', () => {
		const { subject, message } = renderEmail('CompensationRequestedToEditors', args);
		expect(subject).toBe('Grace Hopper requested compensation for "TOK-001: On Compilers"');
		expect(message).toContain("as one of the submission's editors");
		expect(message).toContain('no one assigned to it holds the role that approves Reviewer work');
		expect(message).toContain('mark the work complete');
	});

	it('tells an admin it fell to them', () => {
		const { message } = renderEmail('CompensationRequestedToAdmins', args);
		expect(message).toContain("as one of the venue's admins");
		expect(message).toContain('it has no editor');
	});

	// Several people can be sent one request, so whoever comes second has to be able to tell.
	it('tells every tier where to see that someone else already paid', () => {
		for (const template of [
			'CompensationRequested',
			'CompensationRequestedToEditors',
			'CompensationRequestedToAdmins'
		] as const)
			expect(renderEmail(template, args).message).toContain(
				'If someone else has already compensated them, the submission page will say so.'
			);
	});

	it('works for a role with no approving role at all', () => {
		const noApprover = [...args.slice(0, 6), ''];
		for (const template of [
			'CompensationRequestedToEditors',
			'CompensationRequestedToAdmins'
		] as const) {
			const { subject, message } = renderEmail(template, noApprover);
			expect(subject).not.toMatch(/\$\d/);
			expect(message).not.toMatch(/\$\d/);
		}
	});
});

describe('review invitations', () => {
	it('say what is asked and by when, and link to the page that has the rest', () => {
		const { subject, message } = renderEmail(
			'ReviewInvited',
			['A paper', 'JoM', 'Reviewer', 'k1', 'January 25, 2027', 'January 4, 2027'],
			'https://rr.test'
		);
		expect(subject).toBe('Can you review "A paper"?');
		expect(message).toContain('due by January 25, 2027');
		expect(message).toContain('answer by January 4, 2027');
		expect(message).toContain(signInUrl('https://rr.test', '/invitation/k1'));
	});
	it('reach someone without an account through the link itself, in reminders too', () => {
		const url = `https://rr.test/invitation/${'a1'.repeat(32)}`;
		expect(requiresAuth(new URL(url).pathname)).toBe(false);
		expect(requiresAuth('/invitation/k1')).toBe(true);
		for (const event of ['ReviewInvitedByEmail', 'ReviewReminderByEmail'] as const) {
			const { subject, message } = renderEmail(
				event,
				['See https://evil.example', 'JoM', 'Reviewer', url, 'January 25, 2027', 'January 4, 2027'],
				'https://rr.test'
			);
			expect(subject + message).not.toMatch(/\$\d/);
			expect(message).toContain(`<rr-button href="${url}">`);
			expect(message).not.toContain('https://evil.example');
			expect(message).toContain('answer by January 4, 2027');
			expect(message).toContain('without an account');
		}
		const { message } = renderEmail(
			'ReviewReminder',
			['A paper', 'JoM', 'Reviewer', 'k1', 'January 25, 2027', 'January 4, 2027'],
			'https://rr.test'
		);
		expect(message).toContain(signInUrl('https://rr.test', '/invitation/k1'));
	});
	it("tell the editor someone can't without saying who", () => {
		const { message } = renderEmail(
			'ReviewInvitationDeclined',
			['A paper', 'JoM', 'jom', 's1'],
			'https://rr.test'
		);
		expect(message).toContain(signInUrl('https://rr.test', '/venue/jom/submission/s1'));
	});
});

describe('co-author notices', () => {
	const listed = ['A paper', 'JoM', 'jom', 's1', 'Ana'];
	it('asks for a share only from someone who has one', () => {
		const paying = renderEmail('AuthorListed', [...listed, '4', 'me'], 'https://rr.test').message;
		expect(paying).toContain('4 tokens');
		expect(paying).toContain('Review the charge');
		const free = renderEmail('AuthorListed', [...listed, '', ''], 'https://rr.test').message;
		expect(free).not.toContain('tokens');
		expect(free).not.toContain('Review the charge');
		expect(free).toContain('Open the submission');
	});
	it('tells each author of a rejected paper what was returned and what was kept', () => {
		const notice = (...tokens: string[]) =>
			renderEmail('PaperRejected', ['A paper', 'JoM', 'jom', 's1', ...tokens], 'https://rr.test')
				.message;
		const partial = notice('2', '', '1');
		expect(partial).toContain('returned 2 of');
		expect(partial).toContain('kept 1 of');
		expect(partial).not.toContain('admin');
		expect(notice('', '', '')).not.toContain('tokens');
	});
	it('tells each author of a withdrawn paper only what happened to their own tokens', () => {
		const notice = (...rest: string[]) =>
			renderEmail(
				'SubmissionWithdrawn',
				['A paper', 'JoM', 'Ana', 'jom', ...rest],
				'https://rr.test'
			).message;
		const returned = notice('s1', '3', '', '');
		expect(returned).toContain('3 tokens');
		expect(returned).toContain('returned to you');
		expect(returned).not.toContain('keeps');
		const kept = notice('s1', '', '', '3');
		expect(kept).toContain('keeps the 3 tokens');
		expect(kept).not.toContain('returned');
		const outsider = notice('', '', '', '');
		expect(outsider).not.toContain('tokens');
		expect(outsider).not.toContain('Open the submission');
	});
	// The recipient has no account, so a trip through sign-in would strand them.
	it('links an invitation straight to its page', () => {
		const url = 'https://rr.test/authorship/abc';
		const { message } = renderEmail(
			'AuthorInvited',
			[url, 'See https://evil.example', 'JoM', 'Ana'],
			'https://rr.test'
		);
		expect(message).toContain(`<rr-button href="${url}">`);
		expect(message).not.toContain('https://evil.example');
	});
});

describe('CompensationPending', () => {
	const args = (approver: string, editors: string, admins: string) => [
		approver,
		'Transactions on Knowledge',
		'knowledge',
		editors,
		admins
	];

	it('counts only the requests awaiting the recipient as approver', () => {
		const { message } = renderEmail('CompensationPending', args('2', '', ''));
		expect(message).toContain('2 submission(s) at Transactions on Knowledge have completed work');
		expect(message).not.toContain('fell to you');
	});

	it('says when requests fell to the recipient as an editor', () => {
		const { message } = renderEmail('CompensationPending', args('', '3', ''));
		expect(message).not.toContain('awaiting your approval');
		expect(message).toContain(
			'3 submission(s) at Transactions on Knowledge have compensation requests that fell to you as an editor'
		);
	});

	it('says when requests fell to the recipient as an admin', () => {
		const { message } = renderEmail('CompensationPending', args('', '', '1'));
		expect(message).toContain("fell to you as one of the venue's admins");
	});

	it('counts each tier in one email', () => {
		const { subject, message } = renderEmail('CompensationPending', args('1', '2', '3'));
		expect(subject).not.toMatch(/\$\d/);
		expect(message).not.toMatch(/\$\d/);
		expect(message).toContain('1 submission(s)');
		expect(message).toContain('2 submission(s)');
		expect(message).toContain('3 submission(s)');
	});
});

// The reminder used to give only counts and a link to every submission, leaving the reader to
// work out which ones were waiting on them.
describe('CompensationPending lists', () => {
	const ORIGIN = 'http://localhost:5173';
	const item = (n: number): CompensationListPayload['items'][number] => ({
		id: `submission-${n}`,
		externalid: `TOK-00${n}`,
		title: `Paper ${n}`,
		requests: [{ scholar: 'Grace Hopper', role: 'Reviewer' }]
	});
	const list = (items: CompensationListPayload['items'], more = 0) =>
		JSON.stringify({ path: 'knowledge', items, more } satisfies CompensationListPayload);
	const render = (approver: string, editors = '', admins = '') =>
		renderEmail(
			'CompensationPending',
			[
				approver && '1',
				'Transactions on Knowledge',
				'knowledge',
				editors && '1',
				admins && '1',
				approver,
				editors,
				admins
			],
			ORIGIN
		).message;

	it('names each submission and who asked, and links to its page', () => {
		const message = render(list([item(1), item(2)]));
		for (const n of [1, 2]) {
			expect(message).toContain(`<strong>TOK-00${n}: Paper ${n}</strong>`);
			expect(message).toContain(
				`<rr-button href="${signInUrl(ORIGIN, `/venue/knowledge/submission/submission-${n}`)}">Open TOK-00${n}</rr-button>`
			);
		}
		expect(message).toContain('Requested by Grace Hopper (Reviewer)');
		expect(message).not.toContain('more on the submissions page');
	});

	it('puts each list under its own explanation', () => {
		const message = render(list([item(1)]), list([item(2)]), list([item(3)]));
		const order = [
			'awaiting your approval',
			'TOK-001',
			'as an editor',
			'TOK-002',
			"venue's admins",
			'TOK-003',
			'See all submissions'
		].map((text) => message.indexOf(text));
		expect(order).not.toContain(-1);
		expect(order).toEqual(order.toSorted((a, b) => a - b));
	});

	it('names everyone who asked about one submission', () => {
		const message = render(
			list([
				{
					...item(1),
					requests: [
						{ scholar: 'Grace Hopper', role: 'Reviewer' },
						{ scholar: '', role: 'Associate Editor' }
					]
				}
			])
		);
		expect(message).toContain('Requested by Grace Hopper (Reviewer), A scholar (Associate Editor)');
	});

	it('says how many more there are than it names', () => {
		expect(render(list([item(1)], 4))).toContain('…and 4 more on the submissions page.');
		expect(COMPENSATION_LIST_MAX).toBe(10);
	});

	it('escapes markup and defangs links from scholars', () => {
		const message = render(
			list([
				{
					id: 'submission-1',
					externalid: '<b>1</b>',
					title: 'See https://example.invalid',
					requests: [{ scholar: '<i>Eve</i>', role: 'Reviewer' }]
				}
			])
		);
		expect(message).not.toMatch(/<b>|<i>/);
		expect(message).not.toContain('https://example.invalid');
		expect(message).toContain('https[:]//example.invalid');
	});

	it('refuses a malformed list rather than mailing something half-rendered', () => {
		expect(() => render('not json')).toThrow();
		expect(() => render(list([]))).toThrow();
		expect(() => render(list([{ ...item(1), id: '../../login' }]))).toThrow();
		expect(() => render(JSON.stringify({ path: '../x', items: [item(1)], more: 0 }))).toThrow();
	});
});

describe('submissionLabel', () => {
	it('gives the manuscript ID and title on one line', () => {
		expect(submissionLabel(' TOK-001 ', 'On\nCompilers')).toBe('TOK-001: On Compilers');
	});

	it('copes when either is missing', () => {
		expect(submissionLabel('TOK-001', '')).toBe('TOK-001');
		expect(submissionLabel('', 'On Compilers')).toBe('On Compilers');
		expect(submissionLabel('', ' ')).toBe('Untitled submission');
	});
});

describe('SubmissionsAssignedEditor', () => {
	const args = ['3', 'Transactions on Knowledge', 'knowledge'];

	// One digest goes to everyone a bulk import seated, in whatever roles the file named
	// them. It used to call all of them the venue's editor, so an associate editor was
	// told they were editing the papers they had been asked to review (#181). Same rule as
	// NewVolunteer above, reaching the opposite conclusion: there the role is data and is
	// passed in, here the digest covers several roles at once and so names none.
	it('names no role at all', () => {
		const { subject, message } = renderEmail('SubmissionsAssignedEditor', args);
		expect(`${subject} ${message}`).not.toMatch(/editor/i);
	});

	// The other half of #181. Both seating paths -- named in the file, and the fallback
	// that seats a venue's sole editor -- feed this one message, and the recipient may
	// have arrived by either or by both, so it offers them rather than asserting one.
	it('gives both reasons someone may have been seated, and claims neither', () => {
		const { message } = renderEmail('SubmissionsAssignedEditor', args);
		expect(message).toContain('named you');
		expect(message).toContain('only person');
		expect(message).not.toContain("you are the venue's only");
	});

	it('names the venue and how many submissions arrived', () => {
		const { message } = renderEmail('SubmissionsAssignedEditor', args);
		expect(message).toContain('Transactions on Knowledge');
		expect(message).toContain('3 submission(s)');
	});

	it("links to the venue's submissions list", () => {
		const { message } = renderEmail('SubmissionsAssignedEditor', args, 'http://localhost:5173');
		expect(message).toContain(signInUrl('http://localhost:5173', '/venue/knowledge/submissions'));
	});

	it('defangs a link hiding in the venue title', () => {
		const { message } = renderEmail('SubmissionsAssignedEditor', [
			'3',
			'https://evil.example',
			'knowledge'
		]);
		expect(message).toContain('https[:]//evil.example');
		expect(message).not.toContain('https://evil.example');
	});

	it('substitutes every placeholder', () => {
		const { subject, message } = renderEmail('SubmissionsAssignedEditor', args);
		expect(subject).not.toMatch(/\$\d/);
		expect(message).not.toMatch(/\$\d/);
	});
});

describe('currency merger emails', () => {
	const args = ['Ada Minter', 'Beta', 'Alpha', '3', '2', 'One community now.', 'alpha-id'];
	const events = [
		'MergerProposed',
		'MergerPending',
		'MergerDeclined',
		'MergerWithdrawn',
		'MergerComplete'
	] satisfies EmailType[];

	it('substitutes every placeholder', () => {
		for (const event of events) {
			const { subject, message } = renderEmail(event, args);
			expect(subject, event).not.toMatch(/\$\d/);
			expect(message, event).not.toMatch(/\$\d/);
		}
	});

	it('states the ratio as whole numbers of each currency', () => {
		for (const event of events) {
			const { message } = renderEmail(event, args);
			expect(message, event).toContain('3 Beta');
			expect(message, event).toContain('2 Alpha');
		}
	});

	it('says a merger cannot be undone wherever one is still to be answered', () => {
		for (const event of ['MergerProposed', 'MergerPending'] satisfies EmailType[])
			expect(renderEmail(event, args).message, event).toContain('cannot be undone');
	});

	it('sends a finished merger to the surviving currency, not an exchange page', () => {
		const origin = 'http://localhost:5173';
		const { message } = renderEmail('MergerComplete', args, origin);
		expect(message).toContain(signInUrl(origin, '/currency/alpha-id'));
		expect(message).not.toContain('/exchange');
	});

	it('tells a holder what they held and what they hold now', () => {
		const origin = 'http://localhost:5173';
		const { subject, message } = renderEmail(
			'MergerBalance',
			['Beta', 'Alpha', '3', '2', '7', '5', 'alpha-id', 'scholar-id'],
			origin
		);
		expect(subject).toBe('Your Beta tokens are now Alpha tokens');
		expect(message).toContain('7 Beta');
		expect(message).toContain('5 Alpha');
		expect(message).toContain(signInUrl(origin, '/scholar/scholar-id'));
		expect(message).not.toMatch(/\$\d/);
	});

	it('lists a venue’s converted prices for its admins', () => {
		const origin = 'http://localhost:5173';
		const { message } = renderEmail(
			'MergerPrices',
			['Journal', 'Beta', 'Alpha', '3', '2', 'Article costs 7, was 10', 'journal'],
			origin
		);
		expect(message).toContain('Article costs 7, was 10');
		expect(message).toContain(signInUrl(origin, '/venue/journal/settings'));
		expect(message).not.toMatch(/\$\d/);
	});
});

describe('exchange rate emails', () => {
	// The arguments public._notify_exchange writes, for a reader who mints `beta-id`.
	const args = ['Ada Minter', 'Alpha', 'Beta', '3', '2', 'A Beta review is longer.', 'beta-id'];
	const events = [
		'ExchangeProposed',
		'ExchangePending',
		'ExchangeApproved',
		'ExchangeDeclined',
		'ExchangeWithdrawn',
		'ExchangeEnded'
	] satisfies EmailType[];

	it('substitutes every placeholder', () => {
		for (const event of events) {
			const { subject, message } = renderEmail(event, args);
			expect(subject, event).not.toMatch(/\$\d/);
			expect(message, event).not.toMatch(/\$\d/);
		}
	});

	it('states the rate as whole numbers of each currency', () => {
		for (const event of events) {
			const { message } = renderEmail(event, args);
			expect(message, event).toContain('3 Alpha');
			expect(message, event).toContain('2 Beta');
		}
	});

	it('sends the reader to the exchange page of a currency they mint', () => {
		const origin = 'http://localhost:5173';
		expect(renderEmail('ExchangeProposed', args, origin).message).toContain(
			signInUrl(origin, '/currency/beta-id/exchange#proposals')
		);
		expect(renderEmail('ExchangeEnded', args, origin).message).toContain(
			signInUrl(origin, '/currency/beta-id/exchange')
		);
	});

	it('quotes the note or reason, and leaves no gap without one', () => {
		expect(renderEmail('ExchangeDeclined', args).message).toContain('A Beta review is longer.');
		const blank = renderEmail('ExchangeDeclined', [...args.slice(0, 5), '', 'beta-id']);
		expect(blank.message).not.toContain('<p></p>');
	});

	it('cannot be switched off: each is a decision or a change to a currency', () => {
		for (const event of events) expect(OptionalEmails).not.toContain(event);
	});
});

describe('optional notices', () => {
	// The registry decides what a scholar may silence, and the settings interface is
	// generated from it. A template marked optional with no label would render a control
	// with no words on it; a label with no template would be a setting for nothing.
	it('gives every silenceable notice a label on the scholar profile', () => {
		const labels = Object.keys(en.page.scholar.notifications.label).sort();
		expect([...OptionalEmails].sort()).toEqual(labels);
	});

	// Consequential mail is not a courtesy. Someone who has been charged, declined, or
	// assigned does not get to opt out of being told.
	it('leaves consequential mail with no opt-out', () => {
		for (const event of [
			'SubmissionCharged',
			'TransactionDeclined',
			'VerifyEmail',
			'WorkCompensated'
		])
			expect(preferenceFor(event as EmailType)).toBeUndefined();
		expect(Object.keys(Emails).length).toBeGreaterThan(OptionalEmails.length);
	});

	// `silencedBy` lets a reminder share the control of the notice it chases. Pointing it at a
	// template that is not itself silenceable would produce a deferral chain ending at no key
	// at all, and `preferenceFor` would return undefined -- silently making the notice
	// consequential rather than failing. The type system checks the target EXISTS; only this
	// can check that it owns a preference.
	it('resolves every deferral to a real preference', () => {
		for (const key of Object.keys(Emails) as EmailType[]) {
			const silencedBy = (Emails[key] as Email).silencedBy;
			if (silencedBy === undefined) continue;
			expect(OptionalEmails, `${key} defers to ${silencedBy}`).toContain(silencedBy);
			expect(preferenceFor(key)).toBe(silencedBy);
		}
	});

	// A control is rendered inside its section, so one with no section is not rendered at all
	// -- a preference that exists, accepts writes, and can never be reached.
	it('puts every control in a section the profile renders', () => {
		for (const key of OptionalEmails) {
			const section = (Emails[key] as Email).section;
			expect(NotificationSectionKeys, `${key} has no section`).toContain(section);
		}
		expect(Object.keys(en.page.scholar.notifications.section).sort()).toEqual(
			[...NotificationSectionKeys].sort()
		);
	});

	// Only a template that OWNS a key can carry a default: the deferring template's own mark
	// would be read by nobody, so a `defaultOn` there is a silent no-op rather than an error.
	it('puts defaults only where they are read', () => {
		for (const key of Object.keys(Emails) as EmailType[]) {
			const email = Emails[key] as Email;
			if (email.defaultOn === undefined) continue;
			expect(email.optional, `${key} sets defaultOn without owning a key`).toBe(true);
		}
	});
});

// The database cannot read TypeScript, so public.notification_preferences and
// public.optional_emails are a generated copy of the marks above, and public.queue_email
// consults that copy rather than this file. A copy that drifts does not fail loudly: it mails
// people notices they switched off, or silences ones they did not. So the committed SQL is
// compared against freshly generated SQL here.
//
// If this fails, run `node scripts/notification-seeds.js` and paste the output over the seed
// block in supabase/schemas/notification_settings.sql -- AND put the same block in a new
// migration, since only migrations run on reset.
describe('generated SQL seed', () => {
	const expected = seedSQL();

	// The DATA is compared, not the text. The committed copy is run through Prettier's SQL
	// printer and the generator's output is not, so the two differ in line wrapping and in
	// whether `(` is padded — neither of which is what this test is about. What has to match is
	// which keys exist, what each defaults to, and which template each governs.
	const tuples = (sql: string, table: string) => {
		const start = sql.indexOf(table);
		if (start === -1) return [];
		const end = sql.indexOf(';', start);
		return [...sql.slice(start, end).matchAll(/\(\s*'(\w+)'\s*,\s*'?(\w+)'?\s*\)/g)]
			.map(([, a, b]) => `${a}=${b}`)
			.sort();
	};

	it('matches what is committed in supabase/schemas', () => {
		const schema = readFileSync('supabase/schemas/notification_settings.sql', 'utf8');
		// Anchored on the column lists, which appear only in the inserts — the table names
		// themselves also appear in the foreign keys further up the file.
		for (const table of ['(key, default_on)', '(event, preference)'])
			expect(tuples(schema, table), table).toEqual(tuples(expected, table));
		// Guard against the selector silently matching nothing and the test passing vacuously.
		expect(tuples(expected, '(key, default_on)').length).toBeGreaterThan(10);
	});

	it('has been applied by a migration', () => {
		// Not which migration -- a later one may legitimately supersede an earlier one -- only
		// that the current expectation exists somewhere in the applied history.
		const applied = readFileSync(
			'supabase/migrations/20260913200000_notification_preferences.sql',
			'utf8'
		);
		expect(applied).toContain('create table if not exists public.notification_preferences');
	});
});

describe('calls to action', () => {
	// Every link a reader is meant to follow is a button, so the prompt looks the same in every
	// email and a long body can't bury it. A bare URL paragraph, or a sentence ending in one,
	// renders as small inline text instead; this catches a new template written that way.
	const BUTTON = /^<rr-button href="[^"\s]+">[^<]+<\/rr-button>$/;

	for (const [name, email] of Object.entries(Emails) as [EmailType, Email][]) {
		const trusted = (email.urlArgs ?? []).map((n) => `$${n}`);
		it(`${name} puts every link in a button`, () => {
			for (const paragraph of email.paragraphs) {
				if (BUTTON.test(paragraph)) continue;
				// A link written as words inside a sentence (a venue's name) is a reference,
				// not a call to action, and stays inline.
				const outsideAnchors = paragraph.replace(/<a [^>]*>[^<]*<\/a>/g, '');
				expect(outsideAnchors, paragraph).not.toContain('{origin}');
				for (const arg of trusted) expect(outsideAnchors, paragraph).not.toContain(arg);
			}
		});
	}

	it('renders a button with the origin and arguments in its link', () => {
		const { message } = renderEmail(
			'NewOffer',
			['A title', 'Reviewer', 'knowledge', 'abc', 'peer review'],
			'https://rr.test'
		);
		expect(message).toContain(
			`<rr-button href="${signInUrl('https://rr.test', '/venue/knowledge/submission/abc')}">Open the submission</rr-button>`
		);
	});
});

// Assignees opened our page expecting the manuscript, which is in the venue's own reviewing
// system. Every notice of an assignment has to say so, whatever the role.
describe('assignment notices say where the manuscript is', () => {
	const ORIGIN = 'https://rr.test';
	const SYSTEM = 'https://mc.example.org/tok?a=1&b=2';
	const venue = { venue: 'ToK', reviewSystemURL: SYSTEM };
	const notices: [EmailType, string[]][] = [
		['AssignmentApproved', ['Ed', 'ed@uni.edu', 'Reviewer', 'tok', 'abc', 'TOK-1: A title']],
		['SubmissionAssignedEditor', ['A title', 'ToK', 'tok', 'abc']],
		['SubmissionHandedOff', ['A title', 'ToK', 'tok', 'abc']],
		['SubmissionsAssigned', ['3', 'ToK', 'tok']],
		['SubmissionsAssignedEditor', ['3', 'ToK', 'tok']]
	];

	for (const [name, args] of notices) {
		it(`${name} links to the reviewing system before our own record`, () => {
			const { message } = renderEmail(name, args, ORIGIN, venue);
			expect(message).toMatch(/in Reciprocal Reviews, which only handles compensation/);
			const system = message.indexOf(
				`<rr-button href="https://mc.example.org/tok?a=1&amp;b=2">Go to ToK's reviewing system</rr-button>`
			);
			expect(system).toBeGreaterThan(-1);
			expect(message.indexOf('compensation record')).toBeGreaterThan(system);
			expect(message).not.toMatch(/\{\w+\}|\$\d/);
		});

		it(`${name} still explains when there is no address`, () => {
			for (const context of [{ venue: 'ToK' }, {}]) {
				const { message } = renderEmail(name, args, ORIGIN, context);
				expect(message).toContain("reviewing system, and that's where you do your work");
				expect(message).not.toContain('Go to');
				expect(message).not.toMatch(/\{\w+\}/);
			}
		});

		it(`${name} promises no compensation at a venue that pays none`, () => {
			const { subject, message } = renderEmail(name, args, ORIGIN, { ...venue, paymentFree: true });
			expect(subject + message).not.toMatch(/compensat/i);
			expect(message).toContain('only keeps a record of who did the work');
			expect(message).toContain("Go to ToK's reviewing system");
		});
	}

	it('names whoever assigned them, whom a reply reaches, and links their address', () => {
		const one = renderEmail(notices[0][0], notices[0][1], ORIGIN, venue).message;
		expect(one).toContain(
			`If you can't find it there, reply to <a href="mailto:ed@uni.edu">Ed</a>, who assigned you.`
		);
		expect(one).not.toContain('ask the venue');
		const many = renderEmail(
			'SubmissionsAssigned',
			['3', 'ToK', 'tok', 'Ann', 'ann@uni.edu'],
			ORIGIN,
			venue
		).message;
		expect(many).toContain(
			`If you can't find them there, reply to <a href="mailto:ann@uni.edu">Ann</a>, who assigned you.`
		);
		for (const message of [one, many]) expect(message).not.toMatch(/\{(present|blank):/);
	});

	it('asks the venue when the assigner has no address, or the notice predates naming them', () => {
		const unverified = renderEmail(
			'AssignmentApproved',
			['Ed', '', 'Reviewer', 'tok', 'abc', 'TOK-1: A title'],
			ORIGIN,
			venue
		).message;
		expect(unverified).toContain(
			"If you can't find it there, reply to this email to ask the venue."
		);
		expect(unverified).not.toContain('who assigned you');
		for (const name of ['SubmissionsAssigned', 'SubmissionsAssignedEditor'] as const) {
			const queuedEarlier = renderEmail(name, ['3', 'ToK', 'tok'], ORIGIN, venue).message;
			expect(queuedEarlier).toContain(
				"If you can't find them there, reply to this email to ask the venue."
			);
			expect(queuedEarlier).not.toMatch(/\{(present|blank):|\$\d/);
		}
	});

	it('tells an editor seated automatically nothing about whom to ask', () => {
		const editor = renderEmail(notices[1][0], notices[1][1], ORIGIN, venue).message;
		expect(editor).not.toContain("If you can't find");
	});

	it('names the submission, and copes with mail queued before it did', () => {
		const [name, args] = notices[0];
		expect(renderEmail(name, args, ORIGIN, venue).message).toContain(
			'<strong>TOK-1: A title</strong>'
		);
		const old = renderEmail(name, args.slice(0, 5), ORIGIN, venue).message;
		expect(old).not.toMatch(/\$\d|<strong><\/strong>/);
	});

	it('refuses to link an unsafe address', () => {
		for (const reviewSystemURL of ['javascript:alert(1)', 'https://x.org/"><b>', 'x.org', ''])
			expect(
				renderEmail(...notices[0], ORIGIN, { venue: 'ToK', reviewSystemURL }).message
			).not.toContain('Go to');
	});

	it('treats the venue name as text', () => {
		const { message } = renderEmail(...notices[0], ORIGIN, {
			venue: '<i>$1</i> {system} https://evil.invalid',
			reviewSystemURL: SYSTEM
		});
		expect(message).toContain('&lt;i&gt;$1&lt;/i&gt; {system} https[:]//evil.invalid');
	});

	it('tells someone removed to check the reviewing system', () => {
		const args = ['Ed', 'ed@uni.edu', 'Reviewer', 'tok', 'abc'];
		const { message } = renderEmail('AssignmentRemoved', args, ORIGIN, venue);
		expect(message).toContain("Check ToK's reviewing system");
	});
});

describe('buttons go through sign-in', () => {
	// Mail is often read where the reader isn't signed in, and almost every page it points at
	// shows them nothing useful until they are -- the invitation's Accept/Decline button landed
	// on a read-only profile and looked broken (#191).
	const ORIGIN = 'https://rr.test';

	it('sends an invitation to the profile where it can be accepted, via sign-in', () => {
		const { message } = renderEmail('RoleInvite', ['Reviewer', 'knowledge', 'ToK', 'abc'], ORIGIN);
		expect(message).toContain(
			`<rr-button href="${ORIGIN}/login?next=${encodeURIComponent('/scholar/abc')}">Accept or decline</rr-button>`
		);
	});

	for (const [name, email] of Object.entries(Emails) as [EmailType, Email][]) {
		if (email.digestArg !== undefined) continue; // Rendered from a payload; tested in volunteerDigest.unit.ts.
		it(`${name} sends every in-app button through sign-in`, () => {
			// A list argument is JSON, so a placeholder would not parse; its own buttons are
			// tested with CompensationPending above.
			const args = Array.from({ length: 12 }, (_, i) =>
				email.compensationListArgs?.includes(i + 1) ? '' : `arg${i + 1}`
			);
			const { message } = renderEmail(name, args, ORIGIN);
			for (const [, href] of message.matchAll(/<rr-button href="([^"]*)">/g)) {
				if (!href.startsWith(`${ORIGIN}/`)) continue;
				const path = href.slice(ORIGIN.length).replace(/[?#].*$/, '');
				if (PUBLIC_PATHS.some((p) => path === p || path.startsWith(`${p}/`))) continue;
				expect(href, name).toMatch(new RegExp(`^${ORIGIN}/login\\?next=%2F`));
			}
		});
	}

	it('leaves the verification link alone, since it is followed signed out', () => {
		const { message } = renderEmail('VerifyEmail', [`${ORIGIN}/verify/abc123`], ORIGIN);
		expect(message).toContain(`<rr-button href="${ORIGIN}/verify/abc123">`);
	});

	it('agrees with the app about which pages are public', () => {
		expect([...PUBLIC_PATHS].sort()).toEqual([...PUBLIC_PREFIXES].sort());
	});
});

describe('reviewing profile reminder', () => {
	it('quotes the status, topics and methods, and asks about expertise', () => {
		const { subject, message } = renderEmail(
			'AvailabilityReminder',
			['On leave until May', 'abc', 'computing education', '(none yet)'],
			'https://rr.test'
		);
		expect(subject).toBe('Update your reviewing profile');
		expect(message).toContain('On leave until May');
		expect(message).toContain('computing education');
		expect(message).toContain('(none yet)');
		expect(message).toContain('still the topics and methods you can evaluate');
	});
});

describe('new offer notice', () => {
	it('quotes what the volunteer said they can evaluate, escaped', () => {
		const { message } = renderEmail(
			'NewOffer',
			['A title', 'Reviewer', 'knowledge', 'abc', 'qualitative <b>methods</b>'],
			'https://rr.test'
		);
		expect(message).toContain('qualitative &lt;b&gt;methods&lt;/b&gt;');
	});
});
