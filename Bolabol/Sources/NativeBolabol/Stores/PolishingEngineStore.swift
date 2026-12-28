import Combine
import Darwin
import Foundation
import HuggingFace
import NativeBolabolCore

@MainActor
final class PolishingEngineStore: ObservableObject {
    static let disabledEngineID = "polishing-disabled"
    static let mlxSwiftEngineID = "mlx-swift-local-model"

    private static let selectedEngineDefaultsKey = "polishing.selectedEngineID"
    private static let lastNonDisabledEngineDefaultsKey = "polishing.lastNonDisabledEngineID"
    private static let lastActiveModelDefaultsKey = "polishing.lastActiveModelID"
    private static let modelSettingsDefaultsKey = "polishing.modelSettings"
    private static let apiSettingsDefaultsKey = "polishing.apiProviderSettings"
    /// Shared with the `translation.providerID` AppStorage in ContentView /
    /// TranslationModalView so provider removal can clear a stale selection.
    private static let translationProviderDefaultsKey = "translation.providerID"
    private static let dismissedCustomModelPathsDefaultsKey = "polishing.dismissedCustomModelPaths"

    let catalog: PolishingModelCatalog

    private let ruleEngine: any PolishingEngine
    private let userDefaults: UserDefaults
    private let fileManager: FileManager
    private let modelsDirectory: URL
    private let scanner: LocalModelScanner
    private let credentialStore: any APIProviderCredentialStoring
    private var mlxEngines: [String: MLXSwiftPolishingEngine] = [:]
    private var cloudEngines: [String: CloudTextPolishingEngine] = [:]
    private var preparationTasks: [String: Task<Void, Never>] = [:]
    private var lastPersistedDownloadFractions: [String: Double] = [:]

    @Published private(set) var settings: PolishingModelSettings {
        didSet {
            saveModelSettings()
        }
    }
    @Published private(set) var apiSettings: APIProviderSettings {
        didSet {
            saveAPISettings()
            cloudEngines.removeAll()
        }
    }
    @Published private(set) var preparationSnapshot: ModelPreparationSnapshot
    @Published private(set) var preparingModelIDs: Set<String> = []
    @Published private(set) var downloadingByteProgress: [String: (downloaded: Int64, total: Int64)] = [:]
    @Published private(set) var isScanning: Bool = false
    @Published private(set) var lastScanResultCount: Int?
    @Published private(set) var lastScanSkippedUnsupportedCount: Int?

    @Published var selectedEngineID: String {
        didSet {
            if !Self.validEngineIDs(apiSettings: apiSettings).contains(selectedEngineID) {
                selectedEngineID = Self.defaultEngineID
                return
            }

            userDefaults.set(selectedEngineID, forKey: Self.selectedEngineDefaultsKey)
            if selectedEngineID != Self.disabledEngineID {
                userDefaults.set(selectedEngineID, forKey: Self.lastNonDisabledEngineDefaultsKey)
            }
            if oldValue == Self.mlxSwiftEngineID && selectedEngineID != Self.mlxSwiftEngineID {
                Task { await MLXWarmWorkerPool.shared.evict() }
            }
            refreshPreparationSnapshot()
        }
    }

    init(
        catalog: PolishingModelCatalog = .nativeMLX,
        ruleEngine: any PolishingEngine = LocalRuleBasedPolishingEngine(),
        userDefaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        modelsDirectory: URL? = nil,
        credentialStore: any APIProviderCredentialStoring = KeychainAPIProviderCredentialStore(),
        scanner: LocalModelScanner = LocalModelScanner()
    ) {
        self.catalog = catalog
        self.ruleEngine = ruleEngine
        self.userDefaults = userDefaults
        self.fileManager = fileManager
        self.credentialStore = credentialStore
        self.modelsDirectory = modelsDirectory ?? MLXSwiftPolishingEngine.defaultModelDirectory(
            fileManager: fileManager
        )
        self.scanner = scanner
        self.settings = Self.loadModelSettings(from: userDefaults)
        let loadedAPISettings = Self.hydratedAPISettings(
            Self.loadAPISettings(from: userDefaults),
            credentialStore: credentialStore
        )
        self.apiSettings = loadedAPISettings

        let storedEngineID = userDefaults.string(forKey: Self.selectedEngineDefaultsKey)
        self.selectedEngineID = Self.validEngineIDs(apiSettings: loadedAPISettings).contains(storedEngineID ?? "")
            ? storedEngineID!
            : Self.defaultEngineID
        self.preparationSnapshot = .notReady(
            message: AppText.localized(.modelStatusUnavailable, language: .english)
        )

        if storedEngineID == nil {
            userDefaults.set(Self.defaultEngineID, forKey: Self.selectedEngineDefaultsKey)
        }

        reconcileModelStates(refreshSnapshot: false)
        pruneStaleCustomModels()
        refreshPreparationSnapshot()
        saveAPISettings()
        Task { @MainActor [weak self] in
            await self?.scanForLocalModels()
        }
    }

    static func live() -> PolishingEngineStore {
        PolishingEngineStore()
    }

    var activeEngine: any PolishingEngine {
        engine(for: selectedEngineID) ?? ruleEngine
    }

    /// Resolves a stored engine ID to a polishing engine, or nil when a
    /// custom instance is gone (deleted). Nil lets translation callers fall
    /// back to the active engine instead of polishing with an empty config.
    func engine(for engineID: String) -> (any PolishingEngine)? {
        if engineID == Self.disabledEngineID {
            return MissingPolishingModelEngine()
        }

        if let resolved = apiSettings.resolve(engineID: engineID) {
            if resolved.kind == .custom {
                // Deleted instances resolve to nil so the active-engine
                // fallback runs, the same way an unavailable provider is
                // handled today.
                guard let instance = resolved.customInstanceID.flatMap({ apiSettings.customInstance(id: $0) }) else {
                    return nil
                }
                let cacheKey = instance.engineID
                if let cached = cloudEngines[cacheKey] {
                    return cached
                }
                let engine = CloudTextPolishingEngine(
                    kind: .custom,
                    configuration: instance.configuration,
                    customInstance: instance
                )
                cloudEngines[cacheKey] = engine
                return engine
            }
            let cacheKey = resolved.kind.polishingEngineID
            if let cached = cloudEngines[cacheKey] {
                return cached
            }
            let engine = CloudTextPolishingEngine(
                kind: resolved.kind,
                configuration: apiSettings.configuration(for: resolved.kind)
            )
            cloudEngines[cacheKey] = engine
            return engine
        }

        guard engineID == Self.mlxSwiftEngineID else { return ruleEngine }

        reconcileModelStates()
        guard let activeModel = settings.activeDownloadedModel(catalog: catalog) else {
            return MissingPolishingModelEngine()
        }

        let localURL = activeModel.localURL ?? activeModel.model.localDirectoryURL
        return cachedMLXEngine(
            for: activeModel.model,
            localURL: localURL
        )
    }
    /// Returns an MLX engine for the given model, regardless of which model
    /// is currently "active" in polishing settings. Used by the Translation modal
    /// so users can pick any downloaded model independently.
    func engine(forLocalMLXModel model: PolishingModelDescriptor) -> any PolishingEngine {
        reconcileModelStates()
        guard settings.installationState(for: model.id).isDownloaded else {
            return MissingPolishingModelEngine()
        }
        let localURL = settings.installationState(for: model.id).localURL ?? model.localDirectoryURL
        return cachedMLXEngine(for: model, localURL: localURL)
    }

