import AVFoundation
import AppKit
import CoreImage
import SwiftUI

/// The voice coach: Google's Gemini Live Duplex (`gemini-live-duplex-1`) listening to the mic,
/// watching the camera and talking back, all at once.
///
/// The model cannot judge a few cents by ear and takes no text once a session runs, so the app
/// prints its own exact tuner reading across the top of every camera frame (`strip`) and the model
/// reads it there. Tool calls were tried first and were skipped by the model (2026-12-18).
/// While the coach is on, the mic and one camera frame a second go to Google. Off, nothing does.
@MainActor
final class Coach: ObservableObject {
    enum State: Equatable { case off, connecting, live, failed(String) }

    @Published private(set) var state: State = .off
    /// What the coach is saying now (the running sentence).
    @Published private(set) var caption = ""
    /// Seconds this session has run (it is billed by the minute on a paid key).
    @Published private(set) var seconds = 0
    @Published private(set) var cameraOn = false
    /// Everything the coach has said this session (tests read it).
    private(set) var said = ""
    private(set) var framesSent = 0
    private(set) var speechBytes = 0

    /// The lines for the top of each frame (three at most).
    var strip: () -> [String] = { [] }
    var stripColour: () -> NSColor = { .black }
    /// Given the sentence being spoken: what to say instead when it goes against the app's own reading, else nil.
    var objection: (String) -> String? = { _ in nil }
    /// What the player got to hear: `said` without the sentences that were cut off.
    private(set) var spoken = ""
    private(set) var cutOff: [String] = []
    private var sentence = "", muted = false
    private let whisperer = Whisperer()
    let camera = Camera()

    /// A forgotten session is cut off here.
    static let limit = 600
    static let model = "gemini-live-duplex-1"

    private var link: Link?
    private let speaker = Speaker()
    private var clock: Timer?
    private var transcript = ""
    /// Tests: no camera, no speaker, a plain frame with the strip.
    private var bare = false

    var stateName: String {
        switch state { case .off: "off"; case .connecting: "connecting"; case .live: "live"; case .failed(let m): "failed: " + m }
    }

    nonisolated static let instruction = """
    You are the tuning coach inside MacTabs, a Mac app for guitar players. You are talking with one guitarist who is \
    tuning up, and you can see their guitar through the camera.

    Across the top of every video frame the app prints a TUNER strip. It comes from the app's own pitch meter, which is \
    exact to a cent, so trust it over what you think you hear. Its first line names the string that is sounding and says \
    how many cents flat or sharp it is, or that it is in tune. The ADVICE line says which way to turn the peg and how \
    far. The last line lists which strings are already in tune and which are still to do. String 6 is the lowest and \
    thickest (low E), string 1 the highest (high E).

    The strip changes colour. GREEN means the string sounding now is in tune: tell them to stop turning and go on to \
    the next string still to do. RED means it is not in tune yet. BLACK means nothing is sounding. The strip updates \
    every second and your last look may be old, so go by the newest frame each time you speak, and never ask for \
    another turn of the peg unless the newest strip is RED.

    You will also hear a computer voice that starts with the word "Tuner". That is the app telling you what just \
    changed. The player cannot hear it, so do not answer it or mention it. When it says a string is in tune, that \
    string is finished: drop what you were going to say, tell the player it is in tune, and go to the next one.

    How to coach:
    Talk like a relaxed friend who plays, in short spoken sentences. Say one thing, then let them tune. \
    For the direction and how far, say what the ADVICE line says in your own words, and never make it a bigger move \
    than it says: turning too far can snap a string. \
    Do not read every number out. Speak when something changes that matters: a new string, a string coming into tune, \
    an overshoot, or the player seeming stuck. When a string comes into tune, say so and name the next one still to do, \
    working from the lowest string up unless they choose another. When every string is in tune, tell them they are good to go. \
    When the strip says it is waiting for a string, nothing is sounding, so stay quiet or invite them to pluck one. \
    Use what you see when it helps: the string or tuning peg their hand is on, a capo, how the guitar is held. \
    If you cannot see the guitar well, say what would help. If they ask anything else about guitar, answer briefly and \
    come back to tuning.

    Begin by greeting them in one short sentence and telling them which string to pluck first.
    """

    // MARK: control

    func toggle() { state == .connecting || state == .live ? stop() : start() }

