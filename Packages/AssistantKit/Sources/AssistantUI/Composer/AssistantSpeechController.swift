//
//  AssistantSpeechController.swift
//  AssistantUI
//
//  Opt-in native speech dictation recognizer powered by Apple's `Speech` and
//  `AVFoundation` frameworks. Only activated when host apps opt in via
//  `AssistantConfiguration.enableVoiceInput = true`.
//

import Foundation
import Observation

#if canImport(Speech) && canImport(AVFoundation)
    @preconcurrency import AVFoundation
    @preconcurrency import Speech

    private final class SpeechAudioResources: @unchecked Sendable {
        var audioEngine: AVAudioEngine?
        var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
        var recognitionTask: SFSpeechRecognitionTask?
        var startTask: Task<Void, Never>?
        var didActivateAudioSession = false

        func tearDown() {
            startTask?.cancel()
            startTask = nil
            audioEngine?.stop()
            audioEngine?.inputNode.removeTap(onBus: 0)
            recognitionRequest?.endAudio()
            recognitionTask?.cancel()
            audioEngine = nil
            recognitionRequest = nil
            recognitionTask = nil
            #if os(iOS)
                if didActivateAudioSession {
                    didActivateAudioSession = false
                    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                }
            #endif
        }

        deinit {
            tearDown()
        }
    }

    @MainActor
    @Observable
    public final class AssistantSpeechController {
        public private(set) var isRecording = false
        public private(set) var liveTranscript = ""
        public private(set) var errorMessage: String?

        @ObservationIgnored private let resources = SpeechAudioResources()
        @ObservationIgnored private var commitHandler: ((String) -> Void)?

        public init() {}

        public func toggle(onCommit: @escaping (String) -> Void) {
            if isRecording || resources.startTask != nil {
                stop(commit: isRecording)
            } else {
                commitHandler = onCommit
                resources.startTask = Task { [weak self] in
                    await self?.start()
                }
            }
        }

        public func stop(commit: Bool = true) {
            let finalText = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            let handler = commitHandler
            cleanup()
            if commit, !finalText.isEmpty {
                handler?(finalText)
            }
        }

        private func start() async {
            defer {
                if !isRecording {
                    resources.startTask = nil
                }
            }
            errorMessage = nil
            liveTranscript = ""

            let authStatus = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status)
                }
            }
            guard !Task.isCancelled else { return }
            guard authStatus == .authorized else {
                errorMessage = String(localized: "Speech recognition permission was denied.", bundle: .module)
                return
            }

            #if os(iOS)
                let micGranted = await AVAudioApplication.requestRecordPermission()
                guard !Task.isCancelled else { return }
                guard micGranted else {
                    errorMessage = String(localized: "Microphone permission was denied.", bundle: .module)
                    return
                }
            #endif

            guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
                errorMessage = String(localized: "Speech recognition is currently unavailable.", bundle: .module)
                return
            }
            guard !Task.isCancelled else { return }

            do {
                #if os(iOS)
                    let audioSession = AVAudioSession.sharedInstance()
                    try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
                    try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
                    resources.didActivateAudioSession = true
                #endif

                let engine = AVAudioEngine()
                let request = SFSpeechAudioBufferRecognitionRequest()
                request.shouldReportPartialResults = true

                let inputNode = engine.inputNode
                let recordingFormat = inputNode.outputFormat(forBus: 0)
                inputNode.removeTap(onBus: 0)
                inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { buffer, _ in
                    request.append(buffer)
                }

                engine.prepare()
                try engine.start()

                resources.audioEngine = engine
                resources.recognitionRequest = request
                resources.startTask = nil
                isRecording = true

                resources.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                    let text = result?.bestTranscription.formattedString
                    let isFinal = result?.isFinal ?? false
                    let errDesc = error?.localizedDescription
                    Task { @MainActor [weak self] in
                        guard let self, isRecording else { return }
                        if let text {
                            liveTranscript = text
                        }
                        if isFinal {
                            stop(commit: true)
                        } else if errDesc != nil, !liveTranscript.isEmpty {
                            stop(commit: true)
                        } else if let errDesc {
                            errorMessage = errDesc
                            stop(commit: false)
                        }
                    }
                }
            } catch {
                errorMessage = error.localizedDescription
                cleanup()
            }
        }

        private func cleanup() {
            resources.tearDown()
            commitHandler = nil
            isRecording = false
            liveTranscript = ""
        }
    }
#else
    @MainActor
    @Observable
    public final class AssistantSpeechController {
        public private(set) var isRecording = false
        public private(set) var liveTranscript = ""
        public private(set) var errorMessage: String?

        public init() {}
        public func toggle(onCommit _: @escaping (String) -> Void) {}
        public func stop(commit _: Bool = true) {}
    }
#endif
