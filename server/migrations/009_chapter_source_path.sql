-- For EPUBs, the file inside the book that each chapter's text comes from
-- (its path in the archive, e.g. OEBPS/Text/chapter-1.html), so the app
-- can open the original pages at the chapter being read.
-- NULL for other formats, and not yet looked for on EPUB chapters imported
-- before this migration: those are filled in from the stored book file
-- when the server starts ('' if no file matches).
ALTER TABLE virtual_chapters ADD COLUMN IF NOT EXISTS source_path TEXT;