    var descriptors: [PolishingEngineDescriptor] {
        let localDescriptors = [
            PolishingEngineDescriptor(
                id: Self.disabledEngineID,
                displayName: "Polishing Disabled",
                isActive: selectedEngineID == Self.disabledEngineID
            ),
            PolishingEngineDescriptor(
                id: ruleEngine.id,
                displayName: ruleEngine.displayName,
                isActive: selectedEngineID == ruleEngine.id
            ),
            PolishingEngineDescriptor(
                id: Self.mlxSwiftEngineID,
                displayName: "Local MLX Model",
                isActive: selectedEngineID == Self.mlxSwiftEngineID
            )
        ]
        let cloudDescriptors = apiSettings.availablePolishingProviders.map { provider in
            PolishingEngineDescriptor(
                id: provider.engineID,
                displayName: provider.displayName,
                isActive: selectedEngineID == provider.engineID
            )
        }

        return localDescriptors + cloudDescriptors
    }

    var models: [PolishingModelDescriptor] {
        catalog.models
    }

    var customModels: [PolishingModelDescriptor] {
        settings.customModels
    }

    var allModels: [PolishingModelDescriptor] {
        catalog.models + settings.customModels
    }

    var activeModel: PolishingModelDescriptor? {
        settings.activeModel(catalog: catalog)
    }

    var isPreparingAnyModel: Bool {
        !preparingModelIDs.isEmpty
    }

    var canAutoPolishAfterTranscription: Bool {
        guard selectedEngineID != Self.disabledEngineID else {
            return false
        }

        if apiSettings.resolve(engineID: selectedEngineID) != nil {
            return apiSettings.availablePolishingProviders.contains { $0.engineID == selectedEngineID }
        }

        reconcileModelStates()
        return selectedEngineID != Self.mlxSwiftEngineID || settings.activeDownloadedModel(catalog: catalog) != nil
    }

    /// Whether the active polishing engine can honor a translation instruction.
    /// Only cloud LLM providers and downloaded local MLX models can translate text;
    /// the rule-based engine and missing/disabled engines cannot. Used to decide
    /// whether the HUD language ("A") control may be enabled for transcription
    /// models that have no native translation (Parakeet, English-only Whisper).
    var isActiveEngineTranslationCapable: Bool {
        guard selectedEngineID != Self.disabledEngineID else { return false }

        if apiSettings.resolve(engineID: selectedEngineID) != nil {
            return apiSettings.availablePolishingProviders.contains { $0.engineID == selectedEngineID }
        }

        // Rule-based fallback engine: no LLM, cannot translate.
        guard selectedEngineID == Self.mlxSwiftEngineID else { return false }

        reconcileModelStates()
        return settings.activeDownloadedModel(catalog: catalog) != nil
    }

    func updateAPIConfiguration(
        _ configuration: APIProviderConfiguration,
        for kind: APIProviderKind
    ) {
        apiSettings.setConfiguration(configuration, for: kind)

        if !Self.validEngineIDs(apiSettings: apiSettings).contains(selectedEngineID) {
            selectedEngineID = Self.defaultEngineID
        } else {
            refreshPreparationSnapshot()
        }
    }

    func selectAPIProvider(_ kind: APIProviderKind) {
        guard apiSettings.availablePolishingProviders.contains(where: { $0.kind == kind }) else {
            return
        }

        selectedEngineID = kind.polishingEngineID
    }
    /// Instance-aware configuration write (ADR-031). Returns false when the
    /// engine ID is unknown or its custom instance is gone.
    @discardableResult
    func updateAPIConfiguration(
        _ configuration: APIProviderConfiguration,
        forEngineID engineID: String
    ) -> Bool {
        var settings = apiSettings
        guard settings.setConfiguration(configuration, forEngineID: engineID) else { return false }
        apiSettings = settings

        if !Self.validEngineIDs(apiSettings: apiSettings).contains(selectedEngineID) {
            selectedEngineID = Self.defaultEngineID
        } else {
            refreshPreparationSnapshot()
        }
        return true
    }

    /// Instance-aware provider selection (ADR-031). Ignores engine IDs that
    /// are not currently available, the same way `selectAPIProvider(_:)` does.
    func selectAPIProvider(engineID: String) {
        guard apiSettings.availablePolishingProviders.contains(where: { $0.engineID == engineID }) else {
            return
        }

        selectedEngineID = engineID
    }

    /// Appends a custom provider instance with a fresh UUID id and persists
    /// it (keys go to the keychain via `saveAPISettings`).
    @discardableResult
    func addCustomProvider(name: String) -> CustomAPIProviderInstance {
        var settings = apiSettings
        let instance = settings.addCustomProvider(name: name)
        apiSettings = settings
        return instance
    }

    /// Renames a custom provider instance. Returns false (and changes
    /// nothing) when the name is blank or taken case-insensitively.
    @discardableResult
    func renameCustomProvider(id: String, name: String) -> Bool {
        var settings = apiSettings
        guard settings.renameCustomProvider(id: id, name: name) else { return false }
        apiSettings = settings
        refreshPreparationSnapshot()
        return true
    }

