-- Spoiler-free glossary: "Who is this again?" answers built only from the
-- text before the reader's bookmark, kept per term and bookmark position so
-- a repeat lookup doesn't ask the model again.
CREATE TABLE IF NOT EXISTS glossary_entries (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  book_id UUID NOT NULL REFERENCES books(id) ON DELETE CASCADE,
  term TEXT NOT NULL,
  term_key TEXT NOT NULL,
  max_char_offset INTEGER NOT NULL,
  mention_count INTEGER NOT NULL,
  first_char_offset INTEGER,
  first_chapter_index INTEGER,
  first_chapter_title TEXT,
  content_markdown TEXT NOT NULL,
  model_id TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_glossary_entries_lookup
  ON glossary_entries (user_id, book_id, term_key, created_at DESC);

ALTER TABLE ai_usage_events DROP CONSTRAINT IF EXISTS ai_usage_events_feature_check;
ALTER TABLE ai_usage_events ADD CONSTRAINT ai_usage_events_feature_check
  CHECK (feature IN ('summary', 'trivia', 'embedding', 'idea_search', 'glossary'));
