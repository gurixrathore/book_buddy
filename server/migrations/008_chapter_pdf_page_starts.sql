-- Where each PDF page starts in a chapter's extracted_text, as a JSON list
-- of offsets: entry i is page start_pdf_page + i. Lets the app move between
-- the chapter text and the original PDF pages at the same spot.
-- An empty list means unknown (not a PDF). NULL means not looked for yet:
-- chapters imported before this migration are filled in from the stored
-- book file when the server starts.
ALTER TABLE virtual_chapters ADD COLUMN IF NOT EXISTS pdf_page_starts JSONB;
