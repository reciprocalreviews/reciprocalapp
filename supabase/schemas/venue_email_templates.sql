--------------------------------------
-- Schema
--
-- A venue's own wording of the emails sent for it (#59, #295). Without one, an email goes out in
-- ours, from supabase/functions/_shared/templates.ts.
-- Which emails a venue can reword, and whose wording each uses: an invitation reads the same to
-- someone with an account and someone without. A generated copy of VenueEmails in templates.ts, made
-- by src/email/wordingSeeds.ts and compared with it by src/email/wording.unit.ts.
create table if not exists public.email_templates (
	event text not null primary key,
	template text not null
);

create table if not exists public.venue_email_templates (
	id uuid default gen_random_uuid() not null primary key,
	venueid uuid not null references public.venues (id) on delete cascade,
	template text not null,
	-- Plain text and Markdown, with names such as {paper} where values go
	subject text not null constraint venue_email_templates_subject_check check (
		char_length(btrim(subject)) between 1 and 200
		and subject!~'[\r\n]'
	),
	body text not null constraint venue_email_templates_body_check check (char_length(btrim(body)) between 1 and 10000),
	constraint venue_email_templates_venue_template_unique unique (venueid, template)
);

--------------------------------------
-- Security
alter table public.email_templates OWNER to postgres;

alter table public.venue_email_templates OWNER to postgres;

alter table public.email_templates ENABLE row LEVEL SECURITY;

alter table public.venue_email_templates ENABLE row LEVEL SECURITY;

-- Read by the functions below, and by nobody else.
revoke all on table public.email_templates
from
	anon,
	authenticated,
	service_role;

revoke all on table public.venue_email_templates
from
	anon,
	authenticated,
	service_role;

-- Written only through save_email_template and reset_email_template.
grant
select
	on table public.venue_email_templates to authenticated;

create policy "admins can view their venue's email wording" on public.venue_email_templates for
select
	to authenticated using (public.isAdmin (venueid));

--------------------------------------
-- Functions
-- save_email_template: an admin words one of their venue's emails. Every email of that kind queued
-- from then on uses it; those already queued keep what they had.
create or replace function public.save_email_template (
	_venue uuid,
	_template text,
	_subject text,
	_body text
) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if not public.isAdmin(_venue) then
		raise exception 'Only an admin of the venue can word its emails' using errcode = '42501';
	end if;
	if not exists (select from public.email_templates t where t.template = _template) then
		raise exception 'No email % can be reworded', _template using errcode = '22023';
	end if;
	insert into public.venue_email_templates (venueid, template, subject, body)
	values (_venue, _template, btrim(_subject), btrim(_body))
	on conflict (venueid, template) do update set subject = excluded.subject, body = excluded.body;
end;
$$;

alter function public.save_email_template (uuid, text, text, text) OWNER to "postgres";

