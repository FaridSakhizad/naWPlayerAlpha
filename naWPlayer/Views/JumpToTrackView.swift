import SwiftUI

/// Winamp-style "Jump to file": type part of a song title, pick a match, it plays.
/// Searches the list as it is currently shown (same order), by what the rows show:
/// title and artist.
struct JumpToTrackView: View {
    let tracks: [AudioTrack]
    let currentTrackID: AudioTrack.ID?
    let onJump: (AudioTrack) -> Void
    @Environment(\.playerTheme) private var theme
    @State private var query = ""
    @State private var index: TrackJumpSearch.Index?
    @FocusState private var isFieldFocused: Bool

    private var results: [AudioTrack] {
        guard let index else { return tracks }
        return index.matches(query)
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(theme.palette.mutedText)
                    TextField("Song or artist", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .focused($isFieldFocused)
                        .onSubmit {
                            // Return plays the first match, like Enter in Winamp.
                            if let first = results.first {
                                onJump(first)
                            }
                        }
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(theme.palette.mutedText)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear")
                    }
                }
            }

            Section {
                if results.isEmpty {
                    Text("No matching songs")
                        .font(.subheadline)
                        .foregroundStyle(theme.palette.mutedText)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                } else {
                    ForEach(results) { track in
                        Button {
                            onJump(track)
                        } label: {
                            JumpToTrackRow(track: track, isCurrent: track.id == currentTrackID)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .navigationTitle("Jump to Song")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if index == nil {
                index = TrackJumpSearch.Index(tracks: tracks)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                isFieldFocused = true
            }
        }
    }
}

private struct JumpToTrackRow: View {
    let track: AudioTrack
    let isCurrent: Bool
    @Environment(\.playerTheme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isCurrent ? theme.palette.accent : Color.primary)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.caption)
                    .foregroundStyle(theme.palette.mutedText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(formatTime(track.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(theme.palette.mutedText)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Matching for Jump to Song. Every word of the query must appear somewhere in the
/// title or artist (what a row shows), in any order, ignoring case and diacritics
/// ("ё" matches "е", "e" matches "é"). "depeche enjoy" finds Enjoy the Silence.
enum TrackJumpSearch {
    struct Index {
        private let entries: [(track: AudioTrack, key: String)]

        init(tracks: [AudioTrack]) {
            // Folded once when the sheet opens; filtering per keystroke is then cheap.
            entries = tracks.map { ($0, TrackJumpSearch.fold($0.title + "\n" + $0.artist)) }
        }

        func matches(_ query: String) -> [AudioTrack] {
            let words = TrackJumpSearch.fold(query)
                .split(whereSeparator: { $0.isWhitespace })
                .map(String.init)
            guard !words.isEmpty else { return entries.map(\.track) }
            return entries
                .filter { entry in words.allSatisfy { entry.key.contains($0) } }
                .map(\.track)
        }
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
