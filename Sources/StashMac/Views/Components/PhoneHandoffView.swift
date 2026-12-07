import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

// MARK: - Models

struct PhoneHandoffPayload: Equatable, Sendable {
    let itemType: String
    let itemID: String
    let title: String
    let subtitle: String
    let webURL: String?
    let body: String?
    let metadata: [String: String]

    var isRecipe: Bool {
        itemType == "recipe"
    }

    static func from(item: StashItem) -> PhoneHandoffPayload {
        var meta: [String: String] = [
            "Type": item.isRecipe ? "Recipe" : item.type.label,
            "ID": item.shortID,
        ]
        if let from = item.fromName, !from.isEmpty {
            meta["Source"] = from
        }
        if let size = item.humanFileSize {
            meta["Size"] = size
        }
        if let tags = item.tags, !tags.isEmpty {
            meta["Tags"] = tags.map { "#\($0.name)" }.joined(separator: " ")
        }
        if let cols = item.collections, !cols.isEmpty {
            meta["Collections"] = cols.map(\.name).joined(separator: ", ")
        }

        let sub: String = {
            if let tags = item.tags, !tags.isEmpty {
                return "\(item.isRecipe ? "Recipe" : item.type.label) • " + tags.map { "#\($0.name)" }.joined(separator: " ")
            }
            if let url = item.url, !url.isEmpty {
                return url
            }
            return "\(item.isRecipe ? "Recipe" : item.type.label) • \(item.shortID)"
        }()

        let bodyText = (item.notes?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? (item.extractedText?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }

        return PhoneHandoffPayload(
            itemType: item.isRecipe ? "recipe" : item.type.rawValue,
            itemID: item.id,
            title: item.title,
            subtitle: sub,
            webURL: item.url,
            body: bodyText,
            metadata: meta
        )
    }
}

struct HandoffTarget: Codable, Equatable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let kind: String // "tablet", "phone", "watch", "all"
    let source: String
    let notifyTarget: String?
    let deviceID: String?
    let online: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case kind
        case source
        case notifyTarget = "notify_target"
        case deviceID = "device_id"
        case online
    }

    var symbolName: String {
        switch kind {
        case "tablet": return "ipad.landscape"
        case "watch": return "applewatch"
        case "all": return "ipad.and.iphone"
        default: return "iphone"
        }
    }

    static let fallbackTargets: [HandoffTarget] = [
        HandoffTarget(id: "tablet", name: "Tablet (Stash App)", kind: "tablet", source: "builtin", notifyTarget: nil, deviceID: nil, online: false),
        HandoffTarget(id: "notify.mobile_app_pixel_8_pro", name: "Pixel 8 Pro", kind: "phone", source: "ha", notifyTarget: "notify.mobile_app_pixel_8_pro", deviceID: nil, online: true),
        HandoffTarget(id: "all", name: "All Devices", kind: "all", source: "builtin", notifyTarget: nil, deviceID: nil, online: true),
    ]
}

struct HandoffTargetsResponse: Codable, Sendable {
    let targets: [HandoffTarget]
}

struct PhoneHandoffResponse: Codable, Equatable, Sendable {
    let handoffID: String
    let token: String
    let itemType: String
    let itemID: String
    let title: String
    let subtitle: String?
    let webURL: String?
    let deepLink: String
    let lanReaderURL: String
    let tailscaleReaderURL: String?
    let preferredReaderURL: String
    let pushSent: Bool
    let pushTarget: String?
    let pushError: String?
    let liveDelivered: Bool?
    let targetName: String?
    let autoCook: Bool?
    let expiresAt: String

    enum CodingKeys: String, CodingKey {
        case handoffID = "handoff_id"
        case token
        case itemType = "item_type"
        case itemID = "item_id"
        case title
        case subtitle
        case webURL = "web_url"
        case deepLink = "deep_link"
        case lanReaderURL = "lan_reader_url"
        case tailscaleReaderURL = "tailscale_reader_url"
        case preferredReaderURL = "preferred_reader_url"
        case pushSent = "push_sent"
        case pushTarget = "push_target"
        case pushError = "push_error"
        case liveDelivered = "live_delivered"
        case targetName = "target_name"
        case autoCook = "auto_cook"
        case expiresAt = "expires_at"
    }
}