    /// Removes a custom provider instance (ADR-031): deletes its keychain
    /// item and repairs `selectedEngineID` / last-non-disabled when they
    /// pointed at its engine ID, the same way an unavailable provider is
    /// handled today. A `translation.providerID` pointing at its engine ID
    /// is cleared too, so pipeline translation falls back to the active
    /// engine instead of resolving a deleted instance.
    func removeCustomProvider(id: String) {
        var settings = apiSettings
        guard let removed = settings.removeCustomProvider(id: id) else { return }
        apiSettings = settings
        try? credentialStore.saveKeys([], account: removed.keychainAccount)
        if selectedEngineID == removed.engineID {
            selectedEngineID = Self.defaultEngineID
        } else {
            refreshPreparationSnapshot()
        }
        if userDefaults.string(forKey: Self.lastNonDisabledEngineDefaultsKey) == removed.engineID {
            userDefaults.removeObject(forKey: Self.lastNonDisabledEngineDefaultsKey)
        }
        if userDefaults.string(forKey: Self.translationProviderDefaultsKey) == removed.engineID {
            userDefaults.removeObject(forKey: Self.translationProviderDefaultsKey)
        }
    }

    func isPreparing(_ model: PolishingModelDescriptor) -> Bool {
        preparingModelIDs.contains(model.id)
    }

    func installationState(
        for model: PolishingModelDescriptor
    ) -> PolishingModelInstallationState {
        settings.installationState(for: model.id)
    }

    func activate(_ model: PolishingModelDescriptor) {
        reconcileModelStates()
        guard settings.installationState(for: model.id).isDownloaded else { return }
        guard settings.activate(modelID: model.id, catalog: catalog) else { return }
        userDefaults.set(model.id, forKey: Self.lastActiveModelDefaultsKey)
        selectedEngineID = Self.mlxSwiftEngineID
        refreshPreparationSnapshot()
    }

    /// Automatically enables the polishing engine and activates the last used
    /// or available downloaded model when the user selects Variant 1 or 2 via the HUD widget.
    func ensurePolishingEnabledForWidgetTarget() {
        if selectedEngineID == Self.disabledEngineID {
            let lastEngine = userDefaults.string(forKey: Self.lastNonDisabledEngineDefaultsKey)
            let valid = Self.validEngineIDs(apiSettings: apiSettings)
            if let lastEngine, valid.contains(lastEngine), lastEngine != Self.disabledEngineID {
                selectedEngineID = lastEngine
            } else {
                selectedEngineID = Self.mlxSwiftEngineID
            }
        }

        reconcileModelStates()
        if selectedEngineID == Self.mlxSwiftEngineID && settings.activeDownloadedModel(catalog: catalog) == nil {
            let availableDownloaded = allModels.filter { settings.installationState(for: $0.id).isDownloaded }
            let lastModelID = userDefaults.string(forKey: Self.lastActiveModelDefaultsKey)
            if let lastModelID, let targetModel = availableDownloaded.first(where: { $0.id == lastModelID }) {
                activate(targetModel)
            } else if let firstDownloaded = availableDownloaded.first {
                activate(firstDownloaded)
            }
        }
    }

    func remove(_ model: PolishingModelDescriptor) {
        if model.isCustom {
            dismissCustomModel(model)
            return
        }
        Task { await MLXWarmWorkerPool.shared.evict() }
        try? fileManager.removeItem(at: cacheDirectory(for: model))
        try? fileManager.removeItem(at: directCacheDirectory(for: model))
        if let localURL = settings.installationState(for: model.id).localURL,
           localURL.path.hasPrefix(modelsDirectory.path) {
            try? fileManager.removeItem(at: localURL)
        }

        mlxEngines = mlxEngines.filter { key, _ in
            key != model.id && !key.hasPrefix("\(model.id)|")
        }
        settings.remove(modelID: model.id)
        refreshPreparationSnapshot()
    }

    /// Removes a scanned custom model from the list only and remembers its path
    /// so subsequent scans will not re-add it while the folder still exists.
    func dismissCustomModel(_ model: PolishingModelDescriptor) {
        if let path = model.localDirectoryURL?.standardizedFileURL.path, !path.isEmpty {
            var dismissed = dismissedCustomModelPaths
            dismissed.insert(path)
            saveDismissedCustomModelPaths(dismissed)
        }
        mlxEngines = mlxEngines.filter { key, _ in
            key != model.id && !key.hasPrefix("\(model.id)|")
        }
        settings.removeCustomModel(id: model.id)
        refreshPreparationSnapshot()
    }

    /// Moves a scanned custom model's folder (or its enclosing HuggingFace
    /// `models--*` cache directory when inside `modelsDirectory` or
    /// `~/.cache/huggingface/hub`) to the Trash, falling back to direct removal
    /// only when strictly inside `modelsDirectory`.
    func deleteCustomModelFromDisk(_ model: PolishingModelDescriptor) {
        Task { await MLXWarmWorkerPool.shared.evict() }
        if let localURL = model.localDirectoryURL?.standardizedFileURL {
            let targetURL = deletionTargetURL(forCustomModelURL: localURL)
            do {
                try fileManager.trashItem(at: targetURL, resultingItemURL: nil)
            } catch {
                let modelsPath = modelsDirectory.standardizedFileURL.path
                let targetPath = targetURL.standardizedFileURL.path
                if targetPath.hasPrefix(modelsPath + "/") {
                    try? fileManager.removeItem(at: targetURL)
                }
            }
            var dismissed = dismissedCustomModelPaths
            dismissed.remove(localURL.path)
            saveDismissedCustomModelPaths(dismissed)
        }

        mlxEngines = mlxEngines.filter { key, _ in
            key != model.id && !key.hasPrefix("\(model.id)|")
        }
        settings.removeCustomModel(id: model.id)
        refreshPreparationSnapshot()
    }

    private func deletionTargetURL(forCustomModelURL localURL: URL) -> URL {
        // Match `<root>/models--<org>--<name>/snapshots/<rev>`
        let snapshotsDir = localURL.deletingLastPathComponent()
        if snapshotsDir.lastPathComponent == "snapshots" {
            let repoCacheDir = snapshotsDir.deletingLastPathComponent()
            if repoCacheDir.lastPathComponent.hasPrefix("models--") {
                let rootDir = repoCacheDir.deletingLastPathComponent().standardizedFileURL.path
                let modelsRoot = modelsDirectory.standardizedFileURL.path
                let hfHubRoot = fileManager.homeDirectoryForCurrentUser
                    .appendingPathComponent(".cache/huggingface/hub", isDirectory: true)
                    .standardizedFileURL.path
                if rootDir == modelsRoot
                    || rootDir.hasPrefix(modelsRoot + "/")
                    || rootDir == hfHubRoot
                    || rootDir.hasPrefix(hfHubRoot + "/") {
                    return repoCacheDir
                }
            }
        }
        return localURL
    }

