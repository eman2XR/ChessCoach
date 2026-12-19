import CoachCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The entry in Learn for the positions the player saved.
struct SavedPositionsSection: View {
    @Environment(AppModel.self) private var model
    let openBoard: () -> Void

    var body: some View {
        Section {
            NavigationLink {
                SavedPositionsPage(openBoard: openBoard)
            } label: {
                let count = model.savedPositions.positions.count
                Label(count == 0 ? "My positions" : "My positions: \(count) saved", systemImage: "bookmark")
            }
        } footer: {
            Text("Save a position from the board's view button to come back to it, add notes, or export it.")
        }
    }
}

/// Every saved position, newest first.
struct SavedPositionsPage: View {
    @Environment(AppModel.self) private var model
    let openBoard: () -> Void

    var body: some View {
        StudyForm {
            if model.savedPositions.positions.isEmpty {
                Section {
                    Text("No saved positions yet. On the board, tap the view button and choose Save position.")
                        .foregroundStyle(Theme.cream.opacity(0.75))
                }
            } else {
                Section {
                    ForEach(model.savedPositions.positions) { saved in
                        NavigationLink {
                            SavedPositionDetail(position: saved, openBoard: openBoard)
                        } label: {
                            SavedPositionRow(position: saved)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { model.savedPositions.remove(model.savedPositions.positions[index].id) }
                    }
                }
            }
        }
        .navigationTitle("My positions")
    }
}

/// A saved position in the list: a small board, where it came from and the start of the notes.
struct SavedPositionRow: View {
    let position: SavedPosition

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            MiniBoardView(fen: position.fen, size: 72)
            VStack(alignment: .leading, spacing: 4) {
                Text(position.title)
                    .font(.headline)
                    .lineLimit(2)
                Text("\(position.source) · \(position.sideToMove)")
                    .font(.footnote)
                    .foregroundStyle(Theme.cream.opacity(0.7))
                if !position.note.isEmpty {
                    Text(position.note)
                        .font(.footnote)
                        .foregroundStyle(Theme.cream.opacity(0.85))
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// One saved position: the board, the notes, practicing it again, and its exports.
struct SavedPositionDetail: View {
    @Environment(AppModel.self) private var model
    let position: SavedPosition
    let openBoard: () -> Void
    @State private var note = ""
    @State private var showsAnswer = false
    @State private var copied = false

    var body: some View {
        StudyForm {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    MiniBoardView(fen: position.fen, size: 300, coordinates: true)
                        .frame(maxWidth: .infinity)
                    Text("\(position.source) · \(position.sideToMove) · saved \(position.date.formatted(.dateTime.month(.abbreviated).day()))")
                        .font(.footnote)
                        .foregroundStyle(Theme.cream.opacity(0.7))
                    if let intro = position.intro {
                        Text(intro)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 6)
                Button("Practice it on the board", systemImage: "play.fill") {
                    openBoard()
                    Task { await model.practice(position) }
                }
            }

            Section("Notes") {
                TextField("What to remember about this position", text: $note, axis: .vertical)
                    .lineLimit(3...10)
            }

            if position.answerSAN != nil || position.explanation != nil {
                Section {
                    DisclosureGroup("Answer", isExpanded: $showsAnswer) {
                        if let san = position.answerSAN {
                            Text(san).font(Theme.serif(.title3, weight: .semibold))
                        }
                        if let explanation = position.explanation {
                            Text(explanation).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            Section {
                ShareLink(item: currentPosition.pgn, preview: SharePreview("\(position.title) (PGN)")) {
                    Label("Share as PGN", systemImage: "doc.text")
                }
                ShareLink(item: position.fen, preview: SharePreview("\(position.title) (FEN)")) {
                    Label("Share as FEN", systemImage: "textformat")
                }
                if let image = renderedImage {
                    ShareLink(item: image, preview: SharePreview(position.title, image: image)) {
                        Label("Share as image", systemImage: "photo")
                    }
                }
                Button(copied ? "Copied" : "Copy FEN", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    #if canImport(UIKit)
                    UIPasteboard.general.string = position.fen
                    #endif
                    copied = true
                }
            } header: {
                Text("Export")
            } footer: {
                Text("PGN opens in any chess app and keeps your notes and the answer. FEN is the position alone.")
            }

            Section {
                Button("Delete this position", systemImage: "trash", role: .destructive) {
                    model.savedPositions.remove(position.id)
                }
            }
        }
        .navigationTitle(position.title)
        .onAppear { note = position.note }
        .onChange(of: note) { model.savedPositions.updateNote(note, for: position.id) }
    }

    /// The position with the notes as they are now, for the PGN.
    private var currentPosition: SavedPosition {
        var copy = position
        copy.note = note
        return copy
    }

    /// The board as a picture, with the title and side to move under it.
    @MainActor
    private var renderedImage: Image? {
        let renderer = ImageRenderer(content: PositionImageCard(position: currentPosition))
        renderer.scale = 2
        #if canImport(UIKit)
        guard let image = renderer.uiImage else { return nil }
        return Image(uiImage: image)
        #else
        return nil
        #endif
    }
}

/// What the exported picture shows: the board with coordinates, and a caption.
struct PositionImageCard: View {
    let position: SavedPosition

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MiniBoardView(fen: position.fen, size: 480, coordinates: true)
            Text(position.title)
                .font(.system(size: 22, weight: .semibold, design: .serif))
            Text("\(position.source) · \(position.sideToMove)")
                .font(.system(size: 16, design: .serif))
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 520, alignment: .leading)
        .background(Color(red: 0.97, green: 0.94, blue: 0.87))
        .foregroundStyle(Color(red: 0.2, green: 0.14, blue: 0.08))
    }
}
