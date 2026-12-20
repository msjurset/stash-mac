import SwiftUI

/// Compact aggregate rating & scrollable, editable Cook Log panel displayed
/// beside the 128×128 thumbnail on recipe detail views (and reusable in Recipe Card).
struct RecipeCookSummaryPanel: View {
    @Environment(StashStore.self) private var store

    let item: StashItem
    let recipe: RecipeData
    /// Compact mode sits flush beside the 128pt thumbnail; full mode is used inside RecipeCardView.
    var compact: Bool = true

    @State private var editingIndex: Int? = nil
    @State private var draftRating: Int = 0
    @State private var draftNote: String = ""
    @State private var isAddingNew: Bool = false
    @State private var editorFocusTrigger: Int = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            aggregateHeader

            if isAddingNew {
                inlineEditorRow(
                    title: "New Cook Entry",
                    onSave: {
                        let ratingToSave = draftRating > 0 ? draftRating : nil
                        let noteToSave = draftNote
                        isAddingNew = false
                        Task {
                            await store.logRecipeCooked(
                                for: item.id,
                                recipe: recipe,
                                rating: ratingToSave,
                                note: noteToSave
                            )
                        }
                    },
                    onCancel: {
                        isAddingNew = false
                    }
                )
            }

            if recipe.cookHistory.isEmpty && !isAddingNew {
                Text("Cook notes and taste ratings will appear here each time you make this recipe.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                if compact {
                    Spacer(minLength: 0)
                }
            } else if !recipe.cookHistory.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        let indexed = Array(recipe.cookHistory.enumerated()).reversed()
                        ForEach(Array(indexed), id: \.offset) { originalIdx, entry in
                            if editingIndex == originalIdx {
                                inlineEditorRow(
                                    title: entry.formattedDate,
                                    onSave: {
                                        let ratingToSave = draftRating > 0 ? draftRating : nil
                                        let noteToSave = draftNote
                                        editingIndex = nil
                                        Task {
                                            await store.updateCookEntry(
                                                at: originalIdx,
                                                for: item.id,
                                                recipe: recipe,
                                                rating: ratingToSave,
                                                note: noteToSave
                                            )
                                        }
                                    },
                                    onCancel: {
                                        editingIndex = nil
                                    }
                                )
                            } else {
                                cookEntryRow(index: originalIdx, entry: entry)
                            }
                        }
                    }
                    .padding(.trailing, 2)
                }
                .frame(maxHeight: listMaxHeight)
            }
        }
        .padding(compact ? 10 : 0)
        .frame(maxWidth: .infinity, minHeight: compact ? 128 : nil, alignment: .topLeading)
        .background {
            if compact {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.primary.opacity(0.025))
            }
        }
        .overlay {
            if compact {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.secondary.opacity(0.16), lineWidth: 1)
            }
        }
        .onAppear {
            consumePendingRatingDeepLinkIfNeeded()
        }
        .onChange(of: store.pendingRatingCookAt) { _, _ in
            consumePendingRatingDeepLinkIfNeeded()
        }
        .onChange(of: item.id) { _, _ in
            editingIndex = nil
            isAddingNew = false
            consumePendingRatingDeepLinkIfNeeded()
        }
    }

    private var listMaxHeight: CGFloat {
        if compact {
            return (editingIndex != nil || isAddingNew) ? 160 : 86
        }
        return (editingIndex != nil || isAddingNew) ? 260 : 200
    }

    // MARK: - Header

    private var aggregateHeader: some View {
        HStack(spacing: 8) {
            if let avg = recipe.averageRating {
                aggregateStarsView(average: avg)
                Text(String(format: "%.1f", avg))
                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                    .foregroundStyle(.primary)

                let ratedCount = recipe.ratedCookEntries.count
                let totalCooks = recipe.cookHistory.count
                Text(summarySubtitle(ratedCount: ratedCount, totalCooks: totalCooks))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                aggregateStarsView(average: 0)
                let totalCooks = recipe.cookHistory.count
                Text(totalCooks == 0
                     ? "No ratings yet"
                     : "\(totalCooks) \(totalCooks == 1 ? "cook" : "cooks") · unrated")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if editingIndex == nil && !isAddingNew,
               let pendingIdx = recipe.pendingUnratedRecentCookIndex() {
                Button {
                    beginEditing(index: pendingIdx)
                } label: {
                    Label("How did it taste?", systemImage: "star.bubble.fill")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Rate your recent cook and add tasting notes")
            }

            if !isAddingNew {
                Button {
                    editingIndex = nil
                    draftRating = 0
                    draftNote = ""
                    isAddingNew = true
                    editorFocusTrigger += 1
                } label: {
                    Label("Log Cook", systemImage: "plus")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .focusable(false)
                .help("Manually log a cook session with rating and notes")
            }
        }
    }

    private func summarySubtitle(ratedCount: Int, totalCooks: Int) -> String {
        if ratedCount == totalCooks {
            return "(\(totalCooks) \(totalCooks == 1 ? "cook" : "cooks"))"
        }
        return "(\(ratedCount) rated · \(totalCooks) \(totalCooks == 1 ? "cook" : "cooks"))"
    }

    private func aggregateStarsView(average: Double) -> some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { star in
                let threshold = Double(star)
                let symbol: String = {
                    if average >= threshold - 0.25 {
                        return "star.fill"
                    } else if average >= threshold - 0.75 {
                        return "star.leadinghalf.filled"
                    } else {
                        return "star"
                    }
                }()
                Image(systemName: symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(average > 0 && symbol != "star" ? Color.orange : Color.secondary.opacity(0.35))
            }
        }
    }

    // MARK: - Cook Entry Row

    private func cookEntryRow(index: Int, entry: RecipeCookEntry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(entry.formattedDate)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)

                if let r = entry.rating, r >= 1 {
                    HStack(spacing: 1) {
                        ForEach(1...5, id: \.self) { star in
                            Image(systemName: star <= r ? "star.fill" : "star")
                                .font(.system(size: 10))
                                .foregroundStyle(star <= r ? Color.orange : Color.secondary.opacity(0.3))
                        }
                    }
                } else {
                    Text("Unrated")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                }

                Spacer(minLength: 4)

                Button {
                    beginEditing(index: index)
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Edit rating & cook note")

                Button {
                    if editingIndex == index {
                        editingIndex = nil
                    }
                    Task {
                        await store.deleteCookEntry(at: index, for: item.id, recipe: recipe)
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary.opacity(0.75))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Delete cook log entry")
            }

            if let note = entry.note, !note.isEmpty {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Inline Editor

    private func inlineEditorRow(
        title: String,
        onSave: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.orange)

                HStack(spacing: 3) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            draftRating = (draftRating == star) ? 0 : star
                        } label: {
                            Image(systemName: star <= draftRating ? "star.fill" : "star")
                                .font(.system(size: 13))
                                .foregroundStyle(star <= draftRating ? Color.orange : Color.secondary.opacity(0.4))
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help(draftRating == star ? "Clear rating" : "Rate \(star) star\(star == 1 ? "" : "s")")
                    }
                }

                Spacer(minLength: 4)

                Button("Save") {
                    onSave()
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.mini)
                .focusable(false)

                Button("Cancel") {
                    onCancel()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .focusable(false)
            }

            FilterField(
                placeholder: "How did it taste? Any tweaks for next time…",
                text: $draftNote,
                font: .systemFont(ofSize: 12),
                wraps: true,
                autoFocus: true,
                focusTrigger: editorFocusTrigger,
                onSubmit: {
                    onSave()
                },
                onKey: { key in
                    if key == .escape {
                        onCancel()
                        return true
                    }
                    return false
                }
            )
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color.orange.opacity(0.6), lineWidth: 1)
            )
        }
        .padding(8)
        .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - Helpers

    private func beginEditing(index: Int) {
        guard index >= 0 && index < recipe.cookHistory.count else { return }
        isAddingNew = false
        let entry = recipe.cookHistory[index]
        draftRating = entry.rating ?? 0
        draftNote = entry.note ?? ""
        editingIndex = index
        editorFocusTrigger += 1
    }

    private func consumePendingRatingDeepLinkIfNeeded() {
        guard store.pendingRatingItemID == item.id else { return }
        let targetCookAt = store.pendingRatingCookAt
        store.pendingRatingItemID = nil
        store.pendingRatingCookAt = nil

        if let targetCookAt,
           let matchIdx = recipe.cookHistory.lastIndex(where: { $0.cookedAt == targetCookAt }) {
            beginEditing(index: matchIdx)
        } else if let pendingIdx = recipe.pendingUnratedRecentCookIndex() {
            beginEditing(index: pendingIdx)
        } else if !recipe.cookHistory.isEmpty {
            beginEditing(index: recipe.cookHistory.count - 1)
        }
    }
}
