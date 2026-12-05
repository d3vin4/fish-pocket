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

    /// The app's own bundle id, so the identifier follows the host app.
    public static var identifierPrefix: String {
        (Bundle.main.bundleIdentifier ?? "com.wsw.dsh-ios") + ".chat."
    }
    public static var identifier: String { identifierPrefix + "response" }

    private var task: Any?
    private var finished = false
    private var waitContinuation: CheckedContinuation<Void, Never>?

    private init() {}

    public func register() {
        guard #available(iOS 26.0, *) else { return }
        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.identifier,
            using: nil
        ) { task in
            guard let task = task as? BGContinuedProcessingTask else { return }
            Task { @MainActor in self.handle(task) }
        }
        if !registered {
            NSLog("WQ background task registration failed for %@", Self.identifier)
        }
    }

    public func begin(model: String) {
        guard #available(iOS 26.0, *) else { return }
        finished = false
        let request = BGContinuedProcessingTaskRequest(
            identifier: Self.identifier,
            title: "WQ Chat",
            subtitle: model.isEmpty ? "Answering…" : model
        )
        request.strategy = .queue
        do { try BGTaskScheduler.shared.submit(request) }
        catch { NSLog("WQ background task submit failed: %@", error.localizedDescription) }
    }

    public func end() {
        finished = true
        waitContinuation?.resume()
        waitContinuation = nil
    }

    @available(iOS 26.0, *)
    private func handle(_ task: BGContinuedProcessingTask) {
        self.task = task
        task.progress.totalUnitCount = 100
        task.progress.completedUnitCount = 20
        task.expirationHandler = { [weak self] in
            Task { @MainActor in
                self?.finished = true
                self?.waitContinuation?.resume()
                self?.waitContinuation = nil
                self?.task = nil
            }
        }
        guard !finished else { complete(task); return }
        Task { @MainActor in
            await withCheckedContinuation { continuation in
                self.waitContinuation = continuation
            }
            self.complete(task)
        }
    }

    @available(iOS 26.0, *)
    private func complete(_ task: BGContinuedProcessingTask) {
        task.progress.completedUnitCount = 100
        task.setTaskCompleted(success: true)
        if let current = self.task as? BGContinuedProcessingTask, current === task { self.task = nil }
    }
}