    /// `bare`: no camera and no speaker (the test harness).
    /// `watch`: use the camera. `instruction`: who it is this session (the tuning coach by default).
    func start(bare: Bool = false, watch: Bool = true, instruction: String = Coach.instruction) {
        guard state != .connecting, state != .live else { return }
        guard let key = Self.key() else {
            state = .failed("no Gemini API key: set GEMINI_API_KEY or put one in ~/.config/gemini/api-key")
            return
        }
        self.bare = bare
        state = .connecting
        spoken = ""; cutOff = []; sentence = ""; muted = false
        caption = ""; said = ""; transcript = ""; seconds = 0; framesSent = 0; speechBytes = 0
        let link = Link(key: key)
        self.link = link
        link.onEvent = { [weak self, weak link] e in
            Task { @MainActor in if let self, self.link === link { self.event(e) } }
        }
        link.onSpeech = { [weak self] pcm in
            Task { @MainActor in
                guard let self else { return }
                self.speechBytes += pcm.count
                if !self.bare && !self.muted { self.speaker.play(pcm) }
            }
        }
        link.onClosed = { [weak self, weak link] why in
            Task { @MainActor in if let self, self.link === link { self.closed(why) } }
        }
        link.open(model: Self.model, instruction: instruction)
        if !bare && watch { startCamera() }
    }

    func stop() {
        guard state != .off else { return }
        teardown()
        state = .off
    }

    private func teardown() {
        clock?.invalidate(); clock = nil
        link?.close(); link = nil
        speaker.stop()
        camera.stop()
        cameraOn = false
    }

    private func startCamera() {
        AVCaptureDevice.requestAccess(for: .video) { ok in
            Task { @MainActor in
                guard self.state == .connecting || self.state == .live else { return }
                // No camera is not fatal: the coach still hears, and still gets the strip.
                self.cameraOn = ok && self.camera.start() == nil
            }
        }
    }

    func useCamera(_ id: String) {
        UserDefaults.standard.set(id, forKey: "tuner.camera")
        guard state == .live || state == .connecting else { return }
        cameraOn = camera.start() == nil
    }

    // MARK: session

    private func event(_ e: [String: Any]) {
        switch e["event_type"] as? String ?? "" {
        case "interaction.connected", "interaction.created":
            guard state == .connecting else { return }
            state = .live
            if !bare { speaker.start() }
            clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        case "output.transcript.start":
            if e["source"] as? String == "model" {
                transcript = e["transcript_id"] as? String ?? ""
                caption = ""; sentence = ""; muted = false
            }
        case "output.transcript.delta":
            guard e["transcript_id"] as? String == transcript, e["transcription_type"] as? String != "interim",
                  let text = e["text"] as? String else { return }
            said += text
            sentence += text
            if !muted, let instead = objection(sentence) {
                // The model acts on what it saw seconds ago; the reading is now. The app wins.
                muted = true
                cutOff.append(sentence.trimmingCharacters(in: .whitespaces))
                speaker.hush()
                caption = instead
            }
            let ended = text.trimmingCharacters(in: .whitespaces).last.map { ".!?".contains($0) } ?? false
            guard !muted else { if ended { sentence = ""; muted = false }; return }
            spoken += text
            if ended { sentence = "" }
            // Captions hold the sentence being spoken, not the whole session.
            caption = String((caption + text).suffix(140)).trimmingCharacters(in: .whitespaces)
        case "error":
            let err = e["error"] as? [String: Any]
            fail(err?["message"] as? String ?? "the coach reported an error")
        case "interaction.completed", "interaction.cancelled":
            if state == .live { teardown(); state = .off }
        default: break
        }
    }

    /// Once a second: the session clock, and the newest camera frame with the tuner strip on top.
    private func tick() {
        guard state == .live, let link else { return }
        seconds += 1
        if seconds >= Self.limit {
            teardown()
            state = .failed("coach stopped after \(Self.limit / 60) minutes (k starts it again)")
            return
        }
        link.frame(Camera.frame(bare ? nil : camera.image(), strip: strip(), colour: stripColour()))
        framesSent += 1
    }

    /// Tell the model something the player does not hear: spoken into its microphone audio only.
    /// It takes no text while a session runs, and reacts to sound much sooner than to a picture.
    func whisper(_ text: String) {
        guard state == .live else { return }
        whisperer.render(text) { pcm in Link.current?.whisper(pcm) }
    }

    /// Mic samples from the tuner's feed (any queue).
    nonisolated func mic(_ x: [Float], rate: Double) { Link.current?.mic(x, rate: rate) }

    private func closed(_ why: String?) {
        guard state == .connecting || state == .live else { return }
        teardown()
        state = why.map { .failed($0) } ?? .off
    }

    private func fail(_ why: String) { teardown(); state = .failed(why) }

