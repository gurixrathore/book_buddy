-- Pictures inside each chapter (PDF figures, EPUB images), as a JSON list of
-- {offset, anchor, source, width, height, alt}. offset is relative to the
-- chapter's extracted_text: the picture goes before the paragraph starting
-- there. source says where the picture comes from (a region of a PDF page
-- or a file inside the EPUB); it is rendered or read out on first request
-- and kept next to the book file. The text itself is unchanged.
-- NULL means not looked for yet: chapters imported before this migration
-- are filled in from the stored book file when the server starts.
ALTER TABLE virtual_chapters ADD COLUMN IF NOT EXISTS images JSONB;