    private var dismissedCustomModelPaths: Set<String> {
        Set(userDefaults.stringArray(forKey: Self.dismissedCustomModelPathsDefaultsKey) ?? [])
    }

    private func saveDismissedCustomModelPaths(_ paths: Set<String>) {
        userDefaults.set(Array(paths).sorted(), forKey: Self.dismissedCustomModelPathsDefaultsKey)
    }

    // MARK: - Local Model Scanning

    func scanForLocalModels() async {
        guard !isScanning else { return }
        isScanning = true
        lastScanResultCount = nil
        lastScanSkippedUnsupportedCount = nil

        let scannerCopy = scanner
        let scanResult = await Task.detached(priority: .userInitiated) {
            scannerCopy.scanAll()
        }.value

        // Prune dismissed paths that no longer exist on disk.
        let existingDismissed = dismissedCustomModelPaths.filter {
            fileManager.fileExists(atPath: $0)
        }
        if existingDismissed.count != dismissedCustomModelPaths.count {
            saveDismissedCustomModelPaths(existingDismissed)
        }

        // Filter out models already in catalog (by repositoryID) and dismissed paths
        let catalogRepoIDs = Set(catalog.models.map(\.repositoryID))
        let newModels = scanResult.models.filter { model in
            if catalogRepoIDs.contains(model.repositoryID) {
                return false
            }
            if let path = model.localDirectoryURL?.standardizedFileURL.path,
               existingDismissed.contains(path) {
                return false
            }
            return true
        }

        settings.addCustomModels(newModels)

        // Mark all custom models as downloaded with their local URL
        for model in settings.customModels {
            if let dirURL = model.localDirectoryURL {
                settings.markDownloaded(modelID: model.id, localURL: dirURL)
            }
        }

        lastScanResultCount = newModels.count
        lastScanSkippedUnsupportedCount = scanResult.skippedUnsupportedCount
        isScanning = false
        reconcileModelStates(refreshSnapshot: false)
        refreshPreparationSnapshot()
    }

    func reconcileModelStates() {
        reconcileModelStates(refreshSnapshot: true)
    }

    func removeCustomModel(_ model: PolishingModelDescriptor) {
        // Only remove from list, do NOT delete files from disk
        mlxEngines.removeValue(forKey: model.id)
        settings.removeCustomModel(id: model.id)
        refreshPreparationSnapshot()
    }

