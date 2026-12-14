@preconcurrency import AVFoundation
import Foundation
@preconcurrency import Speech

/// Readiness state for on-device / Apple Mandarin (`zh-CN`) voice search.
public enum SpeechSearchState: Equatable, Sendable {
    case idle
    case requestingPermission
    case listening
    case unavailable(reason: String)
    case permissionDenied(reason: String)
    case error(message: String)
}

/// Snapshot of speech recognition + microphone availability for graceful UI fallback.
public struct SpeechAvailabilityStatus: Equatable, Sendable {
    public let speechSupported: Bool
    public let speechAuthorized: Bool
    public let microphoneAuthorized: Bool
    public let fallbackMessage: String?

    public var canStartImmediately: Bool {
        speechSupported && speechAuthorized && microphoneAuthorized
    }
}

/// `@MainActor` Mandarin Chinese (`zh-CN`) streaming speech-to-text search controller
/// powered by `SFSpeechRecognizer` + `AVAudioEngine`.
@MainActor
public final class SpeechSearchController: ObservableObject {
    @Published public private(set) var state: SpeechSearchState = .idle
    @Published public private(set) var partialText: String = ""
    @Published public private(set) var finalText: String = ""
    @Published public private(set) var isListening: Bool = false

    private let locale = Locale(identifier: "zh-CN")
    private var speechRecognizer: SFSpeechRecognizer?
    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var activeSessionToken: UInt64 = 0

    private var onPartialCallback: ((String) -> Void)?
    private var onFinalCallback: ((String) -> Void)?

    public init() {
        self.speechRecognizer = SFSpeechRecognizer(locale: locale)
    }

    // MARK: - Availability & Permissions

    public func currentAvailability() -> SpeechAvailabilityStatus {
        let recognizer = speechRecognizer ?? SFSpeechRecognizer(locale: locale)
        let supported = recognizer != nil && (recognizer?.isAvailable ?? false)
        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        let micStatus = AVAudioSession.sharedInstance().recordPermission

        let speechOK = (speechStatus == .authorized)
        let micOK = (micStatus == .granted)

        let fallback: String?
        if !supported {
            fallback = "当前设备暂不支持中文语音识别，请直接使用键盘自带语音输入"
        } else if speechStatus == .denied || speechStatus == .restricted {
            fallback = "未授予语音识别权限，可在系统设置开启或直接使用键盘语音输入"
        } else if micStatus == .denied {
            fallback = "未授予麦克风权限，可在系统设置开启或直接使用键盘语音输入"
        } else {
            fallback = nil
        }

        return SpeechAvailabilityStatus(
            speechSupported: supported,
            speechAuthorized: speechOK,
            microphoneAuthorized: micOK,
            fallbackMessage: fallback
        )
    }

    /// Requests both Speech Recognition and Microphone permissions cleanly on iOS 16+.
    public func requestPermissions() async -> Bool {
        state = .requestingPermission

        let speechStatus = await Self.requestSpeechAuthorization()
        guard speechStatus == .authorized else {
            let reason = "未授予语音识别权限，请在系统设置开启或使用键盘自带语音输入"
            state = .permissionDenied(reason: reason)
            return false
        }

        let micGranted = await Self.requestMicrophoneAuthorization()
        guard micGranted else {
            let reason = "未授予麦克风权限，请在系统设置开启或使用键盘自带语音输入"
            state = .permissionDenied(reason: reason)
            return false
        }

        state = .idle
        return true
    }

    // MARK: - Listening Lifecycle

    /// Toggles streaming speech capture on or off.
    public func toggleListening(
        onPartial: ((String) -> Void)? = nil,
        onFinal: ((String) -> Void)? = nil
    ) async {
        if isListening {
            stopListening()
        } else {
            await startListening(onPartial: onPartial, onFinal: onFinal)
        }
    }

