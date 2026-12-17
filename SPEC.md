# Book Buddy — Product & Technical Specification (`SPEC.md`)

## 1. Overview & Vision
**Book Buddy** is a cross-platform Flutter reading companion for **Android, iOS, and macOS** backed by a **thin Dart API server** and **PostgreSQL** (`pgvector`-ready), designed for avid readers of both **physical books** and **ebooks**.

Unlike traditional reading trackers that only log page counts, Book Buddy optionally pairs any book on your shelf with a **freely available virtual copy** (`.epub`, `.pdf`, `.txt`, `.html` — uploaded from a local file or fetched from an online public-domain link). By anchoring your reading progress to the book's actual text—while strictly preventing spoilers beyond your bookmark—Book Buddy unlocks active-reading superpowers:
- **Spoiler-safe summaries** (single chapter, chapter-by-chapter up to your bookmark, or "story so far" up to your exact stopping point).
- **Rich annotations, line highlights, manual notes, and connected references** (highlight specific lines in virtual or physical copies, layer additional commentary and standalone notes, and link passages to other books on your shelf, external books, or web/academic sources with bi-directional backlinks).
- **Cool-Down Trivia** before shelving a book to reinforce what you just read (encoding & active recall).
- **Warm-Up Trivia** before resuming a book to measure retention and refresh your memory before diving back in.
- **Vector-Ready, Multi-Tenant Postgres Foundation:** Built on PostgreSQL (`pgvector/pgvector`) with tenant-scoped schemas (`user_id` isolation, auth middleware seams, and per-user AI/storage scoping) from day one—keeping personal use effortless today, powering **idea-based semantic search** across the shelf (Milestone 9), and enabling a future **paid multi-user SaaS subscription model** without database rewrites.

---

## 2. Target Platforms & Architecture Principles
- **Client Platforms (v1):** Flutter app targeting **Android**, **iOS**, and **macOS Desktop**.
- **Multi-Tenant-Ready Thin Backend API + PostgreSQL (`pgvector`-ready):**
  - **Tenant Isolation by Design (Zero-Friction Personal Mode in v1):** Every user-owned table, query, file storage path (`storage/users/<user_id>/...`), and AI setting is strictly scoped to a `user_id` (`users` table). In v1 personal mode, a lightweight `LocalOwnerAuthMiddleware` automatically resolves requests to a seeded default owner account (no login screen needed), while cleanly isolating the `TenantContext` seam so JWT authentication (e.g., Firebase Auth / OIDC), PostgreSQL Row-Level Security (RLS), and subscription paywalls can be switched on later with zero route or SQL refactoring.
  - **Database:** PostgreSQL 17 (`pgvector/pgvector:pg17` via `docker-compose.yml` for local development, portable to managed cloud Postgres such as Cloud SQL, Supabase, or Neon). Uses native `UUID`, `JSONB`, `TIMESTAMPTZ`, tenant-prefixed composite indexes, full-text search indexes, and pre-enables the `vector` extension.
  - **Thin Backend (`server/`):** A lightweight Dart HTTP/JSON service (`shelf` + `shelf_router` + `postgres`) sharing pure-Dart domain DTOs (`packages/shared`) with the Flutter app. Keeps database credentials, platform LLM keys, and tenant boundaries enforced server-side.
  - **Client Caching:** The Flutter client caches cover thumbnails and active view state locally (keyed by active server/account) for snappy UI transitions and configurable server base URL (`localhost`, Android emulator `10.0.2.2`, LAN IP, or deployed SaaS HTTPS endpoint).
- **Pluggable & Meter-Ready AI Architecture:** All LLM features sit behind an abstract `AiProvider` interface on the backend. AI configuration is stored per-user (`user_settings`) with a server-level fallback (`GEMINI_API_KEY`), supporting both personal/BYOK usage now and platform-managed subscription quotas later (recording token counts per generation). v1 ships with a **Gemini API** implementation (defaulting to `gemini-3.7-flash`, configurable to `gemini-3.5-flash-lite` or `gemini-3.1-pro-preview`). Embeddings for searching the shelf by idea go through a matching `EmbeddingProvider` interface (Gemini `gemini-embedding-2` by default; `gemini-embedding-001` also supported). Additional providers can be swapped or added cleanly.
- **Hard Spoiler Boundary:** The system never relies solely on prompt instructions ("don't spoil past page X") to avoid spoilers. Instead, the text engine **slices the virtual text strictly up to the reader's resolved bookmark position** in code before sending context to the `AiProvider`.

---

## 3. Core User Flows & Functional Requirements

### 3.1 Building the Bookshelf (Adding Books)
1. **Search by Title / Author / ISBN:**
   - Queries the **Google Books API** (`volumes?q=...`) with live debounced search.
   - Falls back to / enriches with **Open Library API** when Google Books omits page count, ISBN, or high-resolution cover art.
   - Displays search results with cover thumbnail, title, author(s), publication year, page count, and edition selector.
2. **Scan ISBN Barcode:**
   - **Android & iOS:** Live camera viewfinder (`mobile_scanner`) detecting EAN-13 / ISBN-13 (`978`/`979`) and ISBN-10 barcodes, with haptic feedback and instant book lookup (`volumes?q=isbn:<code>`).
   - **macOS Desktop:** Camera barcode scanning when available, paired with fast keyboard/scanner ISBN input.
3. **Manual Entry / Metadata Edit:**
   - Users can manually add a book or edit retrieved metadata (especially **Total Page Count**, so physical edition pagination matches the copy in hand, and custom cover URL/upload).
