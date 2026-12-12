import AppKit
import SectrCore
import SwiftUI

@main
struct SectrApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    @State private var model = AppModel()
    @State private var menuBarMonitor = MenuBarMonitor()
    @State private var captureStarted = false

    var body: some Scene {
        Window("Sectr", id: "main") {
            MainWorkspaceView(model: model)
                .frame(minWidth: 940, minHeight: 600)
                .onAppear {
                    menuBarMonitor.attach(appModel: model)
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                    if !captureStarted, let outDir = ScreenshotRunner.captureDirectoryArgument {
                        captureStarted = true
                        ScreenshotRunner.run(model: model, monitor: menuBarMonitor, outputDir: outDir)
                    }
                }
                .onDisappear {
                    // Keep Menu Bar utility active when the main window closes.
                    NSApp.setActivationPolicy(.accessory)
                }
        }
        .defaultSize(width: 1320, height: 800)
        .commands {
            CommandGroup(after: .newItem) {
                Button(model.rescanTitle) {
                    model.rescan()
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(model.isScanning)
            }
            CommandGroup(replacing: .help) {
                Button("Replay Introduction") { model.helpSheet = .intro }
                Button("Keyboard Shortcuts") { model.helpSheet = .shortcuts }
                Button("What Do the Colors Mean?") { model.helpSheet = .colors }
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Move Review List to Trash…") {
                    model.requestMoveToTrash()
                }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(model.reviewItems.isEmpty)

                Button("Put Back Last Trashed Items") {
                    model.undoLastTrash()
                }
                .keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(model.lastTrashedItems.isEmpty)
            }
            // The sections live in the sidebar; ⌘1… jump between them.
            CommandGroup(before: .sidebar) {
                ForEach(Array(WorkspaceTab.visibleTabs.enumerated()), id: \.element) { index, tab in
                    Button(tab.rawValue) {
                        model.activeTab = tab
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command])
                }
                Divider()
                Button("Enclosing Folder") {
                    model.stepUp()
                }
                .keyboardShortcut(.upArrow, modifiers: [.command])
                .disabled(model.breadcrumbs.count <= 1 || model.activeTab != .explorer)
                Divider()
                // Chart style also lives in Settings ▸ Appearance; these are the shortcuts.
                ForEach(Array(ChartViewMode.allCases.enumerated()), id: \.element) { index, mode in
                    Toggle(mode.rawValue, isOn: Binding(
                        get: { model.chartMode == mode },
                        set: { if $0 { model.chartMode = mode; model.activeTab = .explorer } }
                    ))
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
                }
                Divider()
            }
        }

        Settings {
            SettingsView(model: model, monitor: menuBarMonitor)
        }

        MenuBarExtra {
            MenuBarPopoverView(
                monitor: menuBarMonitor,
                model: model,
                onOpenMainWindow: {
                    NSApp.setActivationPolicy(.regular)
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                },
                onPickFolder: {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = false
                    panel.prompt = "Scan Folder"
                    if panel.runModal() == .OK, let url = panel.url {
                        model.startScan(target: .folder(url))
                    }
                }
            )
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chart.pie.fill")
                if !menuBarMonitor.menuBarTitle.isEmpty {
                    Text(menuBarMonitor.menuBarTitle)
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@MainActor
private enum ScreenshotRunner {
    static var captureDirectoryArgument: String? {
        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: "--capture-views"), args.indices.contains(idx + 1) else {
            return nil
        }
        return args[idx + 1]
    }

    static var shouldRescan: Bool {
        CommandLine.arguments.contains("--rescan")
    }

    static var isAppStoreCapture: Bool {
        CommandLine.arguments.contains("--appstore")
    }

    static func run(model: AppModel, monitor: MenuBarMonitor, outputDir: String) {
        Task { @MainActor in
            if isAppStoreCapture {
                DistributionProfile.configure(.appStore)
                model.fdaGranted = true
            }
            let fm = FileManager.default
            let outURL = URL(fileURLWithPath: outputDir, isDirectory: true)
            try? fm.createDirectory(at: outURL, withIntermediateDirectories: true)

            NSApp.appearance = NSAppearance(named: .darkAqua)

            // Wait briefly for main window creation
            var mainWindow: NSWindow?
            for _ in 0..<25 {
                if let win = NSApp.windows.first(where: { $0.title == "Sectr" || $0.isVisible }) {
                    mainWindow = win
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let window = mainWindow else {
                NSApp.terminate(nil)
                return
            }

            window.appearance = NSAppearance(named: .darkAqua)
            window.setContentSize(NSSize(width: 1280, height: 800))
            window.center()
            window.makeKeyAndOrderFront(nil)

            if shouldRescan || model.tree == nil {
                model.activeTab = .explorer
                model.startScan(target: .macintoshHD)
                // Wait up to 120s for scan completion
                for _ in 0..<600 {
                    if !model.isScanning && model.tree != nil {
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }

            // Wait for background DevBloatScanner pass to populate after snapshot load.
            for _ in 0..<50 {
                if !model.devBloatFindings.isEmpty { break }
                try? await Task.sleep(for: .milliseconds(200))
            }

            // 1. Storage - Sunburst
            model.activeTab = .explorer
            model.chartMode = .sunburst
            model.colorMode = .folders
            try? await Task.sleep(for: .milliseconds(1400))
            saveWindowSnapshot(window, to: outURL.appendingPathComponent("storage-sunburst.png"))

            // 2. Storage - Treemap
            model.chartMode = .treemap
            try? await Task.sleep(for: .milliseconds(1400))
            saveWindowSnapshot(window, to: outURL.appendingPathComponent("storage-treemap.png"))

            // 3. Dev & AI Bloat
            model.activeTab = .devBloat
            try? await Task.sleep(for: .milliseconds(900))
            saveWindowSnapshot(window, to: outURL.appendingPathComponent("dev-bloat.png"))

            // 4. Growth Diff
            model.activeTab = .snapshots
            try? await Task.sleep(for: .milliseconds(700))
            saveWindowSnapshot(window, to: outURL.appendingPathComponent("growth-diff.png"))

            // 5. Cloud & Audit (when enabled)
            if FeatureFlags.cloudAuditEnabled {
                model.activeTab = .cloud
                try? await Task.sleep(for: .milliseconds(700))
                saveWindowSnapshot(window, to: outURL.appendingPathComponent("cloud-audit.png"))
            }

            // 6. Menu Bar Popover card
            let popoverView = MenuBarPopoverView(
                monitor: monitor,
                model: model,
                onOpenMainWindow: {},
                onPickFolder: {}
            )
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, .dark)

            let hosting = NSHostingView(rootView: popoverView)
            hosting.appearance = NSAppearance(named: .darkAqua)
            let fitting = hosting.fittingSize
            let cardSize = NSSize(width: max(320, fitting.width), height: max(300, fitting.height))
            let cardWindow = NSWindow(
                contentRect: NSRect(origin: .zero, size: cardSize),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            cardWindow.appearance = NSAppearance(named: .darkAqua)
            cardWindow.backgroundColor = NSColor.windowBackgroundColor
            cardWindow.hasShadow = true
            hosting.frame = NSRect(origin: .zero, size: cardSize)
            hosting.wantsLayer = true
            hosting.layer?.cornerRadius = 12
            hosting.layer?.masksToBounds = true
            hosting.layer?.borderWidth = 1
            hosting.layer?.borderColor = NSColor.separatorColor.cgColor
            cardWindow.contentView = hosting
            cardWindow.center()
            cardWindow.orderFront(nil)
            try? await Task.sleep(for: .milliseconds(500))
            saveViewSnapshot(hosting, to: outURL.appendingPathComponent("menubar-popover.png"))
            cardWindow.close()

            NSApp.terminate(nil)
        }
    }

    private static func saveWindowSnapshot(_ window: NSWindow, to url: URL) {
        window.displayIfNeeded()
        if let themeView = window.contentView?.superview {
            saveViewSnapshot(themeView, to: url)
        } else if let contentView = window.contentView {
            saveViewSnapshot(contentView, to: url)
        }
    }

    private static func saveViewSnapshot(_ view: NSView, to url: URL) {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = view.bitmapImageRepForCachingDisplay(in: bounds)
        else { return }
        view.cacheDisplay(in: bounds, to: rep)
        if let pngData = rep.representation(using: .png, properties: [:]) {
            try? pngData.write(to: url, options: .atomic)
        }
    }
}
