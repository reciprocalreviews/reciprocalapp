-- A conversation among a paper's reviewers (#297). On its own, because Postgres can't use a new enum
-- value in the transaction that adds it.
alter type public.paper_conversation_kind add value 'reviewers' after 'authors';
