-- Changing the emails that bulk actions, volunteering and running a venue send (#328): only by
-- someone who may do what each says, only to the people it concerns, only once it is true.
\ir ../_helpers/helpers.sql.inc

begin;

create extension if not exists pgtap with schema extensions;

select no_plan();

select tests.clear_authentication();
alter table public.emails disable trigger send_on_email_insert;
select tests.create_scholar('cb_steward@test.local', true) as steward \gset
select tests.create_scholar('cb_admin@test.local') as admin \gset
select tests.create_scholar('cb_admin2@test.local') as admin2 \gset
select tests.create_scholar('cb_editor@test.local') as editor \gset
select tests.create_scholar('cb_other@test.local') as other \gset
select tests.create_scholar('cb_author@test.local') as author \gset
select tests.create_scholar('cb_reviewer@test.local') as reviewer \gset
select tests.create_scholar('cb_invited@test.local') as invited \gset
select tests.create_scholar('cb_new@test.local') as new \gset
select tests.create_scholar('cb_outsider@test.local') as outsider \gset
select tests.create_currency(array[:'steward']::uuid[]) as cur \gset
select tests.create_venue(:'cur', array[:'admin', :'admin2']::uuid[]) as ven \gset
select tests.create_venue(:'cur', array[:'other']::uuid[]) as ven2 \gset
select tests.create_role(:'ven', 0) as top \gset
select tests.create_role(:'ven', 1) as rev \gset
select tests.create_role(:'ven', 2) as spare \gset
update public.roles set approver = :'top', name = 'Reviewer', takes_offers = true where id = :'rev';
update public.roles set name = 'Spare' where id = :'spare';
select tests.create_volunteer(:'editor', :'top');
select tests.create_volunteer(:'reviewer', :'rev') as vol \gset
insert into public.volunteers (scholarid, roleid, active, accepted, expertise) values (:'invited', :'rev', false, 'invited', '');
insert into public.volunteers (scholarid, roleid, active, accepted, expertise) values (:'reviewer', :'spare', true, 'accepted', '');
select tests.create_submission_type(:'ven', 0) as stype \gset
insert into public.compensation (submission_type, role, amount) values (:'stype', :'top', 0), (:'stype', :'rev', 0);
insert into public.submissions (venue, submission_type, externalid, title, authors, payments, transactions)
values (:'ven', :'stype', 'CB-1', 'First', array[:'author']::uuid[], array[0], array['00000000-0000-0000-0000-000000000000']::uuid[]) returning id as sub \gset
insert into public.submissions (venue, submission_type, externalid, title, authors, payments, transactions)
values (:'ven', :'stype', 'CB-2', 'Second', array[:'author']::uuid[], array[0], array['00000000-0000-0000-0000-000000000000']::uuid[]) returning id as sub2 \gset
insert into public.assignments (venue, submission, scholar, role, approved) values (:'ven', :'sub', :'reviewer', :'rev', true);
insert into public.conflicts (submissionid, scholarid, reason) values (:'sub', :'admin2', '');
insert into public.transactions (creator, from_scholar, from_venue, to_scholar, to_venue, tokens, currency, purpose, status, decliner, decline_reason)
values (:'author', null, :'ven', :'author', null, array['00000000-0000-0000-0000-000000000000']::uuid[], :'cur', 'A gift', 'declined', :'admin', 'No') returning id as declined \gset
delete from public.emails;

create function pg_temp.as_ (_who uuid, _sql text) returns text language plpgsql as $$
declare
	_out text;
begin
	if _who is null then perform tests.authenticate_as_anon(); else perform tests.authenticate_as(_who); end if;
	execute _sql into _out;
	return coalesce(_out, 'nothing');
exception when others then return sqlstate;
end;
$$;
create function pg_temp.msg (_template text) returns jsonb language sql as $$
	select jsonb_build_object(_template, jsonb_build_object('subject', 'One-off', 'body', 'Just for you.'))
$$;
create function pg_temp.send (_event text, _to uuid, _about uuid, _template text default null) returns text language sql as $$
	select format('select jsonb_array_length(public.send_venue_notice(%L, array[''a'',''b'',''c'',''d'',''e'',''f'',''g'',''h''], array[%L]::uuid[], %L, %L))',
		_event, _to, _about, pg_temp.msg(coalesce(_template, _event)))
$$;
-- Who got an email, in whose words, since the last time this was asked
create function pg_temp.told (_event text) returns text language plpgsql security definer as $$
declare
	_out text;
begin
	select coalesce(string_agg(split_part(e.email, '@', 1) || '=' || coalesce(e.wording ->> 'subject', 'ours') || coalesce('/' || split_part(w.email, '@', 1), ''), ',' order by e.email), '')
	into _out
	from public.emails e
	left join public.email_authors a on a.email = e.id
	left join public.scholars w on w.id = a.scholar
	where e.event = _event;
	delete from public.emails where event = _event;
	return _out;
end;
$$;
grant execute on all functions in schema pg_temp to authenticated, anon;

-- Inviting: whoever staffs the role, to someone invited to it
select is(pg_temp.as_(:'editor', pg_temp.send('RoleInvite', :'invited', :'rev')), '1', 'an editor words an invitation');
select is(pg_temp.told('RoleInvite'), 'cb_invited=One-off/cb_editor', 'and it is kept with who wrote it');
select is(pg_temp.as_(who, pg_temp.send('RoleInvite', :'invited', :'rev')), '42501', 'nobody else does')
from unnest(array[:'other', :'reviewer', :'invited', :'outsider', null]::uuid[]) who;
select is(pg_temp.as_(:'editor', pg_temp.send('RoleInvite', who, :'rev')), '42501', 'only to someone invited')
from unnest(array[:'outsider', :'reviewer']::uuid[]) who;
select is(pg_temp.as_(:'editor', format('select public.send_venue_notice(''RoleInvite'', ''{a}'', array[%L, %L]::uuid[], %L, %L)', :'invited', :'outsider', :'rev', pg_temp.msg('RoleInvite'))), '42501', 'every one of them');
select is(pg_temp.as_(:'editor', format('select public.send_venue_notice(''RoleInvite'', ''{a}'', %L, %L, %L)', '{}', :'rev', pg_temp.msg('RoleInvite'))), '42501', 'and to someone');

-- Assigning many: to someone with a part in a paper the caller has no conflict with
select is(pg_temp.as_(:'admin', pg_temp.send(e, :'reviewer', :'ven')), '1', 'an admin words ' || e)
from unnest(array['SubmissionsAssigned', 'SubmissionsAssignedEditor']) e;
select is(pg_temp.as_(:'admin', pg_temp.send('SubmissionsAssigned', :'outsider', :'ven')), '42501', 'not to someone unassigned');
select is(pg_temp.as_(:'admin2', pg_temp.send('SubmissionsAssigned', :'reviewer', :'ven')), '42501', 'nor someone only on a paper the sender has a conflict with');
select is(pg_temp.as_(who, pg_temp.send('SubmissionsAssigned', :'reviewer', :'ven')), '42501', 'nor from anyone else')
from unnest(array[:'other', :'reviewer', :'author', null]::uuid[]) who;
select is(pg_temp.as_(:'other', pg_temp.send('SubmissionsAssigned', :'reviewer', :'ven2')), '42501', 'nor through another venue');
select is(pg_temp.as_(:'editor', pg_temp.send('SubmissionsNeedEditors', :'admin', :'ven')), '1', 'an editor tells the venue''s editors and admins');
select is(pg_temp.as_(:'editor', pg_temp.send('SubmissionsNeedEditors', :'reviewer', :'ven')), '42501', 'and nobody else');

-- Running the venue
select is(pg_temp.as_(:'admin', pg_temp.send('RolePriorityChanged', :'editor', :'top')), '1', 'an admin tells the top role');
select is(pg_temp.as_(:'admin', pg_temp.send('RolePriorityChanged', :'reviewer', :'rev')), '42501', 'not one that isn''t on top');
select is(pg_temp.as_(:'editor', pg_temp.send('RolePriorityChanged', :'editor', :'top')), '42501', 'nor does an editor');
select is(pg_temp.as_(:'admin', pg_temp.send('VenueReactivated', :'editor', :'ven')), '1', 'an open venue is open');
select is(pg_temp.as_(:'admin', pg_temp.send('VenueDeactivated', :'editor', :'ven')), '42501', 'and not closed');
select is(pg_temp.as_(:'steward', pg_temp.send('VenueReactivated', :'editor', :'ven')), '1', 'a steward may say so');
select is(pg_temp.as_(:'editor', pg_temp.send('VenueReactivated', :'admin', :'ven')), '42501', 'an editor may not');
select is(pg_temp.as_(:'admin', pg_temp.send('TransactionDeclinedVenue', :'author', :'declined')), '1', 'whoever proposed a payment hears it was declined');
select is(pg_temp.as_(:'admin', pg_temp.send('TransactionApproved', :'author', :'declined')), '42501', 'not that it was approved');
select is(pg_temp.as_(:'admin', pg_temp.send('TransactionDeclinedVenue', :'reviewer', :'declined')), '42501', 'nor does anyone else');
select is(pg_temp.as_(:'other', pg_temp.send('TransactionDeclinedVenue', :'author', :'declined')), '42501', 'nor from another venue');

-- Only these
select is(pg_temp.as_(:'admin', pg_temp.send(e, :'reviewer', :'ven')), '22023', e || ' cannot be sent this way')
from unnest(array['VerifyEmail', 'AssignmentApproved', 'CallForVolunteers', 'Nonsense']) e;
select is(pg_temp.as_(:'admin', pg_temp.send(e, :'editor', :'ven')), '42501', e || ' is sent only with its change')
from unnest(array['VenueAdminAdded', 'VenueAdminRemoved']) e;
select is(pg_temp.as_(:'admin', pg_temp.send(e, :'reviewer', :'rev')), '42501', e || ' is sent only with its change')
from unnest(array['RoleEnrolled', 'RoleRemoved', 'RoleDeleted']) e;
select is(pg_temp.as_(:'editor', pg_temp.send('RoleInvite', :'invited', :'rev', 'RoleDeleted')), '22023', 'and only its own wording');

-- Whether it reaches anyone, before the action
select is(pg_temp.as_(:'admin', format('select public.email_reaches(''RoleInvite'', %L, array[%L]::uuid[])', :'rev', :'new')), 'true', 'before inviting someone');
select is(pg_temp.as_(:'admin', format('select public.email_reaches(''VenueDeactivated'', %L, array[%L]::uuid[])', :'ven', :'editor')), 'true', 'before closing the venue');
select is(pg_temp.as_(who, format('select public.email_reaches(''RoleInvite'', %L, array[%L]::uuid[])', :'rev', :'new')), '42501', 'only for those who could send it')
from unnest(array[:'other', :'reviewer', null]::uuid[]) who;

-- The venue's wording, for whoever sends its email
select tests.clear_authentication();
insert into public.venue_email_templates (venueid, template, subject, body) values (:'ven', 'RoleEnrolled', 'House style', 'Welcome.');
select is(pg_temp.as_(who, format('select count(*) from public.venue_email_wording(%L)', :'ven')), '1', 'an admin, editor or steward reads it')
from unnest(array[:'admin', :'editor', :'steward']::uuid[]) who;
select is(pg_temp.as_(who, format('select count(*) from public.venue_email_wording(%L)', :'ven')), '0', 'nobody else does')
from unnest(array[:'other', :'reviewer', :'outsider']::uuid[]) who;
select is(pg_temp.as_(null, format('select count(*) from public.venue_email_wording(%L)', :'ven')), '42501', 'nor signed out');

-- Adding and removing volunteers
select is(pg_temp.as_(:'editor', format('select cardinality(public.add_to_role(%L, array[%L, %L]::uuid[], %L))', :'rev', :'new', :'invited', pg_temp.msg('RoleEnrolled'))), '2', 'two are added at once');
select is(pg_temp.told('RoleEnrolled'), 'cb_invited=One-off/cb_editor,cb_new=One-off/cb_editor', 'and told in the same words');
select is(pg_temp.as_(:'editor', format('select cardinality(public.add_to_role(%L, array[%L]::uuid[]))', :'rev', :'outsider')), '1', 'without a message');
select is(pg_temp.told('RoleEnrolled'), 'cb_outsider=House style', 'it is the venue''s wording');
select is(pg_temp.as_(:'editor', format('select public.remove_volunteer(%L, %L)', :'vol', pg_temp.msg('RoleEnrolled'))), '22023', 'removing takes only its own email');
select isnt(pg_temp.as_(:'editor', format('select public.remove_volunteer(%L, %L)', :'vol', pg_temp.msg('RoleRemoved'))), '22023', 'and that one');
select is(pg_temp.told('RoleRemoved'), 'cb_reviewer=One-off/cb_editor', 'which they get');

-- Calling for volunteers
select tests.clear_authentication();
select is(pg_temp.as_(:'other', format('select public.queue_call_for_volunteers(%L, ''Help'', %L)', :'rev', pg_temp.msg('CallForVolunteers'))), 'P0001', 'another venue''s admin cannot call');
select isnt(pg_temp.as_(:'editor', format('select public.queue_call_for_volunteers(%L, ''Help'', %L)', :'rev', pg_temp.msg('CallForVolunteers'))), 'P0001', 'an editor can');
select is(pg_temp.told('CallForVolunteers'), 'cb_invited=One-off/cb_editor,cb_new=One-off/cb_editor,cb_outsider=One-off/cb_editor', 'and everyone hears it in the same words');

-- Deleting a role
select is(pg_temp.as_(who, format('select public.delete_role(%L)', :'spare')), '42501', 'only an admin deletes a role')
from unnest(array[:'editor', :'other', :'reviewer', null]::uuid[]) who;
select is(pg_temp.as_(:'admin', format('select jsonb_array_length(public.delete_role(%L, %L))', :'spare', pg_temp.msg('RoleDeleted'))), '1', 'an admin does');
select is(pg_temp.told('RoleDeleted'), 'cb_reviewer=One-off/cb_admin', 'and whoever held it is told');
select tests.clear_authentication();
select is((select count(*) from public.roles where id = :'spare'), 0::bigint, 'it is gone');

-- Closing many
select is(pg_temp.as_(who, format('select count(*) from public.bulk_emails(%L, array[%L]::uuid[], ''closePayNobody'')', :'ven', :'sub')), '42501', 'only the venue''s admins and editors ask what closing sends')
from unnest(array[:'other', :'reviewer', :'author', null]::uuid[]) who;
select is(pg_temp.as_(:'editor', format('select string_agg(event || '' '' || count, '','' order by event) from public.bulk_emails(%L, array[%L, %L]::uuid[], ''closePayNobody'')', :'ven', :'sub', :'sub2')), 'AssignmentClosedUnpaid 1,SubmissionDone 2', 'it says how many of each');
select is(pg_temp.as_(:'editor', format('select args::text from public.bulk_emails(%L, array[%L]::uuid[], ''closePayNobody'') where event = ''SubmissionDone''', :'ven', :'sub')), jsonb_build_array('First', (select title from public.venues where id = :'ven'), :'ven', :'sub')::text, 'with the first one''s details');
select is(pg_temp.as_(:'admin2', format('select string_agg(event || '' '' || count, '','' order by event) from public.bulk_emails(%L, array[%L, %L]::uuid[], ''closePayNobody'')', :'ven', :'sub', :'sub2')), 'SubmissionDone 1', 'leaving out a paper they have a conflict with');
select is(pg_temp.as_(:'other', format('select count(*) from public.bulk_emails(%L, array[%L]::uuid[], ''closePayNobody'')', :'ven2', :'sub')), '0', 'and other venues'' papers');
select is(pg_temp.as_(:'editor', format('select count(*) from public.bulk_emails(%L, array[%L]::uuid[], ''refund'')', :'ven', :'sub')), '0', 'nobody paid, so refunding tells nobody');
select is(pg_temp.as_(:'editor', format('select public.close_submissions(%L, array[%L, %L]::uuid[], false, ''p'', ''m'', %L) ->> ''status''', :'ven', :'sub', :'sub2', pg_temp.msg('SubmissionDone'))), 'completed', 'an editor with no part in either closes both');
select is(pg_temp.told('SubmissionDone'), 'cb_author=One-off/cb_editor,cb_author=One-off/cb_editor', 'and the authors of each are told');
select is(pg_temp.told('AssignmentClosedUnpaid'), 'cb_reviewer=ours', 'as is whoever was removed, as usual');

-- Changing admins, last, since it ends who may do the rest
select is(pg_temp.as_(who, format('select public.set_venue_admins(%L, array[%L]::uuid[])', :'ven', :'outsider')), '42501', 'only an admin changes admins')
from unnest(array[:'editor', :'other', :'outsider', null]::uuid[]) who;
select isnt(pg_temp.as_(:'admin', format('select public.set_venue_admins(%L, array[%L, %L]::uuid[], %L)', :'ven', :'new', :'admin2', pg_temp.msg('VenueAdminRemoved'))), '42501', 'one may remove themselves');
select is(pg_temp.told('VenueAdminRemoved'), 'cb_admin=One-off/cb_admin', 'and is told');
select is(pg_temp.told('VenueAdminAdded'), 'cb_new=ours', 'as is whoever they added');
select tests.clear_authentication();
select is((select admins from public.venues where id = :'ven'), array[:'new', :'admin2']::uuid[], 'in the order given');

select finish();
rollback;
