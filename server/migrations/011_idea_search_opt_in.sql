-- Search the shelf by idea is opt-in: a reader's books, ebook text and
-- notes are only sent to the embedding model once they have searched by
-- idea. NULL means they never have, so changes to their shelf don't start
-- background indexing.
ALTER TABLE user_settings ADD COLUMN IF NOT EXISTS idea_search_started_at TIMESTAMPTZ;

-- Readers who already searched by idea (their shelf has an index) stay
-- opted in.
UPDATE user_settings s
SET idea_search_started_at = NOW()
WHERE idea_search_started_at IS NULL
  AND EXISTS (
    SELECT 1 FROM knowledge_index_state k WHERE k.user_id = s.user_id
  );