revoke
execute on function public.save_email_template (uuid, text, text, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.save_email_template (uuid, text, text, text) to authenticated;

-- reset_email_template: go back to our wording.
create or replace function public.reset_email_template (_venue uuid, _template text) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if not public.isAdmin(_venue) then
		raise exception 'Only an admin of the venue can word its emails' using errcode = '42501';
	end if;
	delete from public.venue_email_templates w where w.venueid = _venue and w.template = _template;
end;
$$;

alter function public.reset_email_template (uuid, text) OWNER to "postgres";

revoke
execute on function public.reset_email_template (uuid, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.reset_email_template (uuid, text) to authenticated;

-- use_venue_wording: give an email about a venue that venue's wording of it.
--
-- A trigger for the reason resolve_venue_reply_to is one: many functions queue mail, and one added
-- later should follow the venue's wording without having to know about it. The wording is copied
-- to the row, so the log still says what was sent after the venue changes it.
create or replace function public.use_venue_wording () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	if new.venue is not null and new.wording is null and new.subject is null and new.message is null then
		select jsonb_build_object('subject', w.subject, 'body', w.body) into new.wording
		from public.email_templates t
		join public.venue_email_templates w on w.template = t.template
		where t.event = new.event and w.venueid = new.venue;
	end if;
	return new;
end;
$$;

alter function public.use_venue_wording () OWNER to "postgres";

revoke
execute on function public.use_venue_wording ()
from
	public,
	anon,
	authenticated,
	service_role;

create or replace trigger use_venue_wording
before insert on public.emails for each row
execute function public.use_venue_wording ();

--------------------------------------
-- Seed
insert into
	public.email_templates (event, template)
values
	(
		'AccessibleVersionAdded',
		'AccessibleVersionAdded'
	),
	(
		'AccessibleVersionRequested',
		'AccessibleVersionRequested'
	),
	('AuthorChangeApproved', 'AuthorChangeApproved'),
	('AuthorChangeDeclined', 'AuthorChangeDeclined'),
	('AuthorChangeProposed', 'AuthorChangeProposed'),
	('AuthorChangeRequested', 'AuthorChangeRequested'),
	('AuthorDisowned', 'AuthorDisowned'),
	('AuthorInvited', 'AuthorInvited'),
	('AuthorIsAssigned', 'AuthorIsAssigned'),
	('AuthorLinked', 'AuthorLinked'),
	('AuthorListed', 'AuthorListed'),
	('AuthorRemoved', 'AuthorRemoved'),
	('NewFilesAllowed', 'NewFilesAllowed'),
	('NewFileVersion', 'NewFileVersion'),
	('PaperRejected', 'PaperRejected'),
	('PaperRejectedByOther', 'PaperRejectedByOther'),
	('PaperReturned', 'PaperReturned'),
	('PaperSentBack', 'PaperSentBack'),
	('RefundNeedsApproval', 'RefundNeedsApproval'),
	('RemovedFromPaper', 'RemovedFromPaper'),
	('ReviewerConflicted', 'ReviewerConflicted'),
	(
		'ReviewInvitationAccepted',
		'ReviewInvitationAccepted'
	),
	(
		'ReviewInvitationCancelled',
		'ReviewInvitationCancelled'
	),
	(
		'ReviewInvitationDeclined',
		'ReviewInvitationDeclined'
	),
	('ReviewInvited', 'ReviewInvited'),
	('ReviewInvitedByEmail', 'ReviewInvited'),
	('ReviewOfferAccepted', 'ReviewOfferAccepted'),
	('ReviewReminder', 'ReviewReminder'),
	('ReviewReminderByEmail', 'ReviewReminder'),
	('SubmissionWithdrawn', 'SubmissionWithdrawn'),
	('WithdrawalClosed', 'WithdrawalClosed'),
	('WithdrawalToClose', 'WithdrawalToClose'),
	('WithdrawnAssignment', 'WithdrawnAssignment')
on conflict (event) do update
set
	template=excluded.template;

delete from public.email_templates
where
	event not in (
		'AccessibleVersionAdded',
		'AccessibleVersionRequested',
		'AuthorChangeApproved',
		'AuthorChangeDeclined',
		'AuthorChangeProposed',
		'AuthorChangeRequested',
		'AuthorDisowned',
		'AuthorInvited',
		'AuthorIsAssigned',
		'AuthorLinked',
		'AuthorListed',
		'AuthorRemoved',
		'NewFilesAllowed',
		'NewFileVersion',
		'PaperRejected',
		'PaperRejectedByOther',
		'PaperReturned',
		'PaperSentBack',
		'RefundNeedsApproval',
		'RemovedFromPaper',
		'ReviewerConflicted',
		'ReviewInvitationAccepted',
		'ReviewInvitationCancelled',
		'ReviewInvitationDeclined',
		'ReviewInvited',
		'ReviewInvitedByEmail',
		'ReviewOfferAccepted',
		'ReviewReminder',
		'ReviewReminderByEmail',
		'SubmissionWithdrawn',
		'WithdrawalClosed',
		'WithdrawalToClose',
		'WithdrawnAssignment'
	);
