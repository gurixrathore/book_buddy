# Book Buddy — Implementation Plan (`PLAN.md`)

## 1. Proposed Tech Stack & Packages

| Layer | Choice | Rationale |
|---|---|---|
| **Client Framework** | Flutter 3.41+ / Dart 3.11+ | Targets Android, iOS, and macOS from a single codebase |
| **Database** | **PostgreSQL 17 (`pgvector/pgvector:pg17`)** via Docker Compose | Full relational integrity, `JSONB`, full-text `tsvector` search now, and `pgvector` HNSW vector search powering *search the shelf by idea* |
| **Thin Backend API** | Dart 3.11 (`shelf`, `shelf_router`, `postgres` v3) | Pure-Dart REST server in the same repo; shares DTOs with Flutter, keeps DB & AI credentials off mobile clients, centralizes ebook parsing |
| **Shared Models** | Pure-Dart `packages/shared` workspace package | Single source of truth for DTOs, ISBN utilities, and fuzzy text alignment across `server/` and Flutter `app/` |
| **State Management & DI** | `flutter_riverpod` | Testable async state, clean API client & repository overrides |
| **Navigation** | `go_router` | Declarative routing across Mobile & macOS Desktop |
| **HTTP & Caching** | `dio` + `cached_network_image` / local prefs (`shared_preferences`) | Talks to thin Dart API; stores server base URL setting & caches covers smoothly |
| **Barcode Scanning** | `mobile_scanner` | Native camera barcode scanning on Android, iOS, and macOS (with manual ISBN entry fallback) |
| **File Picking** | `file_picker` | Cross-platform selection of local `.epub`, `.pdf`, `.txt`, `.html` files to upload/link |
| **Ebook Parsing (Server)** | `archive` + `xml` (EPUB), `html` (HTML/TXT), PDF text extractor (`pdftotext` / pure-Dart PDF stream parser) | Server-side text & TOC extraction into unified `virtual_chapters` rows in Postgres |
| **Markdown & Links** | `flutter_markdown_plus` (or `flutter_markdown`) + `url_launcher` | Renders structured summaries & Markdown notes; opens external reference links safely |

---

## 2. Monorepo Directory Structure

```text
book_buddy/
├── SPEC.md
├── PLAN.md
├── docker-compose.yml            # PostgreSQL 17 with pgvector (pgvector/pgvector:pg17)
├── packages/
│   └── shared/                   # Pure-Dart shared models/DTOs, ISBN utils, fuzzy snippet matcher
├── server/                       # Thin Dart REST API (shelf + postgres)
│   ├── bin/server.dart           # HTTP entrypoint & middleware
│   ├── migrations/               # Numbered SQL migrations (001_init.sql enabling pgcrypto & vector)
│   ├── lib/
│   │   ├── config/               # Env config (DATABASE_URL, GEMINI_API_KEY, storage paths)
│   │   ├── auth/                 # TenantContext, AuthMiddleware interface, LocalOwnerAuthMiddleware (JWT-swappable)
│   │   ├── db/                   # Postgres connection pool, migration runner, user_id-scoped SQL repositories
│   │   ├── services/
│   │   │   ├── discovery/        # Google Books, Open Library, and Gutendex clients
│   │   │   ├── parsers/          # EPUB, PDF, TXT, and HTML parsers -> virtual_chapters
│   │   │   ├── alignment/        # BookmarkPositionResolver & SpoilerSafeContextBuilder
│   │   │   └── ai/               # Pluggable AiProvider interface + GeminiAiProvider
│   │   └── routes/               # REST handlers (books, bookmarks, virtual-copy, annotations, summaries, trivia)
│   └── test/                     # API, parser, spoiler-slicer, and Postgres integration tests
└── app/                          # Flutter application (Android, iOS, macOS)
    ├── lib/
    │   ├── main.dart
    │   ├── app/                  # MaterialApp.router, GoRouter, adaptive editorial bookish theme
    │   ├── core/                 # ApiClient (Dio), server connection settings, error handling
    │   └── features/
    │       ├── bookshelf/        # Cover grid, shelves/filters, global Notebook search entry
    │       ├── book_discovery/   # Search (Google Books + Open Library), ISBN scanner, manual add/edit
    │       ├── reading_hub/      # Resume banner ("Page X"), bookmark history, Put-Back-on-Shelf sheet
    │       ├── virtual_copy/     # Link modal (Gutendex suggestions, URL, local file upload), chapter preview & calibration
    │       ├── annotations/      # Chapter text highlighter, physical quote capture, layered notes, tags, cross-book & external reference links + backlinks
    │       ├── ai_companion/
    │       │   ├── summaries/    # Chapter, Up-to-Bookmark rollup, and Session Delta summary views
    │       │   └── trivia/       # Pre-Shelf (Cool-Down) & Pre-Resume (Warm-Up) quiz UI + retention history
    │       └── settings/         # Server URL config, AI provider/model selector, API key config
    └── test/                     # Widget & repository/client unit tests
```

