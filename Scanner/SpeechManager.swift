//
//  SpeechManager.swift
//  Scanner
//

import Foundation
import Speech
import AVFoundation

// Voice entry using iOS's built-in speech recognition (the same engine as keyboard dictation)
final class SpeechManager: ObservableObject {
    enum State: Equatable {
        case idle, listening
        case unavailable(String)
    }

    @Published var state: State = .idle
    @Published var transcript: String = ""

    private let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer()
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    var isListening: Bool { state == .listening }

    func toggle() {
        isListening ? stop() : start()
    }

    func start() {
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                guard status == .authorized else {
                    self?.state = .unavailable(String(localized: "Speech recognition is not allowed. Enable it in Settings > Privacy."))
                    return
                }
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    DispatchQueue.main.async {
                        guard granted else {
                            self?.state = .unavailable(String(localized: "Microphone access is not allowed. Enable it in Settings > Privacy."))
                            return
                        }
                        self?.beginRecognition()
                    }
                }
            }
        }
    }

    func stop() {
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if state == .listening { state = .idle }
    }

    private func beginRecognition() {
        guard let recognizer = recognizer, recognizer.isAvailable else {
            state = .unavailable(String(localized: "Voice entry is not available right now."))
            return
        }
        stop()
        transcript = ""

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            self.request = request

            let input = audioEngine.inputNode
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
                request.append(buffer)
            }
            audioEngine.prepare()
            try audioEngine.start()
            state = .listening

            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if let result = result {
                        self.transcript = result.bestTranscription.formattedString
                    }
                    if error != nil || result?.isFinal == true {
                        self.stop()
                    }
                }
            }
        } catch {
            stop()
            state = .unavailable(String(localized: "Voice entry is not available right now."))
        }
    }
}
