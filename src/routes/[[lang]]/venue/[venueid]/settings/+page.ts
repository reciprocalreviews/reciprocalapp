import { NO_VENUE_ID } from '#lib/data/venuePath.js';
import type { PageLoad } from './$types.js';

export const load: PageLoad = async ({ parent, params }) => {
	const { db, scholar, venue } = await parent();

	// The URL segment may be the venue's web address, so the id comes from the venue the
	// layout resolved, never from the param — every query below is keyed on a uuid column.
	const venueid = venue?.id ?? NO_VENUE_ID;

	// Get the matching venue's currency.
	const { data: currency } = venue ? await db.getCurrency(venue.currency) : { data: null };

	// Get the matching venue's roles.
	const { data: roles } = await db.getVenueRoles(venueid);

	// Get all volunteers for the venue.
	const { data: volunteers } = scholar
		? await db.getVenueSettingsVolunteers(venueid)
		: { data: null };

	// The journal titles in volunteers' ORCID records, so the relevant venues field can
	// show what each line matches.
	const { data: journals } = scholar ? await db.getVenueVolunteerJournals(venueid) : { data: null };

	// Who could be the venue's default editor.
	const { data: editors } = await db.getVenueEditors(venueid);
	// A default editor who has paused or left is not among them, but is still the default,
	// so the selector needs their name to show who is set.
	const defaultEditorID = venue?.default_editor ?? null;
	const { data: defaultEditorNames } =
		defaultEditorID !== null && !editors?.some((editor) => editor.id === defaultEditorID)
			? await db.getScholarNames([defaultEditorID])
			: { data: [] };

	// Who could handle papers if the venue reviews them here, asked once a steward has let it.
	const { data: cover } = venue?.hosting_enabled ? await db.getVenueCover(venueid) : { data: null };

	// The files it takes from authors who submit here.
	const { data: fileKinds } = venue?.hosting_enabled
		? await db.getVenueFileKinds(venueid)
		: { data: null };

	// What it asks authors who submit here.
	const { data: questions } = venue?.hosting_enabled
		? await db.getVenueSubmissionQuestions(venueid)
		: { data: null };

	// What it asks the reviewers in each role.
	const { data: reviewQuestions } = venue?.hosting_enabled
		? await db.getVenueReviewQuestions(venueid)
		: { data: null };

	// What they can decide about a paper.
	const { data: decisions } = venue?.hosting_enabled
		? await db.getVenueDecisions(venueid)
		: { data: null };

	// What its editors check in each paper before anyone reviews it.
	const { data: checkItems } = venue?.hosting_enabled
		? await db.getVenueCheckItems(venueid)
		: { data: null };

	// The emails it worded itself.
	const { data: emailTemplates } = venue
		? await db.getVenueEmailTemplates(venueid)
		: { data: null };

	// Where replies to them go: the addresses it chose, or else its first admin with a verified
	// one, as public.venue_reply_to resolves it when they are sent.
	const { data: adminEmails } =
		venue && venue.reply_emails.length === 0
			? await db.getScholarEmails(venue.admins)
			: { data: null };
	const adminEmail = venue?.admins
		.map((admin) => adminEmails?.find(({ id }) => id === admin)?.email)
		.find((email) => typeof email === 'string');
	const replyTo = venue?.reply_emails.length ? venue.reply_emails : adminEmail ? [adminEmail] : [];

	// Get all the submission types
	const { data: types } = await db.getVenueSubmissionTypes(venueid);

	// Get all the compensation
	const { data: compensation } = await db.getCompensationByTypes(types?.map((s) => s.id) ?? []);

	// Get the venue's preference levels (may be empty if not configured).
	const { data: preferenceLevels } = await db.getVenuePreferenceLevels(venueid);

	// Get the reasons approvers can choose from when declining (may be empty).
	const { data: declineReasons } = await db.getVenueDeclineReasons(venueid);

	return {
		venue,
		roles,
		volunteers,
		editors: editors ?? [],
		cover: cover ?? [],
		questions: questions ?? [],
		reviewQuestions: reviewQuestions ?? [],
		decisions: decisions ?? [],
		checkItems: checkItems ?? [],
		emailTemplates: emailTemplates ?? [],
		replyTo,
		fileKinds: fileKinds ?? [],
		formerDefaultEditor: defaultEditorNames?.[0] ?? null,
		journals: journals ?? [],
		currency,
		types,
		compensation,
		preferenceLevels,
		declineReasons
	};
};
