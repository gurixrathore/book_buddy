-- 001_initial_schema.sql
-- Multi-tenant & pgvector-ready PostgreSQL schema for Book Buddy.

CREATE EXTENSION IF NOT EXISTS "pgcrypto";
CREATE EXTENSION IF NOT EXISTS "vector";

-- 1. Tenants / Users & Per-User Settings
CREATE TABLE IF NOT EXISTS users (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  email TEXT UNIQUE,
  display_name TEXT NOT NULL,
  auth_provider TEXT NOT NULL DEFAULT 'local_owner',
  external_auth_sub TEXT UNIQUE,
  subscription_tier TEXT NOT NULL DEFAULT 'free'
    CHECK (subscription_tier IN ('owner', 'free', 'pro')),
  subscription_status TEXT NOT NULL DEFAULT 'active'
    CHECK (subscription_status IN ('active', 'trialing', 'past_due', 'canceled')),
  subscription_expires_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS user_settings (
  user_id UUID PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  preferred_ai_provider TEXT NOT NULL DEFAULT 'gemini',
  preferred_ai_model TEXT NOT NULL DEFAULT 'gemini-3.7-flash',
  encrypted_byok_api_key TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Seed deterministic local owner for zero-friction v1 personal mode
INSERT INTO users (
  id,
  display_name,
  auth_provider,
  subscription_tier,
  subscription_status
) VALUES (
  '00000000-0000-4000-8000-000000000001',
  'Personal Reader',
  'local_owner',
  'owner',
  'active'
) ON CONFLICT (id) DO NOTHING;

INSERT INTO user_settings (user_id)
VALUES ('00000000-0000-4000-8000-000000000001')
ON CONFLICT (user_id) DO NOTHING;

-- 2. Bookshelf
CREATE TABLE IF NOT EXISTS books (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  google_books_id TEXT,
  isbn_13 TEXT,
  isbn_10 TEXT,
  title TEXT NOT NULL,
  subtitle TEXT,
  authors JSONB NOT NULL DEFAULT '[]'::jsonb,
  description TEXT,
  cover_url TEXT,
  cached_cover_path TEXT,
  total_pages INTEGER CHECK (total_pages IS NULL OR total_pages > 0),
  medium TEXT NOT NULL DEFAULT 'physical'
    CHECK (medium IN ('physical', 'ebook')),
  status TEXT NOT NULL DEFAULT 'to_read'
    CHECK (status IN ('to_read', 'reading', 'paused', 'finished')),
  last_read_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  deleted_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_books_user_shelf
  ON books (user_id, status, last_read_at DESC NULLS LAST)
  WHERE deleted_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_books_user_isbn13
  ON books (user_id, isbn_13)
  WHERE deleted_at IS NULL AND isbn_13 IS NOT NULL;

-- 3. Bookmarks (preserves full history; partial unique index guarantees at most 1 current bookmark per book)
CREATE TABLE IF NOT EXISTS bookmarks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  book_id UUID NOT NULL REFERENCES books(id) ON DELETE CASCADE,
  page_number INTEGER NOT NULL CHECK (page_number >= 0),
  progress_fraction DOUBLE PRECISION CHECK (
    progress_fraction IS NULL OR (progress_fraction >= 0.0 AND progress_fraction <= 1.0)
  ),
  chapter_index INTEGER,
  anchor_snippet TEXT,
  resolved_char_offset INTEGER CHECK (resolved_char_offset IS NULL OR resolved_char_offset >= 0),
  resolution_method TEXT CHECK (
    resolution_method IS NULL OR resolution_method IN ('snippet', 'pdf_page', 'chapter', 'proportional')
  ),
  note TEXT,
  is_current BOOLEAN NOT NULL DEFAULT TRUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  deleted_at TIMESTAMPTZ
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_bookmarks_one_current_per_book
  ON bookmarks (user_id, book_id)
  WHERE is_current = TRUE AND deleted_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_bookmarks_book_history
  ON bookmarks (user_id, book_id, created_at DESC)
  WHERE deleted_at IS NULL;

-- 4. Virtual Copies & Parsed Virtual Chapters
CREATE TABLE IF NOT EXISTS virtual_copies (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  book_id UUID NOT NULL UNIQUE REFERENCES books(id) ON DELETE CASCADE,
  source_type TEXT NOT NULL CHECK (source_type IN ('local_upload', 'url', 'gutenberg')),
  format TEXT NOT NULL CHECK (format IN ('epub', 'pdf', 'txt', 'html')),
  origin_uri TEXT,
  stored_file_path TEXT,
  total_char_length INTEGER,
  total_words INTEGER,
  pdf_page_offset INTEGER NOT NULL DEFAULT 0,
  parse_status TEXT NOT NULL DEFAULT 'pending'
    CHECK (parse_status IN ('pending', 'ready', 'failed')),
  parse_error TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS virtual_chapters (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  virtual_copy_id UUID NOT NULL REFERENCES virtual_copies(id) ON DELETE CASCADE,
  chapter_index INTEGER NOT NULL,
  title TEXT NOT NULL,
  start_char_offset INTEGER NOT NULL,
  end_char_offset INTEGER NOT NULL,
  word_count INTEGER NOT NULL DEFAULT 0,
  start_pdf_page INTEGER,
  end_pdf_page INTEGER,
  extracted_text TEXT NOT NULL,
  cached_full_summary TEXT,
  UNIQUE (virtual_copy_id, chapter_index)
);

CREATE INDEX IF NOT EXISTS idx_virtual_chapters_copy_offsets
  ON virtual_chapters (user_id, virtual_copy_id, start_char_offset);

-- 5. Annotations (Line Highlights, Layered Notes & Manual Notes)
CREATE TABLE IF NOT EXISTS annotations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  book_id UUID NOT NULL REFERENCES books(id) ON DELETE CASCADE,
  parent_annotation_id UUID REFERENCES annotations(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('highlight', 'note')),
  highlighted_text TEXT,
  note_text TEXT,
  color TEXT CHECK (color IS NULL OR color IN ('amber', 'sage', 'sky', 'rose')),
  page_number INTEGER,
  chapter_index INTEGER,
  chapter_label TEXT,
  start_char_offset INTEGER,
  end_char_offset INTEGER,
  tags JSONB NOT NULL DEFAULT '[]'::jsonb,
  search_tsv TSVECTOR GENERATED ALWAYS AS (
    to_tsvector(
      'english',
      COALESCE(highlighted_text, '') || ' ' || COALESCE(note_text, '')
    )
  ) STORED,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  deleted_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_annotations_user_book
  ON annotations (user_id, book_id, created_at DESC)
  WHERE deleted_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_annotations_tags_gin
  ON annotations USING GIN (tags)
  WHERE deleted_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_annotations_search_gin
  ON annotations USING GIN (search_tsv)
  WHERE deleted_at IS NULL;

-- 6. Cross-Book & External Reference Links
CREATE TABLE IF NOT EXISTS reference_links (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  source_book_id UUID NOT NULL REFERENCES books(id) ON DELETE CASCADE,
  source_annotation_id UUID REFERENCES annotations(id) ON DELETE CASCADE,
  ref_type TEXT NOT NULL CHECK (ref_type IN ('shelf_book', 'external_book', 'external_source')),
  relation_label TEXT CHECK (
    relation_label IS NULL OR relation_label IN ('related', 'cites', 'supports', 'contrasts', 'background')
  ),
  target_book_id UUID REFERENCES books(id) ON DELETE SET NULL,
  target_annotation_id UUID REFERENCES annotations(id) ON DELETE SET NULL,
  target_page_number INTEGER,
  citation_locator TEXT,
  external_title TEXT,
  external_authors TEXT,
  external_isbn TEXT,
  external_google_books_id TEXT,
  external_url TEXT,
  note TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  deleted_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_reference_links_source
  ON reference_links (user_id, source_book_id, source_annotation_id)
  WHERE deleted_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_reference_links_backlinks
  ON reference_links (user_id, target_book_id)
  WHERE deleted_at IS NULL AND target_book_id IS NOT NULL;

-- 7. Spoiler-Safe Summaries, Trivia Sessions & AI Metering Seam
CREATE TABLE IF NOT EXISTS summaries (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  book_id UUID NOT NULL REFERENCES books(id) ON DELETE CASCADE,
  bookmark_id UUID REFERENCES bookmarks(id) ON DELETE SET NULL,
  scope TEXT NOT NULL CHECK (scope IN ('current_chapter', 'up_to_bookmark', 'session_delta')),
  max_char_offset INTEGER,
  content_markdown TEXT NOT NULL,
  model_id TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_summaries_user_book
  ON summaries (user_id, book_id, created_at DESC);

CREATE TABLE IF NOT EXISTS trivia_sessions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  book_id UUID NOT NULL REFERENCES books(id) ON DELETE CASCADE,
  bookmark_id UUID REFERENCES bookmarks(id) ON DELETE SET NULL,
  mode TEXT NOT NULL CHECK (mode IN ('pre_shelf', 'pre_resume')),
  start_char_offset INTEGER,
  end_char_offset INTEGER,
  total_questions INTEGER NOT NULL,
  correct_count INTEGER NOT NULL DEFAULT 0,
  completed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_trivia_sessions_user_book
  ON trivia_sessions (user_id, book_id, created_at DESC);

CREATE TABLE IF NOT EXISTS trivia_questions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  session_id UUID NOT NULL REFERENCES trivia_sessions(id) ON DELETE CASCADE,
  question_order INTEGER NOT NULL,
  question_text TEXT NOT NULL,
  options JSONB NOT NULL,
  correct_option_index INTEGER NOT NULL,
  selected_option_index INTEGER,
  explanation TEXT,
  chapter_label TEXT,
  UNIQUE (session_id, question_order)
);

CREATE TABLE IF NOT EXISTS ai_usage_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  feature TEXT NOT NULL CHECK (feature IN ('summary', 'trivia', 'embedding')),
  provider_id TEXT NOT NULL,
  model_id TEXT NOT NULL,
  prompt_tokens INTEGER,
  completion_tokens INTEGER,
  used_byok BOOLEAN NOT NULL DEFAULT FALSE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_ai_usage_user_created
  ON ai_usage_events (user_id, created_at DESC);
