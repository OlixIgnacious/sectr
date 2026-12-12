import SectrCore
import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Sectr ▸ Settings (⌘,): how the app starts, looks, measures and explains.
struct SettingsView: View {
    @Bindable var model: AppModel
    @Bindable var monitor: MenuBarMonitor

    var body: some View {
        TabView {
            GeneralSettings(monitor: monitor)
                .tabItem { Label("General", systemImage: "gearshape") }
            AppearanceSettings(model: model)
                .tabItem { Label("Appearance", systemImage: "paintpalette") }
            SizeSettings(model: model)
                .tabItem { Label("Sizes", systemImage: "internaldrive") }
            IntelligenceSettings()
                .tabItem { Label("Apple Intelligence", systemImage: "sparkles") }
        }
        .frame(width: 540)
        .scenePadding()
    }
}

private struct GeneralSettings: View {
    @Bindable var monitor: MenuBarMonitor
    @AppStorage(AppModel.Settings.Key.rescanAtLaunch) private var rescanAtLaunch = true

    var body: some View {
        Form {
            Section {
                Toggle("Rescan when Sectr opens", isOn: $rescanAtLaunch)
                Text("Sectr scans the location you scanned last each time it opens, and doesn't refresh on its own afterwards. Turn this off to open on the saved summary and rescan with ⌘R when you want.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Open Sectr at login", isOn: $monitor.launchAtLogin)
                Toggle("Show free space in the menu bar", isOn: $monitor.showFreeSpaceInMenuBar)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AppearanceSettings: View {
    @Bindable var model: AppModel
    @AppStorage(AppModel.Settings.Key.sky) private var sky = true
    @AppStorage(AppModel.Settings.Key.snow) private var snow = true

    var body: some View {
        Form {
            Section("Chart") {
                Picker("Style", selection: $model.chartMode) {
                    ForEach(ChartViewMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Text(chartExplanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Picker("Colors", selection: $model.colorMode) {
                    ForEach(ChartColorMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Text(model.colorMode.explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Theme") {
                Picker("Appearance", selection: $model.appearanceMode) {
                    ForEach(AppearanceMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Text(model.appearanceMode.explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Background") {
                Toggle("Sky that follows the time of day", isOn: $sky)
                Toggle("Snow in winter", isOn: $snow)
                    .disabled(!sky)
                Text("Dawn, day, dusk and a starry night where you are. It pauses while the window is hidden and stays still with Reduce Motion.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        // Three sections with notes: tall enough to show them all without scrolling.
        .frame(height: 540)
    }

    private var chartExplanation: String {
        switch model.chartMode {
        case .orbs: "The folder as an orb, with its biggest items around it. Click an orb to select it, double-click to open it, click the centre to go back."
        case .sunburst: "Rings of folders in 3D, the biggest standing tallest. Click a block to select it, double-click to open it, click the middle to go back."
        case .treemap: "Rectangles sized by how much space each item takes."
        }
    }
}

private struct SizeSettings: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section {
                Picker("Measure sizes as", selection: $model.showLogicalSizes) {
                    Text("Space on disk").tag(false)
                    Text("File size").tag(true)
                }
                .pickerStyle(.radioGroup)
            }
            Section {
                LabeledContent("Space on disk") {
                    Text("What items really take up on your drive. Compressed files count smaller, and copies that share space count once. Best for freeing space.")
                        .multilineTextAlignment(.leading)
                }
                LabeledContent("File size") {
                    Text("How big the files say they are, the larger number Finder's Get Info shows. It can add up to more than your disk holds.")
                        .multilineTextAlignment(.leading)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

private struct IntelligenceSettings: View {
    @AppStorage(AppModel.Settings.Key.appleIntelligence) private var enabled = true

    var body: some View {
        Form {
            Section {
                Toggle("Use Apple Intelligence for What Is This?", isOn: $enabled)
                Text("Explanations are written on this Mac; nothing is sent anywhere. Sizes always come from your scan, and only Sectr's own rules can call something safe to remove. When this is off, Sectr answers from its built-in knowledge.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Status", value: status)
            }
        }
        .formStyle(.grouped)
    }

    private var status: String {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return "Ready on this Mac"
            case .unavailable(.appleIntelligenceNotEnabled): return "Turned off in System Settings"
            case .unavailable(.modelNotReady): return "Getting ready"
            case .unavailable(.deviceNotEligible): return "Not available on this Mac"
            default: return "Not available"
            }
        }
        #endif
        return "Needs macOS 26 or later"
    }
}