4. **Cover Caching:**
   - Cover artwork is cached by the backend and Flutter image cache so the bookshelf loads instantaneously.

### 3.2 Visual Bookshelf Experience
- **Cover-First Grid UI:** Displays books as tactile cover cards with:
  - Visual progress indicator (progress bar or ribbon badge showing `%` or `p. X / Y`).
  - Format badge (*Physical* vs *Ebook*) and a *Virtual Copy Linked* indicator icon.
- **Shelves & Filtering:**
  - Tabs/filters for **Currently Reading**, **On Shelf (To Read / Paused)**, and **Finished**, plus title/author search and sort by *Recently Read*, *Title*, or *Progress*.
- **Tap Cover to Open:** Tapping any book cover navigates directly to that book's **Reading Hub**.

### 3.3 Resuming a Book ("Where Did I Leave Off?")
When opening a book from the shelf, the **Reading Hub** highlights:
1. **Last Bookmark Banner:**
   - Clearly announces: **"You last left off on Page 142"** (plus chapter title if known, `%` complete, time elapsed since last session, and any personal bookmark note).
2. **Pre-Resume Actions (when a virtual copy is linked & prior progress exists):**
   - **Warm-Up Trivia ("Test Retention"):** Launches a quick 3–5 question quiz covering material up to the saved bookmark to assess what was retained since the last session.
   - **Recap So Far:** View or generate a summary of either the current chapter up to the bookmark, or all chapters up to the bookmark.
3. **Start / Resume Session:**
   - Marks an active reading session (tracking start page & optional reading duration) or lets the reader jump straight to **Update Bookmark / Put Back on Shelf**.

### 3.4 Saving Progress & Putting a Book Back on the Shelf
When finishing a reading session ("Put Back on Shelf" / "Save Bookmark"):
1. **Progress Input:**
   - Enter current **Page Number** (validated against total pages; option to mark book as *Finished* if at the end).
   - **Virtual Position Anchor (if virtual copy is linked):**
     - Shows the inferred chapter based on page ratio, allowing a 1-tap override from the book's parsed Table of Contents.
     - Optional **"Last phrase read" (Anchor Snippet)** input (4–10 words from the stopping point on the physical page): instantly fuzzy-matches against the virtual book text in Postgres/backend to pinpoint the *exact paragraph* where the reader stopped.
   - Optional **Bookmark Note / Quote** field.
2. **Pre-Shelf Retention Prompt ("Cool-Down Trivia"):**
   - If a virtual copy is linked and the bookmark advanced by at least a minimum threshold (e.g., ≥ 3 pages or ~500 words), prompts the user: *"Quick 3-question check before shelving?"* (with a 1-tap *"Skip & Shelve"* button so saving a bookmark is never high-friction).

### 3.5 Virtual Copy Linking & Ingestion
For any book on the shelf, the user can attach (or replace/remove) a **Virtual Copy** from freely available sources:
1. **Supported Sources:**
   - **Auto-Discover Free Ebooks:** One-tap lookup against **Gutendex (Project Gutenberg API)** and **Open Library / Standard Ebooks** matching title + author for public-domain works.
   - **Direct Online URL:** User pastes an `https://` URL pointing to a freely available `.epub`, `.pdf`, `.txt`, or `.html` document. The backend downloads, stores, and parses the document.
   - **Local File Upload:** Native file picker (`file_picker`) on Android, iOS, and macOS uploads `.epub`, `.pdf`, `.txt`, or `.html` to the backend storage & parser.
2. **Supported Formats & Parsing Pipeline:**
   - **EPUB (`.epub`):** Parses OPF spine + NCX/Navigation Table of Contents; strips XHTML markup into clean chapter-by-chapter plain text while recording character offsets.
   - **PDF (`.pdf`):** Extracts per-page plain text; reads PDF outline/bookmarks for chapters (falling back to heading detection). Supports an optional **Page Offset Calibration** (e.g., `PDF Page = Physical Page + 14` to account for front matter).
   - **Plain Text / HTML (`.txt`, `.html`):** Strips Project Gutenberg header/footer boilerplate if present, extracts `<title>`/`<h1>`–`<h3>` or regex chapter headings (`CHAPTER I`, `Chapter 1`, `Part II`, etc.), and segments into chapters/sections.
3. **Normalized `virtual_chapters` Storage in Postgres:**
   - Regardless of source format, parsing persists ordered `virtual_chapters` rows in PostgreSQL with `start_char_offset`, `end_char_offset`, `word_count`, `extracted_text`, and (for PDFs) `start_pdf_page` / `end_pdf_page`.

### 3.6 Physical-to-Virtual Bookmark Alignment (Spoiler-Safe Slicing)
Because a 420-page paperback and a reflowable Project Gutenberg EPUB don't share native page numbers, Book Buddy resolves a `Bookmark` to a virtual `resolved_char_offset` using a 3-tier priority ladder:
1. **Tier 1 — Exact Anchor Snippet Match (Highest Precision):** Fuzzy substring search over normalized whitespace/punctuation near the expected book region locates the exact stopping sentence/paragraph.
2. **Tier 2 — PDF Calibrated Page / Explicit Chapter + Intra-Chapter Progress:** Uses calibrated PDF page text, or user-confirmed chapter boundary (`end of Chapter 5` / `% through Chapter 6`).
3. **Tier 3 — Proportional Page Ratio Fallback:** Maps `currentPage / totalPages` across body-text character length and displays the last ~12 words at that boundary (tap-to-peek) so the user can confirm or nudge the boundary.

