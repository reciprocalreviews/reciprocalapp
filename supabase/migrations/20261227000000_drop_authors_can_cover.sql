-- authors_can_cover answered whether any scholar held at least a given number of tokens, live and
-- to anyone signed in, so repeated questions gave away an exact balance. Submitting never
-- depended on it: create_submission moves only the submitter's own tokens, and a co-author's
-- charge waits for their approval. The form now checks the submitter's own balance alone.
drop function public.authors_can_cover (uuid, uuid[], integer[]);
