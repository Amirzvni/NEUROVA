# NEUROVA architecture

Status: proposed in Phase 0 (2026-11-28) and awaiting approval.

## 1. Runtime layout

```
NEUROVA.app (SwiftUI, @MainActor view models)
   │ async calls
   ▼
NeurovaKit services (actors)
   ├─ Store ──────────── SQLite (GRDB, WAL) ── ~/Library/Application Support/NEUROVA/neurova.sqlite
   ├─ FileStore ──────── originals/<sha256[0..2]>/<sha256>.<ext>  (read-only)
   │                     renders/<pageId>.png, thumbs/
   ├─ ShiftManager ───── owns the agent_task work loop (on shift only), End Shift, pause/resume, reports
   └─ ClaudeEngine ───── spawns `claude -p …` per job inside jobs/<taskId>/ (scratch, deleted after success)
```

Backups: `backups/neurova-<timestamp>.sqlite` via the SQLite online backup API. The app backs up daily on first launch of the day and before every migration, and keeps 14 daily and 8 weekly copies. Originals are immutable and content-addressed, so they never need re-copying. A manifest records their hashes.

## 2. Data model (normalized; all ids are UUID text, timestamps are UTC ISO-8601)

Hierarchy
- `campus(id, name, icon, color, sort_order, created_at, updated_at, trashed_at)`
- `term(id, campus_id→campus, name, starts_on, ends_on, sort_order, archived, …)`
- `subject(id, term_id→term, name, primary_language, color, icon, sort_order, …)`
- `lesson(id, subject_id→subject, number, title, lecture_date, status[draft|in_review|published], current_version_id→lesson_version, sort_order, …)`

Sources and import
- `source_document(id, sha256 UNIQUE, original_filename, kind[pdf|image|text], byte_size, page_count, stored_path, imported_at)`
- `source_page(id, document_id, page_index, render_path, width, height, phash, vision_text, has_text_layer)`
- `import_item(id, document_id, status, suggested_subject_id, suggestion_confidence, suggestion_reason, target_subject_id, target_lesson_id, duplicate_of_document_id, duplicate_kind[exact|near|none], error, created_at, updated_at)`
  - statuses: `queued → analyzing → awaiting_destination → extracting → awaiting_review → approved | rejected | failed | waiting_for_ai`
- `lesson_source(lesson_id, document_id)` lets several documents feed one lesson.

Content (three layers)
- `lesson_version(id, lesson_id, version_no, parent_version_id, created_at, created_by[cortana|user|restore], model_id, lecture_json, enrichment_json, note)`. This table is **immutable**.
  - `lecture_json` holds ordered blocks `{id, type[heading|paragraph|formula|list|table|figure|example|definition], content, lang, source:{pageId, region?}, confidence}`
  - `enrichment_json` holds blocks anchored to lecture block ids `{id, anchorBlockId, type, content, rationale}`
- `review_flag(id, lesson_version_id, block_id, kind[handwriting|formula|number|symbol|diagram|structure], source_page_id, region, explanation, candidates_json, status[open|resolved|accepted], resolution, resolved_at)`
- `personal_note(id, lesson_id, anchor_block_id?, body, created_at, updated_at)`. Personal notes are versioned separately, and AI never writes them.
- `highlight(id, lesson_id, block_id, range, color)` and `bookmark(id, lesson_id, block_id?, label)`
- `search_index` is an FTS5 virtual table. It holds normalized text from the current version, personal notes and flashcards, with the columns `(kind, ref_id, subject_id, title, body)`.

Chat
- `conversation(id, scope[lesson|subject|global], subject_id?, lesson_id?, title, created_at)`
- `message(id, conversation_id, role[user|cortana], body, citations_json, model_id, created_at, status[complete|partial|failed])`