    func startPreparing(_ model: PolishingModelDescriptor) {
        guard model.backend == .mlxSwiftLLM else { return }
        guard preparingModelIDs.isEmpty else { return }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.prepare(model)
        }
        preparationTasks[model.id] = task
    }

    func cancelPreparing(_ model: PolishingModelDescriptor) {
        preparationTasks[model.id]?.cancel()
        preparationTasks.removeValue(forKey: model.id)
        ActiveDownloadProcessRegistry.shared.terminate(tag: model.id)

        let wasDownloaded = settings.installationState(for: model.id).status == .downloaded
        if !wasDownloaded {
            let snapshotDir = directCacheDirectory(for: model)
                .appendingPathComponent("snapshots", isDirectory: true)
                .appendingPathComponent(model.revision, isDirectory: true)
            if let contents = try? fileManager.contentsOfDirectory(
                at: snapshotDir,
                includingPropertiesForKeys: nil
            ) {
                for url in contents {
                    let name = url.lastPathComponent
                    if name.hasSuffix(".download") || name.hasSuffix(".lock") {
                        try? fileManager.removeItem(at: url)
                    }
                }
            }
            settings.remove(modelID: model.id)
        }

        downloadingByteProgress.removeValue(forKey: model.id)
        lastPersistedDownloadFractions.removeValue(forKey: model.id)
        preparingModelIDs.remove(model.id)
        refreshPreparationSnapshot()
    }

    func prepare(_ model: PolishingModelDescriptor) async {
        guard model.backend == .mlxSwiftLLM else { return }
        guard preparingModelIDs.isEmpty else { return }

        preparingModelIDs.insert(model.id)
        lastPersistedDownloadFractions.removeValue(forKey: model.id)
        settings.markDownloading(modelID: model.id, progressFraction: nil)
        selectedEngineID = Self.mlxSwiftEngineID
        preparationSnapshot = .downloading(
            progressFraction: nil,
            modelDirectory: modelsDirectory,
            message: "Downloading \(model.displayName)."
        )

        defer {
            preparingModelIDs.remove(model.id)
            preparationTasks.removeValue(forKey: model.id)
            downloadingByteProgress.removeValue(forKey: model.id)
            lastPersistedDownloadFractions.removeValue(forKey: model.id)
        }

        do {
            let snapshotURL = try await downloadSnapshot(for: model) { [weak self] progress in
                guard let self else { return }
                let fraction: Double?
                if progress.totalUnitCount > 0 {
                    fraction = progress.fractionCompleted
                    self.downloadingByteProgress[model.id] = (
                        downloaded: progress.completedUnitCount,
                        total: progress.totalUnitCount
                    )
                } else {
                    fraction = nil
                }

                let shouldPersist: Bool
                if let fraction {
                    let previous = self.lastPersistedDownloadFractions[model.id]
                    shouldPersist = previous == nil
                        || abs(fraction - (previous ?? -1)) >= 0.01
                        || fraction >= 1.0
                    if shouldPersist {
                        self.lastPersistedDownloadFractions[model.id] = fraction
                    }
                } else {
                    shouldPersist = self.lastPersistedDownloadFractions[model.id] == nil
                }

                if shouldPersist {
                    self.settings.markDownloading(
                        modelID: model.id,
                        progressFraction: fraction
                    )
                }
                self.preparationSnapshot = .downloading(
                    progressFraction: fraction,
                    modelDirectory: self.modelsDirectory,
                    message: "Downloading \(model.displayName)."
                )
            }

            if Task.isCancelled {
                throw CancellationError()
            }

            settings.markDownloaded(
                modelID: model.id,
                localURL: snapshotURL
            )
            _ = settings.activate(modelID: model.id, catalog: catalog)
            preparationSnapshot = .ready(
                modelDirectory: snapshotURL,
                message: String(
                    format: AppText.localized(.modelDownloadedLoadsOnFirstUse, language: .english),
                    model.displayName
                )
            )
        } catch is CancellationError {
            if settings.installationState(for: model.id).status != .downloaded {
                settings.remove(modelID: model.id)
            }
        } catch {
            if Task.isCancelled {
                if settings.installationState(for: model.id).status != .downloaded {
                    settings.remove(modelID: model.id)
                }
            } else {
                settings.markFailed(
                    modelID: model.id,
                    errorMessage: error.localizedDescription
                )
                preparationSnapshot = .failed(
                    message: error.localizedDescription,
                    modelDirectory: modelsDirectory
                )
            }
        }

        refreshPreparationSnapshot()
    }

    func refreshPreparationSnapshot() {
        guard selectedEngineID != Self.disabledEngineID else {
            preparationSnapshot = .notReady(
                message: AppText.localized(.polishingDisabledStatus, language: .english)
            )
            return
        }

        if let resolved = apiSettings.resolve(engineID: selectedEngineID),
          let configuration = apiSettings.configuration(forEngineID: selectedEngineID)
        {
            let name = apiSettings.displayName(forEngineID: selectedEngineID)
              ?? resolved.kind.displayName
            preparationSnapshot = .ready(
                message: "\(name) \(configuration.textModel) is configured."
            )
            return
        }

        guard selectedEngineID == Self.mlxSwiftEngineID else {
            preparationSnapshot = .ready(
                message: AppText.localized(.noPreparationRequired, language: .english)
            )
            return
        }

        guard let activeModel = settings.activeDownloadedModel(catalog: catalog)?.model else {
            preparationSnapshot = .notReady(
                modelDirectory: modelsDirectory,
                message: AppText.localized(.chooseLocalPolishingModelShort, language: .english)
            )
            return
        }

        let localURL = settings.installationState(for: activeModel.id).localURL
        let engine = cachedMLXEngine(for: activeModel, localURL: localURL)
        Task { @MainActor [weak self] in
            let snapshot = await engine.preparationSnapshot()
            guard self?.settings.activeModelID == activeModel.id else { return }
            self?.preparationSnapshot = snapshot
        }
    }

    private func cachedMLXEngine(
        for model: PolishingModelDescriptor,
        localURL: URL?
    ) -> MLXSwiftPolishingEngine {
        let cacheKey = [model.id, localURL?.path].compactMap(\.self).joined(separator: "|")
        if let cachedEngine = mlxEngines[cacheKey] {
            return cachedEngine
        }

        let engine = MLXSwiftPolishingEngine(
            model: model,
            localModelDirectory: localURL,
            preparationModelDirectory: modelsDirectory
        )
        mlxEngines[cacheKey] = engine
        return engine
    }

    private func downloadSnapshot(
        for model: PolishingModelDescriptor,
        progress: @MainActor @Sendable @escaping (Progress) -> Void
    ) async throws -> URL {
        if Self.directSnapshotDownloadModelIDs.contains(model.id) {
            NativeBolabolLog.models.info(
                "Using direct snapshot download for \(model.repositoryID, privacy: .public)."
            )
            return try await downloadSnapshotDirectly(for: model, progress: progress)
        }

        guard let repoID = Repo.ID(rawValue: model.repositoryID) else {
            throw PolishingModelDownloadError.invalidRepositoryID(model.repositoryID)
        }

        try fileManager.createDirectory(
            at: modelsDirectory,
            withIntermediateDirectories: true
        )

        let hubCache = HubCache(cacheDirectory: modelsDirectory)
        let hubClient = HubClient(cache: hubCache)

        do {
            return try await hubClient.downloadSnapshot(
                of: repoID,
                revision: model.revision,
                matching: Self.mlxModelDownloadPatterns,
                maxConcurrentDownloads: 1,
                progressHandler: progress
            )
        } catch {
            NativeBolabolLog.models.error(
                "Hub snapshot download failed for \(model.repositoryID, privacy: .public): \(error.localizedDescription, privacy: .public). Falling back to direct snapshot download."
            )
            return try await downloadSnapshotDirectly(for: model, progress: progress)
        }
    }

    private func downloadSnapshotDirectly(
        for model: PolishingModelDescriptor,
        progress progressHandler: @MainActor @Sendable @escaping (Progress) -> Void
    ) async throws -> URL {
        let entries = try await directSnapshotEntries(for: model)
        let snapshotURL = modelsDirectory
            .appendingPathComponent("Direct", isDirectory: true)
            .appendingPathComponent(model.huggingFaceCacheFolderName, isDirectory: true)
            .appendingPathComponent("snapshots", isDirectory: true)
            .appendingPathComponent(model.revision, isDirectory: true)

        try fileManager.createDirectory(
            at: snapshotURL,
            withIntermediateDirectories: true
        )

        let totalBytes = entries.reduce(Int64(0)) { partial, entry in
            partial + max(entry.size ?? 1, 1)
        }
        let progress = Progress(totalUnitCount: max(totalBytes, 1))
        progressHandler(progress)

        var completedBytes: Int64 = 0
        for entry in entries {
            guard ModelDownloadPathPolicy.isSafe(entry.path) else {
                throw PolishingModelDownloadError.invalidRemotePath(entry.path)
            }
            let destination = snapshotURL.appendingPathComponent(entry.path)
            let expectedBytes = entry.size ?? entry.lfs?.size
            let expectedSHA256 = entry.lfs?.oid
            if isCompleteDownloadedFile(at: destination, expectedBytes: expectedBytes) {
                completedBytes += max(expectedBytes ?? 1, 1)
                progress.completedUnitCount = min(completedBytes, progress.totalUnitCount)
                progressHandler(progress)
                continue
            }

            try fileManager.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            let sourceURL = try directResolveURL(
                repositoryID: model.repositoryID,
                revision: model.revision,
                path: entry.path
            )
            try await downloadDirectFile(
                modelID: model.id,
                from: sourceURL,
                to: destination,
                expectedBytes: expectedBytes,
                expectedSHA256: expectedSHA256,
                completedBytesBeforeFile: completedBytes,
                progress: progress,
                progressHandler: progressHandler
            )

            completedBytes += max(expectedBytes ?? fileSize(at: destination) ?? 1, 1)
            progress.completedUnitCount = min(completedBytes, progress.totalUnitCount)
            progressHandler(progress)
        }

        guard snapshotHasCompleteWeights(snapshotURL) else {
            throw PolishingModelDownloadError.incompleteSnapshot(model.repositoryID)
        }

        return snapshotURL
    }

    private func directSnapshotEntries(
        for model: PolishingModelDescriptor
    ) async throws -> [DirectHuggingFaceTreeEntry] {
        let urlString = "https://huggingface.co/api/models/\(model.repositoryID)/tree/\(model.revision)?recursive=1&expand=1"
        guard let url = URL(string: urlString) else {
            throw PolishingModelDownloadError.invalidRepositoryID(model.repositoryID)
        }

        let (data, response) = try await URLSession.shared.data(from: url)
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode)
        else {
            throw PolishingModelDownloadError.invalidDownloadResponse(model.repositoryID)
        }

        let entries = try JSONDecoder().decode([DirectHuggingFaceTreeEntry].self, from: data)
        guard entries.allSatisfy({ ModelDownloadPathPolicy.isSafe($0.path) }) else {
            let unsafePath = entries.first(where: {
                !ModelDownloadPathPolicy.isSafe($0.path)
            })?.path ?? ""
            throw PolishingModelDownloadError.invalidRemotePath(unsafePath)
        }

        return entries
            .filter { $0.type == "file" }
            .filter { entry in
                Self.mlxModelDownloadPatterns.contains { pattern in
                    fnmatch(pattern, entry.path, 0) == 0
                }
            }
            .sorted { $0.path < $1.path }
    }

    private func directResolveURL(
        repositoryID: String,
        revision: String,
        path: String
    ) throws -> URL {
        guard let encodedPath = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://huggingface.co/\(repositoryID)/resolve/\(revision)/\(encodedPath)")
        else {
            throw PolishingModelDownloadError.invalidDownloadResponse(path)
        }

        return url
    }

    private func isCompleteDownloadedFile(
        at url: URL,
        expectedBytes: Int64?
    ) -> Bool {
        guard let actualBytes = fileSize(at: url) else { return false }
        guard let expectedBytes else { return true }
        return actualBytes == expectedBytes
    }

    private func downloadDirectFile(
        modelID: String,
        from sourceURL: URL,
        to destination: URL,
        expectedBytes: Int64?,
        expectedSHA256: String?,
        completedBytesBeforeFile: Int64,
        progress: Progress,
        progressHandler: @MainActor @Sendable @escaping (Progress) -> Void
    ) async throws {
        let partialDestination = destination.appendingPathExtension("download")

        try await CurlDownloadTask(
            modelID: modelID,
            sourceURL: sourceURL,
            partialDestination: partialDestination,
            finalDestination: destination,
            expectedBytes: expectedBytes,
            expectedSHA256: expectedSHA256,
            completedBytesBeforeFile: completedBytesBeforeFile,
            progress: progress,
            progressHandler: progressHandler
        ).run()
    }

    private func fileSize(at url: URL) -> Int64? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber
        else {
            return nil
        }
        return size.int64Value
    }

    private func applyPreparationSnapshot(
        _ snapshot: ModelPreparationSnapshot,
        for modelID: String
    ) {
        preparationSnapshot = snapshot

        switch snapshot.phase {
        case .downloading:
            settings.markDownloading(
                modelID: modelID,
                progressFraction: snapshot.progressFraction
            )
        case .loading:
            settings.markDownloading(
                modelID: modelID,
                progressFraction: snapshot.progressFraction ?? 1
            )
        case .notReady, .ready, .failed:
            break
        }
    }

    private func cacheDirectory(
        for model: PolishingModelDescriptor
    ) -> URL {
        modelsDirectory.appendingPathComponent(
            model.huggingFaceCacheFolderName,
            isDirectory: true
        )
    }

    private func directCacheDirectory(
        for model: PolishingModelDescriptor
    ) -> URL {
        modelsDirectory
            .appendingPathComponent("Direct", isDirectory: true)
            .appendingPathComponent(model.huggingFaceCacheFolderName, isDirectory: true)
    }

    private func reconcileModelStates(refreshSnapshot: Bool) {
        settings.resetInterruptedDownloads()

        for model in catalog.models {
            let state = settings.installationState(for: model.id)
            guard state.status != .downloading else { continue }

            if let snapshotURL = cachedSnapshotURL(for: model) {
                settings.markDownloaded(
                    modelID: model.id,
                    localURL: snapshotURL
                )
            } else if state.status == .downloaded || state.status == .failed {
                mlxEngines = mlxEngines.filter { key, _ in
                    key != model.id && !key.hasPrefix("\(model.id)|")
                }
                settings.remove(modelID: model.id)
            }
        }

        pruneStaleCustomModels()
        if refreshSnapshot {
            refreshPreparationSnapshot()
        }
    }

    /// Removes custom models whose directories no longer exist on disk.
    /// Re-marks surviving custom models as downloaded so they always appear
    /// in the polishing dropdown.
    private func pruneStaleCustomModels() {
        let staleIDs = settings.customModels
            .filter { model in
                guard let dirURL = model.localDirectoryURL else { return true }
                return !scanner.validate(dirURL)
            }
            .map(\.id)

        for id in staleIDs {
            settings.removeCustomModel(id: id)
        }

        // Ensure all surviving custom models are marked as downloaded
        for model in settings.customModels {
            if let dirURL = model.localDirectoryURL {
                settings.markDownloaded(modelID: model.id, localURL: dirURL)
            }
        }
    }

    private func cachedSnapshotURL(
        for model: PolishingModelDescriptor
    ) -> URL? {
        cachedSnapshotURL(
            in: cacheDirectory(for: model)
                .appendingPathComponent("snapshots", isDirectory: true)
        ) ?? cachedSnapshotURL(
            in: directCacheDirectory(for: model)
                .appendingPathComponent("snapshots", isDirectory: true)
        )
    }

    private func cachedSnapshotURL(in snapshotsDirectory: URL) -> URL? {
        guard let snapshots = try? fileManager.contentsOfDirectory(
            at: snapshotsDirectory,
            includingPropertiesForKeys: nil
        ) else {
            return nil
        }

        return snapshots.first { snapshotURL in
            Self.requiredCachedMetadataFiles.allSatisfy { filename in
                fileManager.fileExists(atPath: snapshotURL.appendingPathComponent(filename).path)
            } && snapshotHasCompleteWeights(snapshotURL)
        }
    }

    private func snapshotHasCompleteWeights(_ snapshotURL: URL) -> Bool {
        let hasMetadata = Self.requiredCachedMetadataFiles.allSatisfy { name in
            fileManager.fileExists(atPath: snapshotURL.appendingPathComponent(name).path)
        }
        guard hasMetadata else { return false }

        let singleWeightsURL = snapshotURL.appendingPathComponent("model.safetensors")
        if let size = fileSize(at: singleWeightsURL), size > 0 {
            return true
        }

        let indexURL = snapshotURL.appendingPathComponent("model.safetensors.index.json")
        guard fileManager.fileExists(atPath: indexURL.path),
              let data = try? Data(contentsOf: indexURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let weightMap = root["weight_map"] as? [String: String]
        else {
            return false
        }

        let weightFiles = Set(weightMap.values)
        guard !weightFiles.isEmpty else { return false }

        return weightFiles.allSatisfy { filename in
            (fileSize(at: snapshotURL.appendingPathComponent(filename)) ?? 0) > 0
        }
    }

    private func saveModelSettings() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        userDefaults.set(data, forKey: Self.modelSettingsDefaultsKey)
    }

    private func saveAPISettings() {
        for kind in APIProviderKind.allCases where kind != .custom {
            let keys = apiSettings.configuration(for: kind).apiKeys
            try? credentialStore.saveKeys(keys, for: kind)
        }
        // Custom instances persist per-instance accounts; the kind-based
        // `.custom` loop would only cover the legacy account.
        for instance in apiSettings.customProviders {
            try? credentialStore.saveKeys(
                instance.configuration.apiKeys, account: instance.keychainAccount)
        }

        var redactedSettings = apiSettings
        for kind in APIProviderKind.allCases where kind != .custom {
            var configuration = redactedSettings.configuration(for: kind)
            configuration.apiKeys = []
            redactedSettings.setConfiguration(configuration, for: kind)
        }
        for instance in redactedSettings.customProviders {
            var configuration = instance.configuration
            configuration.apiKeys = []
            redactedSettings.setConfiguration(configuration, forCustomInstanceID: instance.id)
        }

        guard let data = try? JSONEncoder().encode(redactedSettings) else { return }
        userDefaults.set(data, forKey: Self.apiSettingsDefaultsKey)
    }

    private static func hydratedAPISettings(
        _ storedSettings: APIProviderSettings,
        credentialStore: any APIProviderCredentialStoring
    ) -> APIProviderSettings {
        var hydratedSettings = storedSettings

        for kind in APIProviderKind.allCases where kind != .custom {
            var configuration = hydratedSettings.configuration(for: kind)
            let keychainKeys = credentialStore.loadKeys(for: kind)

            if !keychainKeys.isEmpty {
                configuration.apiKeys = keychainKeys
            } else if !configuration.apiKeys.isEmpty {
                try? credentialStore.saveKeys(configuration.apiKeys, for: kind)
            }

            hydratedSettings.setConfiguration(configuration, for: kind)
        }

        for instance in hydratedSettings.customProviders {
            var configuration = instance.configuration
            let keychainKeys = credentialStore.loadKeys(account: instance.keychainAccount)

            if !keychainKeys.isEmpty {
                configuration.apiKeys = keychainKeys
            } else if !configuration.apiKeys.isEmpty {
                try? credentialStore.saveKeys(
                    configuration.apiKeys, account: instance.keychainAccount)
            }

            hydratedSettings.setConfiguration(configuration, forCustomInstanceID: instance.id)
        }

        return hydratedSettings
    }

    private static func loadModelSettings(
        from userDefaults: UserDefaults
    ) -> PolishingModelSettings {
        guard let data = userDefaults.data(forKey: modelSettingsDefaultsKey),
              let settings = try? JSONDecoder().decode(PolishingModelSettings.self, from: data)
        else {
            return PolishingModelSettings()
        }

        return settings
    }

    private static func loadAPISettings(
        from userDefaults: UserDefaults
    ) -> APIProviderSettings {
        guard let data = userDefaults.data(forKey: apiSettingsDefaultsKey),
              let settings = try? JSONDecoder().decode(APIProviderSettings.self, from: data)
        else {
            return APIProviderSettings()
        }

        return settings
    }

    private static var defaultEngineID: String {
        disabledEngineID
    }

    private static func validEngineIDs(apiSettings: APIProviderSettings) -> Set<String> {
        Set([disabledEngineID, LocalRuleBasedPolishingEngine().id, mlxSwiftEngineID] + apiSettings.availablePolishingProviders.map {
            $0.engineID
        })
    }

    static let mlxModelDownloadPatterns = [
        "*.safetensors",
        "*.json",
        "*.jinja",
        "*.txt",
        "*.model"
    ]

    private static let requiredCachedMetadataFiles = [
        "config.json",
        "tokenizer.json"
    ]

    private static let directSnapshotDownloadModelIDs: Set<String> = [
        "qwen35-08b-4bit",
        "qwen35-2b-4bit",
        "qwen35-4b-4bit",
        "qwen35-9b-4bit",
        "nemotron3-nano-4b-4bit",
        "gemma4-e4b-it-4bit",
        "gemma4-26b-a4b-it-4bit"
    ]

    private static let directDownloadProgressStepBytes: Int64 = 512 * 1024
}

