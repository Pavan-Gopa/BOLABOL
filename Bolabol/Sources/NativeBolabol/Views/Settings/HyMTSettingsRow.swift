import NativeBolabolCore
import SwiftUI

struct HyMTSettingsRow: View {
    @EnvironmentObject private var settings: GeneralSettingsStore
    @AppStorage("translation.providerID") private var providerID = ""
    @AppStorage("translation.preferDedicatedTranslatorForPolishing") private var preferDedicatedTranslatorForPolishing = true
    @State private var installed = false
    @State private var hasLocalFiles = false
    @State private var downloading = false
    @State private var downloadProgress: Double?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "translate")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 6) {
                    Text(HyMTAssets.name).font(.headline)
                    Text("\(settings.text(.localEngine)) · 4-bit · 1.02 GB")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if let failure {
                        Text(failure).font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 8) {
                    if downloading {
                        VStack(alignment: .trailing, spacing: 4) {
                            ProgressView(value: downloadProgress)
                                .frame(width: 120)
                            Text(downloadLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if !installed {
                        Button {
                            Task { await download() }
                        } label: {
                            Label(settings.text(.download), systemImage: "arrow.down.circle")
                        }
                        .buttonStyle(.borderedProminent)
                    } else if providerID == HyMTAssets.providerID {
                        Label(settings.text(.selected), systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(.green.opacity(0.35), lineWidth: 0.75)
                            )
                    } else {
                        Button(settings.text(.use)) { providerID = HyMTAssets.providerID }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("\(settings.text(.use)) \(HyMTAssets.name)")
                    }

                    if !downloading && (installed || hasLocalFiles) {
                        Button(role: .destructive) {
                            Task { await deleteModel() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "trash")
                                Text(settings.text(.delete))
                            }
                            .foregroundStyle(.red)
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .controlSize(.small)
                    }
                }
            }

            if installed && providerID == HyMTAssets.providerID {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(settings.text(.hyMTUseForPolishingToggle), isOn: $preferDedicatedTranslatorForPolishing)
                        .toggleStyle(.checkbox)
                    Text(settings.text(.hyMTUseForPolishingHint))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 42)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(.separator.opacity(0.5))
        }
        .onAppear { refreshStatus() }
    }

    private var downloadLabel: String {
        guard let progress = downloadProgress else {
            return settings.text(.downloading)
        }
        let percent = Int((progress * 100).rounded())
        return "\(settings.text(.downloading)) \(percent)%"
    }

    private func refreshStatus() {
        installed = HyMTAssets.isInstalled(at: HyMTAssets.directory)
        hasLocalFiles = FileManager.default.fileExists(atPath: HyMTAssets.directory.path)
    }

    private func download() async {
        guard !downloading else { return }
        downloading = true
        downloadProgress = nil
        failure = nil
        defer { downloading = false }
        do {
            _ = try await HyMTAssets.package.install(
                at: HyMTAssets.directory,
                progress: { value in
                    Task { @MainActor in
                        downloadProgress = value
                    }
                },
                fetch: { url in
                    try await PinnedModelPackage.download(url, using: .shared)
                })
            refreshStatus()
        } catch {
            failure = error.localizedDescription
            refreshStatus()
        }
    }

    private func deleteModel() async {
        failure = nil
        await HyMTTranslator.shared.evict()
        try? FileManager.default.removeItem(at: HyMTAssets.directory)
        if providerID == HyMTAssets.providerID {
            providerID = ""
        }
        refreshStatus()
    }
}
