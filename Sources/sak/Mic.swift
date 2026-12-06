// /mic: speak a request (from rak, sak's Rust sibling, alpha.58), with the
// Mac's own speech recognition instead of rak's recorder and speech-to-text
// service: no ffmpeg, no API key, and the words appear as you speak. It
// listens until Enter (Esc drops it) and puts the text in the prompt for you
// to read, change and send: it never runs by itself.
//
// On macOS 26 it runs on the Mac (SpeechAnalyzer: SpeechTranscriber, or
// DictationTranscriber for the languages only it knows, Arabic among them);
// a language's model is downloaded the first time. macOS 15 uses
// SFSpeechRecognizer, which needs Dictation on. SAK_MIC_LANGUAGE picks the
// language (ar, en-US …); the default is the Mac's own.
//
// macOS gives the microphone and speech recognition to the app that started
// a program (Terminal, iTerm …), and ends the program if that app doesn't
// say why it wants them: Terminal says nothing about speech. So /mic runs in
// a helper, `sak __mic`, started as its own app (it disclaims its parent);
// macOS then asks "sak would like to …" with the reasons in the Info.plist
// linked into the binary (Package.swift), and remembers the answer. The
// helper draws on the terminal and hands the words back on its stdout.

@preconcurrency import AVFoundation
import Foundation
@preconcurrency import Speech

enum Mic {
    /// What /mic answers when it can't listen, or what was heard.
    enum Outcome: Equatable {
        case heard(String)
        case nothing
        case dropped
        case problem(String)
    }

    // MARK: - Pure (unit-tested)

