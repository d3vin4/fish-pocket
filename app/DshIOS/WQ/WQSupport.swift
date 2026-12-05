import AVFoundation
import Speech
import SwiftUI
import UIKit

// WQSupport — the small pieces WQ-Coucou used to borrow from its host app.
// Kept here so the WQ core is self-contained inside Fish Pocket: no Mochi
// engine, no Face ID, no Coucou-only views.

enum WQMood: String, Sendable {
    case idle, thinking, finished, dizzy
}

/// The WQ mark. It replaces Coucou's animated Mochi while keeping the same
/// state language: idle, thinking, finished and error.
struct WQAvatar: View {
    let mood: WQMood
    var size: CGFloat = 44

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(WQTheme.accent.opacity(mood == .dizzy ? 0.16 : 0.22))
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(mood == .dizzy ? .red : WQTheme.accent)
                .symbolEffect(.pulse, isActive: mood == .thinking)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var symbol: String {
        switch mood {
        case .idle: "sparkles"
        case .thinking: "ellipsis"
        case .finished: "checkmark"
        case .dizzy: "exclamationmark.triangle"
        }
    }
}

// MARK: - Small controls used by the WQ chat

struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.65 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension View {
    func glassPill<S: Shape>(_ shape: S) -> some View {
        self
            .background(WQTheme.card, in: shape)
            .overlay(shape.stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
    }
}

// MARK: - Dictation

/// Speech to text on the iPhone (on-device when available). Audio callbacks run
/// on their own threads; observable values are only changed on the main actor.
@Observable
final class Dictation: @unchecked Sendable {
    var isRecording = false
    var transcript = ""
    var localeID: String = UserDefaults.standard.string(forKey: "dictationLocale")
        ?? Locale.preferredLanguages.first ?? "en-US" {
        didSet { UserDefaults.standard.set(localeID, forKey: "dictationLocale") }
    }

    static var languages: [String] {
        var ids: [String] = []
        for id in Locale.preferredLanguages + ["fr-FR", "en-US"] where !ids.contains(id) {
            if SFSpeechRecognizer(locale: Locale(identifier: id)) != nil { ids.append(id) }
        }
        return ids
    }

    static func shortName(_ id: String) -> String {
        String(Locale(identifier: id).language.languageCode?.identifier.uppercased().prefix(2) ?? "?")
    }

    var prefix = ""

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?

    @MainActor func toggle(startingFrom text: String) async {
        if isRecording { stop(); return }
        guard await Self.authorized() else { return }
        prefix = text.isEmpty || text.hasSuffix(" ") ? text : text + " "
        transcript = ""
        start()
    }

    nonisolated private func start() {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)) ?? SFSpeechRecognizer(),
              recognizer.isAvailable else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let input = engine.inputNode
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
                request.append(buffer)
            }
            engine.prepare()
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            return
        }
        self.request = request
        isRecording = true
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let words = result?.bestTranscription.formattedString
            let done = error != nil || (result?.isFinal ?? false)
            Task { @MainActor in
                guard let self else { return }
                if let words { self.transcript = words }
                if done { self.stop() }
            }
        }
    }

    @MainActor func stop() {
        guard isRecording else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private static func authorized() async -> Bool {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
        guard speech else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }
}