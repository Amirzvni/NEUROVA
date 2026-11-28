# NEUROVA — state & roadmap

_Last updated: 2026-11-28_

## Overview
NEUROVA is a native macOS learning companion. CORTANA is the AI study assistant inside it and runs on the user's Claude Code installation.
The core loop is: handwritten Freeform notes → import → accurate, reviewed, structured lessons → reading, chat, flashcards, quizzes, and exam preparation.

## Current phase
**Phase 0: Discovery & architecture.** Documents are drafted and **awaiting user approval**.

## Overall completion
| Phase | Name | Status |
|---|---|---|
| 0 | Discovery & architecture | 🟡 Drafted, awaiting approval |
| 1 | Foundation, engine core & visual identity | ⚪ Not started |
| 2 | Campus, term, subject & lesson management | ⚪ Not started |
| 3 | Import inbox & document processing | ⚪ Not started |
| 4 | Lesson generation & reader | ⚪ Not started |
| 5 | CORTANA agent, shifts & chat | ⚪ Not started |
| 6 | Learning system (cards, quizzes, FSRS) | ⚪ Not started |
| 7 | Exam preparation | ⚪ Not started |
| 8 | Search & planning | ⚪ Not started |
| 9 | Reliability, security & release | ⚪ Not started |

## Environment (verified 2026-11-28)
- macOS 27.2.1, Apple Silicon (arm64)
- Xcode 27.2, Swift 6.4.2
- Claude Code 2.1.332 at `~/.local/bin/claude`, logged in through claude.ai (team plan). `claude auth status` returns JSON.
- `claude-opus-5-5` validated with a live no-tools probe, which succeeded.
- Homebrew, git, node 22 and python 3.11 are available. **Not installed:** `gh`, `xcodegen`, `swiftlint`.
- Apple Vision OCR languages include Arabic but **not Persian**.
- **The project folder was empty and is not a git repository** (no `.git`, no remote).

## Phase descriptions & acceptance criteria

### Phase 0: Discovery & architecture
- [x] Inspect the folder, git, and toolchain
- [x] Validate the Claude Code CLI flags, auth detection, and model id
- [x] Check Vision OCR language support
- [x] Write CLAUDE.md, state.md, README.md, docs/ARCHITECTURE.md, and .gitignore
- [ ] User approves the architecture and roadmap
- [ ] Git repository and remote are confirmed or initialized, and the first commit is pushed

### Phase 1: Foundation, engine core & visual identity
Change from the brief: the Claude Code process layer (`ClaudeEngine`) moves here from Phase 5, because Phase 3 depends on it.
- Create the XcodeGen project, the `NeurovaKit` package and its modules, and the app target
- Build the design system: color, type, spacing, radii, "clay 3D" component style, and motion tokens
- Create the original NEUROVA logo, app icon, and mascot (procedural RealityKit model plus 2D poses)
- Add a sidebar shell, dashboard, settings, footer, and fa/en localization with RTL/LTR switching
- Set up the GRDB database with migration v1 for hierarchy and settings, daily backup, and an integrity check on launch
- Implement `ClaudeEngine`: binary discovery, auth status, model probe, stream-json parsing, timeouts, cancellation, and failure classification
- Run the image-input spike (inline stream-json images vs. `Read` in the job dir) and record the decision

**Acceptance**
1. `xcodebuild` builds the app with zero errors, and it launches to a working dashboard and settings screen.
2. Switching the language to Persian mirrors the layout. Persian text uses Vazirmatn, and mixed fa/en strings render correctly (screenshot check).
3. Settings shows the Claude Code status (installed, logged in, login expiry) and a model picker. Choosing an unavailable model shows a clear error and keeps the previous model.
4. `swift test` passes, covering the engine with a fake `claude` script for success, malformed stream, crash, timeout, cancel, not-logged-in, and usage-limit cases, plus migration v1 on an empty DB and a reopened DB, and backup/restore round trip.
5. No engine argument path can include the bypass flags. A test asserts this.
6. Logo, icon, and mascot are original files in the repo, and the footer is visible.