    /// Starts streaming `zh-CN` voice recognition with partial and final callbacks.
    public func startListening(
        onPartial: ((String) -> Void)? = nil,
        onFinal: ((String) -> Void)? = nil
    ) async {
        stopInternal(emitFinalIfNeeded: false)

        let recognizer = speechRecognizer ?? SFSpeechRecognizer(locale: locale)
        speechRecognizer = recognizer
        guard let recognizer, recognizer.isAvailable else {
            state = .unavailable(reason: "当前设备不支持中文语音识别，请直接使用键盘自带语音键")
            isListening = false
            return
        }

        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        let micStatus = AVAudioSession.sharedInstance().recordPermission
        if speechStatus != .authorized || micStatus != .granted {
            let granted = await requestPermissions()
            guard granted else {
                isListening = false
                return
            }
        }

        onPartialCallback = onPartial
        onFinalCallback = onFinal
        partialText = ""
        finalText = ""
        activeSessionToken &+= 1
        let sessionToken = activeSessionToken

        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

            let engine = AVAudioEngine()
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.taskHint = .search

            let inputNode = engine.inputNode
            let recordingFormat = inputNode.outputFormat(forBus: 0)
            guard recordingFormat.sampleRate > 0 && recordingFormat.channelCount > 0 else {
                state = .unavailable(reason: "未检测到可用麦克风输入，请使用键盘语音输入")
                isListening = false
                return
            }

            Self.installAudioTap(on: inputNode, format: recordingFormat, request: request)

            engine.prepare()
            try engine.start()

            audioEngine = engine
            recognitionRequest = request
            isListening = true
            state = .listening

            recognitionTask = Self.startRecognitionTask(
                recognizer: recognizer,
                request: request
            ) { [weak self] transcript, isFinalResult, errorMessage in
                Task { @MainActor [weak self] in
                    self?.handleRecognitionCallback(
                        sessionToken: sessionToken,
                        transcript: transcript,
                        isFinalResult: isFinalResult,
                        errorMessage: errorMessage
                    )
                }
            }
        } catch {
            stopInternal(emitFinalIfNeeded: false)
            state = .error(message: "无法启动语音识别：\(error.localizedDescription)")
        }
    }

    /// Stops recording and emits any recognized partial text as the final query.
    public func stopListening() {
        stopInternal(emitFinalIfNeeded: true)
    }

    /// Cancels recording immediately without emitting a final search callback.
    public func cancelListening() {
        stopInternal(emitFinalIfNeeded: false)
    }

    // MARK: - Private Helpers

    private func handleRecognitionCallback(
        sessionToken: UInt64,
        transcript: String?,
        isFinalResult: Bool,
        errorMessage: String?
    ) {
        guard sessionToken == activeSessionToken else { return }

        if let transcript, !transcript.isEmpty {
            partialText = transcript
            onPartialCallback?(transcript)
            if isFinalResult {
                finalText = transcript
                let callback = onFinalCallback
                stopInternal(emitFinalIfNeeded: false)
                callback?(transcript)
                return
            }
        } else if isFinalResult {
            let committed = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
            let callback = onFinalCallback
            stopInternal(emitFinalIfNeeded: false)
            if !committed.isEmpty {
                finalText = committed
                callback?(committed)
            }
            return
        }

        if let errorMessage, !errorMessage.isEmpty {
            let committed = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
            let callback = onFinalCallback
            stopInternal(emitFinalIfNeeded: false)
            if !committed.isEmpty {
                finalText = committed
                callback?(committed)
            } else {
                state = .error(message: "语音识别中断，可重试或使用键盘语音输入（\(errorMessage)）")
            }
        }
    }

    private func stopInternal(emitFinalIfNeeded: Bool) {
        let pendingTranscript = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
        let callback = onFinalCallback

        activeSessionToken &+= 1
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()

        audioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
        onPartialCallback = nil
        onFinalCallback = nil
        isListening = false

        if case .listening = state {
            state = .idle
        }

        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        if emitFinalIfNeeded, !pendingTranscript.isEmpty {
            finalText = pendingTranscript
            callback?(pendingTranscript)
        }
    }

    /// Non-isolated tap helper so the real-time CoreAudio render thread never asserts MainActor isolation under Swift 6.
    private nonisolated static func installAudioTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest
    ) {
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    /// Non-isolated recognition task launcher so any off-main Speech callback never trips MainActor executor checks.
    private nonisolated static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onEvent: @escaping @Sendable (String?, Bool, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let transcript = result?.bestTranscription.formattedString
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let isFinalResult = result?.isFinal ?? false
            let errorMessage = error?.localizedDescription
            onEvent(transcript, isFinalResult, errorMessage)
        }
    }

    private nonisolated static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private nonisolated static func requestMicrophoneAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }
}