---

## 3. Phased Delivery Milestones

Each milestone produces a runnable, testable increment across Postgres, the thin Dart API, and the Flutter app.

### Milestone 1 — Postgres (`pgvector`), Thin Dart API & Flutter Foundation ✅
**Goal:** Bring up Dockerized PostgreSQL with `pgvector`, the thin Dart REST backend with SQL migrations, shared DTOs, and the adaptive Flutter shell for Android, iOS, and macOS.
- [x] Create `docker-compose.yml` running `pgvector/pgvector:pg17` with a persistent volume and healthcheck.
- [x] Create `packages/shared` pure-Dart package with core DTOs (`Book`, `Bookmark`, `VirtualCopy`, `VirtualChapter`, `Annotation`, `ReferenceLink`, `Summary`, `TriviaSession`).
- [x] Scaffold `server/` (`shelf`, `shelf_router`, `postgres`) with:
  - Automatic startup SQL migration runner (`001_initial_schema.sql` enabling `pgcrypto` + `vector`, creating `users`, `user_settings`, `ai_usage_events`, and all `user_id`-scoped core tables/indexes, and seeding the default local owner user).
  - `TenantContext` & `LocalOwnerAuthMiddleware` so every repository method, file storage path (`storage/users/<user_id>/...`), and API handler operates strictly within a tenant boundary from day one (zero-login personal UX now, drop-in JWT + RLS multi-tenancy later).
  - `GET /health` endpoint.
- [x] Scaffold `app/` (`flutter create --platforms=android,ios,macos app`) and configure platform permissions:
  - Camera permission (`NSCameraUsageDescription` on iOS/macOS, `CAMERA` on Android) for ISBN scanning.
  - Network & User-Selected File Read entitlements (`com.apple.security.network.client`, `com.apple.security.files.user-selected.read-only`) in macOS entitlements, plus local HTTP cleartext allowance for dev API (`localhost` / `10.0.2.2` / LAN).
