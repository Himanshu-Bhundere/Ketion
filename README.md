# Ketion

Ketion is a modern, offline-first, cross-platform note-taking and knowledge base application built with Flutter, designed for high performance, rich multimedia capture, and seamless cross-platform sharing.

---

## Key Features

### 1. Block-Based Rich Text Editor
* **Modular Block Architecture:** Headings, paragraphs, task lists / checkboxes, numbered and bulleted lists, toggles, tables (with bold heading rows), quotes, dividers, callouts, and web link blocks (`webLink`).
* **Multimedia Blocks:** Inline images, native video playback (`video_player` / `video_player_win`), audio player (`just_audio`) with inline captions and duration/scrubbing controls, and PDF/file attachments, with live upload/download progress overlays and modal progress indicators for local saves.
* **Math & Code:** LaTeX / KaTeX mathematical equations (`flutter_math_fork`) and syntax-highlighted code blocks.
* **Interactive Editing & Reordering:** Reorder blocks with native desktop and mobile drag gestures, floating formatting/reordering toolbar on mobile and focused desktop views, cross-platform Backspace deletion for embedded image, video, audio, PDF, and file blocks, improved tap-to-focus and toggle exit handling, and resilient offline mutation persistence.

### 2. Universal Cross-Platform Share Target
* **iOS Share Extension (`KetionShareExtension`):** Native App Extension accepting images, videos/movies (`public.movie`, `public.video`, `com.apple.quicktime-movie`), PDFs, URLs, and plain text directly from Apple Photos, Safari, Instagram, Files, and third-party apps via dynamic App Group resolution (`group.com.example.ketion`) with chunked pasteboard ingestion, iCloud file coordination, and `ketion://share` fallback handling.
* **Android Share Target:** Responds to `ACTION_SEND` and `ACTION_SEND_MULTIPLE` for `image/*`, `video/*`, `audio/*`, `application/pdf`, and `text/plain`. Offloads Content URI and virtual stream ingestion to a background executor with expanded MIME-to-extension normalization.
* **Windows Drag & Drop and CLI:** Supports OLE desktop drop (`desktop_drop`, `super_drag_and_drop`), file URI parsing (including localhost/UNC/drive paths), and command-line file arguments on application launch.
* **Smart Routing:** Shared content attaches to the currently active note or prompts the picker, persisting shared URLs as `webLink` blocks without interrupting your workflow.

### 3. Floating Assistive Ball (Quick Capture)
* **Android Floating Bubble:** Background overlay service (`AssistiveBallService`) with draggable assistive ball and floating quick-note dialog (`SYSTEM_ALERT_WINDOW` / foreground service).
* **Windows Floating Overlay:** Custom Win32 topmost window (`assistive_ball_window.cpp`) with DWM modern rounded corners for distraction-free quick capture over any running application.
* **Overlay Media Support:** Standalone floating note previews and embedded audio sliders are wrapped in an isolated `Overlay` so rich multimedia blocks render properly above the main `Navigator`.

### 4. Offline-First Storage & Cloud Synchronization
* **Local-First Database:** Powered by Drift (SQLite) with SQLite FTS5 for instant full-text search across all notes, tags, and block content (automatically cleared when navigating away).
* **Lists, Favorites & Organization:** Notion-style synced lists (`collections` / `page_collections`) on Home alongside Today's Schedule (all notes remain accessible on the Notes page), with independent expand/collapse toggles for Homepage **Pages** and Windows sidebar **Home**, list renaming, non-empty list deletion guards, drag-and-drop note moves between lists, an existing-list picker when creating notes, case-insensitive duplicate-list reuse, Favorites filtering, multi-colored tags, and trash/restore support.
* **Windows Tabbed Editor:** Open, switch, close (with save/flush guards), and drag-reorder multiple note tabs inside the desktop workspace without hiding the sidebar.
* **Backup & Restore:** Packages the SQLite database and media attachments into a ZIP archive with safe pending-restore handling on restart.
* **Google Drive Sync:** Bidirectional background and manual sync via Google Drive API with automatic conflict resolution, offline write queues, streamed attachment upload/download progress (reporting success only after remote media downloads complete), off-thread image optimization without duplicate local thumbnails, reference-counted local and remote Drive deletion when removing blocks or emptying Trash, cooperative cancellation with disabled sync/sign-out controls while active, sync-guard dialogs before deleting notes or media mid-sync, and iOS fresh-install Keychain auth clearing.

### 5. Native Android Widgets
* **Quick Note Widget:** One-tap entry into a new note from the home screen.
* **Recent Notes Widget:** Scrollable list of recently edited notes with direct deeplinks.
* **Sync Status Widget:** Live indicator of cloud sync and pending local modifications backed by an isolated snapshot database (`widget_snapshot.sqlite`).

### 6. Timezone-Aware Reminders & Full-Screen Alarms
* Exact alarms (`SCHEDULE_EXACT_ALARM`, `USE_FULL_SCREEN_INTENT`) with full-screen ringing UI, audio alerts, occurrence-aware snoozing, device boot auto-rescheduling (`BOOT_COMPLETED`), and Windows toast action hardening.
* **Cross-Platform Alarm Ringing:** Foreground alarm watcher triggers the ringing screen across Windows, Android, and iOS (bringing the Windows window to front), backed by iOS `UNUserNotificationCenter` foreground delegate presentation and time-sensitive interruption levels.
* **Quick Creation:** Dedicated Reminders FAB without mobile shell overlap, with access to all notes when linking a reminder.

### 7. Multi-Format Import & Export
* Export entire notes or workspaces to **PDF** (embedding page cover image, icon, and customizable layout via `printing`), **Markdown**, and **HTML**.

