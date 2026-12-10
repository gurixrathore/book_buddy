-- Milestone 6: spoiler-safe summaries.
-- Record the exact text window a summary was built from, so stored
-- summaries can be reused for the same bookmark and flagged as stale once
-- the bookmark moves.
ALTER TABLE summaries ADD COLUMN IF NOT EXISTS min_char_offset INTEGER;
ALTER TABLE summaries ADD COLUMN IF NOT EXISTS chapter_index INTEGER;
ALTER TABLE summaries ADD COLUMN IF NOT EXISTS chapter_title TEXT;
ALTER TABLE summaries ADD COLUMN IF NOT EXISTS covered_chapter_count INTEGER;

CREATE INDEX IF NOT EXISTS idx_summaries_user_book_scope
  ON summaries (user_id, book_id, scope, created_at DESC);

-- Which model wrote a chapter's cached summary (for display/refresh).
ALTER TABLE virtual_chapters ADD COLUMN IF NOT EXISTS cached_summary_model TEXT;
