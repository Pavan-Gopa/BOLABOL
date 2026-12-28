import Combine
import Foundation

struct AudioInputSelection: Codable, Equatable {
    let uid: String
    let name: String
    /// One-based hardware channel. Nil preserves the original mono mix.
    let channel: Int?
}

struct AudioInputState: Equatable {
    var inventory: AudioInputInventory
    var selection: AudioInputSelection?

    var device: AudioInputDevice? {
        guard let selection else { return inventory.systemDefault }
        return inventory.devices.first { $0.id == selection.uid }
    }

    var isAvailable: Bool {
        guard let device else { return false }
        guard let channel = selection?.channel else { return true }
        return channel > 0 && channel <= device.channelCount
    }
}

/// Notes, hotkeys and translation share the preference and a single device poll.
@MainActor
final class AudioInputStore {
    static let shared = AudioInputStore()
    private static let preferenceKey = "Bolabol.audioInput"
    private let defaults: UserDefaults
    private let discover: () -> AudioInputInventory
    private var monitor: AnyCancellable?
    @Published private(set) var state: AudioInputState

    init(
        defaults: UserDefaults = .standard,
        discover: @escaping () -> AudioInputInventory = AudioInputDevice.discover
    ) {
        self.defaults = defaults
        self.discover = discover
        let selection = defaults.data(forKey: Self.preferenceKey).flatMap {
            try? JSONDecoder().decode(AudioInputSelection.self, from: $0)
        }
        state = AudioInputState(inventory: discover(), selection: selection)
        monitor = Timer.publish(every: 2, on: .main, in: .default)
            .autoconnect()
            .sink { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        let inventory = discover()
        if inventory != state.inventory {
            state.inventory = inventory
        }
    }

    func select(_ device: AudioInputDevice?, channel: Int? = nil) {
        if let device {
            guard let current = state.inventory.devices.first(where: { $0.id == device.id }),
                channel.map({ $0 > 0 && $0 <= current.channelCount }) ?? true
            else { return }
            let selection = AudioInputSelection(uid: current.id, name: current.name, channel: channel)
            guard let data = try? JSONEncoder().encode(selection) else { return }
            defaults.set(data, forKey: Self.preferenceKey)
            state.selection = selection
        } else {
            defaults.removeObject(forKey: Self.preferenceKey)
            state.selection = nil
        }
    }
}
