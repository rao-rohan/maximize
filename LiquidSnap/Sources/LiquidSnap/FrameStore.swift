import Foundation
import SnapCore

/// Saved frames, kept in this app's settings.
@MainActor
final class FrameStore {
    private(set) var frames: [SavedFrame]
    private let defaults = UserDefaults.standard

    init() { frames = defaults.data(forKey: "frames").flatMap { try? JSONDecoder().decode([SavedFrame].self, from: $0) } ?? [] }

    /// Adds a frame, or replaces the one with the same ID.
    func save(_ frame: SavedFrame) {
        if let i = frames.firstIndex(where: { $0.id == frame.id }) { frames[i] = frame } else { frames.append(frame) }
        write()
    }
    func rename(_ id: UUID, to name: String) {
        guard let i = frames.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        frames[i].name = name
        write()
    }
    func delete(_ id: UUID) { frames.removeAll { $0.id == id }; write() }
    subscript(id: UUID?) -> SavedFrame? { frames.first { $0.id == id } }
    private func write() { defaults.set(try? JSONEncoder().encode(frames), forKey: "frames") }
}
