import NativeBolabolCore
import SwiftUI

struct HyMTSettingsRow: View {
    @EnvironmentObject private var settings: GeneralSettingsStore
    @AppStorage("translation.providerID") private var providerID = ""
    @State private var installed = false
    @State private var downloading = false
    @State private var failure: String?

    var body: some View {
        HStack(spacing: 14) {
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
            if downloading {
                ProgressView().controlSize(.small)
                Text(settings.text(.downloading))
            } else if !installed {
                Button {
                    Task { await download() }
                } label: {
                    Label(settings.text(.download), systemImage: "arrow.down.circle")
                }
            } else if providerID == HyMTAssets.providerID {
                Label(settings.text(.selected), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button(settings.text(.use)) { providerID = HyMTAssets.providerID }
                    .accessibilityLabel("\(settings.text(.use)) \(HyMTAssets.name)")
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .onAppear { installed = HyMTAssets.isInstalled(at: HyMTAssets.directory) }
    }

    private func download() async {
        guard !downloading else { return }
        downloading = true
        failure = nil
        defer { downloading = false }
        do {
            _ = try await HyMTAssets.package.install(
                at: HyMTAssets.directory, progress: { _ in },
                fetch: { url in
                    try await PinnedModelPackage.download(url, using: .shared)
                })
            installed = HyMTAssets.isInstalled(at: HyMTAssets.directory)
        } catch {
            failure = error.localizedDescription
        }
    }
}