// MARK: - Service

@MainActor
final class PhoneHandoffService {
    static let shared = PhoneHandoffService()

    static let defaultTargetKey = "handoffDefaultTarget"
    static let recipeTargetKey = "handoffRecipeTarget"
    static let recipeAutoCookKey = "handoffRecipeAutoCook"

    private struct RequestBody: Encodable {
        let itemType: String
        let itemID: String
        let title: String
        let subtitle: String
        let webURL: String?
        let url: String?
        let body: String?
        let metadata: [String: String]
        let pushNotification: Bool
        let notifyTarget: String?
        let targetKind: String?
        let targetDeviceID: String?
        let autoCook: Bool

        enum CodingKeys: String, CodingKey {
            case itemType = "item_type"
            case itemID = "item_id"
            case title
            case subtitle
            case webURL = "web_url"
            case url
            case body
            case metadata
            case pushNotification = "push_notification"
            case notifyTarget = "notify_target"
            case targetKind = "target_kind"
            case targetDeviceID = "target_device_id"
            case autoCook = "auto_cook"
        }
    }

    private var serverPort: Int {
        if let raw = ProcessInfo.processInfo.environment["STASH_PORT"], let p = Int(raw), p > 0 {
            return p
        }
        return 9999
    }

    func fetchTargets() async -> [HandoffTarget] {
        let endpoint = URL(string: "http://127.0.0.1:\(serverPort)/api/v1/handoff/targets")!
        var req = URLRequest(url: endpoint)
        req.httpMethod = "GET"
        req.timeoutInterval = 3
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                let decoded = try JSONDecoder().decode(HandoffTargetsResponse.self, from: data)
                if !decoded.targets.isEmpty {
                    return decoded.targets
                }
            }
        } catch {
            // Fall back to defaults when local daemon is unreachable.
        }
        return HandoffTarget.fallbackTargets
    }

    func preferredTarget(
        for isRecipe: Bool,
        preferredKind: String? = nil,
        targets: [HandoffTarget]
    ) -> HandoffTarget? {
        if let kind = preferredKind,
           let match = targets.first(where: { $0.kind == kind }) {
            return match
        }
        let defaultsKey = isRecipe ? Self.recipeTargetKey : Self.defaultTargetKey
        if let savedID = UserDefaults.standard.string(forKey: defaultsKey),
           let saved = targets.first(where: { $0.id == savedID }) {
            return saved
        }
        if isRecipe, let tablet = targets.first(where: { $0.kind == "tablet" }) {
            return tablet
        }
        if let phone = targets.first(where: { $0.kind == "phone" }) {
            return phone
        }
        return targets.first
    }

    func savePreferredTarget(_ target: HandoffTarget, isRecipe: Bool) {
        let key = isRecipe ? Self.recipeTargetKey : Self.defaultTargetKey
        UserDefaults.standard.set(target.id, forKey: key)
    }

    func defaultAutoCook(for isRecipe: Bool) -> Bool {
        guard isRecipe else { return false }
        if UserDefaults.standard.object(forKey: Self.recipeAutoCookKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: Self.recipeAutoCookKey)
    }

    func send(
        payload: PhoneHandoffPayload,
        push: Bool = true,
        target: HandoffTarget? = nil,
        autoCook: Bool = false
    ) async -> PhoneHandoffResponse {
        let endpoint = URL(string: "http://127.0.0.1:\(serverPort)/api/v1/handoff")!
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 8

        let body = RequestBody(
            itemType: payload.itemType,
            itemID: payload.itemID,
            title: payload.title,
            subtitle: payload.subtitle,
            webURL: payload.webURL,
            url: payload.webURL,
            body: payload.body,
            metadata: payload.metadata,
            pushNotification: push,
            notifyTarget: target?.notifyTarget ?? target?.id,
            targetKind: target?.kind,
            targetDeviceID: target?.deviceID,
            autoCook: autoCook
        )

        do {
            req.httpBody = try JSONEncoder().encode(body)
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                return try JSONDecoder().decode(PhoneHandoffResponse.self, from: data)
            }
        } catch {
            // Fall through to local fallback below.
        }

        // Fallback if local daemon is temporarily unreachable
        var comps = URLComponents()
        comps.scheme = "stash"
        comps.host = "handoff"
        var queryItems = [
            URLQueryItem(name: "type", value: payload.itemType),
            URLQueryItem(name: "id", value: payload.itemID),
            URLQueryItem(name: "title", value: payload.title),
        ]
        if let web = payload.webURL, !web.isEmpty {
            queryItems.append(URLQueryItem(name: "url", value: web))
        }
        if autoCook {
            queryItems.append(URLQueryItem(name: "cook", value: "1"))
        }
        comps.queryItems = queryItems
        let deepLink = comps.string ?? "stash://handoff?id=\(payload.itemID)"
        let fallbackURL = payload.webURL ?? deepLink

        return PhoneHandoffResponse(
            handoffID: UUID().uuidString,
            token: "",
            itemType: payload.itemType,
            itemID: payload.itemID,
            title: payload.title,
            subtitle: payload.subtitle,
            webURL: payload.webURL,
            deepLink: deepLink,
            lanReaderURL: fallbackURL,
            tailscaleReaderURL: nil,
            preferredReaderURL: fallbackURL,
            pushSent: false,
            pushTarget: nil,
            pushError: "Local Stash server (port \(serverPort)) not responding; using direct link.",
            liveDelivered: false,
            targetName: target?.name,
            autoCook: autoCook,
            expiresAt: ""
        )
    }
}

