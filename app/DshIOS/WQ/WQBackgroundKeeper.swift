import Foundation
import UIKit

// WQBackgroundKeeper — honest background time.
//
// iOS does not let a normal app run forever in the background. While a model
// answer is in flight we take a background task assertion so the request can
// finish its current work instead of being cut the instant the app leaves the
// foreground. Long answers can still be suspended by iOS; the conversation is
// saved on every update so reopening the app restores the last real state.

@MainActor
public final class WQBackgroundKeeper {
    public static let shared = WQBackgroundKeeper()

    private var task: UIBackgroundTaskIdentifier = .invalid

    private init() {}

    public func begin() {
        guard task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "WQChatResponse") { [weak self] in
            self?.end()
        }
    }

    public func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