private struct MissingPolishingModelEngine: PolishingEngine {
    let id = "missing-polishing-model"
    let displayName = "MLX Swift Local Model"

    func polish(_ request: PolishingRequest) async throws -> PolishingResult {
        throw MissingPolishingModelError.noPreparedModel
    }
}

private enum MissingPolishingModelError: LocalizedError {
    case noPreparedModel

    var errorDescription: String? {
        AppText.localized(.chooseLocalPolishingModel, language: .english)
    }
}

private struct DirectHuggingFaceLFSInfo: Decodable {
    let oid: String?
    let size: Int64?
}

private struct DirectHuggingFaceTreeEntry: Decodable {
    let path: String
    let type: String
    let size: Int64?
    let lfs: DirectHuggingFaceLFSInfo?
}

private final class ProcessTermination: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var isFinished = false

    func wait() async {
        await withCheckedContinuation { continuation in
            let shouldResumeNow = lock.withLock {
                if isFinished {
                    return true
                }

                self.continuation = continuation
                return false
            }

            if shouldResumeNow {
                continuation.resume()
            }
        }
    }

    func finish() {
        let continuation = lock.withLock {
            isFinished = true
            let continuation = self.continuation
            self.continuation = nil
            return continuation
        }

        continuation?.resume()
    }
}