Learning
Search & planning (v8_search_planner)
- `search_index`: FTS5 (unicode61, diacritics removed) over every entity kind, derived from the source tables and rebuilt in the background a moment after they change. Normalized text (`PersianText.searchKey`, plus a ZWNJ-joined variant) is indexed; the original text is kept for snippets. Trashed material is never indexed.
- Natural-language search: `SearchRewriter` (Cortana) turns the question into keyword phrases and filters (question + subject names only); the app runs them as an FTS OR-query. Related lessons: tf-idf over lecture lines.
- `availability(weekday, minutes)`; `calendar_item` gains `estimate_minutes`, `completed_at`, `external_ref`; `study_plan` / `study_plan_item` (day keys, deadline_day, done_at, external_ref). `StudyPlanner` is deterministic: capacity per day, deadlines, reviews first, shortfalls reported. Old plans are archived.
- Calendar/Reminders: `CalendarExporter.export(ExportApproval)` is the only path; the app's `ExportApprovalSheet` creates approvals; EventKit with write-only event access.

Exam preparation (v7_exam_prep)
- `exam_prep(id, subject_id, calendar_item_id?, title, lesson_ids_json, created_at, deleted_at)` and `exam_prep_doc(id, prep_id, task_id, status, doc_json, report_json, created_at)`: immutable revision guide versions. `quiz.kind` (`quiz` | `practice_exam`) and `quiz.exam_prep_id`.
- A revision guide is built by a "revision" task: the model groups line keys into topics; the app quotes each block verbatim (layer 1), keeps CORTANA's short summary separate and capped (layer 2), and attaches the student's notes (layer 3).
- Topic priority is computed on screen from review_log + quiz_answer on each topic's lines (`ExamPriorities`), with a reason per topic; recommendations (`ExamAdvice`) use the same data.