    /// SAK_MIC_LANGUAGE as a locale: "ar", "ar-SA", "ar_SA" or empty for the
    /// Mac's own.
    static func locale(_ setting: String?) -> Locale {
        guard let raw = setting?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return Locale.current }
        return Locale(identifier: raw.replacingOccurrences(of: "_", with: "-"))
    }

    /// The supported locale for what was asked: the same one, else the same
    /// language in the asked region, else that language anywhere (en_US
    /// before others when no region was given).
    static func pick(_ wanted: Locale, from supported: [Locale]) -> Locale? {
        func key(_ l: Locale) -> String { l.identifier.replacingOccurrences(of: "-", with: "_").lowercased() }
        if let same = supported.first(where: { key($0) == key(wanted) }) { return same }
        guard let language = wanted.language.languageCode?.identifier else { return nil }
        let sameLanguage = supported.filter { $0.language.languageCode?.identifier == language }
            .sorted { $0.identifier < $1.identifier }
        if let region = wanted.region?.identifier, let match = sameLanguage.first(where: { $0.region?.identifier == region }) {
            return match
        }
        return sameLanguage.first { $0.identifier.hasSuffix("_US") || $0.identifier.hasSuffix("_SA") } ?? sameLanguage.first
    }

    /// The words as a line to edit: the direction marks Arabic comes with
    /// (invisible, but the prompt shows them as \\U+200F) and the space
    /// around taken off.
    static func clean(_ text: String) -> String {
        let marks: Set<Unicode.Scalar> = ["\u{200E}", "\u{200F}", "\u{061C}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}",
                                          "\u{202E}", "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}", "\u{FEFF}"]
        let kept = String(String.UnicodeScalarView(text.unicodeScalars.filter { !marks.contains($0) }))
        return kept.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Over SSH the microphone is on the other computer.
    static func remoteProblem(_ environment: [String: String]) -> String? {
        guard environment["SSH_CONNECTION"] != nil || environment["SSH_TTY"] != nil else { return nil }
        return "/mic listens with this Mac's microphone, and you are connected over SSH: the mic is on the other computer. Run sak there instead."
    }

    /// The line shown while listening: the words so far, the end kept when
    /// it is wider than the terminal.
    static func liveLine(_ text: String, width: Int) -> String {
        let label = "🎤 "
        let room = max(10, width - 4)
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        let shown = flat.count > room ? "…" + flat.suffix(room - 1) : flat
        return label + (shown.isEmpty ? "listening… (Enter: done · Esc: drop)" : shown)
    }

    // MARK: - Listening

    /// /mic in the chat: starts the helper and reads what it heard.
    static func listen(settings: Settings, console: Console) async -> Outcome {
        if let problem = remoteProblem(ProcessInfo.processInfo.environment) { return .problem(problem) }
        guard isatty(STDIN_FILENO) != 0 else { return .problem("/mic needs a terminal to wait for Enter.") }
        guard let me = Bundle.main.executablePath else { return .problem("/mic can't find sak's own program to start.") }
        let language = settings["SAK_MIC_LANGUAGE"] ?? ""
        return await Task.detached { Helper.run(me, arguments: [helperCommand, language]) }.value
    }

    static let helperCommand = "__mic"

    /// `sak __mic LANGUAGE`: listens, then writes one line of JSON on stdout.
    static func helperMain(language: String) async -> Never {
        let outcome = await listenHere(language: language, console: Console())
        let json: [String: String]
        switch outcome {
        case .heard(let text): json = ["heard": text]
        case .nothing: json = ["nothing": ""]
        case .dropped: json = ["dropped": ""]
        case .problem(let why): json = ["problem": why]
        }
        if let data = try? JSONSerialization.data(withJSONObject: json) { FileHandle.standardOutput.write(data) }
        exit(0)
    }

    /// Pure — unit-tested. The helper's one line of JSON, back as an outcome.
    static func outcome(fromHelper data: Data) -> Outcome {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else {
            return .problem("/mic stopped without an answer (macOS may have refused it). Try again; if it keeps happening, check System Settings › Privacy & Security › Speech Recognition and Microphone.")
        }
        if let text = json["heard"] { return .heard(text) }
        if let why = json["problem"] { return .problem(why) }
        return json["dropped"] != nil ? .dropped : .nothing
    }

    /// In the helper: the listening itself. macOS 26 and later use the
    /// on-device SpeechAnalyzer, which needs no Dictation setting; macOS 15
    /// uses SFSpeechRecognizer, which works only with Dictation on.
    static func listenHere(language: String, console: Console) async -> Outcome {
        switch await speechAuthorization() {
        case .authorized: break
        case .denied, .restricted:
            return .problem("Speech recognition is off for sak. Turn it on in System Settings › Privacy & Security › Speech Recognition, then try /mic again.")
        default:
            return .problem("macOS didn't allow speech recognition. Try /mic again and answer Allow.")
        }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            return .problem("The microphone is off for sak. Turn it on in System Settings › Privacy & Security › Microphone, then try /mic again.")
        }
        let locale = locale(language)
        if #available(macOS 26, *) { return await OnDevice.listen(locale: locale, console: console) }
        return await Legacy.listen(locale: locale, console: console)
    }

    /// Listens until Enter or Esc, drawing the words so far. `feed` gets each
    /// buffer from the microphone; `words` is what has been heard. True when
    /// Enter ended it.
    static func capture(console: Console, words: @escaping @Sendable () -> String,
                        feed: @escaping @Sendable (AVAudioPCMBuffer) -> Void) async -> Result<Bool, MicProblem> {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            return .failure(MicProblem("No microphone found. Connect one, or pick one in System Settings › Sound › Input."))
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in feed(buffer) }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            return .failure(MicProblem("The microphone couldn't start: \(error.localizedDescription)"))
        }
        let width = Console.width
        let drawer = Task {
            var last = ""
            while !Task.isCancelled {
                let now = liveLine(words(), width: width)
                if now != last {
                    FileHandle.standardError.write(Data(("\r\u{1B}[2K" + console.styled(now, .cyan)).utf8))
                    last = now
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        let key = await Task.detached { Picker.waitForEnterOrEscape() }.value
        engine.stop()
        input.removeTap(onBus: 0)
        drawer.cancel()
        return .success(key == .enter)
    }

    static func clearLine() { FileHandle.standardError.write(Data("\r\u{1B}[2K".utf8)) }

    /// macOS 26 and later: SpeechAnalyzer, on the Mac. SpeechTranscriber
    /// where it knows the language; DictationTranscriber, which knows more
    /// (Arabic among them), for the rest.
    @available(macOS 26, *)
    enum OnDevice {
        static func listen(locale wanted: Locale, console: Console) async -> Outcome {
            let words = Words()
            let module: any SpeechModule
            let results: Task<Void, Never>
            let locale: Locale
            // From the lists themselves: supportedLocale(equivalentTo:) answers
            // ar_SA for SpeechTranscriber, which then can't install it.
            if let found = pick(wanted, from: await SpeechTranscriber.supportedLocales) {
                let transcriber = SpeechTranscriber(locale: found, transcriptionOptions: [],
                                                    reportingOptions: [.volatileResults], attributeOptions: [])
                (module, locale) = (transcriber, found)
                results = Task {
                    do { for try await r in transcriber.results { words.add(String(r.text.characters), final: r.isFinal) } } catch {}
                }
            } else if let found = pick(wanted, from: await DictationTranscriber.supportedLocales) {
                let transcriber = DictationTranscriber(locale: found, contentHints: [], transcriptionOptions: [.punctuation],
                                                       reportingOptions: [.volatileResults], attributeOptions: [])
                (module, locale) = (transcriber, found)
                results = Task {
                    do { for try await r in transcriber.results { words.add(String(r.text.characters), final: r.isFinal) } } catch {}
                }
            } else {
                return .problem("The Mac has no speech recognition for \(wanted.identifier). Set SAK_MIC_LANGUAGE to one it has, such as en-US or ar-SA.")
            }
            do {
                // The language's model, once: a download the first time.
                if await AssetInventory.status(forModules: [module]) != .installed {
                    // An app holds a few languages at a time; asking for one keeps it.
                    try await AssetInventory.reserve(locale: locale)
                    if let install = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                        FileHandle.standardError.write(Data(console.styled("Getting the speech model for \(locale.identifier) (once)…", .dim).utf8))
                        try await install.downloadAndInstall()
                        clearLine()
                    }
                }
            } catch {
                results.cancel()
                return .problem("The speech model for \(locale.identifier) couldn't be installed: \(error.localizedDescription)")
            }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
                results.cancel()
                return .problem("Speech recognition for \(locale.identifier) has no audio format it can use.")
            }
            let analyzer = SpeechAnalyzer(modules: [module])
            let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
            do { try await analyzer.start(inputSequence: stream) } catch {
                results.cancel()
                return .problem("Speech recognition couldn't start: \(error.localizedDescription)")
            }
            let converter = Converter(to: format)
            let ended = await capture(console: console, words: { words.text }) { buffer in
                if let converted = converter.convert(buffer) { input.yield(AnalyzerInput(buffer: converted)) }
            }
            input.finish()
            switch ended {
            case .failure(let problem):
                await analyzer.cancelAndFinishNow()
                return .problem(problem.description)
            case .success(false):
                await analyzer.cancelAndFinishNow()
                clearLine()
                return .dropped
            case .success(true):
                try? await analyzer.finalizeAndFinishThroughEndOfInput()
                _ = await results.value
                clearLine()
                let text = clean(words.text)
                return text.isEmpty ? .nothing : .heard(text)
            }
        }
    }

    /// macOS 15: SFSpeechRecognizer, which needs Dictation on.
    enum Legacy {
        static func listen(locale: Locale, console: Console) async -> Outcome {
            guard let recognizer = SFSpeechRecognizer(locale: locale) else {
                return .problem("The Mac has no speech recognition for \(locale.identifier). Set SAK_MIC_LANGUAGE to one it has, such as en-US or ar-SA.")
            }
            guard recognizer.isAvailable else {
                return .problem("Speech recognition for \(locale.identifier) isn't available right now (it may need the internet). Try again in a moment.")
            }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
            request.addsPunctuation = true
            let heard = Heard()
            let failure = Heard()
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result { heard.update(result.bestTranscription.formattedString, final: result.isFinal) }
                if let error { failure.update(error.localizedDescription, final: true); heard.finish() }
            }
            let ended = await capture(console: console, words: { heard.text }) { request.append($0) }
            switch ended {
            case .failure(let problem):
                task.cancel()
                return .problem(problem.description)
            case .success(false):
                task.cancel()
                clearLine()
                return .dropped
            case .success(true):
                request.endAudio()
                for _ in 0..<30 where !heard.isFinal { try? await Task.sleep(nanoseconds: 100_000_000) }
                task.finish()
                clearLine()
                let text = clean(heard.text)
                if text.isEmpty, failure.text.localizedCaseInsensitiveContains("dictation") {
                    return .problem("On macOS 15 speech recognition needs Dictation: turn it on in System Settings › Keyboard › Dictation, then try /mic again.")
                }
                return text.isEmpty ? .nothing : .heard(text)
            }
        }
    }

    private static func speechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let now = SFSpeechRecognizer.authorizationStatus()
        guard now == .notDetermined else { return now }
        return await withCheckedContinuation { done in
            SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) }
        }
    }
}