private struct CurlDownloadTask {
    private let modelID: String
    private let sourceURL: URL
    private let partialDestination: URL
    private let finalDestination: URL
    private let expectedBytes: Int64?
    private let expectedSHA256: String?
    private let completedBytesBeforeFile: Int64
    private let progress: Progress
    private let progressHandler: @MainActor @Sendable (Progress) -> Void

    init(
        modelID: String,
        sourceURL: URL,
        partialDestination: URL,
        finalDestination: URL,
        expectedBytes: Int64?,
        expectedSHA256: String?,
        completedBytesBeforeFile: Int64,
        progress: Progress,
        progressHandler: @MainActor @Sendable @escaping (Progress) -> Void
    ) {
        self.modelID = modelID
        self.sourceURL = sourceURL
        self.partialDestination = partialDestination
        self.finalDestination = finalDestination
        self.expectedBytes = expectedBytes
        self.expectedSHA256 = expectedSHA256
        self.completedBytesBeforeFile = completedBytesBeforeFile
        self.progress = progress
        self.progressHandler = progressHandler
    }

    func run() async throws {
        let fileLock: DownloadFileLock
        do {
            fileLock = try DownloadFileLock.acquire(for: partialDestination)
        } catch DownloadFileLockError.alreadyLocked {
            throw PolishingModelDownloadError.alreadyDownloading(finalDestination.lastPathComponent)
        }
        defer {
            fileLock.release()
        }

        if let expectedBytes, let actualBytes = Self.fileSize(at: partialDestination), actualBytes > expectedBytes {
            try? FileManager.default.removeItem(at: partialDestination)
        }

        if let actualBytes = Self.fileSize(at: partialDestination),
           expectedBytes == nil || actualBytes == expectedBytes {
            let isValid = try await verifyChecksumIfNeeded(at: partialDestination)
            if isValid {
                try? FileManager.default.removeItem(at: finalDestination)
                try FileManager.default.moveItem(at: partialDestination, to: finalDestination)
                await reportProgress(force: true)
                return
            } else {
                try? FileManager.default.removeItem(at: partialDestination)
            }
        }

        try Task.checkCancellation()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = [
            "--location",
            "--fail",
            "--silent",
            "--show-error",
            "--retry", "3",
            "--retry-delay", "1",
            "--continue-at", "-",
            "--output", partialDestination.path,
            sourceURL.absoluteString
        ]
        let stderr = Pipe()
        process.standardError = stderr
        let termination = ProcessTermination()
        process.terminationHandler = { _ in
            termination.finish()
        }

        ActiveDownloadProcessRegistry.shared.register(process, tag: modelID)
        defer {
            ActiveDownloadProcessRegistry.shared.unregister(process)
        }

        try process.run()
        let monitor = Task {
            await monitorProgress(until: process)
        }
        defer {
            monitor.cancel()
            if process.isRunning {
                process.terminate()
            }
        }

        await reportProgress(force: true)
        await withTaskCancellationHandler {
            await termination.wait()
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }
        await monitor.value

        try Task.checkCancellation()

        guard process.terminationStatus == 0 else {
            let actualBytes = Self.fileSize(at: partialDestination) ?? 0
            if let expectedBytes, actualBytes > expectedBytes {
                try? FileManager.default.removeItem(at: partialDestination)
            }
            let data = try? stderr.fileHandleForReading.readToEnd()
            let message = data.flatMap { String(data: $0, encoding: .utf8) }
                ?? sourceURL.lastPathComponent
            throw PolishingModelDownloadError.curlFailed(message)
        }

        let actualBytes = Self.fileSize(at: partialDestination) ?? 0
        if let expectedBytes, actualBytes != expectedBytes {
            try? FileManager.default.removeItem(at: partialDestination)
            throw PolishingModelDownloadError.incompleteFile(
                finalDestination.lastPathComponent,
                expected: expectedBytes,
                actual: actualBytes
            )
        }

        let isValid = try await verifyChecksumIfNeeded(at: partialDestination)
        guard isValid else {
            try? FileManager.default.removeItem(at: partialDestination)
            throw PolishingModelDownloadError.corruptedFile(finalDestination.lastPathComponent)
        }

        try? FileManager.default.removeItem(at: finalDestination)
        try FileManager.default.moveItem(at: partialDestination, to: finalDestination)
        await reportProgress(force: true)
    }

