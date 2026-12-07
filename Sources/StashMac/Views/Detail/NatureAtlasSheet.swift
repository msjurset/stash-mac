import AppKit
import SwiftUI
import WebKit

/// Full-featured resizable & maximizable sheet hosting the interactive
/// Biogeographic & Seasonality Nature Atlas (`NatureAtlasHTMLBuilder`) inside
/// a macOS `WKWebView`.
struct NatureAtlasSheet: View {
    let focusedItem: StashItem
    let allItems: [StashItem]
    let initialTab: NatureAtlasHTMLBuilder.InitialTab
    let onClose: () -> Void

    @State private var isMaximized = false
    @State private var restoreFrame: NSRect? = nil

    private var htmlContent: String {
        NatureAtlasHTMLBuilder.buildHTML(
            focusedItem: focusedItem,
            allItems: allItems,
            initialTab: initialTab
        )
    }

    private var defaultSize: CGSize {
        if let screen = NSScreen.main?.visibleFrame {
            let w = min(max(980, screen.width * 0.84), 1440)
            let h = min(max(680, screen.height * 0.84), 980)
            return CGSize(width: w, height: h)
        }
        return CGSize(width: 1240, height: 820)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "map.fill")
                    .foregroundStyle(Color(red: 0.98, green: 0.75, blue: 0.14))
                VStack(alignment: .leading, spacing: 1) {
                    Text(focusedItem.nature?.commonName ?? focusedItem.title)
                        .font(.headline)
                    if let sci = focusedItem.nature?.scientificName, !sci.isEmpty {
                        Text(sci)
                            .font(.caption)
                            .italic()
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    openInBrowser()
                } label: {
                    Image(systemName: "safari")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .background(Color.primary.opacity(0.08), in: Circle())
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Open in Browser")

                Button {
                    toggleMaximize()
                } label: {
                    Image(systemName: isMaximized
                        ? "arrow.down.right.and.arrow.up.left"
                        : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .background(Color.primary.opacity(0.08), in: Circle())
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(isMaximized ? "Restore Window Size" : "Maximize Window")

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .focusable(false)
                .help("Close Atlas (Esc)")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            NatureAtlasWebView(html: htmlContent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(
            minWidth: 860,
            idealWidth: defaultSize.width,
            maxWidth: .infinity,
            minHeight: 600,
            idealHeight: defaultSize.height,
            maxHeight: .infinity
        )
        .onAppear {
            configureSheetWindowResizable()
        }
    }

    private func currentSheetWindow() -> NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow?.attachedSheet
    }

    private func configureSheetWindowResizable() {
        DispatchQueue.main.async {
            if let sheetWindow = currentSheetWindow() {
                sheetWindow.styleMask.insert(.resizable)
                sheetWindow.minSize = NSSize(width: 860, height: 600)
            }
        }
    }

    private func toggleMaximize() {
        guard let sheetWindow = currentSheetWindow(),
              let screen = sheetWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else {
            return
        }
        sheetWindow.styleMask.insert(.resizable)
        if isMaximized {
            if let prev = restoreFrame {
                sheetWindow.setFrame(prev, display: true, animate: true)
            } else {
                let w = defaultSize.width
                let h = defaultSize.height
                let centered = NSRect(
                    x: screen.midX - w / 2,
                    y: screen.midY - h / 2,
                    width: w,
                    height: h
                )
                sheetWindow.setFrame(centered, display: true, animate: true)
            }
            isMaximized = false
        } else {
            restoreFrame = sheetWindow.frame
            let target = screen.insetBy(dx: 16, dy: 18)
            sheetWindow.setFrame(target, display: true, animate: true)
            isMaximized = true
        }
    }

    private func openInBrowser() {
        let slug = (focusedItem.nature?.commonName ?? focusedItem.title)
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        let filename = "stash_nature_atlas_\(slug.isEmpty ? focusedItem.shortID : slug).html"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try? htmlContent.write(to: url, atomically: true, encoding: .utf8)
        NSWorkspace.shared.open(url)
    }
}

private struct NatureAtlasWebView: NSViewRepresentable {
    let html: String

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.loadHTMLString(html, baseURL: nil)
        context.coordinator.lastLoadedHTML = html
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastLoadedHTML != html {
            context.coordinator.lastLoadedHTML = html
            webView.loadHTMLString(html, baseURL: nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var lastLoadedHTML: String = ""
    }
}