- [x] Set up `go_router`, Riverpod, `ApiClient`, and a warm, distraction-free bookish theme (responsive grid for mobile vs macOS desktop).
- **Verification:** `docker compose up -d`, run server migration & integration tests verifying Postgres CRUD and strict multi-tenant `user_id` isolation (confirming User A cannot read/link User B's books or bookmarks), and run `flutter test` on the app shell.

### Milestone 2 — Book Discovery (Search + ISBN Scanner) & Visual Bookshelf ✅
**Goal:** Add books by name or barcode scan and browse them on a cover-first bookshelf backed by Postgres.
- [x] Implement server discovery endpoints (`/api/discovery/search`, `/api/discovery/isbn/:isbn`) combining **Google Books API** with **Open Library** fallback for missing covers or page counts, plus `/api/books` CRUD and cover image caching/serving.
- [x] Build **Add Book Flow** in Flutter:
  - Search tab (title/author/ISBN query, edition results list, quick editable total page count before saving).
  - Scan ISBN tab (`mobile_scanner` camera overlay + manual ISBN keyboard input fallback on desktop/simulators).
  - Manual book entry/edit form.
- [x] Build **Bookshelf Screen**:
  - Adaptive cover grid showing book cover art, progress ribbon (`p. X / Y` or `%`), medium badge, and virtual-copy badge.
  - Filter chips (*Reading*, *On Shelf*, *Finished*) and search bar.
- **Verification:** Server unit/integration tests for Google Books + Open Library mapping, ISBN-10/ISBN-13 normalization, and `/api/books` persistence; Flutter widget tests for Bookshelf rendering and Add Book flow.

### Milestone 3 — Reading Hub & Bookmark Lifecycle (Resume & Shelve) ✅
**Goal:** Tap a book cover to see where you left off, and save progress with bookmarks before putting the book back on the shelf.
- [x] Implement `/api/books/:id/bookmarks` endpoints maintaining full session history in Postgres while atomically flipping `is_current = true` to the latest bookmark.
- [x] Build **Reading Hub Screen** (opened on cover tap):
  - Prominent **"Resume from Page X"** hero card (with `%` progress bar, last-read relative timestamp, chapter label, and last bookmark note).
  - Expandable **Bookmark History Timeline** (showing reading progression across sessions).
  - Editable book details (total pages, medium, reading status).
- [x] Build **"Put Back on Shelf" (Save Bookmark) Sheet**:
  - Fast page number stepper/input + quick `+5` / `+10` / `+25` page chips + *"Mark Finished"* toggle.
  - Optional bookmark note / favorite quote field.
  - Hook point for Virtual Position confirmation & Pre-Shelf Cool-Down Trivia prompt.
- **Verification:** End-to-end API + widget test: add book -> tap cover -> save bookmark at page 68 -> return to shelf -> tap cover again -> verify *"You last left off on Page 68"* banner.

### Milestone 4 — Virtual Copy Linking, Parsing & Spoiler-Safe Alignment ✅
**Goal:** Attach local or online freely available ebooks (`.epub`, `.pdf`, `.txt`, `.html`), parse chapters into Postgres, and accurately map physical/ebook bookmarks to virtual character offsets.
- [x] Implement **Free Ebook Discovery** (`GET /api/books/:id/free-ebooks` via **Gutendex API**) to auto-suggest downloadable Project Gutenberg EPUB/TXT editions matching the book's title & author.
- [x] Implement **Virtual Copy Ingestion Endpoints** (`POST /api/books/:id/virtual-copy/url` and `/virtual-copy/upload`):
  - Online URL fetcher and multipart local file upload (`.epub`, `.pdf`, `.txt`, `.html`).
- [x] Implement **Server Format Parsers -> `virtual_chapters` in Postgres**:
  - `EpubParser`: unzip via `archive`, parse `container.xml` -> `.opf` manifest/spine + TOC (`.ncx` / nav XHTML), extract clean chapter text & offsets.
  - `TxtHtmlParser`: strip Gutenberg boilerplate, split chapters by HTML headings or chapter regex heuristics, index offsets.
  - `PdfParser`: extract per-page text + outline headings; support optional front-matter **Page Offset Calibration** (`PDF Page = Book Page + offset`).
- [x] Implement **`BookmarkPositionResolver` (Spoiler-Safe Slicer)**:
  - Tier 1: Fuzzy `anchorSnippet` search near expected book progress.
  - Tier 2: Calibrated PDF page or user-selected chapter from TOC.
  - Tier 3: Proportional `page / totalPages` fallback with an optional *"Peek last line"* boundary nudger in the UI so the reader never accidentally includes unread text.
- [x] Flutter: *Link a Virtual Copy* sheet (Gutenberg suggestions, URL, local file via `file_picker`), Virtual Copy screen (bookmark alignment preview with *Earlier/Later* paragraph nudge, PDF calibration, chapter list with read/current/locked states), and spoiler-safe Chapter Reader with explicit *Read ahead* opt-in.
- *Implementation note:* uploads are sent as raw bytes (`POST .../virtual-copy/upload?fileName=`) rather than multipart; unreadable/corrupt files return `422`.
- **Verification:** Unit & Postgres integration tests with fixture `.epub`, `.txt`, `.html`, and `.pdf` samples verifying chapter extraction, fuzzy snippet matching, and strict substring truncation at `resolved_char_offset`.

### Milestone 5 — Annotations, Line Highlights, Manual Notes & Reference Links ✅
**Goal:** Enable highlighting specific lines, layering additional annotations and standalone manual notes, and connecting passages to other books and external sources.
- [x] Implement Postgres endpoints for `annotations` (with GIN-indexed `tags` and `tsvector` full-text search) and `reference_links` (including bi-directional backlinks query and 1-tap external-cited-book promotion to `books`).
- [x] Build **Virtual Chapter Text Highlighter** in Flutter:
  - Lightweight, spoiler-guarded chapter text reader (fetches chapters up to `currentBookmark` by default, with an explicit toggle to read ahead).
  - Text selection toolbar to highlight specific lines with color swatches (*Amber*, *Sage*, *Sky*, *Rose*) and attach an immediate margin note.
- [x] Build **Physical Quote & Manual Note Composer**:
  - Capture a line highlight from a physical book (`highlightedText` + `pageNumber` + optional `chapterLabel`) or a standalone Markdown manual note.
  - Server auto-anchors physical quotes to exact `virtual_chapters` character spans via fuzzy snippet matching whenever a virtual copy is present (and batch-anchors existing quotes when a virtual copy is linked later).
  - Support **layered follow-up annotations** (`parentAnnotationId`) and custom `#tags`.
- [x] Build **Reference Links & Bi-Directional Backlinks UI**:
  - Attach Shelf Book Cross-References (down to target page or target annotation), External Book Citations (with 1-tap *"Add to Bookshelf"* upgrade), and External Source URLs (`url_launcher`) with relationship badges (*Cites*, *Supports*, *Contrasts*, *Background*, *Related*).
  - Render **Backlinks** inside each book's Notebook tab, plus global cross-shelf annotation search from the Bookshelf.
- **Verification:** Postgres integration & Flutter widget tests covering highlight creation, auto-anchoring physical quotes to virtual offsets, threaded follow-up notes, bi-directional backlinks, `tsvector` search, and promoting an external cited book onto the Bookshelf.
- **Implementation note:** Endpoints are `GET/POST /api/books/:id/annotations`, `PATCH/DELETE /api/books/:id/annotations/:annotationId`, `GET /api/annotations/search?q=&tag=`, `POST /api/references`, `DELETE /api/references/:id`, `POST /api/references/:id/promote`, `GET /api/books/:id/references` (book-level links) and `GET /api/books/:id/backlinks`. Typed quotes anchor with tolerant matching (whole passage, else opening + closing words), preferring the occurrence nearest the quote's page; linking/replacing a virtual copy re-anchors every highlight, unlinking clears offsets. `#hashtags` in note text become tags. In the app: Notebook card on the Reading Hub → Notebook screen (search, colour/tag filters, threads, links, backlinks), Highlight/View note in the chapter text selection menu, and cross-shelf search from the Bookshelf app bar.

### Milestone 6 — Pluggable AI Engine & Spoiler-Safe Summaries ✅
**Goal:** Deliver chapter summaries and "all chapters up to bookmark" summaries powered by the pluggable `AiProvider` (starting with Gemini).
- [x] Implement `AiProvider` interface and `GeminiAiProvider` on `server/` (persisting per-user preferences in `user_settings` and token usage in `ai_usage_events` for future subscription metering), plus `/api/settings/ai` and the Flutter **Settings Screen** (configure server URL, select AI provider, enter/update Gemini API key, choose model `gemini-3.7-flash` / `gemini-3.5-flash-lite` / `gemini-3.1-pro-preview`, and test connection).
- [x] Implement **`SpoilerSafeContextBuilder`**:
  - Hard-slices `virtual_chapters` text *and* reader annotations/highlights in Postgres/Dart at `bookmark.resolved_char_offset` / `bookmark.page_number` (asserted in code & unit-tested so content past `resolved_char_offset` can never enter an AI prompt).
- [x] Implement **Summary Endpoints & Flutter UI**:
  - *Current Chapter Summary* (up to bookmark if mid-chapter).
  - *All Chapters Up to Bookmark*: incrementally caches completed chapter summaries in `virtual_chapters.cached_full_summary`, summarizes any partial final chapter up to the bookmark, and generates a cohesive *"Story / Key Ideas So Far"* rollup (incorporating the reader's own spoiler-safe highlights/notes).
  - *Last Session Recap* (delta between previous and current bookmark).
- **Verification:** Unit tests proving zero text/annotation leakage past `resolved_char_offset`, mock `AiProvider` tests for hierarchical chapter summary caching in Postgres, and UI tests for summary tabs.
- **Implementation note:** Endpoints are `GET/PUT /api/settings/ai`, `POST /api/settings/ai/test`, `GET /api/books/:id/summaries` (latest per scope, flagged `isStale` once the bookmark moves; hidden if built past a bookmark that moved back) and `POST /api/books/:id/summaries {scope, refresh}`. Gemini is called over REST (`x-goog-api-key` header), with automatic retries when Gemini is briefly overloaded. Personal keys are encrypted with AES-256-GCM using `BOOK_BUDDY_SECRET_KEY` or a generated `storage/.server_secret`; `GEMINI_API_KEY` remains an optional server-wide fallback. `SpoilerSafeContextBuilder` keeps text only in `[min, bookmark)` and a highlight/note only if its span, page or fully-read chapter proves it's behind the bookmark (notes with no position are left out, and "Contents" pages never go in because they list later chapter titles); it re-verifies every context and throws `SpoilerLeakError` rather than send anything past the bookmark. Prompts tell the model not to use outside knowledge of the book. "So far" sends the text in one request when short, otherwise summarizes each chapter (cached in `virtual_chapters.cached_full_summary`, never returned to the app) and rolls them up. Migration `003_summary_windows.sql` records each summary's text window. In the app: Settings → AI summaries (model, key, test, remove) and a Summaries card on the Reading Hub opening tabs for *This chapter*, *So far* and *Last session*.

### Milestone 7 — Retention Trivia (Pre-Shelf Cool-Down & Pre-Resume Warm-Up) ✅
**Goal:** Reinforce retention before shelving a book and assess recall before resuming it.
- [x] Implement **`TriviaGeneratorService` & Endpoints**:
  - **Pre-Shelf ("Cool-Down") Mode:** Slices text between `previousBookmark.resolved_char_offset` and `newBookmark.resolved_char_offset` (giving extra weight to passages highlighted/annotated during that session) to generate 3–5 comprehension/retention questions on what was just read.
  - **Pre-Resume ("Warm-Up") Mode:** Uses cached chapter summaries, reader highlights/notes, and sampled passages strictly up to `currentBookmark.resolved_char_offset` (weighting previously missed chapters if any) to generate 3–5 retention assessment questions.
  - Enforces strict JSON output schema via Gemini `responseSchema` and persists sessions/answers in Postgres (`trivia_sessions`, `trivia_questions`).
- [x] Build **Interactive Trivia Sheet / Screen**:
  - Card-based multiple-choice quiz flow with instant answer reveal, book-grounded explanation, and chapter citation.
  - End-of-quiz **Retention Score Card** (`e.g., 4/5 Retained!`).
- [x] Wire seamlessly into the **Reading Hub** (*"Warm-Up Trivia before resuming"*) and **Put Back on Shelf** (*"Quick Cool-Down Trivia"* prompt after saving bookmark, with frictionless skip), plus **Retention Insights** history on the Reading Hub.
- **Verification:** Unit tests for structured trivia JSON parsing, delta-slice vs cumulative-slice prompt building, and widget tests for completing a quiz and viewing retention scores.
- **Implementation note:** Endpoints are `POST /api/books/:id/trivia {mode: pre_shelf|pre_resume}`, `GET /api/books/:id/trivia` (history, newest first), `GET /api/trivia/:id` and `POST /api/trivia/:id/answers {questionId, selectedOptionIndex}`. Both modes build their text through `SpoilerSafeContextBuilder` (cool-down: previous → current bookmark; warm-up: start → bookmark, with cached summaries only for fully read chapters, half the sampled passages from the most recent 30%, and chapters missed in earlier quizzes revisited). Gemini gets a JSON Schema (`generationConfig.responseFormat`, falling back to `responseMimeType` + `responseJsonSchema` on older API revisions); `TriviaParser` drops malformed or duplicate questions, shuffles options and retries once on a bad answer. The correct option and explanation are withheld until the question is answered, and only the first answer counts. Short sessions get 3 questions, longer ones 5; under ~600 characters there's no quiz. Migration `004_trivia_details.sql` adds the pages covered, model and answer time. In the app: a Retention quiz card on the Reading Hub (warm-up, last-session quiz, recent scores), a cool-down offer after Bookmark and Shelve when the bookmark moved forward and a key is set, and a *Warm-up quiz* action when picking a book back up.

### Milestone 8 — Polish, Offline/Error Resilience & End-to-End Verification ✅
**Goal:** Smooth desktop/mobile ergonomics, edge-case handling, and full test pass.
- [x] Empty states, loading skeletons, clear server-connection / no-API-key banners, and helpful error recovery (e.g., scanned ISBN not found -> prefill manual form with ISBN).
- [x] Responsive split-pane polish on **macOS**, and camera permission / lifecycle polish on **iOS & Android**.
- [x] Run `dart analyze` & `dart test` across `packages/shared` and `server/`, `flutter analyze` & `flutter test` on `app/`, and verify live run against Dockerized PostgreSQL.
- **Implementation note:** A shared `ErrorState` panel replaces raw error text across screens (plain messages from `describeApiError`, Retry, and a Server settings shortcut when the server can't be reached). The shelf has placeholder covers while loading, a "no books match" state for searches and filters, an offline banner, and a dismissible banner when no Gemini key is set. An ISBN no catalog knows shows a card that opens the manual form with the ISBN filled in. The scanner explains a denied camera permission and releases the camera while the app is in the background. Windows at least 1100 px wide show the shelf and the selected book side by side. The macOS minimum is now 12.0, as current Xcode requires. The server logs every failed Gemini call (never the key) and makes a fourth attempt after 12 s when Gemini is overloaded.

### Milestone 9 — Search the Shelf by Idea (`pgvector` Semantic Search) ✅
**Goal:** Find books on the shelf by a described idea, even without the exact words or knowing which book it was in (SPEC §3.10, §7.1).
- [x] Add the tenant-scoped `knowledge_embeddings` table (HNSW cosine index + generated `tsvector`) and `knowledge_index_state` (migration `010_knowledge_embeddings.sql`), plus the opt-in timestamp `user_settings.idea_search_started_at` (migration `011_idea_search_opt_in.sql`).
- [x] Add an `EmbeddingProvider` interface, implemented by `GeminiAiProvider` with `gemini-embedding-2` at 768 dimensions (`batchEmbedContents`), and `AiService.embed`, which uses the reader's key or the server key and meters usage as `embedding` in `ai_usage_events`.
- [x] Index book descriptions, ~400-word overlapping passages of linked virtual copies (contents, front and back matter skipped) and the reader's highlights/notes in the background, rebuilding only books whose details, text or notes changed.
- [x] Hybrid, spoiler-safe search (`GET /api/search/ideas`) grouped into books, with index progress (`GET /api/search/ideas/status`).
- [x] A lightbulb *idea mode* in the shelf search field showing matching books with their passages, notes or descriptions.
- **Verification:** Server tests with a fake embedding provider (chunking, snippets, Gemini request shapes, meaning search, spoiler hiding, finished books, notes, keyword fallback, deleted books, tenant isolation, rate-limit backoff, nothing embedded before the first idea search), a shared DTO round-trip, app widget tests for idea mode, and a live check against the local database with real `gemini-embedding-2` calls on macOS and an Android tablet.
- **Implementation note:** Rows are written first, so word matching works straight away (and without a key); embeddings follow, synopses and notes first. A piece keeps its vector until its text changes (`content_hash`); per-book signatures in `knowledge_index_state` make an unchanged shelf cost one query per search. Idea search is opt-in: nothing is sent to the embedding model until the reader's first idea search sets `idea_search_started_at` (readers who already had an index were opted in by the migration). After that, indexing starts after changes to books, ebooks or notes (when an embedding provider and key are available) and on each search while the index is incomplete; the status endpoint alone never opts a reader in. On a Gemini rate limit the job waits ~65 s and then paces later batches (20 s apart), so the reader's own searches keep quota. Search takes the 60 nearest pieces by cosine similarity and the 60 best full-text matches, fuses them by Reciprocal Rank Fusion (k = 60), drops meaning-only matches more than 0.035 below the best (embedding similarities bunch closely), and groups the rest into books with 3 matches each. Because similarities bunch so closely that a query nothing on the shelf is about still has near neighbours, the top 12 books (titles, authors and the snippets the reader would see) go to `gemini-3.5-flash-lite`, which rates each 0–3; books rated 0 are dropped and the rest ordered by rating, then retrieval score (ratings cached per prompt; if the check fails the results stand; usage metered as `idea_search`, migration `012_idea_search_usage.sql`). Passages skip contents pages, copyright/dedication pages, acknowledgments, author and cover notes, reference lists, indexes and short title pages, which otherwise match almost any query. Unless `includeUnread=true`, a passage counts only if it ends at or before the book's current bookmark (finished books count as read); unread passages near the top are only counted, and their text never leaves the database. Synopses and the reader's own notes are always searched. Query vectors are cached in memory. In the app, searches run on submit (not per keystroke), a confirmation guards *Show them*, each new search starts spoiler-safe again, and the results poll index progress and search again when indexing finishes. Not yet indexed: stored chapter summaries.