/// SpeechAnalyzer's words: each final result is a finished stretch of
/// speech, kept; a volatile one is the stretch still being heard, replaced
/// by the next.
final class Words: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = ""
    private var current = ""
    var text: String { lock.withLock { finished + current } }
    func add(_ text: String, final: Bool) {
        lock.withLock { if final { finished += text; current = "" } else { current = text } }
    }
}

/// The words so far, written by the recognizer's thread and read by the drawer.
private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var _text = ""
    private var _final = false
    var text: String { lock.withLock { _text } }
    var isFinal: Bool { lock.withLock { _final } }
    func update(_ text: String, final: Bool) { lock.withLock { _text = text; if final { _final = true } } }
    func finish() { lock.withLock { _final = true } }
}

/// Starts the helper as its own app for macOS's privacy checks: the
/// terminal stays shared (it draws there and reads Enter and Esc), stdout
/// comes back through a pipe.
private enum Helper {
    typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32

    static func run(_ path: String, arguments: [String]) -> Mic.Outcome {
        var pipe: [Int32] = [0, 0]
        guard Darwin.pipe(&pipe) == 0 else { return .problem("/mic couldn't start its helper.") }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // libSystem's own call for this, the one macOS's launchers use; looked
        // up at run time, as it isn't in the public headers.
        if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") {
            _ = unsafeBitCast(symbol, to: Disclaim.self)(&attributes, 1)
        }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, pipe[1], STDOUT_FILENO)
        posix_spawn_file_actions_addclose(&actions, pipe[0])
        let argv = ([path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let started = posix_spawn(&pid, path, &actions, &attributes, argv, environ)
        close(pipe[1])
        guard started == 0 else { close(pipe[0]); return .problem("/mic couldn't start its helper (\(String(cString: strerror(started)))).") }
        let data = FileHandle(fileDescriptor: pipe[0], closeOnDealloc: true).readDataToEndOfFile()
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        return Mic.outcome(fromHelper: data)
    }
}

struct MicProblem: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

/// Microphone buffers into the format the recognizer wants.
private final class Converter: @unchecked Sendable {
    let target: AVAudioFormat
    private var converter: AVAudioConverter?
    private var from: AVAudioFormat?
    init(to target: AVAudioFormat) { self.target = target }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == target { return buffer }
        if from != buffer.format { converter = AVAudioConverter(from: buffer.format, to: target); from = buffer.format }
        guard let converter else { return nil }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && out.frameLength > 0 ? out : nil
    }
}
