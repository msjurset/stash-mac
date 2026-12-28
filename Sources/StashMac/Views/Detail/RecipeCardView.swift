import SwiftUI
import AppKit

/// Uniform, distraction-free Recipe Card displayed in the detail pane for any item
/// with extracted `RecipeData` metadata. Strips away blog preamble, ads, and clutter
/// so every recipe in Stash shares a clean, scannable layout with interactive
/// ingredient checklists and a one-click "Start Cooking" wizard launcher.
struct RecipeCardView: View {
    @Environment(StashStore.self) private var store
    @Environment(AIPrefsStore.self) private var aiPrefs

    let item: StashItem
    let recipe: RecipeData
    var onStartCooking: (_ scaleFactor: Double) -> Void
    var onVerifyIngredients: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @State private var checkedIngredients: Set<String> = []
    @State private var copiedFeedback = false
    @State private var isRefreshingRecipe = false
    @State private var showResetConfirm = false
    @State private var scaleFactor: Double = 1.0

    private var baseServings: Double? {
        RecipeScaler.parseBaseServings(from: recipe.yield)
    }

    private var isScaled: Bool {
        abs(scaleFactor - 1.0) >= 0.001
    }

    private var scaledRecipe: RecipeData {
        RecipeScaler.scale(recipe: recipe, factor: scaleFactor)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cardHeader

            if hasMetaStrip {
                Divider()
                metaStrip
            }

            Divider()

            // Main body: Ingredients + Instructions inside a ScrollView for popover/popout presentation
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !recipe.ingredients.isEmpty {
                        ingredientsSection
                    }

                    if !recipe.ingredients.isEmpty && !recipe.instructions.isEmpty {
                        Divider()
                    }

                    if !recipe.instructions.isEmpty {
                        instructionsSection
                    }

                    if let nutrition = recipe.nutrition, !nutrition.isEmpty {
                        Divider()
                        nutritionSection(nutrition)
                    }

                    if !recipe.cookHistory.isEmpty {
                        Divider()
                        cookLogSection
                    }
                }
                .padding(18)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.orange.opacity(0.3), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.06), radius: 6, x: 0, y: 2)
        .confirmationDialog(
            "Reset Recipe Card from Original Source?",
            isPresented: $showResetConfirm,
            titleVisibility: .visible
        ) {
            Button("Reset from Original Source", role: .destructive) {
                isRefreshingRecipe = true
                Task {
                    _ = await store.extractRecipeForItem(
                        item,
                        prefs: aiPrefs,
                        forceResetFromOriginalSource: true
                    )
                    isRefreshingRecipe = false
                }
            }
            Button("Sync from Notes (Keep Edits)") {
                isRefreshingRecipe = true
                Task {
                    _ = await store.extractRecipeForItem(
                        item,
                        prefs: aiPrefs,
                        forceResetFromOriginalSource: false
                    )
                    isRefreshingRecipe = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let sourceDesc = (item.url?.isEmpty == false) ? "the original webpage URL" : "the raw OCR scan text"
            if recipe.isVerified {
                Text("This recipe has already been verified. Resetting from \(sourceDesc) will discard your verified ingredient and step edits and mark the recipe as Unverified.")
            } else {
                Text("Resetting will rebuild the Recipe Card directly from \(sourceDesc), ignoring any edits made in Notes.")
            }
        }
    }

    // MARK: - Header

    private var cardHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "fork.knife")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.orange)
                        Text("RECIPE CARD")
                            .font(.system(size: 10, weight: .bold))
                            .kerning(0.8)
                            .foregroundStyle(.orange)
                        if let cuisine = recipe.cuisine, !cuisine.isEmpty {
                            Text("•")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text(cuisine.uppercased())
                                .font(.system(size: 10, weight: .semibold))
                                .kerning(0.5)
                                .foregroundStyle(.secondary)
                        }
                        if let category = recipe.category, !category.isEmpty {
                            Text("•")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text(category.uppercased())
                                .font(.system(size: 10, weight: .semibold))
                                .kerning(0.5)
                                .foregroundStyle(.secondary)
                        }
                        if let onVerifyIngredients {
                            Button(action: onVerifyIngredients) {
                                HStack(spacing: 4) {
                                    Image(systemName: recipe.isVerified ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                        .font(.system(size: 10, weight: .bold))
                                    Text(recipe.isVerified ? "VERIFIED" : "UNVERIFIED · CLICK TO VERIFY")
                                        .font(.system(size: 9, weight: .bold))
                                        .kerning(0.4)
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background((recipe.isVerified ? Color.green : Color.orange).opacity(0.18), in: Capsule())
                                .foregroundStyle(recipe.isVerified ? Color.green : Color.orange)
                            }
                            .buttonStyle(.plain)
                            .focusable(false)
                            .pointingHandCursor()
                        }
                    }

                    Text(recipe.title)
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)

                    if let author = recipe.author, !author.isEmpty {
                        Text("By \(author)")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                HStack(spacing: 10) {
                    if !recipe.instructions.isEmpty {
                        Button {
                            onStartCooking(scaleFactor)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "flame.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                Text("Start Cooking")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color.orange, in: Capsule())
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .pointingHandCursor()
                        .help("Open step-by-step Cooking Assistant (advance steps with Spacebar)")
                    }

                    PhoneHandoffButton(
                        payload: .from(item: item),
                        label: "Send to Tablet",
                        controlSize: .regular,
                        preferredTargetKind: "tablet",
                        iconName: "ipad.landscape"
                    )

                    Menu {
                        Button {
                            if RecipePDFGenerator.copyPDFToClipboard(for: scaledRecipe, item: item) {
                                triggerCopiedFeedback(message: "Copied Recipe PDF")
                            }
                        } label: {
                            Label("Copy Recipe PDF", systemImage: "doc.richtext")
                        }
                        Button {
                            RecipePDFGenerator.savePDFWithPanel(for: scaledRecipe, item: item)
                        } label: {
                            Label("Save Recipe PDF…", systemImage: "arrow.down.doc")
                        }
                        Button {
                            RecipePDFGenerator.presentShareSheet(for: scaledRecipe, item: item)
                        } label: {
                            Label("Share Recipe PDF…", systemImage: "square.and.arrow.up")
                        }
                        Divider()
                        Button {
                            copyToClipboard(scaledRecipe.formattedIngredientsPlaintext)
                        } label: {
                            Label("Copy Ingredients List", systemImage: "list.bullet.clipboard")
                        }
                        Button {
                            copyToClipboard(scaledRecipe.formattedMarkdown)
                        } label: {
                            Label("Copy Full Recipe (Markdown)", systemImage: "doc.on.doc")
                        }
                        if !checkedIngredients.isEmpty {
                            Divider()
                            Button("Uncheck All Ingredients") {
                                checkedIngredients.removeAll()
                            }
                        }
                        Divider()
                        Button {
                            isRefreshingRecipe = true
                            Task {
                                _ = await store.extractRecipeForItem(
                                    item,
                                    prefs: aiPrefs,
                                    forceResetFromOriginalSource: false
                                )
                                isRefreshingRecipe = false
                            }
                        } label: {
                            Label("Re-extract Recipe (Keep Edits)", systemImage: "arrow.clockwise")
                        }
                        Button {
                            showResetConfirm = true
                        } label: {
                            Label("Reset from Original Source…", systemImage: "arrow.counterclockwise")
                        }
                        Divider()
                        Button(role: .destructive) {
                            Task {
                                await store.removeRecipe(for: item.id)
                            }
                        } label: {
                            Label("Remove Recipe Card", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: copiedFeedback ? "checkmark.circle.fill" : "square.and.arrow.up.circle")
                            .font(.title3)
                            .foregroundStyle(copiedFeedback ? .green : .secondary)
                            .frame(width: 24, height: 24)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .focusable(false)
                    .help("Share or export Recipe PDF")

                    if let onClose {
                        Button(action: onClose) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .pointingHandCursor()
                        .help("Close Recipe Card (Esc)")
                    }
                }
            }

            if let desc = recipe.description, !desc.isEmpty {
                Text(desc)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
        }
        .padding(18)
        .background(Color.orange.opacity(0.05))
    }

    // MARK: - Metadata Strip

    private var hasMetaStrip: Bool {
        true
    }

    private var cookedSummaryValue: String? {
        guard let last = recipe.cookHistory.last else { return nil }
        let count = recipe.cookHistory.count
        if count == 1 {
            return "1× (\(last.formattedDate))"
        }
        return "\(count)× (last \(last.formattedDate))"
    }

    private var metaStrip: some View {
        HStack(spacing: 24) {
            if let prep = recipe.prepTime, !prep.isEmpty {
                metaBadge(icon: "clock", label: "PREP TIME", value: prep)
            }
            if let cook = recipe.cookTime, !cook.isEmpty {
                metaBadge(icon: "flame", label: "COOK TIME", value: cook)
            }
            if let total = recipe.totalTime, !total.isEmpty {
                metaBadge(icon: "hourglass", label: "TOTAL TIME", value: total)
            }
            if let cooked = cookedSummaryValue {
                metaBadge(icon: "checkmark.seal.fill", label: "COOKED", value: cooked)
            }
            Spacer()
            ServingsScalerControl(
                baseYield: recipe.yield,
                scaleFactor: $scaleFactor
            )
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.02))
    }

    private func metaBadge(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
                Text(value)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
            }
        }
    }

    // MARK: - Ingredients

    private var ingredientsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Ingredients", systemImage: "basket.fill")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text("(\(recipe.ingredients.count))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let onVerifyIngredients {
                    Button(action: onVerifyIngredients) {
                        HStack(spacing: 4) {
                            Image(systemName: recipe.isVerified ? "checkmark.seal.fill" : "checklist.checked")
                            Text(recipe.isVerified ? "Verified (Edit)" : "Verify Ingredients…")
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background((recipe.isVerified ? Color.green : Color.orange).opacity(0.15), in: Capsule())
                        .foregroundStyle(recipe.isVerified ? Color.green : Color.orange)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .pointingHandCursor()
                }
                Spacer()
                if !checkedIngredients.isEmpty {
                    Button("Clear (\(checkedIngredients.count))") {
                        checkedIngredients.removeAll()
                    }
                    .font(.caption)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .focusable(false)
                }
            }

            let grouped = groupIngredients(scaledRecipe.ingredients)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(grouped, id: \.section) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        if let sec = group.section, !sec.isEmpty {
                            Text(sec)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.orange)
                                .padding(.top, 2)
                        }
                        ForEach(Array(group.items.enumerated()), id: \.offset) { idx, ing in
                            let key = "\(group.section ?? "")-\(idx)"
                            let isChecked = checkedIngredients.contains(key)
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 16))
                                    .foregroundStyle(isChecked ? Color.orange : Color.secondary.opacity(0.6))
                                    .padding(.top, 1)
                                Text(ing.text)
                                    .font(.system(size: 15))
                                    .strikethrough(isChecked, color: .secondary)
                                    .foregroundStyle(isChecked ? .secondary : .primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if isChecked {
                                    checkedIngredients.remove(key)
                                } else {
                                    checkedIngredients.insert(key)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private struct IngredientGroup {
        let section: String?
        let items: [RecipeIngredient]
    }

    private func groupIngredients(_ list: [RecipeIngredient]) -> [IngredientGroup] {
        var groups: [IngredientGroup] = []
        var currentSection: String? = nil
        var currentItems: [RecipeIngredient] = []

        for item in list {
            if item.section != currentSection && !currentItems.isEmpty {
                groups.append(IngredientGroup(section: currentSection, items: currentItems))
                currentItems = []
            }
            currentSection = item.section
            currentItems.append(item)
        }
        if !currentItems.isEmpty {
            groups.append(IngredientGroup(section: currentSection, items: currentItems))
        }
        return groups
    }

    // MARK: - Instructions

    private var instructionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Instructions", systemImage: "list.number")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text("(\(recipe.instructions.count) steps)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }

            VStack(alignment: .leading, spacing: 14) {
                let steps = scaledRecipe.instructions
                ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                    let rawTitle = step.displayTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let prevTitle = idx > 0 ? steps[idx - 1].displayTitle?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
                    let nextTitle = idx + 1 < steps.count ? steps[idx + 1].displayTitle?.trimmingCharacters(in: .whitespacesAndNewlines) : nil

                    // If multiple consecutive steps share the same title (mirroring ingredient section headers),
                    // show it ONCE as a group header above the steps instead of repeating it bold on every step.
                    let isRepeatedTitleGroup: Bool = {
                        guard let t = rawTitle, !t.isEmpty else { return false }
                        let matchesPrev = prevTitle?.caseInsensitiveCompare(t) == .orderedSame
                        let matchesNext = nextTitle?.caseInsensitiveCompare(t) == .orderedSame
                        return matchesPrev || matchesNext
                    }()

                    let effectiveSection: String? = {
                        if let sec = step.section?.trimmingCharacters(in: .whitespacesAndNewlines), !sec.isEmpty {
                            return sec
                        }
                        return isRepeatedTitleGroup ? rawTitle : nil
                    }()
                    let prevEffectiveSection: String? = {
                        guard idx > 0 else { return nil }
                        if let sec = steps[idx - 1].section?.trimmingCharacters(in: .whitespacesAndNewlines), !sec.isEmpty {
                            return sec
                        }
                        if let pt = prevTitle, !pt.isEmpty {
                            let prevPrev = idx > 1 ? steps[idx - 2].displayTitle?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
                            let matchesPrevPrev = prevPrev?.caseInsensitiveCompare(pt) == .orderedSame
                            let matchesCur = rawTitle?.caseInsensitiveCompare(pt) == .orderedSame
                            if matchesPrevPrev || matchesCur { return pt }
                        }
                        return nil
                    }()

                    let showInlineTitle: Bool = {
                        guard let t = rawTitle, !t.isEmpty else { return false }
                        if isRepeatedTitleGroup { return false }
                        if let sec = effectiveSection, sec.caseInsensitiveCompare(t) == .orderedSame { return false }
                        return true
                    }()

                    VStack(alignment: .leading, spacing: 6) {
                        if let sec = effectiveSection, !sec.isEmpty,
                           (idx == 0 || prevEffectiveSection?.caseInsensitiveCompare(sec) != .orderedSame) {
                            Text(sec.uppercased())
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.orange)
                                .padding(.top, idx == 0 ? 0 : 6)
                        }

                        HStack(alignment: .top, spacing: 12) {
                            Text("\(step.stepNumber)")
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                                .foregroundStyle(.orange)
                                .frame(width: 28, height: 28)
                                .background(Color.orange.opacity(0.14), in: Circle())

                            VStack(alignment: .leading, spacing: 4) {
                                if showInlineTitle, let title = rawTitle {
                                    Text(title)
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(.primary)
                                }
                                Text(step.text)
                                    .font(.system(size: 15))
                                    .foregroundStyle(.primary.opacity(0.92))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .lineSpacing(3)
                                    .textSelection(.enabled)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Nutrition

    private func nutritionSection(_ nutrition: [String: String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("NUTRITION")
                .font(.system(size: 10, weight: .bold))
                .kerning(0.6)
                .foregroundStyle(.secondary)

            FlowLayout(spacing: 8) {
                ForEach(nutrition.keys.sorted(), id: \.self) { key in
                    if let val = nutrition[key] {
                        HStack(spacing: 4) {
                            Text(key.capitalized + ":")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(val)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.05), in: Capsule())
                    }
                }
            }
        }
    }

    // MARK: - Cook Log

    private var cookLogSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label("Cook Log", systemImage: "flame.fill")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text("(\(recipe.cookHistory.count))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }

            RecipeCookSummaryPanel(item: item, recipe: recipe, compact: false)
        }
    }

    private func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        triggerCopiedFeedback(message: nil)
    }

    private func triggerCopiedFeedback(message: String?) {
        if let message {
            ToastCenter.shared.show(message, kind: .success)
        }
        copiedFeedback = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copiedFeedback = false
        }
    }
}
