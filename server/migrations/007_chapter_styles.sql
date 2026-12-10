-- Bold, italic, underlined and code text inside each chapter, as a JSON list
-- of {k, s, e}: k is the kind (b, i, u or c) and s/e are offsets into the
-- chapter's extracted_text. The text itself is unchanged.
-- NULL means not looked for yet: chapters imported before this migration
-- are filled in from the stored book file when the server starts.
ALTER TABLE virtual_chapters ADD COLUMN IF NOT EXISTS styles JSONB;
