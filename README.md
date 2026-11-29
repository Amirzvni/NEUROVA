<p align="center"><img src="docs/brand/neurova-lockup.png" alt="NEUROVA" width="560"></p>

# NEUROVA

A personal, AI-powered university companion for macOS. NEUROVA turns handwritten Apple Pencil notes (Persian, English, math) into accurate, structured, readable lessons. Its built-in study assistant, **CORTANA**, runs on your own Claude Code installation.

> Status: **Phase 8 complete.** Search everything (Persian spelling variants and digits match either way), ask CORTANA to search by meaning, see related lessons, and plan your study around the time you really have. Calendar and Reminders only get the items you approve. Next: final reliability, security and release work. See [state.md](state.md).

## Install (DMG)
1. Download `NEUROVA-<version>.dmg`, open it, and drag **NEUROVA** into **Applications**.
2. On first launch macOS says Apple could not verify it, because NEUROVA is a personal app without a paid Apple Developer ID. Go to **System Settings → Privacy & Security → Open Anyway**. You only do this once.
3. For CORTANA's AI features, install [Claude Code](https://docs.claude.com/claude-code) and log in with your Claude account (`claude`, then log in).

Requires macOS 15 or later, on Apple Silicon or Intel.

## Features
Already working:
- **Search everything** (⌘K): lessons, lecture lines, your notes, flashcards, quizzes, chats, memory, dates and imports. «ي/ی», «ك/ک», half-spaces and Persian/English digits all match. "Ask CORTANA" turns a question into the right keywords in Persian and English; plain search always works offline. Each lesson shows related lessons and the words they share
- **Study planner**: tell NEUROVA how many minutes you have on each weekday. It plans card reviews, exam preparation (with a practice exam the day before), assignments by their due dates and unread lessons, never fills a day beyond your time, and warns when something won't fit. Move, shorten, finish or remove anything. Exams, assignments and sessions go to Calendar or Reminders only when you confirm each one
- **Exam preparation**: pick the exam and its lessons. CORTANA organizes your notes into a revision guide that quotes your lines word for word (each linked to the lesson), adds short labeled summaries, and keeps your own notes. A "study first" list ranks topics by your actual card and quiz results, with the reason for each. Practice exams lean on your weak topics and are always marked as practice, not the real exam. Export the guide as PDF
- **Flashcards and quizzes** from one lesson, several, or a whole subject. CORTANA writes them from your lecture notes only, and anything not backed by a line of your notes is rejected. Tap "See in notes" on any card or question
- **Spaced repetition (FSRS-6)**, checked against the official reference implementation, with Again/Hard/Good/Easy and the next interval shown on each button. Just looking at a card never changes its schedule
- **Practice quizzes**: multiple choice, true/false and short answers with instant feedback and a short explanation. CORTANA grades short answers (a wrong sign counts as wrong); if she is unavailable, you grade yourself against the expected answer
- **Progress**: study streak, 30-day activity, lessons read, recall rate, quiz accuracy and topics to strengthen, per subject and per learning space, all computed from your real reviews and answers
- **Chat with CORTANA** about one lesson (side panel in the reader), a whole subject, or everything. Answers are short, in the language you write in, and cite the exact spot in your notes; tap a citation to jump there. Anything from outside your notes is clearly marked. Each lesson and subject keeps its own conversation, saved on your Mac
- **Shifts**: Start Shift and CORTANA loads her memory, resumes unfinished work and shows what needs you. End Shift and she finishes or safely pauses the current step and writes a short report. Unfinished work is never reported as done. Pause or resume any task yourself
- **Memory**: preferences, goals and facts CORTANA keeps in mind across shifts. She only remembers something from chat if you say yes
- **Lesson reader**: textbook layout with LaTeX math and Persian typography, table of contents, search, highlights, bookmarks, reading options, and "show original handwriting" for any line
- **Three separate layers**: your lecture content, CORTANA's additions (blue, capped and removable), and your personal notes (yellow, never touched by AI)
- **CORTANA organizes each lesson** into sections, rejoins formulas split across tiles, and removes duplicates. A validator guarantees nothing from your notes is lost or reworded
- **Version history** with diff and restore (nothing is ever deleted), Publish, and paginated PDF export
- **Import Inbox**: drop Freeform PDFs, notebook photos (JPEG/PNG/HEIC) or pasted text, or use "Open With → NEUROVA". Originals are stored read-only, and exact and near-duplicate files are detected
- **CORTANA reads your notes with Claude vision** (no OCR). Huge Freeform boards are cut into readable tiles. Every formula and number is read twice independently, and anything uncertain is flagged
- **Review before anything is added**: your handwriting beside the transcription, one-click fixes for flagged readings, and an Approve button that stays disabled until every flag is checked
- Suggests the right subject and lesson number, and waits safely when Claude is offline, logged out or rate-limited
- Learning spaces → terms → subjects → lessons: create, edit, reorder, Trash with restore, and permanent delete only after confirmation
- A lesson library per subject: numbered lesson path, next-number suggestion, duplicate warnings, exam dates with countdowns
- English and Persian UI, with full right-to-left layout and the Vazirmatn font, plus Solar Hijri dates in Persian
- Playful "clay 3D" design system, an original mascot (2D and real-time 3D), and the app icon
- Local SQLite database with migrations, a daily backup, a backup before every upgrade, and an integrity check on launch
- Claude Code engine: detects whether it's installed and logged in, checks model availability, streams responses, enforces timeouts, supports cancellation, and runs with every tool disabled

Planned:
- Final polish: reliability drills, security review, performance and accessibility

## Technology
Swift 6 · SwiftUI · GRDB (SQLite) · RealityKit · PDFKit · Vision · Claude Code CLI. No other AI providers. Everything stays local.

Architecture: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). Development rules: [CLAUDE.md](CLAUDE.md).

## Development setup
Requirements: Xcode 26+ (free), [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`), and Claude Code. No Apple Developer account is needed.
```sh
git clone git@github.com:Amirzvni/NEUROVA.git && cd NEUROVA
xcodegen generate        # creates NEUROVA.xcodeproj from project.yml
open NEUROVA.xcodeproj   # run the NEUROVA scheme
```

## Build a shareable DMG
```sh
./scripts/make-dmg.sh    # runs tests, builds a universal Release, writes dist/NEUROVA-<version>.dmg
```

## Test
```sh
cd Packages/NeurovaKit && swift test                         # unit + process tests (uses a fake claude CLI)
NEUROVA_LIVE_CLAUDE=1 swift test --filter LiveClaudeTests    # opt-in: against your real Claude Code
```

## Data & privacy
All data lives in `~/Library/Application Support/NEUROVA/`, readable only by your user account. Your notes are sent to Claude only through Claude Code, and only for tasks you start. Claude Code runs with all tools disabled: no shell, no file access, no web, no plugins.

## Credits
- Persian font: [Vazirmatn](https://github.com/rastikerdar/vazirmatn) by Saber Rastikerdar, licensed under the SIL Open Font License (`App/Resources/Fonts/Vazirmatn-OFL.txt`).
- Database: [GRDB.swift](https://github.com/groue/GRDB.swift) (MIT).

---
Created by Amir Rezvani ❤️