### 3.7 Annotations, Line Highlights, Manual Notes & Reference Links
Readers can build a connected commonplace notebook inside every book—whether reading a physical edition, a linked virtual copy, or both:

1. **Highlighting Specific Lines (`highlight`):**
   - **Direct Virtual Text Highlighting:** When a virtual copy is linked, readers can open any chapter in a lightweight, spoiler-guarded **Chapter Text Viewer** (defaulting to text up to the current bookmark, with an explicit override to browse ahead) and drag-select specific lines or passages to highlight them with color swatches (*Amber*, *Sage*, *Sky*, *Rose*). Stores exact `chapter_index`, `start_char_offset`, `end_char_offset`, and `highlighted_text`.
   - **Physical Book Line Highlighting & Auto-Anchoring:** Readers of physical books can type or paste a quoted line/passage along with `page_number` (and optional `chapter_label`). Whenever a virtual copy is linked (either immediately or added weeks later), the fuzzy snippet matcher automatically resolves the quote's `chapter_index` and character offsets so physical highlights appear inline inside the virtual text too.
2. **Additional Annotations & Manual Notes (`note`):**
   - **Layered Commentary on Highlights:** Any highlighted line can carry an immediate margin note *plus* additional follow-up annotations (`parent_annotation_id`) added in later sessions as the reader's perspective evolves.
   - **Standalone Manual Notes:** Readers can add freeform manual notes (Markdown supported) anchored to a specific `page_number`, a `chapter`, or the book as a whole—without needing a highlighted quote.
   - **Tags, Filtering & Global Keyword Search:** Annotations support user tags (e.g., `#key-idea`, `#quote`, `#character`, `#question`), color filtering, and PostgreSQL full-text keyword search (`tsvector`) both within a book's **Notebook** tab and across the entire Bookshelf.
3. **Reference Links to Other Books & External Sources ("Connected Reading"):**
   - Any line highlight, manual note, or book can attach one or more structured **Reference Links**:
     - **Shelf Book Cross-Reference (Bi-Directional):** Link to another book already on your Bookshelf—optionally pinpointing a target `page_number`, `chapter`, or even a specific **target highlight/note** in that other book. Automatically renders **Backlinks** on the referenced book/annotation (e.g., *"Referenced from Dune, p. 142"*).
     - **External Book Citation:** Search Google Books / Open Library inline to link a book not yet in your library (capturing title, author, ISBN, cover, and cited page/note). Includes a 1-tap **"Add to Bookshelf"** action so cited books in non-fiction footnotes can seamlessly grow your reading list—automatically upgrading the link to a Shelf Book Cross-Reference once added.
     - **External Source / Web Link:** Attach external URLs (articles, essays, Wikipedia pages, academic papers/DOIs, videos/podcasts) or formatted bibliographic citations with a title, optional relationship badge (*Cites*, *Supports*, *Contrasts*, *Background*, *Related*), and context note.
   - **Spoiler Safety on Annotations:** If a reader creates or imports notes ahead of their current bookmark (e.g., on a re-read), spoiler-sensitive AI flows filter annotations to `page_number <= currentBookmark.pageNumber` and `end_char_offset <= currentBookmark.resolvedCharOffset`.

### 3.8 Advanced Feature: Summaries
Available whenever a virtual copy is linked and progress > 0:
1. **Current Chapter Summary:**
   - If bookmark is at a chapter boundary: summarizes that chapter.
   - If bookmark is mid-chapter: summarizes the current chapter *strictly up to the bookmark offset*.
2. **All Chapters Up to Bookmark ("Rollup Summary"):**
   - Generates (and caches in Postgres) individual concise summaries for each completed chapter `1..N-1`, plus any partial summary for chapter `N` up to the bookmark, and synthesizes an overarching **"Story / Key Ideas So Far"** recap (including a spoiler-safe list of characters or key concepts encountered *so far*, plus an optional callout of passages the reader personally highlighted up to that point).
3. **Session Delta Summary ("What I Read Last Time"):**
   - Summarizes only the slice between `previousBookmark` and `currentBookmark`.

### 3.9 Advanced Feature: Retention Trivia
1. **Pre-Shelf Trivia ("Cool-Down" — Encoding Mode):**
   - **Source Slice:** Text between the *previous bookmark* and the *newly saved bookmark* (falling back to the last ~2,500 words up to the new bookmark if this is the first bookmark), optionally weighting lines/notes the reader highlighted during that session.
   - **Goal:** Reinforce immediate comprehension and memory encoding right after reading.
2. **Pre-Resume Trivia ("Warm-Up" — Retrieval & Retention Assessment Mode):**
   - **Source Slice:** Completed chapters and text *up to the current bookmark* (incorporating cached chapter summaries, reader highlights/notes up to the bookmark, and targeted passages—optionally revisiting concepts from earlier missed questions).
   - **Goal:** Measure how much the reader retained while away from the book and prime context before resuming.
3. **Quiz Format & Feedback:**
   - Default 3–5 multiple-choice questions (4 options each) per quiz.
   - Structured JSON response from `AiProvider`: question prompt, 4 choices, correct index, brief text-grounded explanation, and chapter reference.
   - Immediate per-question feedback + end-of-quiz **Retention Score** (`e.g., 4/5 — 80%`) persisted in history so readers can view retention trends per book.

