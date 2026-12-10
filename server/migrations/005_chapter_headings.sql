-- Section headings inside each chapter (e.g. "Who Should Read this Book?"),
-- as a JSON list of {title, level, start, end} with offsets relative to the
-- chapter's extracted_text. The text itself is unchanged, so highlights,
-- bookmarks and summaries keep their character offsets.
-- NULL means not looked for yet: chapters imported before this migration
-- are filled in from the stored book file when the server starts.
ALTER TABLE virtual_chapters ADD COLUMN IF NOT EXISTS headings JSONB;
