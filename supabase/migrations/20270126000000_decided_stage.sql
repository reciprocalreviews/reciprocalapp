-- A new value can't be used in the migration that adds it.
alter type public.submission_stage add value 'decided';