### Phase 2: Campus, term, subject & lesson management
- CRUD for campuses, terms, subjects, and lessons, with reordering, trash/restore, and confirmations
- Lesson library per subject, ordered chronologically, with a next-number suggestion
- Exam dates per subject (a basic `calendar_item`)

**Acceptance**
1. All CRUD operations persist across relaunch.
2. Deleting moves the item to trash, it can be restored, and permanent deletion asks for confirmation. Cascading deletes are tested.
3. The next lesson number suggestion is correct when gaps or renumbered lessons exist (unit tests).
4. Every screen renders correctly in fa and en.
5. Repository tests and migration v2 tests pass.

### Phase 3: Import inbox & document processing
- Drag-and-drop, file picker, and paste for PDF, PNG/JPEG, and text, with magic-byte validation and size limits
- Content-addressed original store, page rendering, Vision English OCR, and perceptual hashes
- Exact and near-duplicate detection, with a prompt to the user when a duplicate is found
- AI routing that suggests the campus, term, subject, and lesson number, which the user confirms
- AI transcription with per-block confidence, an independent second pass on math, and review flags
- Persistent job queue (`agent_task`) with idempotent steps and a `waiting_for_ai` state

**Acceptance**
1. Originals are byte-identical after import (hash verified) and read-only. Re-importing the same file is detected.
2. Killing the app during processing and relaunching resumes the task without duplicating steps (test plus manual check).
3. With Claude Code logged out or offline, imports stay queued with a clear status and resume once Claude Code is available again.
4. At least five real Freeform PDFs from `Fixtures-private/` (Persian, English, mixed, math-heavy) are processed. Every math block is either correct or flagged, and the results are recorded in this file.
5. Prompt-injection fixtures (text that says "ignore instructions…") produce normal transcription output with no behavior change.
6. Nothing is published without user confirmation.

### Phase 4: Lesson generation & reader
- Compose step that builds the lecture layer from the transcription, with a bounded enrichment layer and validators
- Review screen: source page beside the extracted block, flag resolution, and inline editing
- Reader: offline template with KaTeX and Vazirmatn, table of contents, in-lesson search, highlights, bookmarks, personal notes, source links, and reading preferences
- Version history with diff and restore, and PDF export

**Acceptance**
1. The three layers are visually distinct, can be edited independently, and are stored separately (tests).
2. Every lecture block links to its source page, and one click opens the page at that region.
3. Enrichment is at most 25% of lecture words by default. Tests show the validator rejects violations.
4. Mixed RTL/LTR paragraphs with inline and display math render correctly in a fixture suite (snapshot tests).
5. Restoring an old version creates a new version, and no version is ever lost.
6. PDF export works offline and keeps the math and Persian text.

### Phase 5: CORTANA agent, shifts & chat
- CORTANA identity and personality prompts, kept model-independent
- Task manager UI, Start Shift / End Shift, pause and resume, shift reports, and agent memory
- Lesson, subject, and global chat with citations and persistent history

**Acceptance**
1. Start Shift loads memory, lists unfinished tasks with next actions, and resumes the tasks that are eligible.
2. End Shift completes even when a task throws or the process hangs (forced kill after timeout). It produces a report and never marks unfinished work as completed (tests).
3. A crash or quit mid-task followed by relaunch leaves the task recoverable, with no duplicated completed steps.
4. Chat answers cite lessons and blocks and mark information from outside the notes. History survives relaunch, and each subject keeps its own conversation.
5. Persona checks: replies default to 1–3 sentences and match the user's language. This is reviewed against a fixed prompt set.

### Phase 6: Learning system
- Flashcard and quiz generation from one lesson, several lessons, or a whole subject, with source links
- FSRS scheduling, review sessions, interactive quizzes with evaluation and short explanations
- Weak-topic tracking and per-subject and per-campus progress dashboards, built only from real activity

