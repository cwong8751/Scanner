//
//  SpeechManager.swift
//  Scanner
//

import Foundation
import Speech
import AVFoundation

// Voice entry using iOS's built-in speech recognition (the same engine as keyboard dictation).
// Listening ends on its own shortly after the user stops speaking.
final class SpeechManager: ObservableObject {
    enum State: Equatable {
        case idle, listening
        case unavailable(String)
    }

    // MARK: Tuning

    // How long without new words and without speech-level sound before listening ends.
    // People reading long numbers pause between digit groups, so keep this around a second or more.
    private static let silenceTimeout: TimeInterval = 1.2
    // Ends listening when no new words arrive for this long, even if the room stays loud
    // (background noise can keep the volume above the speech threshold)
    private static let maxWordGap: TimeInterval = 3.0
    // Gives up if nothing is said at all within this long of starting
    private static let noSpeechTimeout: TimeInterval = 5.0
    // How long to wait for the final transcript after the audio is closed
    private static let finalizeTimeout: TimeInterval = 1.0
    // The background noise level is measured over this first stretch of audio
    private static let calibrationDuration: TimeInterval = 0.3
    // Sound this many decibels above the background counts as speech
    private static let speechMarginDB: Float = 10
    // How often the silence check runs
    private static let checkInterval: TimeInterval = 0.1

    @Published var state: State = .idle
    @Published var transcript: String = ""

    private let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer()
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    // Identifies the current listening session, so callbacks from an earlier one are ignored
    private var sessionID = UUID()
    private var meter: LevelMeter?
    private var silenceTimer: Timer?
    private var finalizeTimer: Timer?
    private var startTime = Date()
    // When the transcript last changed; nil until the first word is heard
    private var lastWordsTime: Date?
    // Audio closed, waiting for the recognizer's final transcript
    private var finishing = false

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

    // Stops right away (the Stop button, leaving voice mode, or a timeout)
    func stop() {
        sessionID = UUID()
        silenceTimer?.invalidate()
        silenceTimer = nil
        finalizeTimer?.invalidate()
        finalizeTimer = nil
        finishing = false
        lastWordsTime = nil
        meter = nil
        stopAudio()
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if state == .listening { state = .idle }
    }

    private func stopAudio() {
        if audioEngine.isRunning { audioEngine.stop() }
        audioEngine.inputNode.removeTap(onBus: 0)
    }

    private func beginRecognition() {
        guard let recognizer = recognizer, recognizer.isAvailable else {
            state = .unavailable(String(localized: "Voice entry is not available right now."))
            return
        }
        stop()
        transcript = ""
        let session = sessionID

        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            self.request = request

            let meter = LevelMeter(calibrationDuration: Self.calibrationDuration, marginDB: Self.speechMarginDB)
            self.meter = meter

            let input = audioEngine.inputNode
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
                request.append(buffer)
                meter.process(buffer)
            }
            audioEngine.prepare()
            try audioEngine.start()
            state = .listening
            startTime = Date()
            meter.start(at: startTime)

            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                DispatchQueue.main.async {
                    guard let self = self, self.sessionID == session else { return }
                    if let result = result {
                        let text = result.bestTranscription.formattedString
                        if text != self.transcript {
                            self.transcript = text
                            if !text.isEmpty { self.lastWordsTime = Date() }
                        }
                    }
                    if error != nil || result?.isFinal == true {
                        self.stop()
                    }
                }
            }

            silenceTimer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
                self?.checkForSilence()
            }
        } catch {
            stop()
            state = .unavailable(String(localized: "Voice entry is not available right now."))
        }
    }

    private func checkForSilence() {
        guard state == .listening, !finishing else { return }
        let now = Date()

        guard let lastWords = lastWordsTime else {
            // Nothing recognised yet
            if now.timeIntervalSince(startTime) > Self.noSpeechTimeout { stop() }
            return
        }

        let sinceWords = now.timeIntervalSince(lastWords)
        let sinceLoud = now.timeIntervalSince(meter?.lastLoudTime ?? startTime)
        // Both signals must agree so a short pause between digit groups doesn't end it, unless no
        // new words have come for a long while (a noisy room can stay "loud" indefinitely)
        if (sinceWords > Self.silenceTimeout && sinceLoud > Self.silenceTimeout) || sinceWords > Self.maxWordGap {
            finish()
        }
    }

    // Closes the audio and lets the recognizer deliver its final, most accurate transcript
    private func finish() {
        finishing = true
        silenceTimer?.invalidate()
        silenceTimer = nil
        stopAudio()
        request?.endAudio()
        // The final result normally ends the session (see the task callback); don't wait forever
        let session = sessionID
        finalizeTimer = Timer.scheduledTimer(withTimeInterval: Self.finalizeTimeout, repeats: false) { [weak self] _ in
            guard let self = self, self.sessionID == session else { return }
            self.stop()
        }
    }
}

// Measures microphone loudness on the audio thread: learns the background noise level from the
// first moments of audio, then records the last time the sound was clearly louder than that
private final class LevelMeter {
    private let lock = NSLock()
    private let calibrationDuration: TimeInterval
    private let marginDB: Float

    private var startTime = Date()
    private var calibrationSum: Float = 0
    private var calibrationCount = 0
    private var noiseFloorDB: Float?
    private var _lastLoudTime: Date?

    init(calibrationDuration: TimeInterval, marginDB: Float) {
        self.calibrationDuration = calibrationDuration
        self.marginDB = marginDB
    }

    func start(at date: Date) {
        lock.lock(); defer { lock.unlock() }
        startTime = date
    }

    var lastLoudTime: Date? {
        lock.lock(); defer { lock.unlock() }
        return _lastLoudTime
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<count { sum += samples[i] * samples[i] }
        let rms = (sum / Float(count)).squareRoot()
        let db = rms > 0 ? 20 * log10(rms) : -160
        let now = Date()

        lock.lock(); defer { lock.unlock() }
        if let floor = noiseFloorDB {
            if db > floor + marginDB { _lastLoudTime = now }
        } else if now.timeIntervalSince(startTime) < calibrationDuration {
            calibrationSum += db
            calibrationCount += 1
        } else {
            noiseFloorDB = calibrationCount > 0 ? calibrationSum / Float(calibrationCount) : db
        }
    }
}