Learning (implemented in v6_learning)
- `card(id, subject_id, lesson_id, block_id, front, back, front_key, topic_id, origin, task_id, created_at, updated_at, suspended_at, deleted_at,` FSRS state: `state, step, stability, difficulty, due_at, last_review_at, reps, lapses)`. The FSRS columns are a cache: replaying `review_log` reproduces them exactly (fuzz is seeded by card id + rep count).
- `review_log(id, card_id, rating[1-4], reviewed_at, state_before, state_after, stability_after, difficulty_after, due_after, duration_ms)`: append-only.
- `quiz(id, subject_id, title, lesson_ids_json, status[generating|ready|failed], task_id, created_at, deleted_at)`, `quiz_question(id, quiz_id, ordinal, kind[mcq|true_false|short], prompt, options_json, answer_index, answer_bool, answer_text, explanation, lesson_id, block_id, topic_id)`
- `quiz_attempt(id, quiz_id, started_at, finished_at)`, `quiz_answer(id, attempt_id, question_id, response, score[0|0.5|1], feedback, evaluated_by[auto|cortana|self], answered_at)`, one answer per question per attempt.
- `topic(id, subject_id, name, key)`: shared by cards and questions; weak topics are computed from review_log and quiz_answer (recency-weighted, at least 3 answers).
- `activity_event(id, kind[lesson_read|card_review|quiz_answer], subject_id, lesson_id, ref_id, at)`. Progress (streak, 30-day strip, retention, quiz accuracy, lessons read) is computed on demand from these tables; there are no counters.
- `study_generation(task_id, kind, subject_id, report_json, created_at, finished_at)`: what a card/quiz task produced and what it rejected.
- Scheduling: FSRS-6 ported from py-fsrs 6.3.4 and checked against 2,285 reference reviews (`Fixtures/fsrs/vectors.json`, `scripts/fsrs-vectors.py`).
- Generation: lecture blocks only (not CORTANA's additions) are sent as keyed lines; every card/question names its key, and the app rejects unknown keys, ungrounded answers (novelty > 0.75 vs. the source section), duplicates and malformed items. Multiple-choice options are shuffled by the app.

Planning
- `calendar_item(id, subject_id?, kind[exam|assignment|goal|event], title, starts_at, due_at, notes, external_event_id?)`
- `study_plan(id, created_at, params_json, status)` and `study_plan_item(id, plan_id, date, subject_id, lesson_id?, kind, minutes, done)`
- `availability(weekday, minutes)` records the user's real study time. The app never assumes daily study.

Agent (CORTANA)
- `agent_task(id, kind, title, status[pending|in_progress|completed|blocked|paused], priority, progress, payload_json, refs_json, next_action, last_error, attempts, idempotency_key UNIQUE, created_at, updated_at, completed_at)`
- `agent_task_step(id, task_id, key, status, attempts, error, started_at, completed_at)`. A step's output is committed in the same transaction as its completion; completed steps are the checkpoints.
- `shift(id, started_at, ended_at, status[active|ending|ended|ended_with_errors|interrupted], report_json)`. The report is computed from DB facts when the shift closes.
- `agent_memory(id, kind[preference|fact|goal|decision|blocker], content, source[user|chat|shift], subject_id?, created_at, updated_at)`
- `chat_thread(id, scope[lesson|subject|global], lesson_id?, subject_id?, created_at, updated_at, archived_at?)`: one live thread per scope (partial unique index); "new conversation" archives.
- `chat_message(id, thread_id, role, text, segments_json, proposals_json, status[pending|done|failed], error, model, created_at)`

Shifts (`ShiftManager`, an actor in Cortana)
- Only the shift manager claims queued tasks. Off shift, nothing runs in the background (chat still answers).
- Start Shift: close a stale shift, recover interrupted work, resume eligible tasks (never those waiting for a student decision), and return a briefing (memory, previous report, unfinished tasks with next actions, priorities).
- End Shift: stop claiming → let the current step finish (grace) → cancel (kills the `claude` process group) → abandon a run that ignores cancellation (it is never claimed again while alive) → pause unfinished work → close with a report.
- Quit: kill all live `claude` process groups and close the shift synchronously. A crash is closed as "interrupted" at next launch. One app instance per library (`flock`).
- `setting(key PK, value_json)`. Secrets never go here; they go in the Keychain.

## 3. Claude Code integration (`ClaudeEngine`)

Verified with CLI v2.1.332 on 2026-11-28. A `claude -p --model claude-opus-5-5` call returned success while authenticated through claude.ai.

Invocation template (an allowlist that is built in code and never comes from strings in AI output):
```
claude -p
  --output-format stream-json --verbose            # streamed events, parsed line by line
  --input-format stream-json                       # only when sending images inline (spike in Phase 1)
  --model <validated id>
  --tools ""                                       # no tools by default; images/text are passed as data
  --restricted --strict-mcp-config --setting-sources "" --permission-prompts none
  --no-session-persistence                         # NEUROVA owns memory, not Claude Code sessions
  --system-prompt <CORTANA role prompt for this task kind>
  --json-schema <schema>                           # for structured tasks (classification, extraction, cards…)
cwd = jobs/<taskId>/   (contains only copies of the pages this task needs)
```
- **Process lifecycle**: `Foundation.Process` in its own process group. Stdout is read line-delimited. Stderr is captured with secrets redacted. The engine kills on timeout (an idle timer plus a total timer) by sending SIGTERM, then SIGKILL after 5 s. Cancellation propagates from Swift `Task` cancellation.
- **Auth detection**: `claude auth status` returns JSON. The engine reads `loggedIn`, `authMethod` and `loginExpiresAt`. It never reads or stores tokens.
- **Model selection**: the CLI has no "list models" command. The settings screen offers known ids and aliases (`opus`, `sonnet`, `fable`, `haiku`, full ids). The engine validates a choice with a tiny no-tools probe, caches the result for 24 h, and shows unavailability clearly. Lighter tasks such as destination classification may use a cheaper model, which is configurable.
- **Failure handling**: the engine classifies failures as `notInstalled`, `notLoggedIn`, `usageLimited`, `offline`, `modelUnavailable`, `timeout`, `crashed`, `invalidOutput` or `cancelled`. Retryable classes move the task to `waiting_for_ai` with backoff. Material is never dropped.
- **Image input**: a Phase 1 spike checks two approaches. Inline images through `--input-format stream-json` with `--tools ""` are preferred because the model then gets no file access at all. The fallback is `--tools Read` confined by `--restricted` to the job dir.

## 4. Note extraction pipeline

1. **Ingest** (local, no AI): validate the type by magic bytes, hash it, check for an exact duplicate, store the original read-only, render pages (PDFKit, about 200 dpi), extract any text layer, find ink regions and cut large canvases (Freeform boards) into tiles of at most 1568 px, and compute a perceptual hash per page for near-duplicate detection. There is no OCR: Claude vision does all reading.
2. **Route** (AI, cheap model): take page thumbnails plus the list of campuses, terms, subjects and recent lesson titles. Return `{subjectId?, newSubjectSuggestion?, lessonNumberSuggestion, isContinuationOf?, confidence, reason}`. The user confirms.
3. **Transcribe** (AI, default Opus, one tile at a time): return lecture blocks with per-block confidence, source region and an `uncertainties[]` list. The prompt says: keep the student's words and meaning, complete obviously truncated words from context (a hasty «ویژ» is «ویژه»), and list only doubts that context cannot settle.
4. **Verify math** (AI, independent second pass on formula and number blocks): the second transcription is compared symbol by symbol after LaTeX normalization.
4b. **Settle** (AI, per tile with doubts; user decision D55): every doubt (math disagreement, uncertain word, low confidence, math without a region) goes back to CORTANA with the image, both readings and the neighbouring blocks. She decides the final text; it becomes the tile's current blocks, and each doubt is stored as a settled `review_flag` with her decision. The student is never asked.
5. **Compose**: organize the transcribed blocks into a lesson structure without changing their content. The compose step produces enrichment as a separate layer, and a validator caps it at about 25% of lecture words by default (configurable). Each enrichment block must anchor to a lecture block. It also produces the **design layer** (D60): a level per section (original clay art, accent, goal), visuals (flow, cycle, compare, timeline, hierarchy, formula breakdown, chart, callouts) and one checkpoint per section, all validated, anchored, bounded and drawn locally by the reader.
5b. **Teach** (D65): a separate pass writes the roadmap and the teaching layer (overview, deep dives, worked examples, analogies, connections, pitfalls, summaries) for the final lecture, never changing it. **Refresh** (D66): editing a block rebuilds only the visuals, checkpoints and teaching built from it (fingerprints in `DesignLayer.basis`).
6. **File**: finished notes go straight into their lesson (a faithful version first, then the compose task). The side-by-side review screen is only used if the destination vanished meanwhile.
7. **Publish**: write a new `lesson_version`, update the FTS index, and log activity.

## 5. Prompt-injection defenses
- Document content reaches the model only as data, either as images or inside clearly delimited `<document>` sections. The system prompt states that the content is untrusted.
- Tools are off (`--tools ""`), with no Bash, Write, Web or MCP. The worst case is wrong text, which output validation and the review step catch.
- Outputs are schema-validated. Unknown fields are rejected. The app checks ids against the DB, so the model cannot address records outside the task's scope.
- The model never triggers actions directly. CORTANA "actions" (create cards, plan, calendar) are typed proposals that the app applies, and the user confirms any that are destructive or external.

## 6. Chat context
- Lesson scope: the current version's lecture blocks, CORTANA's enrichment and the student's notes, each with a short key (`[n12]`).
- Subject and global scope: everything if it fits the budget (60k characters); otherwise the most relevant blocks (Persian-normalized lexical scoring, with neighbours), then an even spread across lessons, plus a lesson outline. FTS replaces the scoring in Phase 8.
- The model returns segments `{text, cites[], outside}`. The app maps keys to `{lessonId, blockId, layer}`; a segment whose cites can't be verified is relabeled "outside your notes".
- Memory (student-approved) goes in a `<memory>` section; the reply language follows the script of the student's message.
- Each conversation's history is stored in the DB and replayed as compact context. Claude Code sessions are not reused.

## 7. Search
- FTS5 with a custom normalization step (Arabic and Persian letter variants, ZWNJ, diacritics removed, Persian/Arabic/Latin digits unified).
- Natural-language queries are rewritten by CORTANA into FTS queries plus filters, then reranked. Without AI, search falls back to plain FTS.
- `SearchProvider` is a protocol so an embedding-based provider and a knowledge graph can be added later.
