import Foundation
import Combine

@MainActor
final class AudioSourceManager: ObservableObject {
    static let shared = AudioSourceManager()

    let youtubeMusicSource = YouTubeMusicSource()

    @Published var customAPIBaseURL: String {
        didSet {
            UserDefaults.standard.set(customAPIBaseURL, forKey: Keys.customAPIBaseURL)
        }
    }

    @Published var useCustomAPI: Bool {
        didSet {
            UserDefaults.standard.set(useCustomAPI, forKey: Keys.useCustomAPI)
        }
    }

    private enum Keys {
        static let customAPIBaseURL = "puremusic.customAPIBaseURL"
        static let useCustomAPI = "puremusic.useCustomAPI"
    }

    private init() {
        self.customAPIBaseURL = UserDefaults.standard.string(forKey: Keys.customAPIBaseURL) ?? ""
        self.useCustomAPI = UserDefaults.standard.bool(forKey: Keys.useCustomAPI)
    }

    var activeSource: any AudioSourceProtocol {
        if useCustomAPI, !customAPIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return CustomAPIAudioSource(baseURLString: customAPIBaseURL)
        }
        return youtubeMusicSource
    }

    func source(for sourceID: String) -> any AudioSourceProtocol {
        if sourceID == "custom_api",
           !customAPIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return CustomAPIAudioSource(baseURLString: customAPIBaseURL)
        }
        return youtubeMusicSource
    }
}
