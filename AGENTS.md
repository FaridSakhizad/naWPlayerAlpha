# naWPlayer — guide for AI agents

Local music player for iPhone (SwiftUI + AVAudioEngine). Plays audio files the user
imports from Files; no streaming, no accounts, no network. iPhone only.

**Read `docs/decisions.md` before changing anything architectural.**

## Hard constraints

1. **iOS version.** The target audience is on **iPhone 7 (max iOS 15.8)**.
   Deployment target is iOS 16.0 for now; a backport to iOS 15 is planned once the
   player is feature-complete. Keep that backport cheap:
   - Every iOS 16+ SwiftUI API goes through a wrapper in `naWPlayer/Supporting/Compat.swift`
     (`AppNavigation`, `LabeledRow`, `.compactSheet()`, `.appNavigationDestination()`).
     Need a new iOS 16 API? Add a wrapper there first, with an iOS 15 fallback note.
   - **No iOS 17+ APIs.** In particular: `@Observable` / Observation, SwiftData,
     two-parameter `onChange`, `ContentUnavailableView`, `scrollPosition`, TipKit.
     Use `ObservableObject` + `@Published`.
   - Do not change the deployment target.
2. **New files must be added to `naWPlayer.xcodeproj/project.pbxproj` by hand.**
   The project does NOT use file-system-synchronized groups. A new `.swift` file needs
   a `PBXFileReference`, a `PBXBuildFile`, an entry in its group, and an entry in the
   Sources build phase. Renames/deletes need the same edits. Otherwise it silently
   isn't compiled.
3. **User data compatibility.** `AudioTrack` and `Playlist` are `Codable` and persisted
   in `Documents/library.json` (`LibraryStore`, `LibrarySnapshot.schemaVersion`).
   Renaming, removing or retyping a stored property breaks existing libraries.
   Any model change = add a migration + bump `schemaVersion`. New properties must
   decode when missing (optional or custom `init(from:)`).
4. **No third-party dependencies** without asking first. The app uses only Apple
   frameworks today.

## Architecture

- `Services/` — playback, audio session, persistence, import. **UI-free and
  iOS 15-compatible; keep it that way.** Newer-OS niceties belong in `Views/` only.
- `AudioPlayerService` (`@MainActor`, `ObservableObject`) is the single playback
  façade used by views. It composes `AudioEngineService` (AVAudioEngine graph:
  player node → 10-band EQ → mixer), `TrackPlaybackScheduler`, `PlaybackQueue`,
  `AudioSessionService`, `NowPlayingService`, `RemoteCommandService`.
- `LibraryStore` (`@MainActor`) owns tracks, playlists and linked folders and saves
  JSON snapshots (with a backup copy). Schema history is documented on
  `LibrarySnapshot`; current version is 2.
- Track storage (`TrackStorageLocation`): `.sandbox` (copied into the app),
  `.externalBookmark` (one linked file), `.folderItem` (a file inside a linked
  `LibraryFolder`, stored as folder ID + relative path). Always resolve through
  `TrackFileResolver`, which also refreshes stale bookmarks.
- `AudioCodecRegistry` is the extension point for new formats.
- Injected at the app root as environment objects: `LibraryStore`,
  `AudioPlayerService`, `PlaybackProgress`, `ThemeManager`.

## Playback invariants (each one was a real bug)

- The engine must be running before `playerNode.play()` — otherwise an ObjC exception
  crashes the app. Use `AudioEngineService.play()`, which restarts the engine.
  The system stops the engine on interruptions and hardware changes; playback resumes
  by **rescheduling from the last position**, not by calling play on the old segment.
