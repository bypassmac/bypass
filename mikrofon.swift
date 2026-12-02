// mikrofon.swift – Mikrofon an die Konsole (Party-/Spiel-Chat) bei Remote Play. Standard: aus.
// PlayStation: libchiaki (chiaki-ng) kann es – Opus-Kodierer + Audio-Sender + Steuerbefehle „Mikrofon verbinden/stumm“
//              (wie chiaki-ngs streamsession.cpp: 48 kHz, Stereo, 16 Bit, 480 Frames je Paket). Aufruf über mikro_bruecke.h.
// Xbox: eigene Tonspur auf dem schon ausgehandelten Ton-Transceiver (sendrecv, xbox.swift); das Mikrofon öffnet das eigene
//       Tongerät (XboxTongeraet, über MikrofonEingang) und liefert es an WebRTC – nur solange es an ist.
import AppKit
import AVFoundation

enum MikrofonRecht {
    /// fragt bei Bedarf nach dem Mikrofon-Recht; fertig(true) auf dem Hauptfaden
    static func pruefe(_ fertig: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: fertig(true)
        case .notDetermined: AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { fertig(ok) } }
        default: fertig(false)
        }
    }
    static let abgelehnt = "Microphone not allowed – System Settings › Privacy & Security › Microphone › Bypass"
}

/// Standard-Eingang des Macs → 48 kHz Stereo Int16 in Blöcken zu 480 Frames
final class MikrofonEingang {
    static let frames = 480
    private var engine: AVAudioEngine?
    private let schlange = DispatchQueue(label: "bypass.mikro", qos: .userInteractive)
    private var rest: [Int16] = []
    /// ein Block (960 Werte, verschachtelt) – auf der Mikrofon-Warteschlange
    var block: ((UnsafeMutablePointer<Int16>) -> Void)?

    func starte() -> Bool {
        guard engine == nil else { return true }
        let e = AVAudioEngine()
        let ein = e.inputNode
        let fmt = ein.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0,
              let ziel = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 2, interleaved: true),
              let wandler = AVAudioConverter(from: fmt, to: ziel) else { protokoll("Mikrofon: kein Eingang"); return false }
        if fmt.channelCount == 1 { wandler.channelMap = [0, 0] }
        ein.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] puffer, _ in
            guard let self else { return }
            let kap = AVAudioFrameCount(Double(puffer.frameLength) * 48000 / fmt.sampleRate) + 64
            guard let aus = AVAudioPCMBuffer(pcmFormat: ziel, frameCapacity: kap) else { return }
            var gegeben = false
            var fehler: NSError?
            wandler.convert(to: aus, error: &fehler) { _, status in
                if gegeben { status.pointee = .noDataNow; return nil }
                gegeben = true; status.pointee = .haveData; return puffer
            }
            guard fehler == nil, aus.frameLength > 0, let p = aus.int16ChannelData?[0] else { return }
            let werte = Array(UnsafeBufferPointer(start: p, count: Int(aus.frameLength) * 2))
            self.schlange.async { self.weiter(werte) }
        }
        do { e.prepare(); try e.start() } catch { ein.removeTap(onBus: 0); protokoll("Mikrofon startet nicht: \(error.localizedDescription)"); return false }
        engine = e
        protokoll("Mikrofon: an (\(Int(fmt.sampleRate)) Hz, \(fmt.channelCount) Kanäle → 48 kHz Stereo)")
        return true
    }

    private func weiter(_ w: [Int16]) {
        rest += w
        let n = MikrofonEingang.frames * 2
        while rest.count >= n {
            rest.withUnsafeMutableBufferPointer { b in block?(b.baseAddress!) }
            rest.removeFirst(n)
        }
    }

    func stoppe() {
        guard let e = engine else { return }
        e.inputNode.removeTap(onBus: 0); e.stop(); engine = nil
        schlange.sync { rest.removeAll() }
        protokoll("Mikrofon: aus")
    }
}

/// PlayStation: Mikrofon über libchiaki. Lebt so lange wie die Sitzung; `ende()` VOR pr_sitzung_ende aufrufen.
final class PSMikrofon {
    private let sitzung: UnsafeMutableRawPointer
    private let kodierer = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 16)
    private let kopf = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 16)
    private let log = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 16)   // ChiakiLog mit Maske 0 = still
    private let eingang = MikrofonEingang()
    private var verbunden = false
    private(set) var an = false

    init(sitzung: OpaquePointer) {
        self.sitzung = UnsafeMutableRawPointer(sitzung)
        for p in [kodierer, kopf, log] { p.initializeMemory(as: UInt8.self, repeating: 0, count: p == kodierer ? 256 : 64) }
        chiaki_opus_encoder_init(kodierer, log)
        chiaki_audio_header_set(kopf, 2, 16, 48000, UInt32(MikrofonEingang.frames))
        chiaki_opus_encoder_header(kopf, kodierer, self.sitzung)
        let k = kodierer
        eingang.block = { p in chiaki_opus_encoder_frame(p, k) }
    }

    func setze(_ neu: Bool) -> Bool {
        guard neu != an else { return true }
        if neu {
            guard eingang.starte() else { return false }
            if !verbunden { _ = chiaki_session_connect_microphone(sitzung); verbunden = true }
            _ = chiaki_session_toggle_microphone(sitzung, true)     // Chiaki: true = „war stumm → Ton an“
        } else {
            eingang.stoppe()
            if verbunden { _ = chiaki_session_toggle_microphone(sitzung, false) }
        }
        an = neu
        return true
    }

    func ende() {
        eingang.stoppe(); an = false
        chiaki_opus_encoder_fini(kodierer)
        kodierer.deallocate(); kopf.deallocate(); log.deallocate()
    }
}
