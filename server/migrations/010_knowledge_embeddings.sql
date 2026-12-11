-- Search the shelf by idea (SPEC 7.1).
-- One row per searchable piece of a book: its synopsis, a ~400-word chunk
-- of its virtual copy, or one of the reader's highlights/notes. Rows are
-- written as soon as a book changes, so keyword search works straight away;
-- `embedding` is filled in afterwards by the embedding model and is NULL
-- until then (or when the text changed since it was embedded).
CREATE TABLE IF NOT EXISTS knowledge_embeddings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  book_id UUID NOT NULL REFERENCES books(id) ON DELETE CASCADE,
  source_type TEXT NOT NULL
    CHECK (source_type IN ('book_synopsis', 'virtual_chunk', 'annotation', 'chapter_summary')),
  -- Stable key of the piece within its book and source type: '' for the
  -- synopsis, '<chapter>:<start offset>' for chunks, the annotation id for
  -- annotations. Lets an unchanged piece keep its embedding.
  source_key TEXT NOT NULL,
  source_id UUID,
  chapter_index INTEGER,
  chapter_title TEXT,
  page_number INTEGER,
  -- Book-wide offsets into the virtual copy text, when the piece has them.
  start_char_offset INTEGER,
  end_char_offset INTEGER,
  content TEXT NOT NULL,
  content_hash TEXT NOT NULL,
  embedding vector(768),
  embedding_model TEXT,
  search_tsv TSVECTOR GENERATED ALWAYS AS (to_tsvector('english', content)) STORED,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (user_id, book_id, source_type, source_key)
);

CREATE INDEX IF NOT EXISTS idx_knowledge_embeddings_vector
  ON knowledge_embeddings USING hnsw (embedding vector_cosine_ops);

CREATE INDEX IF NOT EXISTS idx_knowledge_embeddings_tsv
  ON knowledge_embeddings USING GIN (search_tsv);

CREATE INDEX IF NOT EXISTS idx_knowledge_embeddings_pending
  ON knowledge_embeddings (user_id, created_at)
  WHERE embedding IS NULL;

-- What each book's index rows were built from, per source type, so the
-- index is only rebuilt for books whose text, details or notes changed.
CREATE TABLE IF NOT EXISTS knowledge_index_state (
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  book_id UUID NOT NULL REFERENCES books(id) ON DELETE CASCADE,
  source_type TEXT NOT NULL,
  signature TEXT NOT NULL,
  indexed_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (user_id, book_id, source_type)
);