- **Audio session:** never `setActive` on the main thread and never at launch
  (activating stops other apps' audio). Go through `AudioPlayerService.withActiveSession`,
  which activates once, off the main thread, right before playback starts.
  `AudioSessionService.isActive` is only a cache: the system can deactivate a
  suspended app's session silently. Engine start failures
  (`AudioEngineServiceError.engineStartFailed`) therefore mark it inactive and retry
  once after reactivation; returning to the foreground while paused also clears it.
  Never show such failures as "file damaged".
- `playbackToken` guards completion callbacks: `playerNode.stop()` fires the old
  segment's completion. Any new scheduling path must refresh the token.
- Playback position comes from the engine's render clock
  (`AudioEngineService.currentTime`), not wall-clock time.
- Position lives in `PlaybackProgress`, a separate `ObservableObject`. Never make it
  `@Published` on `AudioPlayerService` — that re-renders the whole UI twice a second.
- Now Playing info is updated on state changes and seeks only, never from the timer.
- **No in-app volume.** The phone's volume (buttons, Control Center) is the only one;
  the engine always plays at 1.0. Don't add a volume slider back: a second volume on
  top of the system's confused users. In-app gain, if needed, belongs in the EQ as a
  preamp.
- Hot UI state (position, levels) must not be `@Published` on `AudioPlayerService`:
  every subscriber, including the whole library list, re-renders on each change.
  Sliders keep a local draft while dragging and commit on release.
- Compare tracks by `id`, not `==` (`==` compares every field, including metadata
  and bookmark data, so it breaks after an edit).
- Moving within the queue uses `PlaybackQueue.moveTo(index:)`; `setTracks` replaces
  the queue and resets the shuffle order.
- Linked (bookmarked) files are security-scoped: every
  `startAccessingSecurityScopedResource()` needs a matching stop (see `TrackFileAccess`).

## Import invariants

Bulk import must survive 500+ files, some of them still in iCloud.

- `ImportManager` runs the job (3 files in parallel, saves every 25 tracks, cancel,
  retry, background-time request); `DocumentImportService` imports one file.
- Open the document picker with `asCopy: false`. With `asCopy: true` the system copies
  and downloads every picked file before returning — no progress, no cancel.
- Files not yet downloaded from iCloud are downloaded by us, with a timeout; reads go
  through `NSFileCoordinator`. Never read a picked file without both. iCloud helpers
  live in `CloudFile`.
- Storage is bounded: iCloud prefetch is a sliding window (`prefetchWindow`), never the
  whole selection; in copy mode the iCloud copy we downloaded is evicted after copying;
  imports never go below `CloudFile.storageReserve` free (preflight + per-file check).
- Linked files can be evicted by iOS at any time. Playback downloads them on demand
  (`PlaybackError.needsDownload`) — never treat "not downloaded" as "missing".
- Folder import is **non-recursive by design** (`DocumentImportService.audioFiles(inFolder:)`):
  only files directly inside the picked folder. Listing reads metadata only and maps
  iOS 15/16 iCloud placeholders (`.Song.mp3.icloud`) to real names. Files from a picked
  folder are accessed through the folder's security scope (`Item.scopeURL`).
- **Link mode is two-phase** (and the default): `DocumentImportService.linkQuickly`
  stores a bookmark/folder item with the file name as title and
  `metadataPending = true` — no download, no `AVAudioFile` validation — and asks iCloud
  to download the file (the system keeps downloading while the app is suspended).
  `MetadataEnricher` then reads tags/artwork as files arrive, off the main thread, with
  backoff polling. Keep phase 1 free of anything that reads file contents. Copy mode is
  still one-phase (download → copy → validate → tags).
- Tag text goes through `TagTextRepair`. Two cases: UTF-8 decoded as Latin-1/CP1252
  (any language; fixed per field, only when the bytes are valid UTF-8) and Windows-1251
  decoded as Latin-1 (common in Russian MP3s; repaired per track: one clear field
  decides for short ones). It also trims and collapses whitespace, NULs and invisible
  marks, so " Infinity" doesn't sort first. Existing libraries are repaired on load. Keep Western
  accented names untouched — there are tests for both directions. Other legacy
  encodings (CP1250, Shift-JIS, GBK…) are planned via Foundation's detector plus a
  manual "Fix Encoding…" action, not more hand-written heuristics.
- Duplicates are skipped by `AudioTrack.sourceFingerprint` ("name|size"), which also makes
  re-running an interrupted import safe.
- Artwork is stored downscaled (600 px JPEG), never as the original embedded image.

## Up Next and Stop after current

- **Play Next** (row swipe / long-press menu) appends to `PlaybackQueue.upNext`, first
  in, first out like Winamp's queue. Up Next songs play before the list continues; while
  one plays, `currentIndex` stays on the list song that played before it, so the list
  resumes right after that song. Always move with `advance(...)`, never with
  `nextIndex` + `moveTo` directly, or Up Next is skipped. Picking another song keeps
  Up Next; deleting a track removes it from Up Next too.
- **Stop After This Song** (long press on Play/Pause) is `stopsAfterCurrent`: when the
  song ends the player moves to the next song without starting it, and the flag clears.
- The line under the format info shows both states; tapping it undoes them.

## UI terminology

Use exactly these user-facing names: **Select Tracks** (pick individual files),
**Select Folder With Tracks** (pick a folder), and the setting **Copy Music Into App**
(a toggle, off by default = tracks are linked). Don't reintroduce "import mode", "link",
"Add Files" or "Add Folder" wording in the UI.

Track rows show title and artist only — no album (owner's request). **Jump to Song**
(in the library next to Sort, and on an open playlist) is Winamp's "Jump to file": searches what the rows show (title and
artist) over the list as currently sorted; picking a match (or Return for the first one)
plays it and scrolls to it. Settings → Track List: **Show Play Button** (on by default) and
**Play Track On** Double Tap (default) / Single Tap — row views read these via
`@AppStorage(TrackListSettingKey…)` and use `.trackRowTaps(...)`, don't hand-roll gestures.

## Performance

The target device is an A10 with 2 GB RAM and an aged battery. Avoid work on the main
thread in lists, decode artwork at display size rather than full resolution, and don't
add periodic timers that touch the whole view tree.

## Build & verify

```sh
xcodebuild -project naWPlayer.xcodeproj -scheme naWPlayer \
  -destination 'generic/platform=iOS Simulator' build

# Unit tests (any available iPhone simulator; list them with `xcrun simctl list devices available`)
xcodebuild -project naWPlayer.xcodeproj -scheme naWPlayer \
  -destination 'platform=iOS Simulator,name=<iPhone model>' test
```

Unit tests live in `naWPlayerTests/` (XCTest, `@testable import naWPlayer`). That folder is
a file-system-synchronized group: **new test files are picked up automatically, no
pbxproj edit** (unlike the app target, see constraint 2). Pure logic gets tests when
touched: `PlaybackQueue`, `LibraryStore` (use `LibraryStore(directory:)` with a temp dir,
never the real Documents folder), import helpers. Library schema changes need a test
that loads a fixture of the previous version.

Audio behavior must be checked on a real device; when you change playback code, list
which of these the user should re-run:

1. Play → incoming call → end call → press play.
2. Connect / disconnect AirPods or wired headphones while playing.
3. Shuffle with repeat off on 5–6 tracks: each plays once, then playback stops.
4. Previous while shuffled; seeking from the lock screen.

## Don't

- Don't touch `DerivedData/`, `.idea/`, or `xcuserdata`.
- Don't reformat or reorganize files you aren't otherwise changing.