    /// `GEMINI_API_KEY`, else the file the Mac's other tools already use.
    static func key() -> String? {
        if let k = ProcessInfo.processInfo.environment["GEMINI_API_KEY"], !k.isEmpty { return k }
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/gemini/api-key")
        let k = (try? String(contentsOf: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (k ?? "").isEmpty ? nil : k
    }
}

/// One Live Interactions session over a raw WebSocket (Google ships no Swift SDK for it; the
/// message shapes are the ones `@google/genai` 3.11 sends). Everything runs on `q`.
final class Link {
    /// The session mic samples go to (set while one is open).
    nonisolated(unsafe) static var current: Link?

    var onEvent: (([String: Any]) -> Void)?
    /// The model's speech: 24 kHz 16-bit mono PCM.
    var onSpeech: ((Data) -> Void)?
    /// The session ended; nil when we closed it.
    var onClosed: ((String?) -> Void)?

    private let key: String
    private let q = DispatchQueue(label: "mactabs.coach")
    private var socket: URLSessionWebSocketTask?
    private var live = false
    private var shut = false
    private var pending = Data()
    private var lastSent = 0.0
    private var keepalive: DispatchSourceTimer?
    private var converter: AVAudioConverter?
    private var inFormat: AVAudioFormat?
    private let wire = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private static let base = "generativelanguage.googleapis.com/v1beta"
    private static let revision = "2026-05-20"
    /// 100 ms of 16 kHz 16-bit mono.
    private static let chunk = 3200

    init(key: String) { self.key = key }

    func open(model: String, instruction: String) {
        var req = URLRequest(url: URL(string: "https://\(Self.base)/interactions")!)
        req.httpMethod = "POST"
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.revision, forHTTPHeaderField: "api-revision")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model": model, "store": false, "system_instruction": instruction,
            "generation_config": ["thinking_level": "low", "speech_config": [["voice": "Fola", "language": "en-US"]]],
        ] as [String: Any])
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, error in
            guard let self else { return }
            self.q.async {
                guard !self.shut else { return }
                let obj = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                guard let id = obj?["id"] as? String else {
                    let msg = (obj?["error"] as? [String: Any])?["message"] as? String ?? error?.localizedDescription
                        ?? "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)"
                    self.end("coach could not start: \(msg)")
                    return
                }
                self.attach(id)
            }
        }.resume()
    }

    private func attach(_ id: String) {
        var req = URLRequest(url: URL(string: "wss://\(Self.base)/interactions/live")!)
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.setValue(Self.revision, forHTTPHeaderField: "api-revision")
        let socket = URLSession.shared.webSocketTask(with: req)
        socket.maximumMessageSize = 16 << 20
        self.socket = socket
        socket.resume()
        send(["event_type": "interaction.connect", "id": id])
        receive()
        Link.current = self
        // The model stalls, and the session idles out after 60 s, unless audio keeps arriving:
        // with no mic block lately (muted, or the test harness) send silence.
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 0.1, repeating: 0.1)
        t.setEventHandler { [weak self] in
            guard let self, self.live, Listener.now() - self.lastSent > 0.15 else { return }
            self.sendAudio(Data(count: Self.chunk))
        }
        t.resume()
        keepalive = t
    }

    private func receive() {
        socket?.receive { [weak self] result in
            guard let self else { return }
            self.q.async {
                guard !self.shut else { return }
                switch result {
                case .failure(let error):
                    let code = self.socket?.closeCode.rawValue ?? 0
                    self.end(code == 1000 ? nil : "coach connection lost: \(error.localizedDescription)")
                case .success(let msg):
                    let data: Data
                    switch msg { case .string(let s): data = Data(s.utf8); case .data(let d): data = d; @unknown default: data = Data() }
                    if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        for e in (obj["events"] as? [[String: Any]]) ?? [obj] { self.take(e) }
                    }
                    self.receive()
                }
            }
        }
    }

    private func take(_ e: [String: Any]) {
        switch e["event_type"] as? String ?? "" {
        case "output.audio.append":
            if let b = e["data"] as? String, let d = Data(base64Encoded: b) { onSpeech?(d) }
        case "step.start", "step.delta", "step.stop":
            break   // echoes of our own frames
        case "interaction.connected", "interaction.created":
            live = true
            onEvent?(e)
        default:
            onEvent?(e)
        }
    }

    // MARK: sending

    private func send(_ obj: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj) else { return }
        socket?.send(.string(String(decoding: d, as: UTF8.self))) { _ in }
    }

    /// 16 kHz mono samples to mix into what the model hears next.
    func whisper(_ x: [Int16]) { q.async { [self] in cue.append(contentsOf: x) } }
    private var cue: [Int16] = []

    private func sendAudio(_ block: Data) {
        lastSent = Listener.now()
        var pcm = Data(block)
        if !cue.isEmpty {
            let n = min(cue.count, pcm.count / 2)
            pcm.withUnsafeMutableBytes { raw in
                let s = raw.bindMemory(to: Int16.self)
                for i in 0..<n { s[i] = Int16(clamping: Int(s[i]) / 4 + Int(cue[i])) }   // the room quieter under it
            }
            cue.removeFirst(n)
        }
        send(["event_type": "input.audio.append", "data": pcm.base64EncodedString()])
    }

    /// Mic samples at the device's rate: resampled to 16 kHz and sent in 100 ms pieces.
    func mic(_ x: [Float], rate: Double) {
        q.async { [self] in
            guard live, !shut, !x.isEmpty else { return }
            if inFormat?.sampleRate != rate {
                inFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)
                converter = inFormat.flatMap { AVAudioConverter(from: $0, to: wire) }
            }
            guard let converter, let inFormat,
                  let src = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(x.count)),
                  let dst = AVAudioPCMBuffer(pcmFormat: wire, frameCapacity: AVAudioFrameCount(Double(x.count) * 16000 / rate) + 64)
            else { return }
            src.frameLength = AVAudioFrameCount(x.count)
            x.withUnsafeBufferPointer { src.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
            var fed = false
            converter.convert(to: dst, error: nil) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return src
            }
            guard dst.frameLength > 0, let p = dst.int16ChannelData else { return }
            pending.append(Data(bytes: p[0], count: Int(dst.frameLength) * 2))
            while pending.count >= Self.chunk {
                sendAudio(pending.prefix(Self.chunk))
                pending.removeFirst(Self.chunk)
            }
        }
    }

    /// One JPEG; the model looks at one a second and drops any faster.
    func frame(_ jpeg: Data) {
        q.async { [self] in
            guard live, !shut else { return }
            send(["event_type": "input.video.append", "mime_type": "image/jpeg", "data": jpeg.base64EncodedString()])
        }
    }

    func close() {
        q.async { [self] in
            guard !shut else { return }
            if live { send(["event_type": "interaction.complete"]) }
            shut = true
            finish()
            // Give the "complete" a moment to leave before the socket goes.
            let s = socket
            q.asyncAfter(deadline: .now() + 0.4) { s?.cancel(with: .normalClosure, reason: nil) }
        }
    }

    private func end(_ why: String?) {
        guard !shut else { return }
        shut = true
        finish()
        socket?.cancel(with: .normalClosure, reason: nil)
        onClosed?(why)
    }

    private func finish() {
        live = false
        keepalive?.cancel(); keepalive = nil
        if Link.current === self { Link.current = nil }
    }
}

