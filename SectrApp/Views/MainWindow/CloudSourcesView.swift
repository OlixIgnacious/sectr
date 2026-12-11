import SectrCore
import SwiftUI

public struct CloudSourcesView: View {
    @Bindable var model: AppModel
    @State private var googleClientID: String = ""
    @State private var showAddS3Sheet: Bool = false

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        HSplitView {
            providersPane
                .frame(minWidth: 320, idealWidth: 360, maxWidth: 440, maxHeight: .infinity, alignment: .top)

            auditPane
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .sheet(isPresented: $showAddS3Sheet) {
            AddS3BucketSheet { creds in
                model.addS3Config(creds)
            }
        }
    }

    private var providersPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Google Drive Section
                GroupBox("Google Drive (OAuth 2.0 PKCE)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Requires `drive.metadata.readonly` (Google restricted scope; unverified OAuth apps are limited to 100 test users).")
                            .font(.sectrCaption)
                            .foregroundStyle(.secondary)

                        if model.driveForDesktopDetected {
                            Label("Google Drive for Desktop detected in ~/Library/CloudStorage (cross-audit flags mirrored cache files).", systemImage: "info.circle")
                                .font(.sectrCaption)
                                .foregroundStyle(.orange)
                        }

                        if model.googleDriveTokens != nil {
                            HStack {
                                Label("Connected", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                    .font(.sectrCaption)
                                Spacer()
                                Button("Scan Drive") {
                                    model.activeTab = .explorer
                                    model.scanGoogleDrive()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(model.isScanning)

                                Button("Sign Out") {
                                    model.disconnectGoogleDrive()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        } else {
                            TextField("Google OAuth Client ID", text: $googleClientID)
                                .textFieldStyle(.roundedBorder)
                                .font(.sectrCaption)
                            Button("Sign In with Google") {
                                model.signInGoogleDrive(clientID: googleClientID)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(googleClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(6)
                }

                // S3 / R2 / IDrive e2 Section
                GroupBox("S3 / IDrive e2 / Cloudflare R2 (SigV4)") {
                    VStack(alignment: .leading, spacing: 8) {
                        if model.s3Configs.isEmpty {
                            Text("No buckets configured. Credentials are stored locally in macOS Keychain.")
                                .font(.sectrCaption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(model.s3Configs) { cfg in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(cfg.providerLabel): \(cfg.bucket)")
                                            .font(.sectrCaption.weight(.semibold))
                                        Text("\(cfg.endpoint) (\(cfg.region))")
                                            .font(.sectrCaption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Button("Scan") {
                                        model.activeTab = .explorer
                                        model.scanS3(cfg)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(model.isScanning)

                                    Button(role: .destructive) {
                                        model.removeS3Config(cfg)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.plain)
                                }
                                Divider()
                            }
                        }

                        Button("Add S3 / R2 / IDrive e2 Bucket…") {
                            showAddS3Sheet = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(6)
                }

                if let hidden = model.lastS3HiddenBilling,
                   (hidden.incompleteMultipartCount > 0 || hidden.nonCurrentVersionCount > 0) {
                    GroupBox("Hidden S3 Billed Storage") {
                        VStack(alignment: .leading, spacing: 4) {
                            if hidden.incompleteMultipartCount > 0 {
                                Text("Incomplete multipart uploads: \(hidden.incompleteMultipartCount)")
                            }
                            if hidden.nonCurrentVersionCount > 0 {
                                Text("Non-current object versions: \(hidden.nonCurrentVersionCount) (\(SizeFormatter.string(fromBytes: hidden.nonCurrentVersionBytes)))")
                            }
                        }
                        .font(.sectrCaption)
                        .foregroundStyle(.orange)
                        .padding(6)
                    }
                }
            }
            .padding(12)
        }
    }

    private var auditPane: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cross-Location Audit (≥ 50 MB)")
                        .font(.headline)
                    Text("Matches local files against cloud hashes (SHA-256 / MD5 / single-part ETag) without downloading dataless files.")
                        .font(.sectrCaption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.isAuditingCloud {
                    ProgressView().controlSize(.small)
                } else if model.lastLocalSnapshot != nil && model.lastCloudSnapshot != nil {
                    Button("Re-run Audit") {
                        Task { await model.runCrossAuditIfReady() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(12)
            Divider()

            if let report = model.crossAuditReport {
                List {
                    if !report.iCloudLocalGiants.isEmpty {
                        Section("Downloaded iCloud Drive Giants (Evictable)") {
                            ForEach(report.iCloudLocalGiants) { item in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name).font(.system(size: 13, weight: .medium))
                                        Text(item.displayPath).font(.sectrCaption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(SizeFormatter.string(fromBytes: item.allocatedSize))
                                        .font(.sectrCaption.monospacedDigit())
                                    Button("Evict Local Copy") {
                                        model.evictLocalCopy(item.ref)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }

                    Section("Local ↔ Cloud Matches (\(report.duplicates.count))") {
                        if report.duplicates.isEmpty {
                            Text("No files ≥ 50 MB matched between your local scan and \(model.lastCloudSourceName ?? "cloud").")
                                .font(.sectrCaption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(report.duplicates) { dup in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(dup.fileName).font(.system(size: 13, weight: .medium))
                                            Text(dup.confidence.rawValue)
                                                .font(.sectrCaption)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color.blue.opacity(0.15), in: Capsule())
                                            if dup.isMirroredDriveCache {
                                                Text("Drive Mirror")
                                                    .font(.sectrCaption)
                                                    .foregroundStyle(.orange)
                                            }
                                        }
                                        Text("Local: \(dup.localPath)")
                                            .font(.sectrCaption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Text("\(dup.remoteSourceName): \(dup.remoteDisplayPath)")
                                            .font(.sectrCaption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(SizeFormatter.string(fromBytes: dup.sizeBytes))
                                        .font(.sectrCaption.monospacedDigit())
                                }
                                .contextMenu {
                                    Button("Reveal Local in Finder") {
                                        if let localSnap = model.lastLocalSnapshot {
                                            FileActions.revealInFinder(path: localSnap.fullDiskPath(for: dup.localRef.index))
                                        }
                                    }
                                    if !dup.isMirroredDriveCache {
                                        Button("Add Local Copy to Review List") {
                                            model.addToReviewList(dup.localRef)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            } else {
                ContentUnavailableView(
                    "Scan Both Local & Cloud to Audit",
                    systemImage: "arrow.left.arrow.right.circle",
                    description: Text("Run a local scan and a Google Drive or S3/R2/e2 scan to detect ≥ 50 MB duplicates and evictable iCloud files.")
                )
            }
        }
    }
}

private struct AddS3BucketSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onSave: (S3Credentials) -> Void

    @State private var preset = "IDrive e2"
    @State private var endpoint = "https://s3.us-west-1.idrivee2.com"
    @State private var region = "us-west-1"
    @State private var bucket = ""
    @State private var accessKey = ""
    @State private var secretKey = ""
    @State private var usePathStyle = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add S3-Compatible Bucket")
                .font(.headline)

            Picker("Provider", selection: $preset) {
                Text("IDrive e2").tag("IDrive e2")
                Text("Cloudflare R2").tag("Cloudflare R2")
                Text("Amazon S3").tag("Amazon S3")
            }
            .onChange(of: preset) {
                if preset == "Cloudflare R2" {
                    region = "auto"
                    endpoint = "https://<ACCOUNT_ID>.r2.cloudflarestorage.com"
                } else if preset == "IDrive e2" {
                    region = "us-west-1"
                    endpoint = "https://s3.us-west-1.idrivee2.com"
                } else {
                    region = "us-east-1"
                    endpoint = "https://s3.us-east-1.amazonaws.com"
                }
            }

            Form {
                TextField("Endpoint URL", text: $endpoint)
                TextField("Region (e.g. us-west-1 or auto)", text: $region)
                TextField("Bucket Name", text: $bucket)
                TextField("Access Key ID", text: $accessKey)
                SecureField("Secret Access Key", text: $secretKey)
                Toggle("Use Path-Style URLs", isOn: $usePathStyle)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save to Keychain") {
                    onSave(
                        S3Credentials(
                            providerLabel: preset,
                            endpoint: endpoint,
                            region: region,
                            bucket: bucket,
                            accessKeyID: accessKey,
                            secretAccessKey: secretKey,
                            usePathStyle: usePathStyle
                        )
                    )
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(bucket.isEmpty || accessKey.isEmpty || secretKey.isEmpty || endpoint.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 440)
    }
}