### 8. Self-Hosted Online Web Publishing (Notion-Style)
* **Editor Publish Popover:** One-tap **Publish** button in the note editor top bar that creates an unguessable 256-bit random URL (`/p/<slug>`) and opens an anchored popover with **Copy**, **Open**, **Update**, and **Unpublish** actions (responsive icon indicator on narrow screens, plus automatic unpublish when moving a note to Trash).
* **Auto-Update:** Automatically republishes edits to live notes after a short debounce (and flushes on editor exit), deduplicating unchanged media via SHA-256 checksums.
* **Viewer-Only Server (`publish_server/`):** Zero-dependency Node.js 22 (`node:sqlite`) server deployed behind Caddy (auto-HTTPS) on Oracle Cloud Always Free VM + attached Block Volume. Serves **only** published pages with Ketion-matched light/dark theming, accent colors, font scaling, cover offset framing, interactive toggles, checklists, callouts, tables, code copy, KaTeX math, lightbox images, HTTP `206` Range media streaming, Open Graph previews, strict `404` for everything else, and `noindex, nofollow`.
* **Google Drive Large-File Fallback:** Automatically routes files larger than `1 GB` (or when Oracle storage reaches `85%`, both configurable in Settings) through the user's Google Drive, proxying Range streams server-side with automatic Drive `/preview` fallback and permission cleanup on unpublish.
* **Build-Time & Settings Config:** Reads optional `PUBLISH_SERVER_URL` and `PUBLISH_API_KEY` from `--dart-define` / GitHub Actions Secrets with secure on-device overrides and live storage quota inspection under **Settings → Web Publishing**.

---

## Tech Stack & Architecture

Ketion follows **Clean Architecture** principles with strict separation into Domain, Data, and Presentation layers:

```
lib/
├── core/                  # Core utilities, theme, router (GoRouter), database bootstrap
│   ├── database/          # Drift SQLite database schema and DAOs
│   ├── router/            # GoRouter configuration and route guards
│   └── theme/             # Material Design 3 tokens and typography
└── features/
    ├── assistive_ball/    # Floating ball UI and platform method channels
    ├── blocks/            # Domain entities and state for content blocks
    ├── collections/       # Folder and notebook management
    ├── editor/            # SuperEditor integration and custom block builders
    ├── home/              # Home workspace state, desktop tabs, and list toggles
    ├── import_export/     # PDF, Markdown, and HTML generators
    ├── incoming_share/    # Unified share receiver coordinator and providers
    ├── media/             # Image/audio/video pickers and local cache storage
    ├── pages/             # Page metadata, favorites, archiving, and trash
    ├── publish/           # Self-hosted web publishing client, Drive fallback, and editor popover
    ├── reminders/         # Notification scheduler and alarm ringing service
    ├── search/            # Full-Text Search (FTS5) queries
    ├── settings/          # Themes, accent colors, database backup/restore
    ├── sync/              # Google Drive OAuth2 and synchronization engine
    └── tags/              # Multi-colored tagging system
```

* **Framework:** [Flutter](https://flutter.dev) (Dart 3.x)
* **State Management:** [Riverpod](https://riverpod.dev) (`flutter_riverpod`)
* **Local Database:** [Drift](https://drift.simonbinder.eu/) + `sqlite3_flutter_libs`
* **Navigation:** [GoRouter](https://pub.dev/packages/go_router)
* **Editor Core:** [SuperEditor](https://pub.dev/packages/super_editor)
* **Media & Audio:** `just_audio`, `video_player`, `video_player_win`, `image_picker`, `file_picker`
* **Notifications:** `flutter_local_notifications`, `timezone`

---

## Platform Details

| Platform | Minimum Version | Native Capabilities |
| :--- | :--- | :--- |
| **iOS** | iOS 14.0+ | Share Extension (`.appex`), App Groups, Custom Document Types, Files audio picker (`.mp3`, `.m4a`, `.wav`, `.aac`, `.flac`), SceneDelegate file dispatch, foreground notification delegate |
| **Android** | Android 8.0+ (API 26+) | Foreground Service Overlay, Glance AppWidgets, Exact Alarm Receiver, Content Resolver stream ingestion |
| **Windows** | Windows 10+ (x64) | Win32 Assistive Ball Window, DWM rounded corners, OLE Drag & Drop, Inno Setup installer |

---

## Getting Started

### Prerequisites
* Flutter SDK (3.x or higher)
* Android Studio / Xcode / Visual Studio (C++ workload for Windows)
* CocoaPods (for iOS dependencies)

### Setup & Installation

1. **Clone the repository:**
   ```bash
   git clone https://github.com/example/ketion.git
   cd ketion
   ```

2. **Install Flutter packages:**
   ```bash
   flutter pub get
   ```

3. **Run code generation (Drift, Freezed, JSON):**
   ```bash
   dart run build_runner build --delete-conflicting-outputs
   ```

---

## Building and Running

### iOS
```bash
cd ios
pod install
cd ..
flutter run -d ios
```
*Note for Share Extension:* Ensure both `Runner` and `KetionShareExtension` targets share the same Development Team and App Group (`group.com.example.ketion`) in Xcode.
*Note for iOS Alarms:* For custom background alarm audio on iOS, bundle a `<= 30s` `.caf` file in `ios/Runner` via Xcode and reference it in notification details.

### Android
```bash
flutter run -d android
```
To build a release APK:
```bash
flutter build apk --release
```

### Windows Desktop
```bash
flutter run -d windows
```
To create a Windows Release build:
```bash
flutter build windows --release
```
To package into an installer, compile `packaging/windows/ketion.iss` using Inno Setup.

---

## License

This project is licensed under the MIT License - see the LICENSE file for details.
