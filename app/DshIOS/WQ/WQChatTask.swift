import BackgroundTasks
import Foundation
import UIKit

// WQChatTask — the real way to keep a user-started answer running in the
// background on iOS 26. The system shows progress in its own Live Activity
// and keeps the process alive while the request runs. The app still starts
// the work from a user action; nothing polls in the background.
//
// On iOS 17–25 this is a no-op and WQBackgroundKeeper's short background
// assertion is the only extension, which is the honest limit of those systems.

@MainActor
public final class WQChatTaskRunner {
    public static let shared = WQChatTaskRunner()

    /// A wildcard base: Info.plist permits `<bundle>.chat.response.*`, and each
    /// submission uses a concrete id under it, as BGContinuedProcessingTask expects.
    public static var identifierPrefix: String {
        (Bundle.main.bundleIdentifier ?? "com.wsw.dsh-ios") + ".chat.response."
    }

    private var task: Any?
    private var submitted: String?
    private var finished = false
    private var waitContinuation: CheckedContinuation<Void, Never>?

    private init() {}

    /// Kept for the app entry point. Continued-processing handlers are
    /// registered per run, because registering the wildcard itself is not supported.
    public func register() {}

    public func begin(model: String) {
        guard #available(iOS 26.0, *) else { return }
        guard task == nil, submitted == nil else { return }
        finished = false
        let identifier = Self.identifierPrefix + UUID().uuidString
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated { self.handle(task) }
        }
        guard registered else { return }
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: "WQ Chat",
            subtitle: model.isEmpty ? "Answering…" : model
        )
        request.strategy = .queue
        do {
            try BGTaskScheduler.shared.submit(request)
            submitted = identifier
        } catch {
            NSLog("WQ background task submit failed: %@", error.localizedDescription)
        }
    }

    public func end() {
        finished = true
        if #available(iOS 26.0, *), let identifier = submitted {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            submitted = nil
        }
        resume()
    }

    @available(iOS 26.0, *)
    private func handle(_ task: BGTask) {
        guard let task = task as? BGContinuedProcessingTask else { return }
        submitted = nil
        self.task = task
        task.progress.totalUnitCount = 100
        task.progress.completedUnitCount = 20
        task.expirationHandler = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.finished = true
                self.task = nil
                task.setTaskCompleted(success: false)
                self.resume()
            }
        }
        guard !finished else { complete(task); return }
        Task { @MainActor in
            await withCheckedContinuation { continuation in
                self.waitContinuation = continuation
            }
            if let current = self.task as? BGContinuedProcessingTask, current === task { self.complete(task) }
        }
    }

    private func resume() {
        waitContinuation?.resume()
        waitContinuation = nil
    }

    @available(iOS 26.0, *)
    private func complete(_ task: BGContinuedProcessingTask) {
        task.progress.completedUnitCount = 100
        task.setTaskCompleted(success: true)
        if let current = self.task as? BGContinuedProcessingTask, current === task { self.task = nil }
    }
}