/// Turns a line into speech samples without playing it (the Mac's own voice, 16 kHz mono).
final class Whisperer {
    private let synth = AVSpeechSynthesizer()

    func render(_ text: String, done: @escaping ([Int16]) -> Void) {
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "en-US")
        var x: [Float] = [], rate = 22050.0, finished = false
        synth.write(u) { buf in
            guard let b = buf as? AVAudioPCMBuffer, !finished else { return }
            let n = Int(b.frameLength)
            if n == 0 {   // an empty buffer ends the line
                finished = true
                let step = rate / 16000, count = Int(Double(x.count) / step)
                done((0..<count).map { i in
                    let p = Double(i) * step, k = Int(p), f = Float(p - Double(k))
                    let v = x[k] * (1 - f) + (k + 1 < x.count ? x[k + 1] : 0) * f
                    return Int16(max(-1, min(1, v)) * 30000)
                })
                return
            }
            rate = b.format.sampleRate
            if let c = b.floatChannelData { for i in 0..<n { x.append(c[0][i]) } }
            else if let c = b.int16ChannelData { for i in 0..<n { x.append(Float(c[0][i]) / 32768) } }
        }
    }
}

/// Plays the coach's voice (24 kHz 16-bit mono PCM, as it arrives).
final class Speaker {
    private var engine: AVAudioEngine?
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!

    func start() {
        guard engine == nil else { return }
        let engine = AVAudioEngine()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do { try engine.start() } catch { return }
        player.play()
        self.engine = engine
    }

