import { NO_VENUE_ID } from '#lib/data/venuePath.js';
import type { PageLoad } from './$types';

export const load: PageLoad = async ({ parent, params }) => {
	// The venue comes from the layout, which is what resolves a web address to a venue; the
	// URL segment is not an id and must not be used as one.
	const { db, scholar, venue: resolved } = await parent();

	const venueid = resolved?.id ?? NO_VENUE_ID;
	const submissionid = params.submissionid;

	// The reads run in three waves, each waiting only on what it actually needs. Run one after
	// another, as they were, they took eighteen round trips before the page could appear,
	// which on a slow connection was the better part of ten seconds.

	// Wave 1: everything keyed by the submission's id or the venue alone.
	const [
		{ data: found },
		{ data: foundAssignments },
		// The status of each author's charge. Not a transactions read: that policy hides a
		// charge from an Associate Editor, who can still see the authors.
		{ data: foundTransactions },
		// Thank-you notes for this submission. RLS returns only what the viewer may see (their
		// own as author, all as a vetter, approved as a recipient).
		{ data: foundThanks },
		// Assignments the import could not match to a scholar on this submission. RLS shows
		// only the ones this viewer could approve, and an empty list otherwise.
		{ data: foundUnmatched },
		{ data: venueRoles },
		// Whether anyone holds the venue's editor role on this submission. A boolean rather
		// than a read of `assignments`, which is RLS-filtered: a venue editor who is not a
		// venue admin sees none of them, and would be told every submission is unclaimed.
		{ data: submissionEditors },
		// The submission types, in case it needs changing.
		{ data: submissionTypes },
		// The venue's preference levels (may be empty), for rendering offer labels.
		{ data: preferenceLevels },
		// The reasons an approver may choose from when declining an offer or claim.
		{ data: declineReasons },
		// The viewer's own declared conflicts, to know whether they are recused here.
		{ data: viewerConflicts },
		// Who has been asked to review a paper reviewed here. The database answers only whoever
		// assigns them.
		{ data: foundInvitations },
		// Requests for more time, likewise, and the viewer's own.
		{ data: foundExtensions },
		// When reviewers are reminded, for whoever assigns them.
		{ data: foundReminders }
	] = await Promise.all([
		db.getSubmission(submissionid),
		db.getSubmissionAssignments(submissionid),
		db.getSubmissionCharges([submissionid]),
		db.getSubmissionThanks(submissionid),
		resolved === null ? { data: [] } : db.getUnmatchedAssignments(resolved.id, submissionid),
		resolved === null ? { data: null } : db.getVenueRoles(resolved.id),
		db.getVenueSubmissionEditors(venueid),
		db.getVenueSubmissionTypes(venueid),
		db.getVenuePreferenceLevels(venueid),
		db.getVenueDeclineReasons(venueid),
		scholar === null ? { data: [] } : db.getScholarConflicts(scholar.id),
		scholar === null ? { data: [] } : db.getPaperInvitations(submissionid),
		scholar === null ? { data: [] } : db.getPaperExtensions(submissionid),
		scholar === null ? { data: [] } : db.getReviewReminders(submissionid)
	]);

	// A submission the viewer can't see, or that isn't there, leaves nothing to show, so
	// nothing read about it goes on.
	const submission = found;
	const venue = submission === null ? null : resolved;
	const assignments = submission === null ? null : foundAssignments;
	const transactions = submission === null ? null : foundTransactions;
	const thanks = submission === null ? null : foundThanks;
	const unmatched = submission === null ? [] : foundUnmatched;
	const roles = venue === null ? null : venueRoles;
	const invitations = submission === null ? [] : (foundInvitations ?? []);
	const extensions = submission === null ? [] : (foundExtensions ?? []);
	const reminders = submission === null ? [] : (foundReminders ?? []);

	const submissionHasEditor =
		submissionEditors === null || submission === null
			? undefined
			: (submissionEditors.find((s) => s.submission === submission.id)?.has_editor ?? undefined);

	// Names of scholars assigned or invited, for stable sorting by family name.
	const assignmentScholarIDs = Array.from(
		new Set(
			[...(assignments ?? []), ...invitations]
				.map((a) => a.scholar)
				// Someone invited by address has no account.
				.filter((id) => id !== null)
		)
	);

	// Wave 2: what needs the submission row, its roles, or its assignments.
	const [
		{ data: authors },
		{ data: previous },
		{ data: volunteers },
		{ data: viewerVolunteering },
		{ data: assignmentScholars },
		{ data: assigneeEmails },
		{ data: loads },
		{ data: compensation },
		{ data: people },
		{ data: answers },
		{ data: awaitingPayment },
		{ data: authorChanges },
		{ data: files },
		{ data: filesStatus },
		{ data: fileKinds },
		{ data: accessibilityRequest },
		{ data: check },
		{ data: checkItems },
		{ data: letters },
		{ data: decisions },
		{ data: questions },
		{ data: mail },
		{ data: reviews },
		{ data: myReviews },
		{ data: reviewQuestions },
		{ data: conversations },
		{ data: discussion },
		{ data: myDecision },
		{ data: recommendations },
		{ data: released }
	] = await Promise.all([
		submission === null ? { data: null } : db.getScholarsByIDs(submission.authors),
		// Prefer the explicit on-platform link (submission.previous FK); fall back to the
		// legacy/bulk free-text match of previousid against an externalid in the same venue
		// (#124).
		submission !== null && submission.previous !== null
			? db.getPreviousSubmissionByID(submission.previous)
			: submission !== null && submission.previousid !== null && submission.previousid.length > 0
				? db.getPreviousSubmissionByExternalID(venueid, submission.previousid)
				: { data: null },
		// The volunteer records of those assigned, to render their expertise.
		assignments === null
			? { data: null }
			: db.getVolunteersByRoles([...assignments, ...invitations].map((a) => a.role)),
		// The viewer's OWN accepted volunteer records among this venue's roles. Needed by
		// canViewSubmission's volunteer branch: an accepted volunteer on any role that takes offers may
		// read every submission in the venue, whether or not they are assigned to this one.
		// `volunteers` cannot answer this — it covers only the roles with assignments here.
		scholar === null || roles === null || roles.length === 0
			? { data: null }
			: db.getScholarAcceptedVolunteering(
					scholar.id,
					roles.map((r) => r.id)
				),
		// Widened from getScholarNames to carry the mirrored ORCID columns the table shows
		// under each name. Same round trip: the profile travels as a PostgREST embed, and a
		// scholar RR has not read comes back with a null one.
		assignmentScholarIDs.length === 0 ? { data: [] } : db.getScholarCards(assignmentScholarIDs),
		// Contact addresses of everyone with an assignment here, accepted or still volunteering, so
		// an approver can ask a volunteer about their offer before accepting it and invite an
		// accepted one in a venue's own reviewing system. The page shows them only to approvers.
		assignmentScholarIDs.length === 0 ? { data: [] } : db.getScholarEmails(assignmentScholarIDs),
		// How busy each candidate already is: their active assignments per role here, and in
		// other venues, for the indicator beside their cap. True counts, not RLS-limited ones,
		// which is what keeps an associate editor from seeing a full reviewer as free; the RPC
		// answers only the venue's admins and approvers, and nobody else sees the column.
		db.getAssignmentLoads(venueid, assignmentScholarIDs),
		// What each role is paid for this submission's type, so the editor closing it out can
		// see what each choice to pay costs before committing to it.
		submission === null ? { data: [] } : db.getCompensationByTypes([submission.submission_type]),
		// What a paper reviewed here has and one reviewed elsewhere doesn't.
		submission?.hosted ? db.getSubmissionPeople(submission.id) : { data: [] },
		submission?.hosted ? db.getSubmissionAnswers(submission.id) : { data: [] },
		submission?.hosted ? db.getAwaitingPayment(submission.id) : { data: false },
		submission?.hosted ? db.getAuthorChanges(submission.id) : { data: [] },
		// Its files are only for people with a part in it, who are never signed out.
		submission?.hosted && scholar !== null ? db.getPaperFiles(submission.id) : { data: [] },
		submission?.hosted && scholar !== null ? db.getPaperFilesStatus(submission.id) : { data: null },
		submission?.hosted && scholar !== null ? db.getVenueFileKinds(submission.venue) : { data: [] },
		submission?.hosted && scholar !== null
			? db.getAccessibilityRequest(submission.id)
			: { data: null },
		// The database gives each of these only to those it is for.
		submission?.hosted && scholar !== null ? db.getPaperCheck(submission.id) : { data: null },
		submission?.hosted && scholar !== null ? db.getVenueCheckItems(submission.venue) : { data: [] },
		submission?.hosted && scholar !== null ? db.getPaperLetters(submission.id) : { data: [] },
		submission?.hosted && scholar !== null ? db.getVenueDecisions(submission.venue) : { data: [] },
		// Asked again only of an author correcting it.
		submission?.stage === 'returned' && scholar !== null
			? db.getVenueSubmissionQuestions(submission.venue)
			: { data: [] },
		// For showing whoever handles it the emails they are about to send.
		submission !== null && scholar !== null && !submission.authors.includes(scholar.id)
			? db.getPaperMail(submission.id)
			: { data: null },
		// The database returns only the reviews the viewer may read, and never says others exist.
		submission?.hosted && scholar !== null ? db.getPaperReviews(submission.id) : { data: [] },
		submission?.hosted && scholar !== null ? db.getMyReviews(submission.id) : { data: [] },
		// Which roles write one.
		submission?.hosted && scholar !== null
			? db.getVenueReviewQuestions(submission.venue)
			: { data: [] },
		submission?.hosted && scholar !== null ? db.getConversations(submission.id) : { data: [] },
		submission?.hosted && scholar !== null ? db.getDiscussionState(submission.id) : { data: null },
		// What they can do about a decision, what was recommended, and what was decided, each
		// given only to those it is for.
		submission?.hosted && scholar !== null ? db.getMyDecision(submission.id) : { data: null },
		submission?.hosted && scholar !== null ? db.getRecommendations(submission.id) : { data: [] },
		submission?.hosted && scholar !== null ? db.getPaperDecisions(submission.id) : { data: [] }
	]);

	// Wave 3: the token balances of each volunteer and each assignee in the venue's currency,
	// so we can sort by them. Assignees too: a scholar can be assigned without ever
	// volunteering, and leaving them out showed their balance as 0 even after they were paid.
	const balanceScholarIDs = Array.from(
		new Set([...(volunteers ?? []).map((v) => v.scholarid), ...assignmentScholarIDs])
	);
	const { data: balances } =
		venue === null ? { data: null } : await db.getTokenBalances(venue.currency, balanceScholarIDs);

	return {
		submission,
		venue,
		compensation: compensation ?? [],
		unmatched: unmatched ?? [],
		authors,
		people: people ?? [],
		answers: answers ?? [],
		authorChanges: authorChanges ?? [],
		files: files ?? [],
		filesStatus,
		fileKinds: fileKinds ?? [],
		accessibilityRequest,
		check,
		checkItems: checkItems ?? [],
		letters: letters ?? [],
		decisions: decisions ?? [],
		questions: questions ?? [],
		mail,
		reviews: reviews ?? [],
		myReviews: myReviews ?? [],
		reviewQuestions: reviewQuestions ?? [],
		conversations: conversations ?? [],
		discussion,
		myDecision,
		recommendations: recommendations ?? [],
		released: released ?? [],
		awaitingPayment,
		previous: previous !== null && previous.length > 0 ? previous[0] : null,
		transactions,
		assignments,
		invitations,
		extensions,
		reminders,
		submissionHasEditor,
		volunteers,
		roles,
		balances,
		submissionTypes,
		assignmentScholars: assignmentScholars ?? [],
		assigneeEmails: assigneeEmails ?? [],
		preferenceLevels,
		declineReasons: declineReasons ?? [],
		loads: loads ?? [],
		viewerVolunteering,
		viewerConflicted: (viewerConflicts ?? []).some((c) => c.submissionid === submissionid),
		thanks
	};
};
