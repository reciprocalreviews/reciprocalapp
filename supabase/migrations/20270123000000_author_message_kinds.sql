-- A conversation with a paper's authors (#297). On its own, because Postgres can't use a new enum value
-- in the transaction that adds it.
alter type public.paper_conversation_kind add value 'authors' after 'editors';

alter type public.paper_message_side add value 'author';
