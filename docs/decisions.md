# Decisions

Why the project is the way it is. Add a new entry instead of silently reversing one.
Entries marked *(inferred)* were reconstructed from the code — confirm or correct them.

## 2026-12 · Target audience on iPhone 7 → iOS 16 now, iOS 15 later

**Context.** The intended users are on iPhone 7, which stops at iOS 15.8. Apple's
current Xcode still supports an iOS 15 deployment target, and App Store uploads will
require at least iOS 15 from April 2027.

**Decision.** Finish the player on iOS 16 first, then backport to iOS 15. Until then,
every iOS 16 API goes through `Supporting/Compat.swift`, and iOS 17+ APIs are not used,
so the backport stays roughly a one-day job. Run a one-off performance spike on a real
iPhone 7 midway through development, not at the end.

**Consequences.** No Observation framework or SwiftData. When Apple eventually raises
the minimum above iOS 15, the App Store keeps serving the last compatible build to
iPhone 7 users, so raising the target later doesn't strand them.

## AVAudioEngine instead of AVPlayer *(inferred)*

**Why.** The 10-band EQ needs `AVAudioUnitEQ` in an engine graph; `AVPlayer` has no
equivalent insert point.

**Cost.** We own things AVPlayer does for free: restarting the engine after
interruptions and hardware changes, tracking position from the render clock, and
(eventually) gapless playback by pre-scheduling the next segment.

## JSON snapshot instead of Core Data / SwiftData *(inferred)*

**Why.** The library is small (tracks + playlists), SwiftData is iOS 17+, and a single
versioned `library.json` with a backup copy is easy to reason about and recover.

**Rule.** Model changes require a migration and a `schemaVersion` bump (see AGENTS.md).

## Two import modes: copy vs link in place *(inferred)*

Copy is robust (the file lives in the app sandbox). Linking keeps the user's storage
free but depends on security-scoped bookmarks, which can go stale or point to files
that were moved or deleted. Both are supported; copy is the safer default.

## 2026-12 · Playback position is separate from the player

`PlaybackProgress` is its own `ObservableObject`, read from the engine clock. Keeping
it on `AudioPlayerService` re-rendered every observing view twice a second, which is
unacceptable on the target hardware.

## 2026-12 · Folder import is non-recursive; linked folders use one bookmark

**Context.** The typical "Music" folder holds hundreds of loose files (favourite
tracks) next to per-artist subfolders. Picking 500 files one by one is unusable, and
recursive scans of large trees are where other players hang or crash.

**Decision.** "Add a folder" imports only the audio files directly inside it; to add a
subfolder, the user picks that subfolder. In link mode the folder gets one
security-scoped bookmark (`LibraryFolder`) and its tracks are stored as folder ID +
relative path, instead of one bookmark per file. Library schema bumped to v2.

**Consequences.** One grant covers the whole folder; moving the folder only needs that
one bookmark refreshed. A future "rescan folder" can build on `LibraryFolder`.
Recursive import, if ever added, must be opt-in and streamed.

## 2026-12 · Linking is the default; link imports are two-phase

**Context.** Importing 691 songs by link took ~15 minutes: over 80% were only in
iCloud, and the import downloaded, validated and read tags of each file before adding
it. Copying would also have kept a second copy of every file inside the app.

**Decision.** New users import by link by default (files stay where the user keeps
them; copy remains an option). A link import only records where each file is, with its
file name as the title, so hundreds of files appear in seconds; iCloud downloads them in
the background, and tags and artwork are filled in as they arrive (`MetadataEnricher`).
Damaged files are found when played. Copy mode is unchanged for now.

**Consequences.** Tracks can show a file name and a cloud icon for a while. A deleted
or moved-away file stops playing; this needs to be visible ("remove missing files" in
the roadmap).

## 2026-12 · No synced folders for now

"Select Folder With Tracks" stays a one-time add: it takes the tracks that are in the
folder at that moment and does not watch it. Synced ("connected") folders come later,
once the basic player is done; open questions for then: tracks removed from the library
coming back on rescan, files that disappear while in playlists, and subfolders.
`LibraryFolder` is kept so that sync can build on it.
