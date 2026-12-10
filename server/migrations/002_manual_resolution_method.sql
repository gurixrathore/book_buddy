-- Allow bookmarks whose virtual-copy position was adjusted by hand
-- (Earlier/Later nudges) to be labelled 'manual' instead of 'snippet'.
ALTER TABLE bookmarks DROP CONSTRAINT IF EXISTS bookmarks_resolution_method_check;
ALTER TABLE bookmarks ADD CONSTRAINT bookmarks_resolution_method_check CHECK (
  resolution_method IS NULL
  OR resolution_method IN ('snippet', 'pdf_page', 'chapter', 'proportional', 'manual')
);