### 3.10 Search the Shelf by Idea
> *"I remember reading an interesting idea about urban feedback loops or survivorship bias, and I want to find it on my shelf—even if I don't remember the exact words or which book it was in."*
1. **Idea Mode on the Shelf:** A lightbulb button in the shelf search field switches it from filtering by title/author/ISBN to describing an idea. Searches run when the reader presses Enter (each one asks the embedding model), with example ideas to start from.
2. **What Is Searched:** Each book's title, authors and description; ~400-word overlapping passages of its linked virtual copy (leaving out title, contents, copyright and dedication pages, acknowledgments, author bios, reference lists and indexes, which match almost anything); and the reader's own highlights and notes.
3. **Results:** Books ranked by how well they match—after a fast model checks the top candidates against the idea and drops the ones that are only loosely similar (if that check can't run, the results are shown unchecked)— each with up to 3 matching passages, notes or descriptions (query words in bold). Tapping a passage opens that chapter at the passage; tapping a note opens the Notebook; tapping the book opens it on the shelf.
4. **Spoiler Safety:** By default a passage only counts if it ends before the book's current bookmark (finished books count as read). Strong matches past the bookmark are only counted (*"3 strong matches are past your bookmarks"*); their text is never sent to the app unless the reader taps **Show them** and confirms. Each new search starts spoiler-safe again. Descriptions and the reader's own notes are always searched.
5. **Indexing & Fallbacks:** The reader's first idea search opts the shelf in; from then on it is indexed in the background (see §6 and §7.1) and the results show progress while it runs, then search again when it finishes. Without an API key, or while the model is unavailable, results match the reader's words only, with a note saying so.

### 3.11 Who Is This Again? (Spoiler-Free Glossary)
> *"Who was Orla again? I don't want to flip back, and searching online would spoil the ending."*
1. **Asking:** Select a name or idea (up to 80 characters) in the chapter text, the PDF pages or the EPUB pages and choose **Who is this?**, or open **Who is this again?** on the book's page and type it.
2. **Spoiler Safety:** The answer is built only from the text before the current bookmark (the same cut-off as summaries). The server finds where the term comes up there (whole words, any case; a name of several words with no mentions falls back to its surname) and sends the model only short passages around those mentions — the first few, the latest few and some in between — plus the reader's own notes that mention it. A term that doesn't come up before the bookmark is answered with *"doesn't come up before your bookmark"* without asking the model.
3. **Answer:** A short Markdown answer (who or what it is, then what has happened with it so far), how often it comes up and the chapter it first appears in.
4. **Reuse:** Answers are kept per term and bookmark position, so asking again costs nothing. Earlier lookups are listed in the sheet and on the book's page; once the bookmark moves on they are marked and can be asked again with the newer text.

---

## 4. PostgreSQL Data Model (Multi-Tenant & `pgvector`-Ready)

Initial migrations run `CREATE EXTENSION IF NOT EXISTS "pgcrypto";` and `CREATE EXTENSION IF NOT EXISTS "vector";`.

### Multi-Tenancy Design Rules
1. **Mandatory Tenant Key (`user_id`):** Every user-owned table carries `user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE`, and all primary query indexes lead with `user_id` (e.g., `(user_id, status, last_read_at DESC)`).
2. **Tenant-Scoped Uniqueness & Cross-Links:** Deduplication checks (such as ISBN lookup on a user's shelf) and cross-book `reference_links` are strictly scoped within the same `user_id` so one user can never observe or link to another user's rows.
3. **RLS-Compatible Repositories:** Every repository method requires a `TenantContext` (`userId`), and transactions can set `SET LOCAL app.current_user_id = '<uuid>'` so PostgreSQL **Row-Level Security (RLS)** policies can be enabled seamlessly when opening the service to external subscribers.
4. **Tenant-Namespaced Object Storage:** Uploaded virtual copies and cached user covers live under `storage/users/<user_id>/books/<book_id>/...` (portable directly to S3 / Google Cloud Storage object prefixes).
5. **Seeded Personal Owner in v1:** Migration `001` seeds a deterministic local owner row in `users` (`subscription_tier = 'owner'`), used automatically by `LocalOwnerAuthMiddleware` until multi-user auth is enabled.

### `users` & `user_settings` (Tenant & Subscription Foundation)
- **`users`:**
  - `id UUID PRIMARY KEY DEFAULT gen_random_uuid()`
  - `email TEXT UNIQUE` (nullable for seeded local owner)
  - `display_name TEXT NOT NULL`
  - `auth_provider TEXT NOT NULL` (`local_owner` \| `firebase` \| `oidc` \| `email`)
  - `external_auth_sub TEXT UNIQUE` (maps to JWT `sub` claim when multi-user auth is added)
  - `subscription_tier TEXT NOT NULL DEFAULT 'free'` (`owner` \| `free` \| `pro`)
  - `subscription_status TEXT NOT NULL DEFAULT 'active'` (`active` \| `trialing` \| `past_due` \| `canceled`)
  - `subscription_expires_at TIMESTAMPTZ`
  - `created_at TIMESTAMPTZ`, `updated_at TIMESTAMPTZ`
- **`user_settings`:**
  - `user_id UUID PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE`
  - `preferred_ai_provider TEXT DEFAULT 'gemini'`
  - `preferred_ai_model TEXT DEFAULT 'gemini-3.7-flash'`
  - `encrypted_byok_api_key TEXT` (nullable; keeps per-user BYOK keys isolated from platform subscription keys)
  - `updated_at TIMESTAMPTZ`

### `books`
| Column | Postgres Type | Notes |
|---|---|---|
| `id` | `UUID PRIMARY KEY` | `DEFAULT gen_random_uuid()` |
| `user_id` | `UUID NOT NULL` | `REFERENCES users(id) ON DELETE CASCADE` (tenant key) |
| `google_books_id` | `TEXT` | Nullable external reference |
| `isbn_13` / `isbn_10` | `TEXT` | Composite index `(user_id, isbn_13)` for per-tenant deduplication |
| `title` | `TEXT NOT NULL` | Book title |
| `subtitle` | `TEXT` | Optional subtitle |
| `authors` | `JSONB NOT NULL` | JSON array of author names (`'[]'::jsonb`) |
| `description` | `TEXT` | Synopsis |
| `cover_url` | `TEXT` | Remote cover URL |
| `cached_cover_path` | `TEXT` | Server-cached cover file path |
| `total_pages` | `INTEGER` | Editable to match reader's edition |
| `medium` | `TEXT NOT NULL` | `physical` \| `ebook` |
| `status` | `TEXT NOT NULL` | `to_read` \| `reading` \| `paused` \| `finished` |
| `last_read_at` | `TIMESTAMPTZ` | Composite index `(user_id, status, last_read_at DESC)` |
| `created_at` / `updated_at` / `deleted_at` | `TIMESTAMPTZ` | Audit & soft-delete timestamps |

### `bookmarks`
| Column | Postgres Type | Notes |
|---|---|---|
| `id` | `UUID PRIMARY KEY` | `DEFAULT gen_random_uuid()` |
| `user_id` | `UUID NOT NULL` | `REFERENCES users(id) ON DELETE CASCADE` |
| `book_id` | `UUID NOT NULL` | `REFERENCES books(id) ON DELETE CASCADE` |
| `page_number` | `INTEGER NOT NULL` | Page where reader stopped |
| `progress_fraction` | `DOUBLE PRECISION` | `0.0` – `1.0` |
| `chapter_index` | `INTEGER` | Optional/confirmed chapter index in virtual copy |
| `anchor_snippet` | `TEXT` | Optional short phrase for exact text matching |
| `resolved_char_offset` | `INTEGER` | Computed spoiler-safe cutoff in `virtual_copies` |
| `resolution_method` | `TEXT` | `snippet` \| `pdf_page` \| `chapter` \| `proportional` |
| `note` | `TEXT` | Optional reader note or quote |
| `is_current` | `BOOLEAN NOT NULL` | Partial unique index `WHERE is_current = true AND deleted_at IS NULL` per `(user_id, book_id)` |
| `created_at` / `updated_at` / `deleted_at` | `TIMESTAMPTZ` | Audit & soft-delete timestamps |

### `virtual_copies` & `virtual_chapters`
- **`virtual_copies`:** `id UUID PK`, `user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE`, `book_id UUID UNIQUE REFERENCES books(id)`, `source_type TEXT` (`local_upload` \| `url` \| `gutenberg`), `format TEXT` (`epub` \| `pdf` \| `txt` \| `html`), `origin_uri TEXT`, `stored_file_path TEXT` (namespaced by `user_id`), `total_char_length INTEGER`, `total_words INTEGER`, `pdf_page_offset INTEGER DEFAULT 0`, `parse_status TEXT`, `created_at TIMESTAMPTZ`, `updated_at TIMESTAMPTZ`.
- **`virtual_chapters`:** `id UUID PK`, `user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE`, `virtual_copy_id UUID REFERENCES virtual_copies(id) ON DELETE CASCADE`, `chapter_index INTEGER`, `title TEXT`, `start_char_offset INTEGER`, `end_char_offset INTEGER`, `word_count INTEGER`, `start_pdf_page INTEGER`, `end_pdf_page INTEGER`, `extracted_text TEXT`, `cached_full_summary TEXT`.

### `annotations` (Line Highlights, Layered Annotations & Manual Notes)
| Column | Postgres Type | Notes |
|---|---|---|
| `id` | `UUID PRIMARY KEY` | `DEFAULT gen_random_uuid()` |
| `user_id` | `UUID NOT NULL` | `REFERENCES users(id) ON DELETE CASCADE` |
| `book_id` | `UUID NOT NULL` | `REFERENCES books(id) ON DELETE CASCADE` |
| `parent_annotation_id` | `UUID` | `REFERENCES annotations(id) ON DELETE CASCADE` (layered follow-up notes) |
| `kind` | `TEXT NOT NULL` | `highlight` \| `note` |
| `highlighted_text` | `TEXT` | Quoted/selected book lines (for `highlight`) |
| `note_text` | `TEXT` | Margin annotation or standalone manual note (Markdown) |
| `color` | `TEXT` | `amber` \| `sage` \| `sky` \| `rose` |
| `page_number` | `INTEGER` | Associated physical or ebook page |
| `chapter_index` | `INTEGER` | Associated `virtual_chapters.chapter_index` |
| `chapter_label` | `TEXT` | Freeform chapter label when no virtual copy is linked |
| `start_char_offset` / `end_char_offset` | `INTEGER` | Exact virtual character span (selected directly or fuzzy-anchored) |
| `tags` | `JSONB NOT NULL` | JSON array of user tags (`'[]'::jsonb`), GIN-indexed |
| `search_tsv` | `TSVECTOR` | Generated full-text search column (`highlighted_text` + `note_text`), GIN-indexed |
| `created_at` / `updated_at` / `deleted_at` | `TIMESTAMPTZ` | Audit & soft-delete timestamps |

### `reference_links` (Cross-Book & External Source References)
| Column | Postgres Type | Notes |
|---|---|---|
| `id` | `UUID PRIMARY KEY` | `DEFAULT gen_random_uuid()` |
| `user_id` | `UUID NOT NULL` | `REFERENCES users(id) ON DELETE CASCADE` (enforces intra-tenant links only) |
| `source_book_id` | `UUID NOT NULL` | `REFERENCES books(id) ON DELETE CASCADE` |
| `source_annotation_id` | `UUID` | `REFERENCES annotations(id) ON DELETE CASCADE` (nullable for book-level links) |
| `ref_type` | `TEXT NOT NULL` | `shelf_book` \| `external_book` \| `external_source` |
| `relation_label` | `TEXT` | `related` \| `cites` \| `supports` \| `contrasts` \| `background` |
| `target_book_id` | `UUID` | Indexed `REFERENCES books(id) ON DELETE SET NULL` (powers bi-directional backlinks!) |
| `target_annotation_id` | `UUID` | Optional `REFERENCES annotations(id) ON DELETE SET NULL` |
| `target_page_number` | `INTEGER` | Specific cited page in target book |
| `citation_locator` | `TEXT` | Chapter/section or formatted bibliographic string |
| `external_title` | `TEXT` | Title of external book, article, paper, or web source |
| `external_authors` | `TEXT` | Author(s) of external book or source |
| `external_isbn` / `external_google_books_id` | `TEXT` | Enables 1-tap *"Add to Bookshelf"* promotion for cited books |
| `external_url` | `TEXT` | `https://` link to external article, DOI, Wikipedia, or source |
| `note` | `TEXT` | Reader's explanation of the connection |
| `created_at` / `updated_at` / `deleted_at` | `TIMESTAMPTZ` | Audit & soft-delete timestamps |

### `summaries`, `trivia_sessions`, `trivia_questions` & `ai_usage_events`
- **`summaries`:** `id UUID PK`, `user_id UUID NOT NULL REFERENCES users(id)`, `book_id UUID REFERENCES books(id)`, `bookmark_id UUID REFERENCES bookmarks(id)`, `scope TEXT` (`current_chapter` \| `up_to_bookmark` \| `session_delta`), `max_char_offset INTEGER`, `content_markdown TEXT`, `model_id TEXT`, `created_at TIMESTAMPTZ`.
- **`trivia_sessions`:** `id UUID PK`, `user_id UUID NOT NULL REFERENCES users(id)`, `book_id UUID REFERENCES books(id)`, `bookmark_id UUID REFERENCES bookmarks(id)`, `mode TEXT` (`pre_shelf` \| `pre_resume`), `start_char_offset INTEGER`, `end_char_offset INTEGER`, `total_questions INTEGER`, `correct_count INTEGER`, `completed_at TIMESTAMPTZ`, `created_at TIMESTAMPTZ`.
- **`trivia_questions`:** `id UUID PK`, `session_id UUID REFERENCES trivia_sessions(id) ON DELETE CASCADE`, `question_order INTEGER`, `question_text TEXT`, `options JSONB`, `correct_option_index INTEGER`, `selected_option_index INTEGER`, `explanation TEXT`, `chapter_label TEXT`.
- **`glossary_entries`:** `id UUID PK`, `user_id UUID NOT NULL REFERENCES users(id)`, `book_id UUID REFERENCES books(id)`, `term TEXT`, `term_key TEXT` (lower case, single spaces), `max_char_offset INTEGER` (the bookmark it was built at), `mention_count INTEGER`, `first_char_offset INTEGER`, `first_chapter_index INTEGER`, `first_chapter_title TEXT`, `content_markdown TEXT`, `model_id TEXT`, `created_at TIMESTAMPTZ`.
- **`ai_usage_events` (Metering Seam for Future Subscriptions):** `id UUID PK`, `user_id UUID NOT NULL REFERENCES users(id)`, `feature TEXT` (`summary` \| `trivia` \| `embedding` \| `idea_search` \| `glossary`), `provider_id TEXT`, `model_id TEXT`, `prompt_tokens INTEGER`, `completion_tokens INTEGER`, `used_byok BOOLEAN DEFAULT false`, `created_at TIMESTAMPTZ`.

### `knowledge_embeddings` & `knowledge_index_state` (Search the Shelf by Idea)
- **`user_settings.idea_search_started_at`** `TIMESTAMPTZ`: when the reader first searched by idea (NULL: never). Background indexing only runs for readers who have.
- **`knowledge_embeddings`:** one row per searchable piece of a book. `id UUID PK`, `user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE`, `book_id UUID NOT NULL REFERENCES books(id) ON DELETE CASCADE`, `source_type TEXT` (`book_synopsis` \| `virtual_chunk` \| `annotation` \| `chapter_summary`, the last reserved), `source_key TEXT` (stable key within the book: `''` for the synopsis, `<chapter>:<start offset>` for passages, the annotation id for notes), `source_id UUID`, `chapter_index INTEGER`, `chapter_title TEXT`, `page_number INTEGER`, `start_char_offset INTEGER`, `end_char_offset INTEGER` (book-wide virtual-copy offsets), `content TEXT`, `content_hash TEXT`, `embedding vector(768)` (NULL until embedded or after the text changes), `embedding_model TEXT`, generated `search_tsv TSVECTOR`, `created_at` / `updated_at TIMESTAMPTZ`; `UNIQUE (user_id, book_id, source_type, source_key)`. Indexed with HNSW (`USING hnsw (embedding vector_cosine_ops)`), GIN on `search_tsv`, and a partial index on rows still waiting for an embedding. Every query filters on `user_id`.
- **`knowledge_index_state`:** `(user_id, book_id, source_type) PK`, `signature TEXT`, `indexed_at TIMESTAMPTZ` — what each book's rows were last built from, so only books whose details, text or notes changed are rebuilt.

---

## 5. Backend REST API & Pluggable Interfaces

### 5.1 Thin Dart API Endpoints (`server/`)
- `GET /health` — Server + Postgres connectivity check.
- `GET /api/discovery/search?q=...` & `GET /api/discovery/isbn/:isbn` — Google Books + Open Library metadata lookup.
- `GET /api/discovery/free-ebooks?title=...&author=...` — Gutendex / Project Gutenberg lookup.
- `GET/POST /api/books`, `GET/PATCH/DELETE /api/books/:id` — Bookshelf CRUD & cover proxy/cache.
- `GET/POST /api/books/:id/bookmarks` — Bookmark creation (triggers virtual position alignment) & history.
- `POST/GET/DELETE /api/books/:id/virtual-copy` & `GET /api/books/:id/chapters` — Upload local ebook or ingest URL/Gutenberg link, parse chapters, calibrate PDF offset, fetch spoiler-guarded chapter text.
- `GET/POST/PATCH/DELETE /api/books/:id/annotations` & `GET /api/annotations/search?q=...` — Highlights, layered notes, tags, and cross-shelf full-text search.
- `POST/DELETE /api/references` & `GET /api/books/:id/backlinks` — Cross-book references, external book promotion to shelf, and backlinks.
- `POST/GET /api/books/:id/summaries` — Spoiler-safe chapter, rollup, and session-delta summaries.
- `POST/GET /api/books/:id/glossary` — "Who is this again?" about a name or idea, from the text before the bookmark; `GET` lists earlier lookups (§3.11).
- `POST /api/books/:id/trivia/generate` & `PATCH /api/trivia-sessions/:sessionId` — Cool-Down & Warm-Up quiz generation and score persistence.
- `GET/PUT /api/settings/ai` — Inspect/configure active `AiProvider`, model ID, and API key status.
- `GET /api/search/ideas?q=...&includeUnread=true` — Search the shelf by idea: books ranked by meaning + words, each with its best passages, notes or description; passages past the bookmark are only counted unless `includeUnread=true`.
- `GET /api/search/ideas/status` — Idea index progress (pieces indexed / total, indexing, last error); starts indexing anything new.

### 5.2 External Book & Free Ebook Catalogs
- **Google Books API v1:** `GET https://www.googleapis.com/books/v1/volumes?q=...`
- **Open Library Books / Search API:** Fallback for missing covers and page counts.
- **Gutendex API (`https://gutendex.com/books`):** Free JSON search over Project Gutenberg's 70,000+ public-domain ebooks.

### 5.3 Pluggable `AiProvider` Contract
```dart
abstract interface class AiProvider {
  String get providerId;
  String get displayName;

  Future<bool> isConfigured();

  Future<GeneratedSummary> generateSummary(SummaryRequest request);

  Future<List<GeneratedTriviaQuestion>> generateTrivia(TriviaRequest request);
}
```
- **Default v1 Implementation (`GeminiAiProvider`):**
  - Calls Gemini REST `generateContent` with **Structured Outputs (`responseSchema`)** for deterministic trivia JSON and clean Markdown for summaries.
  - Default model: `gemini-3.7-flash` (1M context window, fast & high-accuracy) with toggle for `gemini-3.5-flash-lite` or `gemini-3.1-pro-preview`.
  - Hierarchical summarization strategy: caches completed chapter summaries in `virtual_chapters.cached_full_summary` so subsequent "summarize all chapters up to bookmark" requests only summarize newly read chapters + synthesize the rollup.

### 5.4 Pluggable `EmbeddingProvider` Contract
```dart
enum EmbeddingTask { document, query }

abstract class EmbeddingProvider {
  String get id; // matches the AiProvider id, e.g. 'gemini'

  Future<EmbeddingResult> embed({
    required String apiKey,
    required String model,
    required List<EmbeddingInput> inputs, // text + optional title
    required EmbeddingTask task,
    required int dimensions,
  });
}
```
- **Default Implementation (`GeminiAiProvider`):** REST `batchEmbedContents` (up to 100 texts per call) with `gemini-embedding-2` at 768 dimensions. That model takes the task written into the text (`task: search result | query: …` for queries, `title: … | text: …` for passages); `gemini-embedding-001` gets `taskType` and `title` fields instead. Vectors are scaled to unit length. Errors map to the same `AiProviderException` kinds as text generation, with retries on overload and per-minute rate limits (a used-up daily quota is not retried at once); waits follow the delay Gemini asks for in the error body (`RetryInfo`; its headers carry none), and the log names the limit that was hit. When background indexing has to give up, it starts again by itself: 10 minutes after a passing error, hourly while the daily quota is used up, and when the server starts.

---

## 6. Non-Functional Requirements, Privacy & Guardrails
- **Copyright & Legal Respect:** v1 explicitly targets user-owned local files and freely available public-domain / open-licensed online ebooks (e.g., Project Gutenberg, Standard Ebooks). Virtual text stays in the user's Postgres database / local server storage and is only sent in bounded slices to the user's configured AI provider on explicit user request.
- **Idea Search Is Opt-In:** Searching the shelf by idea needs the shelf's text embedded, so nothing is sent to the embedding model until the reader first searches by idea (recorded in `user_settings.idea_search_started_at`). From then on, when an AI key is available, the server sends book descriptions, virtual-copy passages and the reader's highlights/notes to the configured embedding model in the background (after changes to books, ebooks or notes, and while a search finds the index incomplete), and stores the vectors in the user's own Postgres. Each idea search also sends the query with the titles, authors and snippets of the top candidate books (never passages past a bookmark unless the reader asked to see them) to the reader's generation provider to check relevance. Embedding and relevance-check calls are metered in `ai_usage_events` (`embedding` \| `idea_search`).
- **Zero-Friction Core Loop:** Adding a book, tapping a cover to see the last page read, taking notes/highlights, and updating a bookmark work **without an AI API key configured**. AI features gracefully prompt to configure an API key only when invoked.
- **Responsive Adaptive Layout:** Single-column mobile navigation on Android/iOS; spacious multi-column bookshelf grid and master-detail Reading Hub on macOS Desktop.

---

## 7. Future Roadmap (Out of v1 Scope, Enabled by Architecture)

### 7.1 Idea-Based Semantic Search Across the Bookshelf (`pgvector`) — *Shipped in Milestone 9*
> **Goal:** *"I remember reading an interesting idea about urban feedback loops or survivorship bias, and I want to search my bookshelf by concept/idea—even if I don't remember the exact words or which book it was in."*

Shipped as planned below, with these differences: rows store the full piece text (`content`) rather than a preview, plus a stable `source_key`, `content_hash` and `embedding_model` so unchanged pieces keep their vectors; stored chapter summaries are not indexed yet; finished books count as read; and strong matches past the bookmark are counted for the reader instead of silently dropped. See §3.10 (user flow), §4 (`knowledge_embeddings`), §5.1 (endpoints) and §5.4 (`EmbeddingProvider`).

Because PostgreSQL runs with the `pgvector` extension enabled from day one and already stores normalized `virtual_chapters`, `annotations` (`highlighted_text` + `note_text`), `summaries`, and `books.description`, semantic search layered cleanly onto the existing schema without migration churn:
- **`knowledge_embeddings` Table (Tenant-Scoped):**
  - `id UUID PK`, `user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE`, `book_id UUID REFERENCES books(id)`, `source_type TEXT` (`book_synopsis` \| `virtual_chunk` \| `annotation` \| `chapter_summary`), `source_id UUID`, `chapter_index INTEGER`, `start_char_offset INTEGER`, `end_char_offset INTEGER`, `text_preview TEXT`, `embedding vector(768)` (or configurable dimension matching the active embedding model), indexed via HNSW (`USING hnsw (embedding vector_cosine_ops)`) with strict `WHERE user_id = $userId` tenant filtering.
- **Pluggable `EmbeddingProvider` Extension:**
  - Extends the pluggable AI layer (e.g., Gemini `gemini-embedding-2` or `gemini-embedding-001`) to embed book synopses, user highlights/notes, chapter summaries, and overlapping ~400-word chunks of linked virtual copies asynchronously upon ingestion/creation.
- **Spoiler-Aware Hybrid Retrieval:**
  - Combines `pgvector` cosine similarity with existing PostgreSQL `tsvector` keyword search (Reciprocal Rank Fusion) to return ranked **Books** on your shelf alongside the most relevant **Passages & Personal Notes**—with an optional **"Hide unread passages beyond my current bookmark"** toggle for in-progress books!

### 7.2 Multi-Tenant SaaS & Subscription Commercialization — *Architecture-Ready*
Because every table, repository method, storage directory, and AI configuration is already scoped by `user_id` (`TenantContext`), commercializing Book Buddy into a subscription service requires zero core schema refactoring:
- **Authentication Swap:** Replace `LocalOwnerAuthMiddleware` with `JwtAuthMiddleware` (verifying Firebase Auth / Clerk / Supabase / OIDC bearer tokens and mapping `sub` -> `users.external_auth_sub`), plus enable PostgreSQL Row-Level Security (`ENABLE ROW LEVEL SECURITY`) policies on all `user_id`-scoped tables for defense-in-depth isolation.
- **Subscription & Entitlement Gateways:**
  - Connect **RevenueCat** (iOS App Store & Google Play in-app subscriptions) and **Stripe Billing** (Web/macOS subscriptions) webhooks to update `users.subscription_tier` (`free` vs `pro`) and `subscription_status`.
  - Add an `EntitlementGuard` middleware using `ai_usage_events` to offer a free tier (e.g., bookshelf + manual bookmarks/notes + limited monthly trivia/summaries) and a paid `Pro` tier (unlimited chapter/rollup summaries, retention trivia, virtual copy hosting in S3/GCS, and `pgvector` semantic idea search).

### 7.3 Additional Future Capabilities
- Cloud deployment profile (hosted API + managed Postgres with user auth for remote mobile access outside home Wi-Fi).
- Built-in lightweight EPUB/PDF reader view that auto-updates bookmarks while reading inside the app. — *Mostly shipped:* the original pages of PDFs and EPUBs have **Bookmark this page** (saving the exact spot in the text) and offer to move the bookmark when leaving a page past it.
- Spaced-repetition flashcard deck across finished books ("Remember key ideas 30/90 days later").
- Character & concept glossary auto-built strictly up to the current bookmark ("Who is this character again, without spoilers?"). — *Shipped as lookups (§3.11):* answers are built on demand for the names and ideas the reader asks about, not as a full list up front.
- Voice recap mode (audio summary before a commute).
