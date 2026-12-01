import AppKit
import SectrCore
import SwiftUI

@main
struct SectrApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    @State private var model = AppModel()
    @State private var menuBarMonitor = MenuBarMonitor()

    var body: some Scene {
        Window("Sectr", id: "main") {
            MainWorkspaceView(model: model)
                .frame(minWidth: 860, minHeight: 580)
                .onAppear {
                    menuBarMonitor.attach(appModel: model)
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                }
                .onDisappear {
                    // Keep Menu Bar utility active when the main window closes.
                    NSApp.setActivationPolicy(.accessory)
                }
        }
        .defaultSize(width: 1120, height: 740)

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