    private func verifyChecksumIfNeeded(at fileURL: URL) async throws -> Bool {
        guard let expectedSHA256 = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines),
              !expectedSHA256.isEmpty else {
            return true
        }
        return try await Task.detached(priority: .utility) {
            try SHA256FileVerifier.verify(fileURL: fileURL, expectedHex: expectedSHA256)
        }.value
    }

    private func monitorProgress(until process: Process) async {
        while process.isRunning && !Task.isCancelled {
            await reportProgress(force: false)
            try? await Task.sleep(for: .milliseconds(1000))
        }
    }

    @MainActor
    private func reportProgress(force: Bool) {
        let downloadedBytes = Self.fileSize(at: partialDestination) ?? 0
        let completedUnitCount = min(
            progress.totalUnitCount,
            completedBytesBeforeFile + downloadedBytes
        )
        guard force || completedUnitCount != progress.completedUnitCount else {
            return
        }
        progress.completedUnitCount = completedUnitCount
        progressHandler(progress)
    }

    private static func fileSize(at url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber
        else {
            return nil
        }
        return size.int64Value
    }
}

private enum PolishingModelDownloadError: LocalizedError {
    case invalidRepositoryID(String)
    case invalidDownloadResponse(String)
    case invalidRemotePath(String)
    case alreadyDownloading(String)
    case curlFailed(String)
    case incompleteFile(String, expected: Int64, actual: Int64)
    case corruptedFile(String)
    case incompleteSnapshot(String)

    var errorDescription: String? {
        switch self {
        case .invalidRepositoryID(let repositoryID):
            "Invalid Hugging Face repository ID: \(repositoryID)"
        case .invalidDownloadResponse(let path):
            "Invalid Hugging Face download response for \(path)"
        case .invalidRemotePath(let path):
            "Refusing unsafe Hugging Face model path: \(path)"
        case .alreadyDownloading(let filename):
            "Another download is already writing \(filename)."
        case .curlFailed(let message):
            "Hugging Face download failed: \(message)"
        case .incompleteFile(let filename, let expected, let actual):
            "Downloaded \(filename) is incomplete: \(actual) of \(expected) bytes."
        case .corruptedFile(let filename):
            "Downloaded \(filename) failed SHA-256 verification and was removed. Please retry."
        case .incompleteSnapshot(let repositoryID):
            "Downloaded snapshot for \(repositoryID) is incomplete."
        }
    }
}
