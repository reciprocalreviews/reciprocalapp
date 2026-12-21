-- Notices that someone was assigned reply to whoever assigned them (queue_email).
--
-- An assignee who can't find the manuscript in the venue's reviewing system yet needs the
-- editor who assigned them, usually an Associate Editor, not the venue's first admin. The
-- address comes from the caller's own verified email, never an argument.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select plan(5);

select tests.clear_authentication();
select tests.create_scholar('reply_admin@test.local') as admin \gset
select tests.create_scholar('reply_ae@test.local') as ae \gset
select tests.create_scholar('reply_unverified@test.local') as unverified \gset
select tests.create_scholar('reply_reviewer@test.local') as reviewer \gset
select tests.create_currency(array[:'admin']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin']::uuid[]) as ven \gset
update public.scholars set email = null where id = :'unverified';

select tests.authenticate_as(:'ae');
select public.queue_email('AssignmentApproved', array['AE', 'reply_ae@test.local', 'Reviewer', 'v', 's', 'X-1: T'], array[:'reviewer']::uuid[], null, :'ven');
select public.queue_email('SubmissionsAssigned', array['2', 'Venue', 'v'], array[:'reviewer']::uuid[], null, :'ven');
select public.queue_email('SubmissionsAssignedEditor', array['2', 'Venue', 'v'], array[:'reviewer']::uuid[], null, :'ven');
select public.queue_email('AssignmentRemoved', array['AE', 'reply_ae@test.local', 'Reviewer', 'v', 's'], array[:'reviewer']::uuid[], null, :'ven');
select tests.authenticate_as(:'unverified');
select public.queue_email('SubmissionsAssigned', array['1', 'Venue', 'v'], array[:'reviewer']::uuid[], null, :'ven');
select tests.clear_authentication();

select is(
	(select reply_to from public.emails where scholar = :'reviewer' and event = 'AssignmentApproved'),
	'reply_ae@test.local',
	'a single assignment replies to the editor who made it'
);

select is(
	(select reply_to from public.emails where scholar = :'reviewer' and event = 'SubmissionsAssigned' and sender = :'ae'),
	'reply_ae@test.local',
	'a list of assignments replies to the editor who made them'
);

select is(
	(select reply_to from public.emails where scholar = :'reviewer' and event = 'SubmissionsAssignedEditor'),
	'reply_ae@test.local',
	'seating from an import replies to whoever imported it'
);

select is(
	(select reply_to from public.emails where scholar = :'reviewer' and event = 'AssignmentRemoved'),
	'reply_admin@test.local',
	'other venue mail still replies to the venue'
);

select is(
	(select reply_to from public.emails where scholar = :'reviewer' and event = 'SubmissionsAssigned' and sender = :'unverified'),
	'reply_admin@test.local',
	'an assigner with no verified address leaves replies with the venue'
);

select * from finish();

rollback;
