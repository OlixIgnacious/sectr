import AppKit
import SectrCore
import SwiftUI

/// The apps in the scan, with what each leaves behind. Pick some, add them to the Review List, and the usual Trash
/// confirmation does the rest: nothing is removed from this page.
public struct AppsView: View {
    @Bindable var model: AppModel
    @State private var filter: Filter = .all
    @State private var sort: Sort = .size
    @State private var includeLeftovers = true
    /// Saved data (documents, virtual machines, databases) is never included unless asked for.
    @State private var includeData = false
    @State private var runningKeys: Set<String> = AppModel.runningAppKeys()
    @State private var selected: Set<String> = []
    @State private var expanded: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case unused = "Unused 90+ days"
        case big = "Over 1 GB"
        var id: String { rawValue }
    }

    enum Sort: String, CaseIterable, Identifiable {
        case size = "Size"
        case name = "Name"
        case lastOpened = "Last opened"
        var id: String { rawValue }
    }

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        Group {
            if model.tree == nil {
                ContentUnavailableView {
                    Label("Scan to See Your Apps", systemImage: "square.stack.3d.up")
                } description: {
                    Text("Sectr lists the apps in your scan, how big each is, when you last opened it, and the files it leaves behind.")
                } actions: {
                    Button("Go to Storage to Scan") { model.activeTab = .explorer }
                        .sectrGlassButton(prominent: true)
                        .controlSize(.large)
                }
            } else if model.isShowingSummary {
                ContentUnavailableView {
                    Label("Rescan to List Your Apps", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("Sectr keeps only a folder summary between launches. Apps are found during a scan.")
                } actions: {
                    Button(model.rescanTitle) { model.rescan() }
                        .sectrGlassButton(prominent: true)
                        .controlSize(.large)
                        .disabled(model.isScanning)
                }
            } else if model.installedApps.isEmpty {
                ContentUnavailableView(
                    "No Apps Found",
                    systemImage: "square.stack.3d.up",
                    description: Text("This scan has nothing in /Applications or ~/Applications. Scan the whole disk to see your apps.")
                )
            } else {
                content
            }
        }
        .task(id: model.tree?.arenaID) { model.refreshInstalledApps() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            runningKeys = AppModel.runningAppKeys()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            runningKeys = AppModel.runningAppKeys()
        }
        .onChange(of: model.tree?.arenaID) { selected = []; expanded = [] }
    }

    // MARK: - Data

    private var visibleApps: [InstalledApp] {
        let cutoff = Date().addingTimeInterval(-90 * 86_400)
        let filtered = model.installedApps.filter { app in
            switch filter {
            case .all: true
            // No record of it being opened counts as unused: Spotlight has nothing for an app that was never launched.
            case .unused: app.info.lastUsed.map { $0 < cutoff } ?? true
            case .big: app.size >= 1_000_000_000
            }
        }
        switch sort {
        case .size: return filtered.sorted { $0.totalBytes > $1.totalBytes }
        case .name: return filtered.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .lastOpened:
            return filtered.sorted { ($0.info.lastUsed ?? .distantFuture) < ($1.info.lastUsed ?? .distantFuture) }
        }
    }

    private var chosen: [InstalledApp] { model.installedApps.filter { selected.contains($0.id) && $0.isRemovable } }

    /// What would go onto the Review List: the apps, plus the leftovers the toggles allow.
    private var chosenBytes: UInt64 {
        chosen.reduce(0 as UInt64) { total, app in
            total &+ app.size &+ (includeLeftovers ? app.leftovers.filter { includeData || !AppLeftover.dataKinds.contains($0.kind) }
                .reduce(0 as UInt64) { $0 &+ $1.size } : 0)
        }
    }

    private var chosenDataBytes: UInt64 { chosen.reduce(0 as UInt64) { $0 &+ $1.dataBytes } }

    // MARK: - Page

    private var content: some View {
        // The header stays put; only the list scrolls under it.
        VStack(spacing: 14) {
            header
                .frame(maxWidth: 940)
                .padding(.horizontal, 20)
                .padding(.top, 18)
            ScrollView {
                LazyVStack(spacing: 0) {
                    let apps = visibleApps
                    if apps.isEmpty {
                        Text("No apps match this filter.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(30)
                    }
                    ForEach(apps) { app in
                        row(app)
                        if app.id != apps.last?.id { Divider().opacity(0.4).padding(.leading, 62) }
                    }
                }
                .padding(.vertical, 6)
                .sectrGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .frame(maxWidth: 940)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
            .scrollContentBackground(.hidden)
            .safeAreaInset(edge: .bottom, spacing: 0) { if !selected.isEmpty { actionBar } }
        }
        .frame(maxWidth: .infinity)
        .animation(.smooth(duration: 0.25), value: selected.isEmpty)
    }

    private var header: some View {
        let total = model.installedApps.reduce(0 as UInt64) { $0 &+ $1.size }
        let leftovers = model.installedApps.reduce(0 as UInt64) { $0 &+ $1.leftoverBytes }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(model.installedApps.count) apps")
                        .font(.sectrHero)
                    Text("\(SizeFormatter.string(fromBytes: total)) of apps, and \(SizeFormatter.string(fromBytes: leftovers)) of settings, caches and data they keep in your Library")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    Picker("Sort by", selection: $sort) { ForEach(Sort.allCases) { Text($0.rawValue).tag($0) } }
                } label: {
                    Label("Sort: \(sort.rawValue)", systemImage: "arrow.up.arrow.down")
                        .font(.callout.weight(.medium))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    ForEach(Filter.allCases) { item in
                        Button {
                            withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { filter = item }
                        } label: {
                            Text(item.rawValue)
                                .font(.callout.weight(filter == item ? .semibold : .regular))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background { if filter == item { Capsule().fill(Color.accentColor.opacity(0.85)) } }
                                .foregroundStyle(filter == item ? .white : .primary)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .sectrGlass()
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    Toggle("Also remove settings and caches", isOn: $includeLeftovers)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .help("Preferences, caches and logs the app keeps in your Library.")
                    Toggle("Also remove saved data", isOn: $includeData)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(!includeLeftovers)
                        .help("Documents, virtual machines and databases the app keeps. Off by default: reinstalling the app can't bring them back.")
                }
            }
        }
        .padding(18)
        .sectrGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    // MARK: - Rows

    private func row(_ app: InstalledApp) -> some View {
        let isOn = selected.contains(app.id)
        let staged = model.isInReviewList(app.diskPath)
        let running = AppModel.isRunning(app, in: runningKeys)
        let open = expanded.contains(app.id)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    guard app.isRemovable, !running else { return }
                    if isOn { selected.remove(app.id) } else { selected.insert(app.id) }
                } label: {
                    Image(systemName: !app.isRemovable ? "lock.fill" : (isOn ? "checkmark.circle.fill" : "circle"))
                        .font(.system(size: 18))
                        .foregroundStyle(!app.isRemovable ? Color.secondary : (isOn ? Color.accentColor : Color.secondary.opacity(0.6)))
                        .frame(width: 24)
                }
                .buttonStyle(.plain)
                .disabled(!app.isRemovable || running)
                .help(app.blockedReason.map { "Sectr keeps it: \($0)." } ?? (running ? "Quit \(app.name) first." : "Select"))
                .accessibilityLabel(isOn ? "Deselect \(app.name)" : "Select \(app.name)")

                AppIconView(name: app.name, path: app.diskPath)
                    .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(app.name).font(.callout.weight(.semibold)).lineLimit(1)
                        if staged { badge("On the Review List", color: .accentColor) }
                        else if running { badge("Running", color: .sectrAttention) }
                        else if let reason = app.blockedReason { badge("Kept: \(reason)", color: .secondary) }
                    }
                    Text(subtitle(app))
                        .font(.sectrCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(SizeFormatter.string(fromBytes: app.size))
                        .font(.callout.weight(.semibold).monospacedDigit())
                    if app.leftoverBytes > 0 {
                        let hasData = app.dataBytes > 0
                        Text("+ \(SizeFormatter.string(fromBytes: app.leftoverBytes)) leftovers")
                            .font(.sectrCaption.monospacedDigit().weight(hasData ? .semibold : .regular))
                            .foregroundStyle(hasData ? Color.sectrAttention : Color.secondary)
                            .help(hasData ? "Includes \(SizeFormatter.string(fromBytes: app.dataBytes)) of saved data (documents, virtual machines or databases). It is left alone unless you turn on \"Also remove saved data\"." : "")
                    }
                }
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { if open { expanded.remove(app.id) } else { expanded.insert(app.id) } }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .opacity(app.leftovers.isEmpty ? 0.25 : 1)
                .disabled(app.leftovers.isEmpty)
                .help(app.leftovers.isEmpty ? "No leftover files found" : "Show what it keeps in your Library")
                .accessibilityLabel(open ? "Hide leftovers of \(app.name)" : "Show leftovers of \(app.name)")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
            .onTapGesture {
                guard app.isRemovable, !running else { return }
                if isOn { selected.remove(app.id) } else { selected.insert(app.id) }
            }

            if open {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(app.leftovers) { item in
                        HStack(spacing: 8) {
                            Text(item.kind)
                                .font(.sectrCaption.weight(.semibold))
                                .frame(width: 118, alignment: .leading)
                            Text(displayPath(item.diskPath))
                                .font(.sectrCaption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(SizeFormatter.string(fromBytes: item.size))
                                .font(.sectrCaption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.leading, 84)
                .padding(.trailing, 16)
                .padding(.bottom, 10)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.sectrCaption.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }

    private func subtitle(_ app: InstalledApp) -> String {
        var parts: [String] = []
        if let version = app.info.version, !version.isEmpty { parts.append("Version \(version)") }
        if let last = app.info.lastUsed {
            parts.append("Opened \(last.formatted(.relative(presentation: .named)))")
        } else {
            parts.append("No record of it being opened")
        }
        if !app.leftovers.isEmpty { parts.append("\(app.leftovers.count) leftover item\(app.leftovers.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    /// "~/Library/Caches/com.x" instead of the full path.
    private func displayPath(_ path: String) -> String {
        let home = Permissions.realHomeDirectory()
        let normalized = DeletionGuard.normalize(path)
        return normalized.hasPrefix(home + "/") ? "~" + normalized.dropFirst(home.count) : normalized
    }

    // MARK: - Action bar

    private var actionBar: some View {
        let apps = chosen
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(apps.count) app\(apps.count == 1 ? "" : "s") selected")
                    .font(.callout.weight(.semibold))
                Text("\(SizeFormatter.string(fromBytes: chosenBytes))\(includeLeftovers ? " with leftovers" : "") · nothing moves until you confirm")
                    .font(.sectrCaption)
                    .foregroundStyle(.secondary)
                if includeLeftovers, includeData, chosenDataBytes > 0 {
                    Label("Includes \(SizeFormatter.string(fromBytes: chosenDataBytes)) of saved data. Look at it before you confirm.", systemImage: "exclamationmark.triangle.fill")
                        .font(.sectrCaption.weight(.semibold))
                        .foregroundStyle(Color.sectrAttention)
                }
            }
            Spacer()
            Button("Clear") { selected = [] }
                .sectrGlassButton()
            Button {
                model.stageApps(apps, includeLeftovers: includeLeftovers, includeData: includeData)
                selected = []
            } label: {
                Label("Add to Review List", systemImage: "tray.and.arrow.down.fill")
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 4)
            }
            .sectrGlassButton(prominent: true)
            .controlSize(.large)
            .disabled(apps.isEmpty)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        // A solid layer under the glass: the list scrolls behind this bar and must not show through the text.
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .sectrGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .frame(maxWidth: 940)
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// The app's own icon. On the demo Mac (whose apps aren't real) and for an app whose icon can't be read, a lit
/// rounded tile: a symbol that suggests what the app does, on a colour of its own, with a soft highlight.
private struct AppIconView: View {
    let name: String
    let path: String

    var body: some View {
        // The demo Mac's apps get tiles even where this Mac has the same app, so a demo shows no one's real apps.
        if !AppModel.isDemo, FileManager.default.fileExists(atPath: path) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
                .aspectRatio(contentMode: .fit)
        } else {
            let look = Self.look(for: name)
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(LinearGradient(colors: [look.top, look.bottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(LinearGradient(colors: [.white.opacity(0.42), .white.opacity(0)], startPoint: .top, endPoint: .center))
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(.white.opacity(0.22), lineWidth: 0.8)
                if let symbol = look.symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                } else {
                    Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
            .shadow(color: look.bottom.opacity(0.45), radius: 5, y: 2)
        }
    }

    private struct Look {
        let symbol: String?
        let top: Color
        let bottom: Color
    }

    private static func look(for name: String) -> Look {
        func l(_ symbol: String?, _ a: UInt32, _ b: UInt32) -> Look { Look(symbol: symbol, top: Color(hex: a), bottom: Color(hex: b)) }
        switch name {
        case "Xcode": return l("hammer.fill", 0x4FB4FF, 0x1565D8)
        case "Final Cut Pro": return l("film.fill", 0xB87CFF, 0x5B2BC4)
        case "Logic Pro": return l("waveform", 0xA0A6B4, 0x4B5160)
        case "Adobe Photoshop 2026": return l("paintbrush.pointed.fill", 0x3EC8FF, 0x0A4FA8)
        case "Microsoft Word": return l("doc.text.fill", 0x5AA2FF, 0x1B50C4)
        case "Docker": return l("shippingbox.fill", 0x4FD0FF, 0x0F78D0)
        case "Google Chrome": return l("globe", 0xFF7A6B, 0xD62E4F)
        case "Blender": return l("cube.fill", 0xFFB347, 0xE0561A)
        case "Visual Studio Code": return l("chevron.left.forwardslash.chevron.right", 0x4DA3FF, 0x0B5FB5)
        case "Slack": return l("number", 0xE56BD6, 0x6B2A9E)
        case "Figma": return l("pencil.and.outline", 0xFF7A8A, 0x8C4CE0)
        case "Spotify": return l("music.note", 0x3DDC84, 0x0E8F4A)
        case "Ollama": return l("brain", 0xC8CEDA, 0x5E6678)
        case "UTM": return l("desktopcomputer", 0x8C9BFF, 0x3F4FD0)
        case "Things 3": return l("checkmark.circle.fill", 0x5BC0FF, 0x1F6FE0)
        default:
            // Any other app: its first letter on a colour taken from its name.
            let hue = Double(abs(name.unicodeScalars.reduce(7) { ($0 &* 31) &+ Int($1.value) }) % 360) / 360
            return Look(symbol: nil, top: Color(hue: hue, saturation: 0.55, brightness: 0.98),
                        bottom: Color(hue: hue, saturation: 0.8, brightness: 0.72))
        }
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
}
