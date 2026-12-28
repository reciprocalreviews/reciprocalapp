-- Where a paper reviewed here stands before review (#59, #295). On their own, because Postgres
-- can't use a new enum value in the transaction that adds it.
alter type public.submission_stage add value 'returned';

alter type public.submission_stage add value 'checked';

alter type public.submission_stage add value 'rejected';