// MARK: - QR Generator

enum PhoneQRCodeGenerator {
    static func image(for string: String, size: CGFloat = 180) -> NSImage? {
        guard !string.isEmpty else { return nil }
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"

        guard let outputImage = filter.outputImage else { return nil }
        let extent = outputImage.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }

        let scaleX = size / extent.width
        let scaleY = size / extent.height
        let transformed = outputImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
    }
}

// MARK: - Button & Popover

struct PhoneHandoffButton: View {
    let payload: PhoneHandoffPayload
    var label: String? = nil
    var controlSize: ControlSize = .small
    var preferredTargetKind: String? = nil
    var iconName: String? = nil
    var externalIsPresented: Binding<Bool>? = nil

    @State private var internalIsPresented = false

    private var isPresentedBinding: Binding<Bool> {
        externalIsPresented ?? $internalIsPresented
    }

    private var resolvedIcon: String {
        if let iconName { return iconName }
        if preferredTargetKind == "tablet" { return "ipad.landscape" }
        return payload.isRecipe ? "ipad.and.iphone" : "iphone.and.arrow.forward"
    }

    var body: some View {
        Button {
            isPresentedBinding.wrappedValue.toggle()
        } label: {
            if let label, !label.isEmpty {
                Label(label, systemImage: resolvedIcon)
            } else {
                Image(systemName: resolvedIcon)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(controlSize)
        .focusable(false)
        .pointingHandCursor()
        .accessibilityLabel(label ?? "Send to Device")
        .help("Send to Phone or Tablet — push, live tablet cooking handoff & QR code (⌘⇧O)")
        .background(
            PersistentPopoverHost(
                isPresented: isPresentedBinding,
                preferredEdge: .minY
            ) {
                PhoneHandoffPopoverView(
                    payload: payload,
                    preferredTargetKind: preferredTargetKind
                )
            }
        )
    }
}

struct PhoneHandoffPopoverView: View {
    let payload: PhoneHandoffPayload
    var preferredTargetKind: String? = nil

    enum LinkMode: String, CaseIterable, Identifiable {
        case reader = "Reader View"
        case app = "Companion App"
        case web = "Web Link"
        var id: String { rawValue }
    }

    enum NetworkRoute: String, CaseIterable, Identifiable {
        case lan = "LAN Wi-Fi"
        case tailscale = "Tailscale"
        var id: String { rawValue }
    }

    @AppStorage(PhoneHandoffService.recipeAutoCookKey) private var autoCookRecipes: Bool = true

    @State private var targets: [HandoffTarget] = []
    @State private var selectedTargetID: String = ""
    @State private var response: PhoneHandoffResponse?
    @State private var isLoading = true
    @State private var linkMode: LinkMode = .reader
    @State private var networkRoute: NetworkRoute = .lan
    @State private var copiedFeedback = false

    private var selectedTarget: HandoffTarget? {
        targets.first(where: { $0.id == selectedTargetID })
    }

    private var effectiveAutoCook: Bool {
        payload.isRecipe && autoCookRecipes
    }

    private var availableModes: [LinkMode] {
        if let web = payload.webURL, !web.isEmpty {
            return [.reader, .app, .web]
        }
        return [.reader, .app]
    }

    private var activeURLString: String {
        guard let response else {
            return payload.webURL ?? "stash://handoff?id=\(payload.itemID)"
        }
        switch linkMode {
        case .reader:
            if networkRoute == .tailscale, let ts = response.tailscaleReaderURL, !ts.isEmpty {
                return ts
            }
            return response.lanReaderURL
        case .app:
            return response.deepLink
        case .web:
            return response.webURL ?? response.lanReaderURL
        }
    }

    private var qrPayloadString: String {
        guard let response else { return activeURLString }
        if linkMode == .app {
            let base = (networkRoute == .tailscale && !(response.tailscaleReaderURL ?? "").isEmpty)
                ? (response.tailscaleReaderURL ?? response.preferredReaderURL)
                : response.preferredReaderURL
            if base.hasPrefix("http") {
                return base + "?open=app"
            }
        }
        return activeURLString
    }

    private var headerIcon: String {
        selectedTarget?.symbolName ?? (payload.isRecipe ? "ipad.landscape" : "iphone.and.arrow.forward")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Header
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: headerIcon)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))