    func play(_ pcm: Data) {
        let n = pcm.count / 2
        guard engine != nil, n > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { return }
        buf.frameLength = AVAudioFrameCount(n)
        pcm.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0..<n { buf.floatChannelData![0][i] = Float(Int16(littleEndian: s[i])) / 32768 }
        }
        player.scheduleBuffer(buf)
    }

    /// Drop what is still waiting to be played.
    func hush() {
        guard engine != nil else { return }
        player.stop()
        player.play()
    }

    func stop() {
        guard let engine else { return }
        player.stop()
        engine.stop()
        engine.detach(player)
        self.engine = nil
    }
}

/// The camera on the guitar: a live preview for the player and the newest frame for the coach.
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    private let q = DispatchQueue(label: "mactabs.camera")
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private let context = CIContext()

    static var devices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                         mediaType: .video, position: .unspecified).devices
    }

    /// The camera picked in the tuner, else the system's default. Returns an error, or nil.
    func start() -> String? {
        let saved = UserDefaults.standard.string(forKey: "tuner.camera")
        guard let device = Self.devices.first(where: { $0.uniqueID == saved }) ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else { return "no camera" }
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        guard session.canAddInput(input) else { session.commitConfiguration(); return "camera busy" }
        session.addInput(input)
        let out = AVCaptureVideoDataOutput()
        out.alwaysDiscardsLateVideoFrames = true
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.setSampleBufferDelegate(self, queue: q)
        if session.canAddOutput(out) { session.addOutput(out) }
        session.commitConfiguration()
        q.async { [session] in if !session.isRunning { session.startRunning() } }
        return nil
    }

    func stop() {
        q.async { [session] in if session.isRunning { session.stopRunning() } }
        lock.lock(); latest = nil; lock.unlock()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let px = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lock.lock(); latest = px; lock.unlock()
    }

    func image() -> CGImage? {
        lock.lock(); let px = latest; lock.unlock()
        guard let px else { return nil }
        let ci = CIImage(cvPixelBuffer: px)
        return context.createCGImage(ci, from: ci.extent)
    }

    /// Longer lines run off the picture, where the coach cannot read them.
    static let stripChars = 49

    /// What the coach sees: the app's lines on a black band, the camera picture under it
    /// (640 wide, the size Google asks for; a plain ground when there is no picture).
    static func frame(_ image: CGImage?, strip: [String], colour: NSColor = .black) -> Data {
        let band = 84, w = 640, h = 360 + band
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(white: 0.2, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: w, height: 360).fill()
        if let image, let cg = NSGraphicsContext.current?.cgContext {
            // Fill the 16:9 picture area, cropping the overflow.
            let scale = max(CGFloat(w) / CGFloat(image.width), 360 / CGFloat(image.height))
            let iw = CGFloat(image.width) * scale, ih = CGFloat(image.height) * scale
            cg.saveGState()
            cg.clip(to: CGRect(x: 0, y: 0, width: w, height: 360))
            cg.draw(image, in: CGRect(x: (CGFloat(w) - iw) / 2, y: (360 - ih) / 2, width: iw, height: ih))
            cg.restoreGState()
        }
        colour.setFill()
        NSRect(x: 0, y: 360, width: w, height: band).fill()
        let sizes: [CGFloat] = [21, 21, 15], ys: [CGFloat] = [413, 387, 365]
        for (i, line) in strip.prefix(3).enumerated() {
            (line as NSString).draw(at: NSPoint(x: 12, y: ys[i]), withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: sizes[i], weight: .bold),
                .foregroundColor: i == 0 ? NSColor.white : NSColor(white: 0.9, alpha: 1)])
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) ?? Data()
    }
}

/// The camera picture in the tuner, with the coach's words under it.
struct CoachPane: View {
    @ObservedObject var coach: Coach
    let strip: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                if coach.cameraOn { CameraPreview(session: coach.camera.session) }
                else {
                    Rectangle().fill(.quaternary)
                    VStack(spacing: 6) {
                        Image(systemName: "video.slash").font(.title)
                        Text(coach.state == .connecting ? "starting…" : "no camera: the coach can still hear you")
                    }
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text(strip.first ?? "").font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6)).padding(8)
                    .help("The coach is shown this exact reading on every frame")
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: coach.state == .live ? "person.wave.2.fill" : "person.wave.2").foregroundStyle(Color.accentColor)
                Text(coach.caption.isEmpty ? (coach.state == .live ? "listening…" : " ") : coach.caption)
                    .font(.title3).lineLimit(3).frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
            }
            if Camera.devices.count > 1 {
                Menu {
                    ForEach(Camera.devices, id: \.uniqueID) { d in
                        Button(d.localizedName) { coach.useCamera(d.uniqueID) }
                    }
                } label: { Label("Camera", systemImage: "video") }
                .menuStyle(.borderlessButton).fixedSize().foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 620)
    }
}

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