**Acceptance**
1. The FSRS implementation matches the reference test vectors.
2. Review history persists, and opening a card without rating it changes nothing.
3. Every generated card or question links to a source block, and cards whose source cannot be found are rejected.
4. Dashboards reproduce exactly from the `activity_event`, `review_log`, and `quiz_answer` tables (tests).

### Phase 7: Exam preparation
**Acceptance**
1. The user chooses the lesson scope. The output document follows the three-layer and traceability rules.
2. Topic priority uses actual weak-topic data, and the reasons are shown.
3. Practice exams are labeled as practice. The app makes no claims about real exam questions.

### Phase 8: Search & planning
**Acceptance**
1. Global FTS search covers every entity type, and Persian normalization is tested (ي/ی, ك/ک, ZWNJ, digits).
2. Natural-language queries are rewritten by CORTANA, and plain FTS still works without AI.
3. The study planner respects the declared availability and deadlines, and plans can be adjusted.
4. Nothing is written to Calendar or Reminders without explicit per-action approval (EventKit).

### Phase 9: Reliability, security & release
**Acceptance**
1. Backup/restore drill and DB corruption recovery drill are documented and pass.
2. A security review checklist is complete: engine flags, logging, file permissions, injection suite, and destructive-action confirmations.
3. Performance: a 100-page PDF imports without UI hangs (main thread less than 100 ms per frame in Instruments), and memory stays bounded.
4. Accessibility: VoiceOver labels, Dynamic Type in the reader, and Reduce Motion are respected.
5. A signed release build (Developer ID or local) works, and the docs are final.

## Completed tasks
- 2026-11-28: Phase 0 discovery, environment verification, and documentation drafts.

## Pending tasks
- User approval of the architecture and roadmap
- Git setup (see blockers)
- Sample real lecture notes from the user for `Fixtures-private/`

## Current blockers
1. **No git repository or remote.** The brief says one exists, but `/Users/amirsmac/Desktop/NEUROVA` has no `.git` folder. The user needs to provide the remote URL or approve `git init`.
2. `gh` CLI is not installed. It is only needed for GitHub operations beyond `git push`.

## Key technical decisions
| # | Decision | Reason |
|---|---|---|
| D1 | Persian handwriting is extracted with Claude multimodal, and Vision is used only for English and layout | Vision has no Persian support (verified) |
| D2 | Two independent passes on math, and disagreements become review flags | A wrong sign or exponent must never pass silently |
| D3 | `claude` runs with no tools, restricted mode, no MCP, no settings, and no session persistence | Least privilege and prompt-injection containment |
| D4 | CORTANA memory lives in the NEUROVA DB, not in Claude Code sessions | Model-independent and recoverable |
| D5 | No App Sandbox, with Hardened Runtime | Required to spawn the user's `claude` binary |
| D6 | The reader uses an offline WKWebView with KaTeX | Best bidi and math rendering, plus native PDF export |
| D7 | GRDB/SQLite instead of SwiftData | Explicit migrations, FTS5, online backup |
| D8 | ClaudeEngine moved to Phase 1 | Import processing depends on it |
| D9 | XcodeGen for the project file | Reviewable, merge-friendly |

## Risks
- **Handwriting accuracy** on messy Persian and math is the biggest product risk. It is mitigated by the second pass, review flags, and side-by-side review, and needs real samples early.
- **Subscription usage limits** on the team plan: a large import is many calls. The app queues work, can use a cheaper model for routing, and shows a cost estimate before large jobs.
- **CLI drift**: flags and output events may change between Claude Code versions. The app records the version, tests parsing tolerance, and degrades clearly instead of failing silently.
- **3D asset quality**: original assets are procedural RealityKit models plus layered vector illustrations, not studio-modeled 3D.

## Next actions
1. User reviews and approves the plan and answers the open questions.
2. Set up git per the user's answer, then commit Phase 0 docs (`📝 docs: add project architecture and roadmap`).
3. Start Phase 1.
