-- What reviewers are called where their names aren't shown (#59, #296): "Reviewer 4" or "Reviewer
-- Otter". A label is drawn at random, so it says nothing about who was assigned first or how many
-- others there are, and belongs to one person for a paper and all its revisions.
--------------------------------------
-- Schema
create table if not exists public.reviewer_labels (
	id uuid default gen_random_uuid() not null primary key,
	submission uuid not null references public.submissions (id) on delete cascade,
	-- Null once they erased their account. Their review keeps its label.
	scholar uuid default null references public.scholars (id) on delete set null,
	-- The words come from the locale, by their place in its list, from 1. Past the end of a list,
	-- they start again with a number: 27 is the first animal's "2".
	label_set public.reviewer_label_set not null,
	item integer not null constraint reviewer_labels_item_check check (item>0),
	constraint reviewer_labels_scholar_unique unique (submission, scholar),
	constraint reviewer_labels_item_unique unique (submission, label_set, item)
);

create index reviewer_labels_scholar_index on public.reviewer_labels using btree (scholar);

--------------------------------------
-- Security
-- No client reads these: a list of them would count a paper's reviewers.
alter table public.reviewer_labels OWNER to postgres;

alter table public.reviewer_labels ENABLE row LEVEL SECURITY;

revoke all on table public.reviewer_labels
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Functions
-- _label_reviewer: a scholar's label on a paper, drawing one if they have none. Someone who reviewed
-- an earlier or later version keeps theirs. A paper stays with the set its labels already come from,
-- whatever the venue has chosen since.
create or replace function public._label_reviewer (_submission uuid, _scholar uuid) returns uuid language plpgsql security definer
set
	search_path='' as $$
declare
	_id uuid;
	_versions uuid[];
	_set public.reviewer_label_set;
	_item integer;
	_first integer := 1;
	_last integer;
begin
	-- Two people assigned at once can't draw the same label.
	perform pg_advisory_xact_lock(hashtextextended('reviewer_labels:' || _submission::text, 0));
	select l.id into _id from public.reviewer_labels l where l.submission = _submission and l.scholar = _scholar;
	if found then
		return _id;
	end if;

	with recursive versions (id) as (
		select _submission
		union
		select s.id from versions v
		join public.submissions this on this.id = v.id
		join public.submissions s on s.id = this.previous or s.previous = this.id
	)
	select array_agg(v.id) into _versions from versions v;

	select l.label_set, l.item into _set, _item from public.reviewer_labels l
	where l.scholar = _scholar and l.submission = any (_versions)
		-- Only if two papers that each had labels were linked afterward
		and not exists (
			select from public.reviewer_labels taken
			where taken.submission = _submission and taken.label_set = l.label_set and taken.item = l.item
		)
	limit 1;

	if _item is null then
		select coalesce(
			(select l.label_set from public.reviewer_labels l
				where l.submission = any (_versions) order by l.submission = _submission desc limit 1),
			v.reviewer_label_set
		) into _set
		from public.submissions s join public.venues v on v.id = s.venue where s.id = _submission;
		_last := case _set when 'numbers' then 9 else 26 end;
		loop
			select n into _item from generate_series(_first, _last) n
			where not exists (
				select from public.reviewer_labels l
				where l.submission = any (_versions) and l.label_set = _set and l.item = n
			)
			order by random() limit 1;
			exit when found;
			_first := _last + 1;
			_last := case _set when 'numbers' then _last * 10 + 9 else _last + 26 end;
		end loop;
	end if;

	insert into public.reviewer_labels (submission, scholar, label_set, item)
	values (_submission, _scholar, _set, _item)
	returning id into _id;
	return _id;
end;
$$;

alter function public._label_reviewer (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._label_reviewer (uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- Everyone assigned to write a review gets a label then, before anyone has written anything.
create or replace function public.label_reviewer () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	if public._review_form(new.submission, new.role) <> '[]'::jsonb then
		perform public._label_reviewer(new.submission, new.scholar);
	end if;
	return null;
end;
$$;

alter function public.label_reviewer () OWNER to "postgres";

revoke
execute on function public.label_reviewer ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger label_reviewer
after insert or update of approved on public.assignments for each row when (new.approved)
execute function public.label_reviewer ();
