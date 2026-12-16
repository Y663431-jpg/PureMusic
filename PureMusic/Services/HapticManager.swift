import Foundation
import UIKit
import Combine

@MainActor
final class HapticManager: ObservableObject {
    static let shared = HapticManager()

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
        }
    }

    private static let enabledKey = "puremusic.haptics.enabled"

    private let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private let mediumGenerator = UIImpactFeedbackGenerator(style: .medium)
    private let selectionGenerator = UISelectionFeedbackGenerator()
    private let notificationGenerator = UINotificationFeedbackGenerator()
    private var lastTriggerTime: TimeInterval = 0
    private let minInterval: TimeInterval = 0.04

    private init() {
        if UserDefaults.standard.object(forKey: Self.enabledKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        }
        prepareAll()
    }

    func prepareAll() {
        lightGenerator.prepare()
        mediumGenerator.prepare()
        selectionGenerator.prepare()
        notificationGenerator.prepare()
    }

    func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        guard isEnabled, canTrigger() else { return }
        switch style {
        case .medium, .heavy, .rigid:
            mediumGenerator.impactOccurred()
            mediumGenerator.prepare()
        default:
            lightGenerator.impactOccurred()
            lightGenerator.prepare()
        }
    }

    func selection() {
        guard isEnabled, canTrigger() else { return }
        selectionGenerator.selectionChanged()
        selectionGenerator.prepare()
    }

    func notification(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard isEnabled else { return }
        notificationGenerator.notificationOccurred(type)
        notificationGenerator.prepare()
    }

    private func canTrigger() -> Bool {
        let now = Date().timeIntervalSinceReferenceDate
        guard now - lastTriggerTime >= minInterval else { return false }
        lastTriggerTime = now
        return true
    }
}