                VStack(alignment: .leading, spacing: 2) {
                    Text(payload.isRecipe ? "Send Recipe to Device" : "Send to Device")
                        .font(.headline)
                    Text(payload.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()
            }

            // Target Device Picker
            if !targets.isEmpty {
                HStack(spacing: 8) {
                    Text("Device:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $selectedTargetID) {
                        ForEach(targets) { target in
                            HStack(spacing: 5) {
                                Image(systemName: target.symbolName)
                                Text(targetPickerLabel(target))
                            }
                            .tag(target.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .onChange(of: selectedTargetID) { _, newID in
                        guard let target = targets.first(where: { $0.id == newID }) else { return }
                        PhoneHandoffService.shared.savePreferredTarget(target, isRecipe: payload.isRecipe)
                        Task { await triggerHandoff(push: true) }
                    }
                }
            }

            // Cooking Wizard toggle for recipes
            if payload.isRecipe {
                Toggle(isOn: $autoCookRecipes) {
                    Label("Open straight into Cooking Wizard", systemImage: "flame.fill")
                        .font(.caption)
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .onChange(of: autoCookRecipes) { _, _ in
                    Task { await triggerHandoff(push: true) }
                }
            }

            // Status Banner
            statusBanner

            // Mode Picker
            Picker("", selection: $linkMode) {
                ForEach(availableModes) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if linkMode == .reader,
               let ts = response?.tailscaleReaderURL, !ts.isEmpty {
                HStack(spacing: 6) {
                    Text("Network:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $networkRoute) {
                        ForEach(NetworkRoute.allCases) { route in
                            Text(route.rawValue).tag(route)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.mini)
                    .labelsHidden()
                }
            }

            // QR Code Card
            VStack(spacing: 8) {
                if let qrImage = PhoneQRCodeGenerator.image(for: qrPayloadString, size: 172) {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 172, height: 172)
                        .padding(10)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                        )
                }

                Text(modeHintText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Text(activeURLString)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 260)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)

            Divider()

            // Action Buttons
            HStack(spacing: 8) {
                Button {
                    Task { await triggerHandoff(push: true) }
                } label: {
                    Label(isLoading ? "Sending…" : "Send Again", systemImage: "paperplane.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isLoading)
                .focusable(false)
                .pointingHandCursor()

                Button {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(activeURLString, forType: .string)
                    copiedFeedback = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedFeedback = false
                    }
                } label: {
                    Label(copiedFeedback ? "Copied!" : "Copy", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .focusable(false)
                .pointingHandCursor()

                if let url = URL(string: activeURLString), url.scheme?.hasPrefix("http") == true {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Image(systemName: "safari")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .focusable(false)
                    .pointingHandCursor()
                    .help("Preview mobile reader in browser")
                }
            }
        }
        .padding(14)
        .frame(width: 316)
        .task(id: payload.itemID) {
            if payload.isRecipe {
                linkMode = .app
            }
            let fetched = await PhoneHandoffService.shared.fetchTargets()
            targets = fetched
            if let preferred = PhoneHandoffService.shared.preferredTarget(
                for: payload.isRecipe,
                preferredKind: preferredTargetKind,
                targets: fetched
            ) {
                selectedTargetID = preferred.id
            }
            await triggerHandoff(push: true)
        }
    }

    private func targetPickerLabel(_ target: HandoffTarget) -> String {
        if target.source == "stash" && target.online {
            return "\(target.name) (Live)"
        }
        return target.name
    }

    @ViewBuilder
    private var statusBanner: some View {
        if isLoading {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Sending to \(selectedTarget?.name ?? "device")…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        } else if let response {
            if response.liveDelivered == true {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.circle.fill")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Opened live on \(resolvedTargetDisplayName(response))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(effectiveAutoCook
                             ? "Launched directly in the Stash Cooking Wizard"
                             : "Delivered directly to the open Stash app")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            } else if response.pushSent {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Sent to \(resolvedTargetDisplayName(response))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(effectiveAutoCook
                             ? "Tap notification to start cooking, or scan QR"
                             : "Tap notification on device or scan QR code")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            } else if selectedTarget?.kind == "tablet" {
                HStack(spacing: 8) {
                    Image(systemName: "ipad.landscape")
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Queued for \(resolvedTargetDisplayName(response))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Open Stash on your tablet to auto-launch, or scan QR")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "qrcode.viewfinder")
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Mobile Reader Ready (30m TTL)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Scan QR with device camera or open Companion App")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func resolvedTargetDisplayName(_ response: PhoneHandoffResponse) -> String {
        if let name = response.targetName, !name.isEmpty {
            return name
        }
        if let pushTarget = response.pushTarget, !pushTarget.isEmpty {
            return prettyTargetName(pushTarget)
        }
        return selectedTarget?.name ?? "Device"
    }

    private var modeHintText: String {
        switch linkMode {
        case .reader:
            return "Zero-login dark reader view with full text, media & attachments"
        case .app:
            return effectiveAutoCook
                ? "Opens straight into the Stash Cooking Wizard on phone or tablet"
                : "Opens directly inside the Stash Android companion app"
        case .web:
            return "Opens the original web URL directly in your device browser"
        }
    }

    private func prettyTargetName(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "Device" }
        let parts = raw.split(separator: ",").map { part -> String in
            let suffix = String(part).replacingOccurrences(of: "notify.mobile_app_", with: "")
            return suffix
                .split(separator: "_")
                .map { $0.capitalized }
                .joined(separator: " ")
        }
        return parts.joined(separator: ", ")
    }

    private func triggerHandoff(push: Bool) async {
        isLoading = true
        let res = await PhoneHandoffService.shared.send(
            payload: payload,
            push: push,
            target: selectedTarget,
            autoCook: effectiveAutoCook
        )
        response = res
        isLoading = false
    }
}
