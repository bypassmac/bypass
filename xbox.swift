// Xbox Remote Play (xHome) in Bypass – Protokoll nach Greenlight (MIT), siehe fernspiel/xbox_protokoll.md.
//  Ablauf der Xbox-Verbindung (Kandidaten, Codec-Reihenfolge, Kanäle, Nachrichten) seit 2.12. an „xstreaming-player“ /
//  „XStreaming“ von Geocld angeglichen (MIT-Lizenz, https://github.com/Geocld/xstreaming-player) – nur Abläufe nachgebaut, kein Code übernommen.
// Anmeldung: Microsoft-Gerätecode (Nutzer gibt den Code selbst auf microsoft.com/link ein).
// Strom: WebRTC (Google, BSD) – Bild als CVPixelBuffer in denselben Bildweg wie die Capture Card.
// Ton: eigenes WebRTC-Tongerät (XboxTongeraet) → Tonweg (Lautstärke, Ausgabegerät, Pegel, Aufnahme/Clips); WebRTC öffnet
// selbst kein Core-Audio-Gerät mehr (kein doppelter Ton). Mikrofon: dasselbe Gerät liefert es an WebRTC (nur wenn an).
import AppKit
import CoreMedia
import Synchronization
import GameController
import WebRTC

/// Tongerät für WebRTC (RTCAudioDevice, Erklärungen in bruecke.h). WebRTC selbst spielt nichts ab und nimmt nichts auf:
/// - Wiedergabe: ein eigener Echtzeit-Faden holt alle 5 ms 240 Frames (48 kHz Stereo, Int16) über getPlayoutData
///   (NetEq dekodiert dabei und gleicht Netz-Schwankung aus) und schreibt sie über `senke` in den Tonweg-Ring.
///   Die Ausgabe des Tonwegs gleicht die Uhr-Drift (Faden ↔ Ausgabegerät) fein aus. Der Faden legt keinen Speicher an,
///   schreibt keinen Text und nimmt keine Sperre außer der kurzen des Tonwegs (wie Chiakis Tonfaden bei PS).
/// - Aufnahme: nur wenn WebRTC aufnimmt (Mikrofon-Spur gesetzt) UND das Mikrofon an ist → MikrofonEingang
///   (48 kHz Stereo, 480 Frames) → deliverRecordedData. Sonst wird kein Mikrofon geöffnet.
final class XboxTongeraet: NSObject, RTCAudioDevice, @unchecked Sendable {
    static let rate = 48000.0
    /// Frames je Abruf (5 ms) – bestimmt zusammen mit der Reserve des Tonwegs die Verzögerung
    static let block = 240
    /// Prüfstand (--xbox-tontest): Protokollzeilen kennzeichnen
    nonisolated(unsafe) static var test = false
    private let senke: (UnsafePointer<Int16>, Int, Int) -> Void
    /// Wiedergabe startet (true) / endet (false) – auf dem Hauptfaden
    var wiedergabe: ((Bool) -> Void)?
    private let sperre = NSLock()
    private var delegat: RTCAudioDeviceDelegate?
    private var bereit = false, wiedergabeBereit = false, spielt = false, aufnahmeBereit = false, nimmtAuf = false
    private var mikroGewuenscht = false
    private let lauf = Atomic<Int>(0)
    private var pumpeFertig: DispatchSemaphore?
    private let mikro = MikrofonEingang()
    private var mikroLaeuft = false
    private let steuer = DispatchQueue(label: "bypass.xbox.ton")
    // Zähler (Faden schreibt, Prüfstand/Protokoll liest)
    let abrufe = Atomic<Int>(0)
    let fehlAbrufe = Atomic<Int>(0)
    let verspaetet = Atomic<Int>(0)
    let spitze = Atomic<Int>(0)
    let mikroBloecke = Atomic<Int>(0)
    private var aufrufListe: [String] = []
    /// Aufrufe von WebRTC (für Prüfstand/Protokoll)
    var aufrufe: [String] { sperre.lock(); defer { sperre.unlock() }; return aufrufListe }

    init(senke: @escaping (UnsafePointer<Int16>, Int, Int) -> Void) { self.senke = senke; super.init() }

    private func merke(_ s: String) { sperre.lock(); aufrufListe.append(s); sperre.unlock() }
    private func log(_ s: String) { protokoll((XboxTongeraet.test ? "[Test] " : "") + s) }

    // MARK: Eigenschaften (WebRTC fragt sie beim Einrichten ab)
    var deviceInputSampleRate: Double { XboxTongeraet.rate }
    var inputIOBufferDuration: TimeInterval { Double(MikrofonEingang.frames) / XboxTongeraet.rate }
    var inputNumberOfChannels: Int { 2 }
    var inputLatency: TimeInterval { 0.02 }
    var deviceOutputSampleRate: Double { XboxTongeraet.rate }
    var outputIOBufferDuration: TimeInterval { Double(XboxTongeraet.block) / XboxTongeraet.rate }
    var outputNumberOfChannels: Int { 2 }
    /// grob: Abruf + Reserve des Tonwegs + Gerät (nur für WebRTCs Echo-Unterdrückung)
    var outputLatency: TimeInterval { 0.02 }
    var isInitialized: Bool { sperre.lock(); defer { sperre.unlock() }; return bereit }
    var isPlayoutInitialized: Bool { sperre.lock(); defer { sperre.unlock() }; return wiedergabeBereit }
    var isPlaying: Bool { sperre.lock(); defer { sperre.unlock() }; return spielt }
    var isRecordingInitialized: Bool { sperre.lock(); defer { sperre.unlock() }; return aufnahmeBereit }
    var isRecording: Bool { sperre.lock(); defer { sperre.unlock() }; return nimmtAuf }

    func initialize(with delegate: RTCAudioDeviceDelegate) -> Bool {
        merke("initialize")
        sperre.lock(); delegat = delegate; bereit = true; sperre.unlock()
        log("Xbox-Ton: eigenes Tongerät eingerichtet (WebRTC wünscht Ausgabe \(Int(delegate.preferredOutputSampleRate)) Hz / \(String(format: "%.1f", delegate.preferredOutputIOBufferDuration * 1000)) ms, Eingang \(Int(delegate.preferredInputSampleRate)) Hz)")
        return true
    }
    func terminateDevice() -> Bool {
        merke("terminate")
        _ = stopPlayout(); _ = stopRecording()
        sperre.lock(); delegat = nil; bereit = false; wiedergabeBereit = false; aufnahmeBereit = false; sperre.unlock()
        return true
    }

    // MARK: Wiedergabe
    func initializePlayout() -> Bool { merke("initializePlayout"); sperre.lock(); wiedergabeBereit = true; sperre.unlock(); return true }
    func startPlayout() -> Bool {
        merke("startPlayout")
        sperre.lock()
        guard !spielt, let d = delegat else { let s = spielt; sperre.unlock(); return s }
        spielt = true
        let nr = lauf.add(1, ordering: .relaxed).newValue
        let fertig = DispatchSemaphore(value: 0); pumpeFertig = fertig
        sperre.unlock()
        let hole = d.getPlayoutData
        let senke = self.senke
        let n = XboxTongeraet.block
        let t = Thread { [self] in
            XboxTongeraet.echtzeit(periode: Double(n) / XboxTongeraet.rate)
            let puffer = UnsafeMutablePointer<Int16>.allocate(capacity: n * 2)
            puffer.initialize(repeating: 0, count: n * 2)
            var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(n * 4), mData: puffer))
            var zeit = AudioTimeStamp()
            zeit.mFlags = [.sampleTimeValid, .hostTimeValid]
            let schritt = UInt64(Double(n) / XboxTongeraet.rate * 1e9 / machNsJeTick)
            var frist = mach_absolute_time()
            while lauf.load(ordering: .relaxed) == nr {
                var flags = AudioUnitRenderActionFlags()
                abl.mBuffers.mNumberChannels = 2; abl.mBuffers.mDataByteSize = UInt32(n * 4); abl.mBuffers.mData = UnsafeMutableRawPointer(puffer)
                zeit.mHostTime = frist
                if hole(&flags, &zeit, 0, UInt32(n), &abl) == noErr {
                    if flags.contains(.unitRenderAction_OutputIsSilence) { puffer.update(repeating: 0, count: n * 2) }
                    var sp: Int16 = 0
                    for i in 0..<(n * 2) { let v = puffer[i]; sp = max(sp, v == Int16.min ? Int16.max : abs(v)) }
                    if Int(sp) > spitze.load(ordering: .relaxed) { spitze.store(Int(sp), ordering: .relaxed) }
                    senke(puffer, n, 2)
                    abrufe.add(1, ordering: .relaxed)
                } else { fehlAbrufe.add(1, ordering: .relaxed) }
                zeit.mSampleTime += Double(n)
                frist &+= schritt
                let jetzt = mach_absolute_time()
                // weit hinterher (Faden lange nicht dran): nicht nachholen, sondern neu ansetzen – der Tonweg füllt neu auf
                if jetzt > frist &+ 8 &* schritt { frist = jetzt; verspaetet.add(1, ordering: .relaxed) }
                else { mach_wait_until(frist) }
            }
            puffer.deallocate()
            fertig.signal()
        }
        t.name = "bypass.xbox.ton.wiedergabe"
        t.qualityOfService = .userInteractive
        t.start()
        log("Xbox-Ton: eigenes Tongerät, \(Int(XboxTongeraet.rate / 1000)) kHz Stereo Int16, Abruf \(n) Frames (\(String(format: "%.1f", Double(n) / XboxTongeraet.rate * 1000)) ms) über getPlayoutData → Tonweg (WebRTC spielt nicht selbst ab)")
        DispatchQueue.main.async { self.wiedergabe?(true) }
        return true
    }
    func stopPlayout() -> Bool {
        sperre.lock()
        guard spielt else { sperre.unlock(); return true }
        aufrufListe.append("stopPlayout")
        spielt = false; wiedergabeBereit = false
        lauf.add(1, ordering: .relaxed)
        let f = pumpeFertig; pumpeFertig = nil
        sperre.unlock()
        // höchstens 100 ms warten (der Faden endet nach dem laufenden Abruf, spätestens 5 ms)
        if f?.wait(timeout: .now() + 0.1) == .timedOut { log("Xbox-Ton: Wiedergabe-Faden endet nicht rechtzeitig (läuft nach dem Abruf aus)") }
        log("Xbox-Ton: Wiedergabe gestoppt (\(abrufe.load(ordering: .relaxed)) Abrufe, \(fehlAbrufe.load(ordering: .relaxed)) Fehler, \(verspaetet.load(ordering: .relaxed))× neu angesetzt)")
        DispatchQueue.main.async { self.wiedergabe?(false) }
        return true
    }

    // MARK: Aufnahme (Mikrofon an die Xbox)
    func initializeRecording() -> Bool { merke("initializeRecording"); sperre.lock(); aufnahmeBereit = true; sperre.unlock(); return true }
    func startRecording() -> Bool {
        merke("startRecording")
        sperre.lock(); nimmtAuf = true; sperre.unlock()
        mikroAbgleichen()
        return true
    }
    func stopRecording() -> Bool {
        sperre.lock(); let war = nimmtAuf; nimmtAuf = false; aufnahmeBereit = false; sperre.unlock()
        if war { merke("stopRecording") }
        mikroAbgleichen()
        return true
    }
    /// Mikrofon-Schalter (Hauptfaden): offen ist das Mikrofon nur, wenn WebRTC aufnimmt und es gewünscht ist
    var mikrofon: Bool {
        get { sperre.lock(); defer { sperre.unlock() }; return mikroGewuenscht }
        set { sperre.lock(); mikroGewuenscht = newValue; sperre.unlock(); mikroAbgleichen() }
    }
    private func mikroAbgleichen() {
        steuer.async { [self] in
            sperre.lock(); let soll = nimmtAuf && mikroGewuenscht, d = delegat; sperre.unlock()
            if soll && !mikroLaeuft, let d {
                let liefere = d.deliverRecordedData
                var zeit = AudioTimeStamp(); zeit.mFlags = [.sampleTimeValid, .hostTimeValid]
                mikro.block = { p in
                    var flags = AudioUnitRenderActionFlags()
                    var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(MikrofonEingang.frames * 4), mData: UnsafeMutableRawPointer(p)))
                    zeit.mHostTime = mach_absolute_time()
                    _ = liefere(&flags, &zeit, 1, UInt32(MikrofonEingang.frames), &abl, nil, nil)
                    zeit.mSampleTime += Double(MikrofonEingang.frames)
                    self.mikroBloecke.add(1, ordering: .relaxed)
                }
                mikroLaeuft = mikro.starte()
                log(mikroLaeuft ? "Xbox-Ton: Mikrofon → WebRTC (48 kHz Stereo, 480 Frames je Block)" : "Xbox-Ton: Mikrofon ließ sich nicht öffnen")
            } else if !soll && mikroLaeuft {
                mikro.stoppe(); mikro.block = nil; mikroLaeuft = false
                log("Xbox-Ton: Mikrofon zu (\(mikroBloecke.load(ordering: .relaxed)) Blöcke an WebRTC)")
            }
        }
    }

    /// Echtzeit-Vorrang für den Wiedergabe-Faden (Periode = Abruf, Rechenzeit ≤ 1,5 ms, Frist 80 %)
    static func echtzeit(periode: Double) {
        let tick = { (s: Double) in UInt32(s * 1e9 / machNsJeTick) }
        var p = thread_time_constraint_policy_data_t(period: tick(periode), computation: tick(0.0015), constraint: tick(periode * 0.8), preemptible: 1)
        let n = mach_msg_type_number_t(MemoryLayout<thread_time_constraint_policy_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &p) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
                thread_policy_set(pthread_mach_thread_np(pthread_self()), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, n)
            }
        }
    }
}

struct XboxKonto: Codable {
    var refresh: String
    var zugang: String
    var ablauf: Date
}

struct XboxKonsole: Equatable {
    var id: String
    var name: String
    var zustand: String          // "On", "ConnectedStandby", …
    var streamingAn: Bool
}

final class XboxFernspiel: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, RTCVideoRenderer {
    // Öffentliche Client-Kennung der Xbox-App (wie in Greenlight/xal-node) – kein Nutzer-Geheimnis
    static let clientID = "1f907974-e22b-4810-a9de-d9647380c97e"
    /// Geräte-Angabe wie xbox.com/Greenlight; das Betriebssystem ist der einzige Auflösungsschalter („windows“ = 1080p, „android“ = 720p)
    static func geraeteInfo(hd: Bool) -> String {
        #"{"appInfo":{"env":{"clientAppId":"www.xbox.com","clientAppType":"browser","clientAppVersion":"26.1.97","clientSdkVersion":"10.3.7","httpEnvironment":"prod","sdkInstallId":""}},"dev":{"hw":{"make":"Microsoft","model":"unknown","sdktype":"web"},"os":{"name":""# + (hd ? "windows" : "android") + #"","ver":"22631.2715","platform":"desktop"},"displayInfo":{"dimensions":{"widthInPixels":1920,"heightInPixels":1080},"pixelDensity":{"dpiX":1,"dpiY":1}},"browser":{"browserName":"chrome","browserVersion":"130.0"}}}"#
    }
    /// Geräte-Angabe der laufenden Sitzung (beim Verbinden festgelegt)
    private var geraeteInfo = XboxFernspiel.geraeteInfo(hd: true)

    // Einstellungen (wirken ab der nächsten Verbindung, außer Trigger-Vibration)
    /// 0 = 720p, 1 = 1080p
    var aufloesung = ud.object(forKey: "xboxAufloesung") as? Int ?? 1 { didSet { aufloesung = aufloesung == 0 ? 0 : 1; ud.set(aufloesung, forKey: "xboxAufloesung") } }
    /// Obergrenze der Bildrate in Mbit/s (0 = automatisch, sonst z. B. 10/20/30/40) – über b=AS in der Aushandlung
    var bitrateMbit = ud.object(forKey: "xboxBitrate") as? Int ?? 0 { didSet { bitrateMbit = max(0, min(100, bitrateMbit)); ud.set(bitrateMbit, forKey: "xboxBitrate") } }
    static let bitrateStufen = [0, 10, 20, 30, 40]
    /// Trigger-Motoren (Impulse Trigger) an den Controller geben – wirkt sofort
    var triggerVibration = ud.object(forKey: "xboxTriggerRumble") as? Bool ?? true {
        didSet { ud.set(triggerVibration, forKey: "xboxTriggerRumble"); if !triggerVibration { controller?.triggerRumble(0, 0); controller2?.triggerRumble(0, 0) } }
    }
    /// zweiter Controller am Mac = zweiter Spieler (lokaler Mehrspieler) – wirkt sofort
    var zweiterController = ud.object(forKey: "xboxZweiterController") as? Bool ?? true {
        didSet { ud.set(zweiterController, forKey: "xboxZweiterController"); zweitenPruefen() }
    }
    /// Auflösung der laufenden Sitzung (für Anzeigen)
    private(set) var sitzungHD = true
    /// true nach stoppeUndWarte(): verspätete Aufrufe tun nichts mehr
    private(set) var beendet = false

    // An die App
    var bildSenke: ((CMSampleBuffer) -> Void)?
    var formatNeu: ((Bool, Int, Int) -> Void)?      // vollerBereich, Breite, Höhe
    var meldung: ((String) -> Void)?
    var geaendert: (() -> Void)?
    var verbundenGeaendert: ((Bool) -> Void)?

    private(set) var konto: XboxKonto?
    private(set) var konsolen: [XboxKonsole] = []
    /// nach dem Laden der Konsolenliste gleich verbinden (einmalig; Quellenwahl)
    var gleichVerbinden = false
    private(set) var status = "Ready"
    private(set) var verbunden = false
    private(set) var verbindet = false
    /// laufende Anmeldung: Code und Seite
    private(set) var anmeldeCode: (code: String, seite: String)?
    var gewaehlt: String? = ud.string(forKey: "xboxKonsole") { didSet { ud.set(gewaehlt, forKey: "xboxKonsole"); geaendert?() } }
    private(set) var bilder = 0
    /// Ablauf für den Verbinden-Bildschirm (statusbilder.swift): Sitzung → Verbinden → Bild
    private(set) var phase: FernPhase = .bereit(nil)
    private(set) var verbindungsStart = CACurrentMediaTime()
    /// Netz-Werte aus der WebRTC-Statistik (jede Sekunde über netzMessen)
    /// 1.12.: dazu Jitter, Dekodierzeit, Verlust in % (je Messfenster), Codec, Bilder/s und Netzart (local-candidate)
    struct Netz { var mbit = 0.0; var verloren = 0; var verworfen = 0; var rttMs: Double?
                  var jitterMs: Double?; var dekodierMs: Double?; var verlustProzent: Double?; var codec = ""; var fps = 0; var netzArt: String? }
    private(set) var netz = Netz()
    private var netzBytes = 0.0, netzZeit = 0.0
    /// letzte Zählerstände für Verlust und Dekodierzeit je Messfenster
    private var vorEmpfangen = 0, vorVerloren = 0, vorDekodiert = 0, vorDekodierZeit = 0.0

    private var gsToken: (token: String, basis: String, ablauf: Date)?
    private var sitzungPfad: String?
    /// 2.12. („beim ersten Mal geht es“): Kurzinfo aus der SDP-Antwort und Zahl beendeter alter Sitzungen – für die Diagnosezeile
    private var sdpKurz = "–"
    private var alteBeendet = 0
    /// 2.12.: Nachrichten für Kanäle, die noch nicht offen sind (vorher still verworfen → z. B. authorizationRequest weg,
    /// wenn „message“ vor „control“ aufging: Ton ja, Bild nein – je nach Reihenfolge mal ja, mal nein). Nur Hauptfaden.
    private var warteschlange: [String: [Data]] = [:]
    private var nachgeschickt = 0
    /// 2.12. (Analyse): Zeit seit HandshakeAck – Neuversuch und Diagnose zählen ab hier, nicht ab dem Klick
    private var hsZeit = 0.0
    /// Eingabe-Takt darf erst senden, wenn ClientMetadata wirklich raus ist (unter padSperre)
    private var eingabeFrei = false
    /// 2.12.: eingehende Nachrichten zählen/loggen; letzte unbeantwortete Transaktion für die Diagnosezeile
    private var eingangZahl = 0, txZahl = 0, letzteTx = "–"
    private var aktivStatus = -1, aktivAnzahl = -1
    private var trKB = 0, auPakete = 0, inZahl = 0, paarText = "?", sdpFehler = false
    /// über Instanzen hinweg (main.swift legt je Quellenwahl ein neues XboxFernspiel an)
    private static var versuche = 0, letztesBild = 0.0, letzteAbmeldung = 0.0
    static let bauKennung = "x11"
    private static let letzteSitzungSchluessel = "xboxLetzteSitzung"
    private var basis = ""
    private var fabrik: RTCPeerConnectionFactory?
    private var pc: RTCPeerConnection?
    private var kanaele: [String: RTCDataChannel] = [:]
    private var lokaleKandidaten: [RTCIceCandidate] = []
    private var videoSpur: RTCVideoTrack?
    /// Ton-Transceiver (sendrecv, Chat-Kanal ist ausgehandelt): bekommt beim Einschalten die Mikrofon-Spur (mikrofon.swift)
    private var tonSender: RTCRtpTransceiver?
    private var mikroSpur: RTCAudioTrack?
    private(set) var mikrofonAn = false
    /// Ton an Bypass (main.swift): PCM-Senke (Wiedergabe-Faden des Tongeräts) und Start/Ende (Rate oder nil, Hauptfaden).
    /// Beide vor starte() setzen.
    var tonSenke: ((UnsafePointer<Int16>, Int, Int) -> Void)?
    var tonStart: ((Double?) -> Void)?
    private var tongeraet: XboxTongeraet?
    private var tonAktiv = false
    /// Mikrofon an/aus (nur verbunden); Antwort: nil = geklappt, sonst Hinweistext
    func setzeMikrofon(_ an: Bool, fertig: @escaping (String?) -> Void) {
        guard verbunden, let t = tonSender, let f = fabrik else { fertig(an ? "The microphone only works once the Xbox is connected" : nil); return }
        if !an { tongeraet?.mikrofon = false; mikroSpur?.isEnabled = false; t.sender.track = nil; mikrofonAn = false; protokoll("Xbox: Mikrofon aus"); fertig(nil); return }
        MikrofonRecht.pruefe { [weak self] ok in
            guard let self, self.tonSender === t else { return }
            guard ok else { fertig(MikrofonRecht.abgelehnt); return }
            if self.mikroSpur == nil {
                let quelle = f.audioSource(with: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
                self.mikroSpur = f.audioTrack(with: quelle, trackId: "bypass-mikrofon")
            }
            self.tongeraet?.mikrofon = true
            self.mikroSpur?.isEnabled = true
            t.sender.track = self.mikroSpur
            self.mikrofonAn = true
            protokoll("Xbox: Mikrofon an")
            fertig(nil)
        }
    }
    private var controller: FernController?
    private let padSperre = NSLock()
    private var pad = PRController()
    private var eingabeTakt: DispatchSourceTimer?
    private let eingabeSchlange = DispatchQueue(label: "bypass.xbox.eingabe", qos: .userInteractive)
    private var sequenz: UInt32 = 0
    private var startZeit = CACurrentMediaTime()
    private var keepalive: Timer?
    private var anmeldeTask: Task<Void, Never>?
    private var anmeldeNr = 0
    private var verbindungsNr = 0
    /// ICE kurz „disconnected“: Kulanzzeit, bevor abgebrochen wird
    private var iceKulanz: DispatchWorkItem?
    private var iceZustand: RTCIceConnectionState = .new
    /// Bild-Wächter: Keyframe bei Paketverlust oder Standbild anfordern
    private var waechter: Timer?
    private var letzteKeyframeAnfrage = 0.0
    private var waechterVerloren = 0, waechterVerworfen = 0, waechterBilder = 0
    private var waechterStandSeit: Double?
    /// zweiter Spieler (Gamepad-Index 1)
    private var controller2: FernController?
    private var pad2 = PRController()
    private var pad2Aktiv = false
    private var zweiterTakt: Timer?
    private var rumbleFolge = [0, 0]
    private var ausgabeFormat: CMVideoFormatDescription?
    private var letzterBereich: Bool?
    /// Bild-Diagnose + Rückfall (1.12., Fehlerbericht „Ton ja, Bild nein“): WebRTC-Bilder, die nicht als zeichenbarer
    /// CVPixelBuffer kommen (Software-Decoder → I420, beschnittene Puffer, fremdes Format), wurden früher stumm verworfen.
    /// Jetzt werden sie in ein eigenes 420v-Bild umgewandelt; Empfang/Decoder werden protokolliert.
    private var umwandelPool: CVPixelBufferPool?
    private var umwandelGroesse = (0, 0)
    private var erstesBildGemeldet = false
    private var umwandlungGemeldet = false
    private var umwandlungFehler = 0
    /// Codec-Rückfall: 0 = H.264 High/Main/Baseline, 1 = nur Baseline, 2 = WebRTC wählt frei (VP8/VP9/AV1 → Software-Decoder)
    private var codecStufe = 0
    /// 2.12. (Fehlerbericht M5 Pro, „Ton ja, Bild nein“, ohne Log): Bilder kommen vom Decoder, werden aber nicht gezeigt →
    /// jedes Bild selbst in 420v umwandeln statt den Decoder-Puffer direkt zu nehmen
    private var zwangUmwandeln = false
    /// 2.12.: true nur für den automatischen Neuversuch des Bild-Rückfalls – sonst beginnt jede Verbindung wieder bei Stufe 0
    private var rueckfallVerbindung = false
    private var keinVideoNeuversuch = false
    private var handshakeNeuversuch = false
    private var keinVideoHinweis = 0.0
    /// 2.12.: kurze Diagnose für den Status-Bildschirm „Waiting for picture“ (wird alle Messungen erneuert)
    private(set) var diagZeile = ""
    private var letzteBildMeldung = 0.0
    private var videoDiagZeit = 0.0
    private var videoDiagZeilen = 0
    private var dekodiertSeitStart = 0
    struct VideoDiag { var codec = "?"; var decoder = "?"; var pakete = 0; var empfangen = 0; var dekodiert = 0; var keyframes = 0; var breite = 0; var hoehe = 0; var pli = 0; var fir = 0; var nack = 0 }
    private var videoDiag = VideoDiag()

    override init() {
        super.init()
        if let d = Schluesselbund.lies("xbox-konto") { konto = try? JSONDecoder().decode(XboxKonto.self, from: d) }
    }

    private func setzeStatus(_ s: String) { DispatchQueue.main.async { self.status = s; self.geaendert?() } }
    private func speichereKonto() { if let k = konto, let d = try? JSONEncoder().encode(k) { Schluesselbund.schreibe("xbox-konto", d) } }

    func starte() {
        if konto != nil { konsolenLaden() }
    }
    func stoppeUndWarte(beimBeenden: Bool = false) {
        beendet = true
        anmeldeTask?.cancel(); anmeldeTask = nil; anmeldeNr += 1
        // 2.12.: beim Beenden die Sitzung WIRKLICH abmelden (asynchron kommt das DELETE nicht mehr raus → beim nächsten Start
        // hängt die alte Sitzung noch auf der Xbox: Ton ja, Bild nein)
        if beimBeenden, let pfad = sitzungPfad, gsToken != nil, let u = URL(string: basis + "/" + pfad) {
            Self.letzteAbmeldung = CACurrentMediaTime()
            var r = URLRequest(url: u); r.httpMethod = "DELETE"; r.timeoutInterval = 2.5
            for (k, v) in kopfGS { r.setValue(v, forHTTPHeaderField: k) }
            let warte = DispatchSemaphore(value: 0)
            var ok = false
            URLSession.shared.dataTask(with: r) { _, a, _ in
                let st = (a as? HTTPURLResponse)?.statusCode ?? 0
                ok = (200..<300).contains(st) || st == 404
                warte.signal()
            }.resume()
            if warte.wait(timeout: .now() + 3) == .timedOut { ok = false }
            if ok { UserDefaults.standard.removeObject(forKey: Self.letzteSitzungSchluessel) }
            protokoll("Xbox: Sitzung beim Beenden \(ok ? "abgemeldet" : "nicht bestätigt")")
            sitzungPfad = nil
        }
        trenne()
    }

    /// Sitzung auf dem Server löschen; gelingt es, ist sie auch nicht mehr die „letzte offene“
    private func sitzungLoeschen(_ url: String, kopf: [String: String]) async {
        guard let r = try? await anfrage(url, methode: "DELETE", kopf: kopf) else { return }
        if (200..<300).contains(r.0) || r.0 == 404,
           UserDefaults.standard.string(forKey: Self.letzteSitzungSchluessel) == url {
            UserDefaults.standard.removeObject(forKey: Self.letzteSitzungSchluessel)
        }
    }

    /// 2.12. („beim ersten Mal geht es“): vor jeder neuen Sitzung alte beenden – die zuletzt gemerkte (Absturz/Beenden)
    /// und alle, die der Server noch als aktiv meldet. Gibt die Zahl beendeter Sitzungen zurück.
    private func alteSitzungenBeenden(_ b: String, kopf: [String: String]) async -> Int {
        var urls: [String] = []
        if let alt = UserDefaults.standard.string(forKey: Self.letzteSitzungSchluessel), !alt.isEmpty { urls.append(alt) }
        // eigener Abbau eben erst geschickt (Neuversuch/Neu-Verbinden) → der Xbox mindestens 4 s geben
        let seitAbmeldung = CACurrentMediaTime() - Self.letzteAbmeldung
        if Self.letzteAbmeldung > 0, seitAbmeldung < 4 { try? await Task.sleep(nanoseconds: UInt64((4 - seitAbmeldung) * 1e9)) }
        let aktiv = try? await anfrage(b + "/v5/sessions/home/active", kopf: kopf)
        await MainActor.run { self.aktivStatus = aktiv?.0 ?? 0 }
        if let r = aktiv, r.0 == 200 {
            let roh = try? JSONSerialization.jsonObject(with: r.1)
            let liste = (roh as? [[String: Any]]) ?? ((roh as? [String: Any])?["sessions"] as? [[String: Any]]) ?? []
            for e in liste {
                if let p = e["sessionPath"] as? String { urls.append(b + "/" + p) }
                else if let id = e["sessionId"] as? String { urls.append(b + "/v5/sessions/home/" + id) }
            }
            let anzahl = liste.count
            await MainActor.run { self.aktivAnzahl = anzahl }
            protokoll("Xbox: aktive Sitzungen laut Server \(liste.count): \(String(data: r.1.prefix(240), encoding: .utf8) ?? "")")
        } else {
            protokoll("Xbox: aktive Sitzungen nicht abrufbar")
        }
        var n = 0, alleWeg = true
        var gesehen = Set<String>()
        for u in urls where gesehen.insert(u).inserted {
            let st = (try? await anfrage(u, methode: "DELETE", kopf: kopf))?.0 ?? 0
            if (200..<300).contains(st) { n += 1 } else if st != 404 { alleWeg = false }
        }
        if alleWeg { UserDefaults.standard.removeObject(forKey: Self.letzteSitzungSchluessel) }
        if n > 0 {
            protokoll("Xbox: \(n) alte Sitzung(en) beendet")
            // bis zu 15 s warten, bis der Server keine aktive Sitzung mehr meldet (mind. 2 s)
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            for i in 0..<13 {
                guard let r = try? await anfrage(b + "/v5/sessions/home/active", kopf: kopf), r.0 == 200 else { break }
                let roh = try? JSONSerialization.jsonObject(with: r.1)
                let rest = ((roh as? [[String: Any]]) ?? ((roh as? [String: Any])?["sessions"] as? [[String: Any]]) ?? []).count
                if rest == 0 { protokoll("Xbox: alte Sitzungen nach \(i + 2) s weg"); break }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        return n
    }

    // MARK: HTTP

    struct Fehler: LocalizedError { let text: String; var errorDescription: String? { text } }

    private func anfrage(_ url: String, methode: String = "GET", kopf: [String: String] = [:], json: Any? = nil, form: String? = nil) async throws -> (Int, Data) {
        guard let u = URL(string: url) else { throw Fehler(text: "Invalid address") }
        var r = URLRequest(url: u)
        r.httpMethod = methode
        r.timeoutInterval = 20
        for (k, v) in kopf { r.setValue(v, forHTTPHeaderField: k) }
        if let json {
            r.httpBody = try JSONSerialization.data(withJSONObject: json)
            if kopf["Content-Type"] == nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        } else if let form {
            r.httpBody = Data(form.utf8)
            r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        let (d, a) = try await URLSession.shared.data(for: r)
        return ((a as? HTTPURLResponse)?.statusCode ?? 0, d)
    }
    private func jsonObjekt(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }
    private static func kodiert(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }

    // MARK: Anmeldung (Gerätecode)

    func anmelden() {
        anmeldeTask?.cancel()
        anmeldeNr += 1
        let nr = anmeldeNr
        anmeldeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (st, d) = try await self.anfrage("https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode",
                                                    methode: "POST", form: "client_id=\(Self.clientID)&scope=xboxlive.signin%20openid%20profile%20offline_access")
                let j = self.jsonObjekt(d)
                guard st == 200, let code = j["user_code"] as? String, let geraet = j["device_code"] as? String else { throw Fehler(text: "Microsoft isn’t responding (\(st))") }
                let seite = j["verification_uri"] as? String ?? "https://www.microsoft.com/link"
                var takt = Double(j["interval"] as? Int ?? 5)
                let ende = Date().addingTimeInterval(Double(j["expires_in"] as? Int ?? 900))
                let aktuell: () async -> Bool = { await MainActor.run { !Task.isCancelled && self.anmeldeNr == nr } }
                guard await aktuell() else { return }
                await MainActor.run {
                    self.anmeldeCode = (code, seite)
                    self.status = "Enter code \(code) at \(seite.replacingOccurrences(of: "https://", with: ""))"
                    self.geaendert?()
                }
                while Date() < ende {
                    try await Task.sleep(nanoseconds: UInt64(takt * 1_000_000_000))   // wirft bei Abbruch
                    guard await aktuell() else { return }
                    let (s2, d2) = try await self.anfrage("https://login.microsoftonline.com/consumers/oauth2/v2.0/token", methode: "POST",
                                                          form: "grant_type=urn:ietf:params:oauth:grant-type:device_code&client_id=\(Self.clientID)&device_code=\(geraet)")
                    guard await aktuell() else { return }
                    let k = self.jsonObjekt(d2)
                    if s2 == 200, let zugang = k["access_token"] as? String, let refresh = k["refresh_token"] as? String {
                        let dauer = Double(k["expires_in"] as? Int ?? 3600)
                        let uebernommen: Bool = await MainActor.run {
                            // abgebrochen, während die Antwort unterwegs war → nicht übernehmen
                            guard !Task.isCancelled, self.anmeldeNr == nr else { return false }
                            self.konto = XboxKonto(refresh: refresh, zugang: zugang, ablauf: Date().addingTimeInterval(dauer))
                            self.speichereKonto()
                            self.anmeldeCode = nil
                            self.anmeldeTask = nil
                            protokoll("Xbox: Microsoft-Anmeldung erfolgreich")
                            return true
                        }
                        guard uebernommen else { return }
                        self.setzeStatus("Signed in to Xbox")
                        self.konsolenLaden()
                        return
                    }
                    switch k["error"] as? String {
                    case "authorization_pending": continue
                    case "slow_down": takt += 5
                    default: throw Fehler(text: "Sign-in denied (\(k["error"] as? String ?? "\(s2)"))")
                    }
                }
                throw Fehler(text: "Sign-in expired – please try again")
            } catch {
                // Abbruch oder veralteter Versuch: still (die Meldung „Sign-in canceled“ bleibt stehen)
                let t = error.localizedDescription
                await MainActor.run {
                    guard !(error is CancellationError), self.anmeldeNr == nr else { return }
                    self.anmeldeCode = nil
                    self.anmeldeTask = nil
                    self.status = t
                    self.geaendert?()
                }
            }
        }
    }
    func anmeldungAbbrechen() {
        anmeldeTask?.cancel(); anmeldeTask = nil
        anmeldeNr += 1
        anmeldeCode = nil
        setzeStatus("Sign-in canceled")
    }
    func abmelden() {
        trenne()
        konto = nil; gsToken = nil; konsolen = []
        Schluesselbund.schreibe("xbox-konto", nil)
        setzeStatus("Signed out")
    }
    func seiteOeffnen() {
        if let s = anmeldeCode?.seite, let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }

    // MARK: Token-Kette

    private func msalZugang() async throws -> XboxKonto {
        guard var k = konto else { throw Fehler(text: "Sign in to Xbox first") }
        if k.ablauf.timeIntervalSinceNow <= 60 {
            let (st, d) = try await anfrage("https://login.microsoftonline.com/consumers/oauth2/v2.0/token", methode: "POST",
                                            kopf: ["Cache-Control": "no-store, must-revalidate, no-cache"],
                                            form: "client_id=\(Self.clientID)&grant_type=refresh_token&refresh_token=\(Self.kodiert(k.refresh))&scope=xboxlive.signin+openid+profile+offline_access")
            let j = jsonObjekt(d)
            guard st == 200, let zugang = j["access_token"] as? String else { throw Fehler(text: "Xbox sign-in expired – please sign in again") }
            k.zugang = zugang
            if let r = j["refresh_token"] as? String { k.refresh = r }
            k.ablauf = Date().addingTimeInterval(Double(j["expires_in"] as? Int ?? 3600))
            let neu = k
            await MainActor.run { self.konto = neu; self.speichereKonto() }
        }
        return k
    }

    private static let xblKopf = ["x-xbl-contract-version": "1", "Cache-Control": "no-cache", "Origin": "https://www.xbox.com", "Referer": "https://www.xbox.com/"]

    private func nutzerToken() async throws -> String {
        let k = try await msalZugang()
        let (st, d) = try await anfrage("https://user.auth.xboxlive.com/user/authenticate", methode: "POST", kopf: Self.xblKopf,
                                        json: ["Properties": ["AuthMethod": "RPS", "RpsTicket": "d=" + k.zugang, "SiteName": "user.auth.xboxlive.com"],
                                               "RelyingParty": "http://auth.xboxlive.com", "TokenType": "JWT"])
        guard st == 200, let t = jsonObjekt(d)["Token"] as? String else { throw Fehler(text: "Xbox Live sign-in failed (\(st))") }
        return t
    }

    private func xsts(_ partei: String, nutzer: String) async throws -> (token: String, uhs: String) {
        var kopf = Self.xblKopf
        kopf["Accept"] = "*/*"; kopf["ms-cv"] = "0"
        let (st, d) = try await anfrage("https://xsts.auth.xboxlive.com/xsts/authorize", methode: "POST", kopf: kopf,
                                        json: ["Properties": ["SandboxId": "RETAIL", "UserTokens": [nutzer]], "RelyingParty": partei, "TokenType": "JWT"])
        let j = jsonObjekt(d)
        guard st == 200, let t = j["Token"] as? String else {
            if st == 401, let x = j["XErr"] as? Int { throw Fehler(text: "Xbox account not authorized (XErr \(x))") }
            throw Fehler(text: "Xbox authorization failed (\(st))")
        }
        let uhs = ((j["DisplayClaims"] as? [String: Any])?["xui"] as? [[String: Any]])?.first?["uhs"] as? String ?? ""
        return (t, uhs)
    }

    private func streamToken() async throws -> (token: String, basis: String) {
        if let g = gsToken, g.ablauf.timeIntervalSinceNow > 120 { return (g.token, g.basis) }
        let nutzer = try await nutzerToken()
        let gssv = try await xsts("http://gssv.xboxlive.com/", nutzer: nutzer)
        let (st, d) = try await anfrage("https://xhome.gssv-play-prod.xboxlive.com/v2/login/user", methode: "POST",
                                        kopf: ["Cache-Control": "no-store, must-revalidate, no-cache", "x-gssv-client": "XboxComBrowser"],
                                        json: ["token": gssv.token, "offeringId": "xhome"])
        let j = jsonObjekt(d)
        guard st == 200, let gs = j["gsToken"] as? String,
              let regionen = (j["offeringSettings"] as? [String: Any])?["regions"] as? [[String: Any]],
              let b = (regionen.first { $0["isDefault"] as? Bool == true } ?? regionen.first)?["baseUri"] as? String else {
            throw Fehler(text: "Xbox streaming not authorized (\(st))")
        }
        let dauer = Double(j["durationInSeconds"] as? Int ?? 3600)
        gsToken = (gs, b, Date().addingTimeInterval(dauer))
        return (gs, b)
    }

    // MARK: Konsolen

    func konsolenLaden() {
        Task {
            do {
                let nutzer = try await nutzerToken()
                let web = try await xsts("http://xboxlive.com", nutzer: nutzer)
                let (st, d) = try await anfrage("https://xccs.xboxlive.com/lists/devices?queryCurrentDevice=false&includeStorageDevices=true",
                                                kopf: ["Accept-Language": "en-US", "Accept": "application/json", "x-xbl-contract-version": "4",
                                                       "skillplatform": "RemoteManagement", "Authorization": "XBL3.0 x=\(web.uhs);\(web.token)"])
                guard st == 200, let liste = jsonObjekt(d)["result"] as? [[String: Any]] else { throw Fehler(text: "Couldn’t get the console list (\(st))") }
                let k = liste.map { e in
                    XboxKonsole(id: e["id"] as? String ?? "", name: e["name"] as? String ?? "Xbox", zustand: e["powerState"] as? String ?? "",
                                streamingAn: (e["consoleStreamingEnabled"] as? Bool ?? false) && (e["remoteManagementEnabled"] as? Bool ?? false))
                }
                await MainActor.run {
                    self.konsolen = k
                    if self.gewaehlt == nil || !k.contains(where: { $0.id == self.gewaehlt }) { self.gewaehlt = k.first?.id }
                    // aus der Quellenwahl (main.swift): gewählte Xbox gleich verbinden – der Verbinden-Bildschirm zeigt den Weg
                    if self.gleichVerbinden {
                        self.gleichVerbinden = false
                        if !self.beendet, !self.verbunden, !self.verbindet, self.gewaehlteKonsole?.streamingAn == true { self.verbinde() }
                    }
                    protokoll("Xbox: \(k.count) Konsole(n): " + k.map { "„\($0.name)“ (\($0.zustand)\($0.streamingAn ? "" : ", Remote-Funktionen aus"))" }.joined(separator: ", "))
                    self.status = k.isEmpty ? "No Xbox found on this account" : "Ready"
                    self.geaendert?()
                }
            } catch { setzeStatus(error.localizedDescription) }
        }
    }
    var gewaehlteKonsole: XboxKonsole? { konsolen.first { $0.id == gewaehlt } }

    func wecken() { stromBefehl("WakeUp") }
    /// Konsole ausschalten (gleicher Befehlsweg wie Einschalten); trennt vorher eine laufende Verbindung
    func ausschalten() {
        if pc != nil || verbindet { trenne() }
        stromBefehl("TurnOff")
    }
    private func stromBefehl(_ befehl: String) {
        guard let k = gewaehlteKonsole else { return }
        let an = befehl == "WakeUp"
        Task {
            do {
                let nutzer = try await nutzerToken()
                let web = try await xsts("http://xboxlive.com", nutzer: nutzer)
                let (st, _) = try await anfrage("https://xccs.xboxlive.com/commands", methode: "POST",
                                                kopf: ["Accept": "application/json", "x-xbl-contract-version": "4", "skillplatform": "RemoteManagement",
                                                       "Authorization": "XBL3.0 x=\(web.uhs);\(web.token)"],
                                                json: ["destination": "Xbox", "type": "Power", "command": befehl, "sessionId": UUID().uuidString.lowercased(),
                                                       "sourceId": "com.microsoft.smartglass", "parameters": [] as [Any], "linkedXboxId": k.id])
                let ok = st == 200 || st == 202 || st == 204
                protokoll("Xbox: \(befehl) → \(st)")
                setzeStatus(ok ? (an ? "Waking \(k.name) …" : "Turning off \(k.name) …") : (an ? "Wake failed (\(st))" : "Turn off failed (\(st))"))
            } catch { setzeStatus(error.localizedDescription) }
        }
    }

    // MARK: Verbinden

    func verbinde() {
        guard !beendet, pc == nil, !verbindet else { return }
        verbindungsStart = CACurrentMediaTime()
        if !rueckfallVerbindung { codecStufe = 0; zwangUmwandeln = false; keinVideoNeuversuch = false; handshakeNeuversuch = false }
        keinVideoHinweis = 0
        rueckfallVerbindung = false
        sdpKurz = "–"; alteBeendet = 0; aktivStatus = -1; aktivAnzahl = -1; sdpFehler = false
        eingangZahl = 0; txZahl = 0; letzteTx = "–"
        hsZeit = 0; bilder = 0; trKB = 0; auPakete = 0; inZahl = 0; paarText = "?"
        Self.versuche += 1
        guard let k = gewaehlteKonsole else { setzeStatus("Choose an Xbox first"); phase = .fehler("Choose an Xbox first – Settings (E) → Source", schritt: 0); return }
        verbindet = true
        phase = .vorbereiten
        verbindungsNr += 1
        let nr = verbindungsNr
        sitzungHD = aufloesung == 1
        geraeteInfo = Self.geraeteInfo(hd: sitzungHD)
        let info = geraeteInfo
        setzeStatus("Starting session on \(k.name) …")
        Task {
            do {
                let (gs, b) = try await streamToken()
                guard self.verbindungsNr == nr else { return }
                basis = b
                let kopf = ["Accept": "application/json", "X-Gssv-Client": "XboxComBrowser", "X-MS-Device-Info": info, "Authorization": "Bearer \(gs)"]
                let alt = await self.alteSitzungenBeenden(b, kopf: kopf)
                guard self.verbindungsNr == nr else { return }
                await MainActor.run { self.alteBeendet = alt }
                let offset = TimeZone.current.secondsFromGMT() / 60
                let (st, d) = try await anfrage(b + "/v5/sessions/home/play", methode: "POST", kopf: kopf, json: [
                    "clientSessionId": "", "titleId": "", "systemUpdateGroup": "",
                    "settings": ["nanoVersion": "V3;WebrtcTransport.dll", "enableOptionalDataCollection": false, "enableTextToSpeech": false, "highContrast": 0,
                                 "locale": "de-DE", "useIceConnection": false, "timezoneOffsetMinutes": offset, "sdkType": "web", "osName": sitzungHD ? "windows" : "android"],
                    "serverId": k.id, "fallbackRegionNames": [] as [String]])
                guard (200..<300).contains(st), let pfad = jsonObjekt(d)["sessionPath"] as? String else {
                    throw Fehler(text: "Xbox session won’t start (\(st)) \(String(data: d, encoding: .utf8)?.prefix(120) ?? "")")
                }
                // inzwischen getrennt → die eben angelegte Sitzung gleich wieder löschen (sonst bleibt sie auf dem Server)
                let aktuell = await MainActor.run { () -> Bool in
                    guard self.verbindungsNr == nr else { return false }
                    self.sitzungPfad = pfad
                    UserDefaults.standard.set(b + "/" + pfad, forKey: Self.letzteSitzungSchluessel)
                    return true
                }
                guard aktuell else { await sitzungLoeschen(b + "/" + pfad, kopf: kopf); return }
                protokoll("Xbox: Sitzung \(pfad)")
                // Zustand abwarten (bei ReadyToConnect einmal das Übergabe-Token schicken)
                var verbundenGeschickt = false
                var bereit = false
                var letzterZustand = "unknown"
                let ende = Date().addingTimeInterval(120)
                while Date() < ende {
                    guard self.verbindungsNr == nr else { return }
                    let (s2, d2) = try await anfrage(b + "/" + pfad + "/state", kopf: kopf)
                    if s2 == 200 {
                        let j = jsonObjekt(d2)
                        let zustand = j["state"] as? String ?? ""
                        if !zustand.isEmpty { letzterZustand = zustand }
                        if zustand == "Provisioned" { bereit = true; break }
                        if zustand == "Failed" {
                            let e = j["errorDetails"] as? [String: Any]
                            let m = e?["message"] as? String ?? ""
                            throw Fehler(text: m.contains("WaitingForServerToRegister") ? "Xbox isn’t connected to the Xbox servers (Remote features on? Power mode “Sleep”?)" : "Xbox declined: \(e?["code"] as? String ?? "") \(m)")
                        }
                        if zustand == "ReadyToConnect" && !verbundenGeschickt {
                            verbundenGeschickt = true
                            let kk = try await msalZugang()
                            let (s3, d3) = try await anfrage("https://login.live.com/oauth20_token.srf", methode: "POST",
                                                             form: "client_id=\(Self.clientID)&scope=\(Self.kodiert("service::http://Passport.NET/purpose::PURPOSE_XBOX_CLOUD_CONSOLE_TRANSFER_TOKEN"))&grant_type=refresh_token&refresh_token=\(Self.kodiert(kk.refresh))")
                            guard s3 == 200, let uebergabe = jsonObjekt(d3)["access_token"] as? String else { throw Fehler(text: "Transfer token missing (\(s3))") }
                            let (s4, _) = try await anfrage(b + "/" + pfad + "/connect", methode: "POST", kopf: kopf, json: ["userToken": uebergabe])
                            if !(200..<300).contains(s4) { throw Fehler(text: "Connection rejected (\(s4))") }
                        }
                        setzeStatus("Xbox is getting ready … (\(zustand))")
                    }
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
                guard self.verbindungsNr == nr else { return }
                guard bereit else { throw Fehler(text: "Xbox didn’t get ready in time (last state: \(letzterZustand)) – is it waking up or updating?") }
                await MainActor.run { if self.verbindungsNr == nr { self.starteWebRTC(gs: gs, nr: nr) } }
            } catch {
                let t = error.localizedDescription
                await MainActor.run {
                    // veralteter Versuch (getrennt/neu verbunden): nichts überschreiben
                    guard self.verbindungsNr == nr else { return }
                    protokoll("Xbox: \(t)")
                    // Sitzung auf dem Server aufräumen
                    if let pfad = self.sitzungPfad, self.pc == nil {
                        let b = self.basis, k = self.kopfGS
                        self.sitzungPfad = nil
                        Task { await self.sitzungLoeschen(b + "/" + pfad, kopf: k) }
                    }
                    self.verbindet = false; self.status = t
                    self.phase = .fehler(t, schritt: 0)
                    self.geaendert?()
                }
            }
        }
    }

    // MARK: WebRTC

    private func starteWebRTC(gs: String, nr: Int) {
        guard verbindungsNr == nr, !beendet, pc == nil, let pfad = sitzungPfad else { return }
        // 2.12.: kommt kein HandshakeAck (Ton evtl. schon da), nicht ewig hängen – einmal neu, dann Fehler
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self, self.verbindungsNr == nr, !self.beendet, !self.verbunden, self.verbindet else { return }
            protokoll("Xbox: nach 25 s keine Antwort auf den Handshake (Kanäle offen \(self.kanaele.values.filter { $0.readyState == .open }.count)/\(self.kanaele.count))")
            if !self.handshakeNeuversuch {
                self.handshakeNeuversuch = true
                self.meldung?("The Xbox isn’t answering – reconnecting")
                self.trenne()
                self.rueckfallVerbindung = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self, !self.beendet, !self.verbunden, !self.verbindet else { return }
                    self.verbinde()
                }
            } else {
                self.trenne()
                self.status = "The Xbox isn’t answering"
                self.phase = .fehler("The Xbox isn’t answering – restart it and try again", schritt: 1)
                self.geaendert?()
            }
        }
        RTCInitializeSSL()
        let f: RTCPeerConnectionFactory
        if ud.bool(forKey: "xboxTonWebRTC") {
            // Notweg (nur per defaults write local.zockfenster xboxTonWebRTC -bool true): WebRTC spielt selbst ab
            f = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: XboxDekoderWahl.fabrik())  // 2.12.: eigener H.264-Decoder
            tongeraet = nil
            protokoll("Xbox-Ton: WebRTC spielt selbst ab (Notweg xboxTonWebRTC) – ohne Lautstärke, Pegel und Aufnahme-Ton")
        } else {
            let senke = tonSenke ?? { _, _, _ in }
            let g = XboxTongeraet(senke: senke)
            g.wiedergabe = { [weak self] an in
                guard let self, an, !self.tonAktiv, self.tongeraet === g else { return }
                self.tonAktiv = true
                self.tonStart?(XboxTongeraet.rate)
            }
            tongeraet = g
            f = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: XboxDekoderWahl.fabrik(), audioDevice: g)  // 2.12.: eigener H.264-Decoder
            protokoll("Xbox-Ton: Fabrik mit eigenem Tongerät (48 kHz Stereo, \(XboxTongeraet.block) Frames je Abruf) – Ton läuft durch den Tonweg")
        }
        fabrik = f
        let konf = RTCConfiguration()
        konf.iceServers = [RTCIceServer(urlStrings: ["stun:worldaz.relay.teams.microsoft.com:3478", "stun:stun.l.google.com:19302", "stun:stun1.l.google.com:19302"])]   // 2.12.: wie xstreaming-player
        konf.sdpSemantics = .unifiedPlan
        konf.continualGatheringPolicy = .gatherOnce
        guard let p = f.peerConnection(with: konf, constraints: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil), delegate: self) else {
            verbindet = false; setzeStatus("WebRTC won’t start"); phase = .fehler("WebRTC won’t start", schritt: 1); return
        }
        pc = p
        iceZustand = .new
        phase = .verbinden
        netz = Netz(); netzBytes = 0; netzZeit = 0; vorEmpfangen = 0; vorVerloren = 0; vorDekodiert = 0; vorDekodierZeit = 0
        lokaleKandidaten = []
        warteschlange = [:]; nachgeschickt = 0
        for (name, proto) in [("input", "1.0"), ("chat", "chatV1"), ("control", "controlV1"), ("message", "messageV1")] {   // 2.12.: Reihenfolge wie xstreaming-player
            let k = RTCDataChannelConfiguration()
            k.isOrdered = true
            k.`protocol` = proto
            if let c = p.dataChannel(forLabel: name, configuration: k) { c.delegate = self; kanaele[name] = c }
        }
        let ton = RTCRtpTransceiverInit(); ton.direction = .sendRecv
        tonSender = p.addTransceiver(of: .audio, init: ton)
        mikroSpur = nil; mikrofonAn = false
        let bild = RTCRtpTransceiverInit(); bild.direction = .recvOnly
        if p.addTransceiver(of: .video, init: bild) != nil {
            // 2.12. (wie xstreaming-player/XStreaming): keine Codec-Vorgabe, alle Codecs im Angebot – H.264 nur in der SDP nach vorn
            let alle = f.rtpReceiverCapabilities(forKind: kRTCMediaStreamTrackKindVideo).codecs
            let namen = alle.map { $0.name + (($0.parameters["profile-level-id"]).map { "(\($0))" } ?? "") }.joined(separator: ", ")
            protokoll("Xbox: Empfangs-Codecs dieses Macs: \(namen) · Stufe \(codecStufe) (\(codecStufe == 0 ? "H.264 Main vorn" : codecStufe == 1 ? "H.264 Baseline vorn" : "WebRTC-Reihenfolge"))")
        }
        let c = RTCMediaConstraints(mandatoryConstraints: ["OfferToReceiveAudio": "true", "OfferToReceiveVideo": "true"], optionalConstraints: nil)
        p.offer(for: c) { [weak self] angebot, fehler in
            guard let self, self.pc === p else { return }
            guard let angebot else { DispatchQueue.main.async { if self.pc === p { self.abbruch("Offer failed: \(fehler?.localizedDescription ?? "?")") } }; return }
            // Opus in Stereo (nur das erste Vorkommen, wie Greenlight)
            var sdp = angebot.sdp
            if let r = sdp.range(of: "useinbandfec=1") { sdp.replaceSubrange(r, with: "useinbandfec=1; stereo=1") }
            // Bitrate-Obergrenze (wie Greenlight: b=AS im Video-Abschnitt, kbit/s)
            if self.bitrateMbit > 0 { sdp = XboxFernspiel.mitBitrate(sdp, kbps: self.bitrateMbit * 1024) }
            if self.codecStufe == 0 { sdp = XboxFernspiel.h264Zuerst(sdp, profil: "4d") }
            else if self.codecStufe == 1 { sdp = XboxFernspiel.h264Zuerst(sdp, profil: "42e") }
            // 2.12. (wie play.xbox.com für Geräte ohne 1440p): Obergrenze fürs Video ansagen – seit dem Xbox-Update 10/2026
            // streamt Remote Play bis 1440p, je nach Ausgabe der Konsole (Monitor mit 1440p/120 Hz)
            // (2.12. imageattr wieder raus – xstreaming-player setzt keins)
            let neu = RTCSessionDescription(type: .offer, sdp: sdp)
            p.setLocalDescription(neu) { e in if let e { protokoll("Xbox: eigenes Angebot abgelehnt: \(e.localizedDescription)") } }
            Task { await self.tauscheSDP(sdp: sdp, gs: gs, pfad: pfad, nr: nr) }
        }
        setzeStatus("Connecting to the Xbox …")
    }

    private var kopfGS: [String: String] {
        ["Accept": "application/json", "X-Gssv-Client": "XboxComBrowser", "X-MS-Device-Info": geraeteInfo, "Authorization": "Bearer \(gsToken?.token ?? "")"]
    }

    /// b=AS:<kbps> hinter die m=video-Zeile (i=/c=-Zeilen überspringen; vorhandene b=-Zeile ersetzen)
    /// Kurzfassung des Video-Teils einer SDP (für das Protokoll): Port (0 = abgelehnt), Richtung, Codecs mit fmtp
    static func videoAusSDP(_ sdp: String) -> String {
        let z = sdp.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let m = z.firstIndex(where: { $0.hasPrefix("m=video") }) else { return "kein Video-Abschnitt (m=video fehlt)" }
        let ende = z[(m + 1)...].firstIndex(where: { $0.hasPrefix("m=") }) ?? z.count
        let teil = Array(z[m..<ende])
        let kopf = teil[0].split(separator: " ")
        let port = kopf.count > 1 ? String(kopf[1]) : "?"
        let pts = kopf.dropFirst(3).map(String.init)
        let richtung = teil.first { ["a=sendrecv", "a=sendonly", "a=recvonly", "a=inactive"].contains($0) }?.dropFirst(2) ?? "?"
        var codecs: [String] = []
        for pt in pts.prefix(6) {
            guard let r = teil.first(where: { $0.hasPrefix("a=rtpmap:\(pt) ") }) else { continue }
            var c = String(r.dropFirst("a=rtpmap:\(pt) ".count))
            if let f = teil.first(where: { $0.hasPrefix("a=fmtp:\(pt) ") }) { c += " [" + f.dropFirst("a=fmtp:\(pt) ".count) + "]" }
            codecs.append(c)
        }
        return "Port \(port)\(port == "0" ? " (Video ABGELEHNT)" : ""), \(richtung), " + (codecs.isEmpty ? "keine Codecs" : codecs.joined(separator: "; "))
    }

    /// sehr kurze Form von videoAusSDP für die Diagnosezeile: „H264 sendonly“, „refused“, „none“
    static func videoKurz(_ s: String) -> String {
        if s.contains("ABGELEHNT") { return "refused" }
        if s.hasPrefix("kein") || s.hasSuffix("keine Codecs") { return "none" }
        let teile = s.components(separatedBy: ", ")
        let richtung = teile.count > 1 ? teile[1] : "?"
        let codec = teile.count > 2 ? (teile[2].split(separator: "/").first.map(String.init) ?? "?") : "?"
        return codec + " " + richtung
    }

    /// a=imageattr:<pt> recv [x=[0:B],y=[0:H],fps=[0:60]] hinter jede fmtp-Zeile des Video-Abschnitts (nur wenn noch keins da)
    /// wie xstreaming-player _setCodec: nur die Payload-Nummern des Profils in m=video nach vorn, nichts entfernen
    static func h264Zuerst(_ sdp: String, profil: String) -> String {
        let tr = sdp.contains("\r\n") ? "\r\n" : "\n"
        var z = sdp.components(separatedBy: tr)
        guard let m = z.firstIndex(where: { $0.hasPrefix("m=video") }) else { return sdp }
        let ende = z[(m + 1)...].firstIndex(where: { $0.hasPrefix("m=") }) ?? z.count
        var pts: [String] = []
        for l in z[m..<ende] where l.hasPrefix("a=fmtp:") {
            if let r = l.range(of: "profile-level-id="), l[r.upperBound...].lowercased().hasPrefix(profil) {
                let pt = String(l.dropFirst(7).prefix { $0 != " " })
                if !pts.contains(pt) { pts.append(pt) }
            }
        }
        let t = z[m].trimmingCharacters(in: .whitespaces).split(separator: " ").map(String.init)
        guard !pts.isEmpty, t.count > 3 else { return sdp }
        z[m] = (Array(t.prefix(3)) + pts + t.dropFirst(3).filter { !pts.contains($0) }).joined(separator: " ")
        return z.joined(separator: tr)
    }

    static func mitBildgrenze(_ sdp: String, breite: Int, hoehe: Int) -> String {
        guard !sdp.contains("a=imageattr") else { return sdp }
        let trenner = sdp.contains("\r\n") ? "\r\n" : "\n"
        var aus: [String] = [], imVideo = false
        for z in sdp.components(separatedBy: trenner) {
            aus.append(z)
            if z.hasPrefix("m=") { imVideo = z.hasPrefix("m=video") }
            if imVideo, z.hasPrefix("a=fmtp:"), let pt = z.dropFirst(7).split(separator: " ").first {
                aus.append("a=imageattr:\(pt) recv [x=[0:\(breite)],y=[0:\(hoehe)],fps=[0:60]]")
            }
        }
        return aus.joined(separator: trenner)
    }

    static func mitBitrate(_ sdp: String, kbps: Int) -> String {
        let trenner = sdp.contains("\r\n") ? "\r\n" : "\n"
        var z = sdp.components(separatedBy: trenner)
        guard let m = z.firstIndex(where: { $0.hasPrefix("m=video") }) else { return sdp }
        var i = m + 1
        while i < z.count, z[i].hasPrefix("i=") || z[i].hasPrefix("c=") { i += 1 }
        if i < z.count, z[i].hasPrefix("b=") { z[i] = "b=AS:\(kbps)" } else { z.insert("b=AS:\(kbps)", at: i) }
        return z.joined(separator: trenner)
    }

    private func tauscheSDP(sdp: String, gs: String, pfad: String, nr: Int) async {
        func aktuell() async -> Bool { await MainActor.run { self.verbindungsNr == nr } }
        do {
            let konf: [String: Any] = [
                "chatConfiguration": ["bytesPerSample": 2, "expectedClipDurationMs": 20, "format": ["codec": "opus", "container": "webm"], "numChannels": 1, "sampleFrequencyHz": 24000],
                "chat": ["minVersion": 1, "maxVersion": 1], "control": ["minVersion": 1, "maxVersion": 3],
                "input": ["minVersion": 1, "maxVersion": 8], "message": ["minVersion": 1, "maxVersion": 1],
            ]
            let (st, _) = try await anfrage(basis + "/" + pfad + "/sdp", methode: "POST", kopf: kopfGS, json: ["messageType": "offer", "sdp": sdp, "configuration": konf])
            if !(200..<300).contains(st) { throw Fehler(text: "SDP rejected (\(st))") }
            var antwort: String?
            for _ in 0..<40 {
                let (s2, d2) = try await anfrage(basis + "/" + pfad + "/sdp", kopf: kopfGS)
                if s2 == 200, let ex = jsonObjekt(d2)["exchangeResponse"] as? String,
                   let j = (try? JSONSerialization.jsonObject(with: Data(ex.utf8))) as? [String: Any], let s = j["sdp"] as? String { antwort = s; break }
                try await Task.sleep(nanoseconds: 750_000_000)
            }
            guard let antwort else { throw Fehler(text: "No response from the Xbox (SDP)") }
            guard await aktuell() else { return }
            let videoText = XboxFernspiel.videoAusSDP(antwort)
            protokoll("Xbox: Video laut Antwort: " + videoText)
            let kurz = XboxFernspiel.videoKurz(videoText)
            let vteil = antwort.components(separatedBy: "m=video").dropFirst().first?.components(separatedBy: "\nm=").first ?? ""
            let profil = vteil.range(of: "profile-level-id=").map { String(vteil[$0.upperBound...].prefix(6)) } ?? "?"
            let flags = " p\(profil) b\(antwort.contains("a=group:BUNDLE") ? 1 : 0) s\(vteil.components(separatedBy: "a=ssrc:").count - 1)"
            await MainActor.run { self.sdpKurz = kurz + flags }
            await MainActor.run {
                self.pc?.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: antwort)) { [weak self] e in
                    if let e { protokoll("Xbox: Antwort-SDP: \(e.localizedDescription)"); DispatchQueue.main.async { self?.sdpFehler = true } }
                }
            }
            // lokale Kandidaten einsammeln lassen, dann schicken
            // wie XStreaming: alle bisher gesammelten eigenen Kandidaten, ungefiltert (kurz warten, falls noch gesammelt wird)
            try await Task.sleep(nanoseconds: 300_000_000)
            let lokal = await MainActor.run { self.lokaleKandidaten }
            let liste = lokal.map { ["candidate": $0.sdp, "sdpMLineIndex": Int($0.sdpMLineIndex), "sdpMid": $0.sdpMid ?? "0"] as [String: Any] }
            let (s3, _) = try await anfrage(basis + "/" + pfad + "/ice", methode: "POST", kopf: kopfGS, json: ["messageType": "iceCandidate", "candidate": liste])
            if !(200..<300).contains(s3) { throw Fehler(text: "ICE rejected (\(s3))") }
            var fern: [[String: Any]] = []
            for _ in 0..<40 {
                let (s4, d4) = try await anfrage(basis + "/" + pfad + "/ice", kopf: kopfGS)
                if s4 == 200, let ex = jsonObjekt(d4)["exchangeResponse"] as? String,
                   let a = (try? JSONSerialization.jsonObject(with: Data(ex.utf8))) as? [[String: Any]] { fern = a; break }
                try await Task.sleep(nanoseconds: 750_000_000)
            }
            await MainActor.run {
                guard self.verbindungsNr == nr else { return }
                self.setzeKandidaten(fern)
                self.starteKeepalive()
            }
        } catch {
            let t = error.localizedDescription
            await MainActor.run { if self.verbindungsNr == nr { self.abbruch(t) } }
        }
    }

    /// Adresse (5. Feld) eines Kandidaten
    static func kandidatAdresse(_ c: String) -> String {
        let t = c.split(separator: " ").map(String.init); return t.count > 4 ? t[4] : ""
    }
    /// 2.12. (Foto M5 Pro: Weg host>host über IPv6, Ton ja, Video-Pakete kommen nie an): IPv4 bevorzugen, wenn es ihn gibt.
    /// Abschaltbar: defaults write local.zockfenster xboxIPv6 -bool true
    static var ipv6Erlaubt: Bool { UserDefaults.standard.bool(forKey: "xboxIPv6") }

    /// 2.12.: wie XStreaming (xcloudapi.ts checkIce + xstreaming-player setIceCandidates) – Kandidaten der Xbox umbauen:
    /// Teredo-Zusätze vor dem Original, neu nummeriert (Platz 1 höchste Priorität, Rest 1), UDP, TCP raus; ipv6 = IPv6 nach vorn
    static func xstreamingKandidaten(_ liste: [[String: Any]], ipv6: Bool) -> (kandidaten: [String], erster: String) {
        var roh: [String] = []
        for e in liste {
            guard let c = e["candidate"] as? String, c != "a=end-of-candidates" else { continue }
            let t = c.split(separator: " ").map(String.init)
            if t.count > 4, t[4].hasPrefix("2001"), let (ip, port) = teredo(t[4]) {
                roh.append("a=candidate:10 1 UDP 1 \(ip) 9002 typ host ")
                roh.append("a=candidate:11 1 UDP 1 \(ip) \(port) typ host ")
            }
            roh.append(c)
        }
        var lst: [(ip: String, port: String, rest: String)] = []
        for c in roh {
            let s = c.hasPrefix("a=") ? String(c.dropFirst(2)) : c
            let t = s.split(separator: " ", maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
            guard t.count == 7, t[0].hasPrefix("candidate:"), Int(t[1]) != nil, Int(t[3]) != nil, !t[4].isEmpty, Int(t[5]) != nil else {
                protokoll("Xbox: Kandidat nicht lesbar: \(c)"); continue
            }
            lst.append((ip: t[4], port: t[5], rest: t[6]))
        }
        if ipv6 { lst = lst.filter { $0.ip.contains(":") } + lst.filter { !$0.ip.contains(":") } }
        var aus: [String] = []
        for (i, k) in lst.enumerated() {
            let neu = "candidate:\(i + 1) 1 UDP \(i == 0 ? 2130706431 : 1) \(k.ip) \(k.port) \(k.rest)"
            if neu.contains("tcptype") { continue }
            aus.append(neu)
        }
        return (aus, lst.first.map { "\($0.ip):\($0.port)" } ?? "-")
    }

    private func setzeKandidaten(_ liste: [[String: Any]]) {
        guard let p = pc else { return }
        let (kandidaten, erster) = Self.xstreamingKandidaten(liste, ipv6: Self.ipv6Erlaubt)
        for k in kandidaten {
            p.add(RTCIceCandidate(sdp: k, sdpMLineIndex: 0, sdpMid: "0")) { e in if let e { protokoll("Xbox: Kandidat abgelehnt: \(e.localizedDescription)") } }
        }
        protokoll("Xbox: \(kandidaten.count) Kandidaten der Xbox gesetzt (wie XStreaming, Platz 1: \(erster)), \(lokaleKandidaten.count) eigene geschickt")
    }

    /// Teredo-IPv6 → IPv4 und Port (letzte 32 Bit bzw. Gruppe 6, jeweils invertiert)
    static func teredo(_ adresse: String) -> (String, Int)? {
        var a = in6_addr()
        guard inet_pton(AF_INET6, adresse, &a) == 1 else { return nil }
        let b = withUnsafeBytes(of: a) { Array($0) }
        let ip = (12..<16).map { String(b[$0] ^ 0xff) }.joined(separator: ".")
        let port = Int((UInt16(b[10]) << 8 | UInt16(b[11])) ^ 0xffff)
        return (ip, port)
    }

    private func starteKeepalive() {
        keepalive?.invalidate()
        keepalive = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            guard let self, let pfad = self.sitzungPfad else { return }
            let b = self.basis, k = self.kopfGS
            Task { _ = try? await self.anfrage(b + "/" + pfad + "/keepalive", methode: "POST", kopf: k, json: [String: Any]()) }
        }
    }

    private func abbruch(_ grund: String) {
        protokoll("Xbox: Abbruch – \(grund)")
        let schritt = verbunden ? 2 : (pc != nil ? 1 : 0)
        trenne()
        phase = .fehler(grund, schritt: schritt)
        setzeStatus(grund)
    }

    /// WebRTC-Statistik abfragen: Datenrate, verlorene Pakete, zu spät verworfene Bilder, Ping (RTT)
    private var letzteMessung = 0.0
    func netzMessen() {
        guard let pc, verbunden else { return }
        let jetzt = CACurrentMediaTime()
        guard jetzt - letzteMessung >= 0.5 else { return }
        letzteMessung = jetzt
        pc.statistics { [weak self] bericht in
            var bytes = 0.0, verloren = 0, verworfen = 0
            var rtt: Double?
            var diag = VideoDiag(); var codecId: String?
            var jitter: Double?, dekodierZeit = 0.0, fps = 0
            var lokalId: String?
            var trBytes = 0.0, auP = 0, nIn = 0, paarId: String?
            func zahl(_ v: [String: NSObject], _ k: String) -> Int { (v[k] as? NSNumber)?.intValue ?? 0 }
            for s in bericht.statistics.values {
                let v = s.values
                if s.type == "inbound-rtp" {
                    nIn += 1
                    if (v["kind"] as? String ?? v["mediaType"] as? String) == "audio" { auP = zahl(v, "packetsReceived") }
                }
                if s.type == "transport" {
                    trBytes += (v["bytesReceived"] as? NSNumber)?.doubleValue ?? 0
                    paarId = v["selectedCandidatePairId"] as? String ?? paarId
                }
                if s.type == "inbound-rtp", (v["kind"] as? String ?? v["mediaType"] as? String) == "video" {
                    bytes = (v["bytesReceived"] as? NSNumber)?.doubleValue ?? 0
                    verloren = (v["packetsLost"] as? NSNumber)?.intValue ?? 0
                    verworfen = (v["framesDropped"] as? NSNumber)?.intValue ?? 0
                    diag.pakete = zahl(v, "packetsReceived"); diag.empfangen = zahl(v, "framesReceived"); diag.dekodiert = zahl(v, "framesDecoded")
                    diag.keyframes = zahl(v, "keyFramesDecoded"); diag.breite = zahl(v, "frameWidth"); diag.hoehe = zahl(v, "frameHeight")
                    diag.pli = zahl(v, "pliCount"); diag.fir = zahl(v, "firCount"); diag.nack = zahl(v, "nackCount")
                    diag.decoder = v["decoderImplementation"] as? String ?? "–"
                    codecId = v["codecId"] as? String
                    jitter = (v["jitter"] as? NSNumber).map { $0.doubleValue * 1000 }
                    dekodierZeit = (v["totalDecodeTime"] as? NSNumber)?.doubleValue ?? 0
                    fps = Int(((v["framesPerSecond"] as? NSNumber)?.doubleValue ?? 0).rounded())
                }
                if s.type == "candidate-pair", (v["state"] as? String) == "succeeded", (v["nominated"] as? NSNumber)?.boolValue ?? true,
                   let t = v["currentRoundTripTime"] as? NSNumber { rtt = t.doubleValue * 1000; lokalId = v["localCandidateId"] as? String }
            }
            if let codecId, let c = bericht.statistics[codecId] {
                diag.codec = (c.values["mimeType"] as? String ?? "?") + ((c.values["sdpFmtpLine"] as? String).map { " [\($0)]" } ?? "")
            }
            let netzArt = lokalId.flatMap { bericht.statistics[$0]?.values["networkType"] as? String }
            if diag.decoder == "?" { diag.decoder = "nostream" }
            var pfad = "?"
            if let id = paarId, let pv = bericht.statistics[id]?.values,
               let l = (pv["localCandidateId"] as? String).flatMap({ bericht.statistics[$0]?.values }),
               let r = (pv["remoteCandidateId"] as? String).flatMap({ bericht.statistics[$0]?.values }) {
                let ra = r["address"] as? String ?? r["ip"] as? String ?? ""
                pfad = "\(l["candidateType"] as? String ?? "?")>\(r["candidateType"] as? String ?? "?")/\(ra.contains(":") ? 6 : 4)/\(l["networkType"] as? String ?? "?")"
            }
            let trKB = Int(trBytes / 1024)
            let zeit = bericht.timestamp_us / 1_000_000
            DispatchQueue.main.async {
                guard let self else { return }
                self.videoDiag = diag
                self.trKB = trKB; self.auPakete = auP; self.inZahl = nIn; self.paarText = pfad
                self.videoDiagnose()
                if self.netzZeit > 0, zeit > self.netzZeit, bytes >= self.netzBytes {
                    self.netz.mbit = (bytes - self.netzBytes) * 8 / (zeit - self.netzZeit) / 1_000_000
                }
                self.netzBytes = bytes; self.netzZeit = zeit
                self.netz.verloren = verloren; self.netz.verworfen = verworfen
                if let rtt { self.netz.rttMs = rtt }
                // Verlust und Dekodierzeit im Messfenster (Differenz der Zähler)
                let dE = diag.pakete - self.vorEmpfangen, dV = verloren - self.vorVerloren
                if dE >= 0 && dV >= 0 && dE + dV > 0 && self.vorEmpfangen > 0 { self.netz.verlustProzent = Double(dV) / Double(dE + dV) * 100 }
                let dD = diag.dekodiert - self.vorDekodiert, dZ = dekodierZeit - self.vorDekodierZeit
                if dD > 0 && dZ >= 0 && self.vorDekodiert > 0 { self.netz.dekodierMs = dZ / Double(dD) * 1000 }
                self.vorEmpfangen = diag.pakete; self.vorVerloren = verloren; self.vorDekodiert = diag.dekodiert; self.vorDekodierZeit = dekodierZeit
                if let jitter { self.netz.jitterMs = jitter }
                if fps > 0 { self.netz.fps = fps }
                let mime = diag.codec.split(separator: " ").first.map { String($0).replacingOccurrences(of: "video/", with: "") } ?? ""
                if !mime.isEmpty && mime != "?" { self.netz.codec = mime == "H264" ? "H.264" : (mime == "H265" ? "HEVC" : mime) }
                if let a = NetzArt.ausWebRTC(netzArt) { self.netz.netzArt = a }
                self.waechterPruefen()
            }
        }
    }

    func trenne() {
        verbindungsNr += 1
        iceKulanz?.cancel(); iceKulanz = nil
        waechter?.invalidate(); waechter = nil
        zweiterTakt?.invalidate(); zweiterTakt = nil
        rumbleFolge = rumbleFolge.map { $0 &+ 1 }
        controller2?.stoppe(); controller2 = nil
        padSperre.lock(); pad2Aktiv = false; pad2 = PRController(); padSperre.unlock()
        eingabeTakt?.cancel(); eingabeTakt = nil
        keepalive?.invalidate(); keepalive = nil
        videoSpur?.remove(self); videoSpur = nil
        tonSender?.sender.track = nil; tonSender = nil; mikroSpur = nil; mikrofonAn = false
        tongeraet?.mikrofon = false
        if tonAktiv { tonAktiv = false; tonStart?(nil) }
        for c in kanaele.values { c.delegate = nil; c.close() }
        kanaele = [:]
        warteschlange = [:]
        pc?.close(); pc = nil
        controller?.stoppe(); controller = nil
        if let pfad = sitzungPfad, gsToken != nil {
            Self.letzteAbmeldung = CACurrentMediaTime()
            let b = basis, k = kopfGS
            Task { await self.sitzungLoeschen(b + "/" + pfad, kopf: k) }
        }
        sitzungPfad = nil
        let war = verbunden
        verbunden = false; verbindet = false
        phase = .bereit(war ? "Disconnected" : nil)
        if war { DispatchQueue.main.async { self.verbundenGeaendert?(false) } }
        setzeStatus("Disconnected")
    }

    // MARK: RTCPeerConnectionDelegate

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {
        if let v = stream.videoTracks.first { DispatchQueue.main.async { if peerConnection === self.pc { self.nimmVideo(v) } } }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        DispatchQueue.main.async {
            // Zustände einer alten PeerConnection ignorieren
            guard peerConnection === self.pc else { return }
            protokoll("Xbox: ICE \(newState.rawValue)")
            self.iceZustand = newState
            switch newState {
            case .failed:
                self.iceKulanz?.cancel(); self.iceKulanz = nil
                self.abbruch(self.verbunden ? "Connection to the Xbox lost" : "Can’t connect to the Xbox (network/router)")
            case .closed:
                self.iceKulanz?.cancel(); self.iceKulanz = nil
                if self.verbunden { self.abbruch("Connection to the Xbox lost") }
            case .disconnected:
                // meist nur ein kurzer Aussetzer: 7 s Kulanz, erst danach abbrechen
                guard self.verbunden, self.iceKulanz == nil else { return }
                self.setzeStatus("Reconnecting …")
                let nr = self.verbindungsNr
                let w = DispatchWorkItem { [weak self] in
                    guard let self, self.verbindungsNr == nr else { return }
                    self.iceKulanz = nil
                    if self.iceZustand == .disconnected { self.abbruch("Connection to the Xbox lost") }
                }
                self.iceKulanz = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 7, execute: w)
            case .connected, .completed:
                if self.iceKulanz != nil {
                    self.iceKulanz?.cancel(); self.iceKulanz = nil
                    protokoll("Xbox: Verbindung wieder da")
                    self.setzeStatus("Connected to \(self.gewaehlteKonsole?.name ?? "Xbox")")
                    self.keyframeAnfordern(grund: "nach Aussetzer")
                }
            default: break
            }
        }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        DispatchQueue.main.async { if peerConnection === self.pc { self.lokaleKandidaten.append(candidate) } }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {
        if let v = rtpReceiver.track as? RTCVideoTrack { DispatchQueue.main.async { if peerConnection === self.pc { self.nimmVideo(v) } } }
    }

    private func nimmVideo(_ v: RTCVideoTrack) {
        guard videoSpur !== v else { return }
        protokoll("Xbox: Video-Spur empfangen (\(v.trackId))")
        videoSpur?.remove(self)
        videoSpur = v
        v.add(self)
    }

    // MARK: Bild (RTCVideoRenderer)

    func setSize(_ size: CGSize) {}
    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }
        let pb: CVPixelBuffer
        let cv = frame.buffer as? RTCCVPixelBuffer
        if !zwangUmwandeln, let cv, !cv.requiresCropping(), MetalBild.gezeichneteFormate.contains(CVPixelBufferGetPixelFormatType(cv.pixelBuffer)),
           CVPixelBufferGetIOSurface(cv.pixelBuffer) != nil {
            pb = cv.pixelBuffer
        } else {
            // Rückfall: Software-Decoder (I420), beschnittener oder nicht zeichenbarer Puffer → eigenes 420v-Bild
            if !umwandlungGemeldet {
                umwandlungGemeldet = true
                let art = cv.map { "CVPixelBuffer '\(Self.vierZeichen(CVPixelBufferGetPixelFormatType($0.pixelBuffer)))'" + ($0.requiresCropping() ? " beschnitten" : "") + (CVPixelBufferGetIOSurface($0.pixelBuffer) == nil ? " ohne IOSurface" : "") } ?? String(describing: type(of: frame.buffer))
                protokoll("Xbox: Bild kommt als \(art) (\(frame.width)×\(frame.height)) – wird in 420v umgewandelt")
            }
            guard let neu = umwandeln(frame.buffer.toI420()) else {
                umwandlungFehler += 1
                if umwandlungFehler == 1 || umwandlungFehler % 600 == 0 { protokoll("Xbox: Bild-Umwandlung fehlgeschlagen (\(umwandlungFehler)×)") }
                return
            }
            pb = neu
        }
        bilder += 1
        Self.letztesBild = CACurrentMediaTime()
        if !erstesBildGemeldet {
            erstesBildGemeldet = true
            protokoll("Xbox: erstes Bild \(CVPixelBufferGetWidth(pb))×\(CVPixelBufferGetHeight(pb)), Format '\(Self.vierZeichen(CVPixelBufferGetPixelFormatType(pb)))'" + (cv != nil && pb === cv!.pixelBuffer ? " (direkt vom Decoder)" : " (umgewandelt)"))
        }
        let voll = CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        if letzterBereich != voll {
            letzterBereich = voll
            let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
            DispatchQueue.main.async { self.formatNeu?(voll, w, h) }
        }
        if ausgabeFormat == nil || !CMVideoFormatDescriptionMatchesImageBuffer(ausgabeFormat!, imageBuffer: pb) {
            var f: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb, formatDescriptionOut: &f)
            ausgabeFormat = f
        }
        guard let fmt = ausgabeFormat else { return }
        var zeit = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60), presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        if CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb, formatDescription: fmt, sampleTiming: &zeit, sampleBufferOut: &sb) == noErr, let sb {
            bildSenke?(sb)
        }
    }

    static func vierZeichen(_ px: OSType) -> String {
        String((0..<4).map { i -> Character in let b = UInt8((px >> (24 - 8 * UInt32(i))) & 0xff); return b >= 32 && b < 127 ? Character(UnicodeScalar(b)) : "?" })
    }

    /// I420 (Y, U, V getrennt) → 420v (Y + UV verschachtelt), IOSurface/Metal-fähig aus eigenem Pool (Decoder-Faden)
    private func umwandeln(_ q: RTCI420BufferProtocol) -> CVPixelBuffer? {
        let w = Int(q.width), h = Int(q.height)
        guard w > 0, h > 0 else { return nil }
        if umwandelPool == nil || umwandelGroesse != (w, h) {
            let attr: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                       kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
                                       kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](), kCVPixelBufferMetalCompatibilityKey as String: true]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey as String: 6] as CFDictionary, attr as CFDictionary, &pool)
            umwandelPool = pool; umwandelGroesse = (w, h)
        }
        guard let pool = umwandelPool else { return nil }
        var aus: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &aus) == kCVReturnSuccess, let aus else { return nil }
        CVPixelBufferLockBaseAddress(aus, [])
        defer { CVPixelBufferUnlockBaseAddress(aus, []) }
        guard let yZiel = CVPixelBufferGetBaseAddressOfPlane(aus, 0)?.assumingMemoryBound(to: UInt8.self),
              let uvZiel = CVPixelBufferGetBaseAddressOfPlane(aus, 1)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let yS = CVPixelBufferGetBytesPerRowOfPlane(aus, 0), uvS = CVPixelBufferGetBytesPerRowOfPlane(aus, 1)
        let sy = Int(q.strideY), su = Int(q.strideU), sv = Int(q.strideV)
        for z in 0..<h { memcpy(yZiel + z * yS, q.dataY + z * sy, w) }
        let cw = min(Int(q.chromaWidth), (w + 1) / 2), ch = min(Int(q.chromaHeight), (h + 1) / 2)
        for z in 0..<ch {
            let u = q.dataU + z * su, v = q.dataV + z * sv, d = uvZiel + z * uvS
            for x in 0..<cw { d[2 * x] = u[x]; d[2 * x + 1] = v[x] }
        }
        return aus
    }

    // MARK: Datenkanäle

    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        guard dataChannel.readyState == .open else { return }
        DispatchQueue.main.async {
            guard self.kanaele[dataChannel.label] === dataChannel else { return }
            if let liste = self.warteschlange.removeValue(forKey: dataChannel.label), !liste.isEmpty {
                for d in liste { dataChannel.sendData(RTCDataBuffer(data: d, isBinary: true)) }
                self.nachgeschickt += liste.count
                protokoll("Xbox: \(liste.count) Nachricht(en) für „\(dataChannel.label)“ nachgeschickt (Kanal ging später auf)")
            }
            if dataChannel.label == "input" { self.padSperre.lock(); self.eingabeFrei = true; self.padSperre.unlock() }
            if dataChannel.label == "message" {
                self.sendeJSON("message", ["type": "Handshake", "version": "messageV1", "id": "f9c5f412-0e69-4ede-8e62-92c7f5358c56", "cv": ""])
            }
        }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let label = dataChannel.label
        let d = buffer.data
        if label == "input" {
            if let erst = d.first, erst == 128, d.count >= 13 { rumble(d, kanal: dataChannel) }
            return
        }
        guard let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return }
        DispatchQueue.main.async { if self.kanaele[label] === dataChannel { self.nachricht(label, j) } }
    }

    private func sendeJSON(_ kanal: String, _ objekt: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: objekt) else { return }
        sendeOderMerke(kanal, d)
    }

    /// offen → senden; noch im Aufbau → merken und beim Öffnen nachschicken (nur Hauptfaden)
    private func sendeOderMerke(_ kanal: String, _ d: Data) {
        guard let c = kanaele[kanal] else { return }
        if c.readyState == .open, warteschlange[kanal]?.isEmpty ?? true { c.sendData(RTCDataBuffer(data: d, isBinary: true)) }
        else if c.readyState == .connecting || c.readyState == .open { warteschlange[kanal, default: []].append(d) }
    }

    private func nachricht(_ kanal: String, _ j: [String: Any]) {
        eingangZahl += 1
        if eingangZahl <= 80 {
            let t0 = j["type"] as? String ?? (j["message"] as? String ?? "?")
            let inh = (j["content"] as? String).map { String($0.prefix(240)) } ?? ""
            protokoll("Xbox \(kanal) ← \(t0) \(j["target"] as? String ?? "-") cv=\(j["cv"] as? String ?? "") \(inh)")
        }
        guard kanal == "message" else { return }
        let typ = j["type"] as? String ?? ""
        if typ == "HandshakeAck" {
            hsZeit = CACurrentMediaTime()
            let kanalListe = ["input", "chat", "control", "message"].map { name -> String in
                guard let k = kanaele[name] else { return name + "=fehlt" }
                switch k.readyState { case .open: return name + "=open"; case .connecting: return name + "=connecting"; default: return name + "=closed" }
            }.joined(separator: " ")
            protokoll("Xbox: Kanäle bei HandshakeAck: \(kanalListe)")
            sendeJSON("control", ["message": "authorizationRequest", "accessKey": "4BDB3609-C1F1-4195-9B37-FEFF45DA8B8E"])
            sendeJSON("control", ["message": "gamepadChanged", "gamepadIndex": 0, "wasAdded": false])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.verbunden || self.verbindet else { return }
                self.sendeJSON("control", ["message": "gamepadChanged", "gamepadIndex": 0, "wasAdded": true])
            }
            starteEingabe()
            let breite = sitzungHD ? 1920 : 1280, hoehe = sitzungHD ? 1080 : 720
            let nachrichten: [(String, Any)] = [
                ("/streaming/systemUi/configuration", ["version": [0, 2, 0], "systemUis": [10, 19, 31, 27, 32, -44, 40, 41, -43]]),
                ("/streaming/properties/clientappinstallidchanged", ["clientAppInstallId": UUID().uuidString.lowercased()]),   // 2.12.: je Verbindung neu (wie xstreaming-player)
                ("/streaming/characteristics/orientationchanged", ["orientation": 0]),
                ("/streaming/characteristics/touchinputenabledchanged", ["touchInputEnabled": false]),
                ("/streaming/characteristics/clientdevicecapabilities", [String: Any]()),
                ("/streaming/characteristics/dimensionschanged", ["horizontal": breite, "vertical": hoehe, "preferredWidth": breite, "preferredHeight": hoehe,
                                                                  "safeAreaLeft": 0, "safeAreaTop": 0, "safeAreaRight": breite, "safeAreaBottom": hoehe, "supportsCustomResolution": true]),
            ]
            for (ziel, inhalt) in nachrichten {
                let text = (try? JSONSerialization.data(withJSONObject: inhalt)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                sendeJSON("message", ["type": "Message", "content": text, "id": UUID().uuidString.lowercased(), "target": ziel, "cv": ""])
            }
            keyframeAnfordern(grund: nil)
            videoDiagZeit = 0; videoDiagZeilen = 0; dekodiertSeitStart = 0; erstesBildGemeldet = false; umwandlungGemeldet = false; umwandlungFehler = 0
            verbunden = true; verbindet = false
            starteWaechter()
            zweitenPruefen()
            phase = .bild
            setzeStatus("Connected to \(gewaehlteKonsole?.name ?? "Xbox")")
            protokoll("Xbox: verbunden (\(sitzungHD ? "1080p" : "720p")" + (bitrateMbit > 0 ? ", höchstens \(bitrateMbit) Mbit/s)" : ")"))
            meldung?("Xbox connected" + (controller?.name.map { " · Controller: \($0)" } ?? " · no controller on Mac"))
            verbundenGeaendert?(true)
            return
        }
        if typ == "Message" || typ == "TransactionStart" {
            let ziel = j["target"] as? String ?? ""
            let id = j["id"] as? String ?? ""
            if ziel.hasSuffix("serverInitiatedDisconnect") {
                sendeJSON("message", ["type": "TransactionComplete", "content": "\"\"", "id": id, "cv": ""])
                abbruch("The Xbox ended the connection")
            } else if ziel.hasSuffix("ShowMessageDialog") {
                sendeJSON("message", ["type": "TransactionComplete", "content": #"{"Result":0}"#, "id": id, "cv": ""])
                txZahl += 1; letzteTx = "dialog"
            } else if typ == "TransactionStart" {
                // 2.12. (wie xstreaming-player _sendUnhandled): jede andere Rückfrage beantworten, statt sie offen zu lassen
                var cv = (j["cv"] as? String ?? "").split(separator: ".").map(String.init)
                if let l = cv.last, let n = Int(l) { cv[cv.count - 1] = String(n + 1) }
                sendeJSON("message", ["type": "Unhandled", "id": id, "target": ziel, "cv": cv.joined(separator: ".")])
                txZahl += 1; letzteTx = ziel.split(separator: "/").last.map(String.init) ?? ziel
                protokoll("Xbox message: Rückfrage „\(ziel)“ mit Unhandled beantwortet")
            }
        }
    }

    // MARK: Eingabe (Controller am Mac → Xbox-Gamepad, alle 16 ms; zweiter Controller = Gamepad-Index 1)

    private func starteEingabe() {
        let c = FernController()
        c.zustand = { [weak self] z in guard let self else { return }; self.padSperre.lock(); self.pad = z; self.padSperre.unlock() }
        controller = c
        startZeit = CACurrentMediaTime()
        sequenz = 0
        // ClientMetadata: 15 Bytes (Typ 8, Sequenz 0, Zeit, maxTouchpoints 1)
        var meta = kopf(typ: 8, sequenz: 0)
        meta.append(0)   // 2.12.: maxTouchPoints 0 wie xstreaming-player (passt zu touchInputEnabled false)
        padSperre.lock(); eingabeFrei = false; padSperre.unlock()
        sendeOderMerke("input", meta)
        if kanaele["input"]?.readyState == .open, warteschlange["input"]?.isEmpty ?? true { padSperre.lock(); eingabeFrei = true; padSperre.unlock() }
        let t = DispatchSource.makeTimerSource(queue: eingabeSchlange)
        t.schedule(deadline: .now() + .milliseconds(16), repeating: .milliseconds(16), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.sendePad() }
        t.resume()
        eingabeTakt = t
        zweiterTakt?.invalidate()
        zweiterTakt = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.zweitenPruefen() }
    }

    /// zweiten Controller an- bzw. abmelden (Hauptfaden, jede Sekunde und bei Änderung der Einstellung)
    private func zweitenPruefen() {
        guard verbunden, kanaele["control"] != nil else { return }
        if let c2 = controller2, !zweiterController || !c2.hatController {
            c2.stoppe(); controller2 = nil
            padSperre.lock(); pad2Aktiv = false; pad2 = PRController(); padSperre.unlock()
            sendeJSON("control", ["message": "gamepadChanged", "gamepadIndex": 1, "wasAdded": false])
            protokoll("Xbox: zweiter Controller abgemeldet")
        }
        guard zweiterController, controller2 == nil, controller?.hatController == true,
              let frei = GCController.controllers().first(where: { $0.extendedGamepad != nil && !FernController.istBelegt($0) }) else { return }
        let c2 = FernController(fest: frei)
        guard c2.hatController else { c2.stoppe(); return }
        c2.zustand = { [weak self] z in guard let self else { return }; self.padSperre.lock(); self.pad2 = z; self.padSperre.unlock() }
        controller2 = c2
        padSperre.lock(); pad2Aktiv = true; padSperre.unlock()
        sendeJSON("control", ["message": "gamepadChanged", "gamepadIndex": 1, "wasAdded": true])
        protokoll("Xbox: zweiter Controller (\(c2.name ?? "?")) als Spieler 2")
        meldung?("Second controller: \(c2.name ?? "Controller") · player 2")
    }

    private func kopf(typ: UInt16, sequenz: UInt32) -> Data {
        var d = Data()
        var t = typ.littleEndian, s = sequenz.littleEndian
        var z = ((CACurrentMediaTime() - startZeit) * 1000).bitPattern.littleEndian
        withUnsafeBytes(of: &t) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: &s) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: &z) { d.append(contentsOf: $0) }
        return d
    }

    private func sendePad() {
        padSperre.lock(); let p = pad, p2 = pad2, zwei = pad2Aktiv; padSperre.unlock()
        sequenz &+= 1
        var d = kopf(typ: 2, sequenz: sequenz)
        d.append(zwei ? 2 : 1)           // Anzahl Gamepads
        func u16(_ v: UInt16) { var l = v.littleEndian; withUnsafeBytes(of: &l) { d.append(contentsOf: $0) } }
        func i16(_ v: Int16) { var l = v.littleEndian; withUnsafeBytes(of: &l) { d.append(contentsOf: $0) } }
        func u32(_ v: UInt32) { var l = v.littleEndian; withUnsafeBytes(of: &l) { d.append(contentsOf: $0) } }
        func rahmen(_ index: UInt8, _ p: PRController) {
            d.append(index)
            // PlayStation-Bits (wie im Fernspiel) → Xbox-Bits
            let k = p.knoepfe
            var x: UInt16 = 0
            func setze(_ ps: Int32, _ xb: UInt16) { if k & UInt32(ps) != 0 { x |= xb } }
            setze(Int32(PR_KNOPF_PS), 0x0002); setze(Int32(PR_KNOPF_OPTIONS), 0x0004); setze(Int32(PR_KNOPF_SHARE), 0x0008)
            setze(Int32(PR_KNOPF_KREUZ), 0x0010); setze(Int32(PR_KNOPF_KREIS), 0x0020); setze(Int32(PR_KNOPF_QUADRAT), 0x0040); setze(Int32(PR_KNOPF_DREIECK), 0x0080)
            setze(Int32(PR_KNOPF_HOCH), 0x0100); setze(Int32(PR_KNOPF_RUNTER), 0x0200); setze(Int32(PR_KNOPF_LINKS), 0x0400); setze(Int32(PR_KNOPF_RECHTS), 0x0800)
            setze(Int32(PR_KNOPF_L1), 0x1000); setze(Int32(PR_KNOPF_R1), 0x2000); setze(Int32(PR_KNOPF_L3), 0x4000); setze(Int32(PR_KNOPF_R3), 0x8000)
            if k & UInt32(PR_KNOPF_TOUCHPAD) != 0 { x |= 0x0008 }   // Touchpad-Klick = Ansicht
            u16(x)
            // Achsen: Fernspiel-Y ist „nach unten positiv“ → Xbox will „hoch positiv“
            func neg(_ v: Int16) -> Int16 { v == Int16.min ? Int16.max : -v }
            i16(p.lx == Int16.min ? -32767 : p.lx); i16(neg(p.ly)); i16(p.rx == Int16.min ? -32767 : p.rx); i16(neg(p.ry))
            u16(UInt16(p.l2) * 257); u16(UInt16(p.r2) * 257)
            u32(0); u32(0)               // Physicality wie die ausgelieferte Greenlight-App
        }
        rahmen(0, p)
        if zwei { rahmen(1, p2) }
        sendeEingabe(d)
    }

    private func sendeEingabe(_ d: Data) {
        padSperre.lock(); let frei = eingabeFrei; padSperre.unlock()
        guard frei, let c = kanaele["input"], c.readyState == .open else { return }
        c.sendData(RTCDataBuffer(data: d, isBinary: true))
    }

    /// Vibration (reportType 128): Griff-Motoren, Trigger-Motoren, Dauer, Pause, Wiederholungen, Gamepad-Index
    private func rumble(_ d: Data, kanal: RTCDataChannel) {
        let b = [UInt8](d)
        let index = Int(b[3])
        let links = Int(b[4]), rechts = Int(b[5]), lt = Int(b[6]), rt = Int(b[7])
        let dauer = Int(UInt16(b[8]) | UInt16(b[9]) << 8)
        let pause = Int(UInt16(b[10]) | UInt16(b[11]) << 8)
        let wiederholen = Int(b[12])
        func p(_ v: Int) -> Int { min(255, v * 255 / 100) }
        DispatchQueue.main.async {
            guard self.kanaele["input"] === kanal, index <= 1 else { return }
            let i = index
            self.rumbleFolge[i] &+= 1
            let folge = self.rumbleFolge[i]
            self.spieleRumble(i, folge: folge, p(links), p(rechts), p(lt), p(rt), dauer: max(30, dauer), pause: pause, rest: wiederholen)
        }
    }

    private func spieleRumble(_ i: Int, folge: Int, _ l: Int, _ r: Int, _ lt: Int, _ rt: Int, dauer: Int, pause: Int, rest: Int) {
        guard rumbleFolge[i] == folge else { return }
        let c = i == 0 ? controller : controller2
        c?.rumble(l, r)
        c?.triggerRumble(triggerVibration ? lt : 0, triggerVibration ? rt : 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(dauer)) { [weak self] in
            guard let self, self.rumbleFolge[i] == folge else { return }
            let c = i == 0 ? self.controller : self.controller2
            c?.rumble(0, 0); c?.triggerRumble(0, 0)
            // Wiederholung nach der Pause (höchstens 20, damit ein kaputtes Paket nicht ewig brummt)
            guard rest > 0, l + r + lt + rt > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(max(0, pause))) { [weak self] in
                self?.spieleRumble(i, folge: folge, l, r, lt, rt, dauer: dauer, pause: pause, rest: min(rest, 20) - 1)
            }
        }
    }

    // MARK: Bild-Diagnose (1.12.): Empfang → Decoder → Bild, mit Codec-Rückfall

    /// Hauptfaden, nach jeder Messung: 3 s nach dem Verbinden einmal, danach alle 5 s, solange kein Bild gezeigt wird
    /// (höchstens 40 Zeilen je Verbindung). Kommen Pakete, aber dekodiert der Decoder 10 s lang nichts → neu verbinden
    /// mit der nächsten Codec-Stufe (nur Baseline, dann freie Wahl).
    private func videoDiagnose() {
        guard verbunden else { return }
        let jetzt = CACurrentMediaTime(), d = videoDiag
        let seit = hsZeit > 0 ? jetzt - hsZeit : 0
        let ohneBild = bilder == 0 || (waechterStandSeit.map { jetzt - $0 >= 2 } ?? false)
        if videoDiagZeilen < 40, (videoDiagZeilen == 0 && seit >= 3) || (ohneBild && jetzt - videoDiagZeit >= 5) {
            videoDiagZeit = jetzt; videoDiagZeilen += 1
            protokoll("Xbox-Video: Codec \(d.codec), Decoder \(d.decoder), Pakete \(d.pakete), Bilder empfangen \(d.empfangen), dekodiert \(d.dekodiert) (Keyframes \(d.keyframes)), \(d.breite)×\(d.hoehe), gezeigt \(bilder)\(umwandlungFehler > 0 ? ", Umwandlung fehlgeschlagen \(umwandlungFehler)" : ""), PLI \(d.pli) FIR \(d.fir) NACK \(d.nack), Codec-Stufe \(codecStufe)")
        }
        if d.dekodiert > 0 { dekodiertSeitStart = d.dekodiert }
        let lastok = Self.letztesBild > 0 ? "\(Int(jetzt - Self.letztesBild))s" : "–"
        diagZeile = "\(Self.bauKennung) · run \(Self.versuche)\(rueckfallVerbindung || keinVideoNeuversuch ? " retry" : "") · hs \(hsZeit > 0 ? "\(Int(seit))s" : "–") · packets \(d.pakete) · decoded \(d.dekodiert) · shown \(bilder) · \(d.decoder) · tr \(trKB)kB · au \(auPakete) · in \(inZahl) · \(paarText) · sdp \(sdpKurz)\(sdpFehler ? " ERR" : "") · old \(alteBeendet)/\(aktivStatus)/\(aktivAnzahl) · ch \(kanaele.values.filter { $0.readyState == .open }.count)/\(kanaele.count)\(kanaele.filter { $0.value.readyState != .open }.keys.sorted().map { " -" + $0 }.joined()) · late \(nachgeschickt) · rx \(eingangZahl) tx \(txZahl) \(letzteTx) · lastok \(lastok)"
        // 2.12.: sichtbare Diagnose, solange kein Bild kommt (Foto davon reicht zur Fehlersuche ohne Log)
        if ohneBild, seit >= 5, jetzt - letzteBildMeldung >= 5 {
            letzteBildMeldung = jetzt
            meldung?("No picture · packets \(d.pakete) · decoded \(d.dekodiert) · shown \(bilder) · \(d.codec) \(d.decoder) · step \(codecStufe)\(zwangUmwandeln ? " · convert" : "")")
        }
        // 2.12.: Bilder werden dekodiert, aber keins wird gezeigt → selbst umwandeln
        if !zwangUmwandeln, seit >= 6, d.dekodiert > 30, bilder == 0 {
            zwangUmwandeln = true
            protokoll("Xbox-Video: \(d.dekodiert) Bilder dekodiert, aber keins gezeigt – wandle ab jetzt jedes Bild selbst um")
        }
        // 2.12.: es kommen (fast) keine Videodaten – Videoformat frei wählen lassen und neu verbinden
        if !keinVideoNeuversuch, seit >= 20, d.pakete == 0, bilder == 0 {
            keinVideoNeuversuch = true
            protokoll("Xbox-Video: nach \(Int(seit)) s kein einziges Video-Paket – verbinde einmal neu (H.264 bleibt)")
            meldung?("No video from the Xbox – reconnecting")
            trenne()
            rueckfallVerbindung = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, !self.beendet, !self.verbunden else { return }
                self.verbinde()
            }
            return
        }
        // 2.12. (Online-Abgleich: bekannter Xbox-Fehler): auch nach dem Neuversuch kein Video → Konsole/Fernseher
        if keinVideoNeuversuch, seit >= 20, d.pakete == 0, bilder == 0, jetzt - keinVideoHinweis >= 20 {
            keinVideoHinweis = jetzt
            protokoll("Xbox-Video: auch nach dem Neuversuch kein Video – Hinweis Fernseher/Konsole")
            meldung?("No video from the Xbox – turn on the TV at the Xbox, or restart the console")
        }
        // Decoder liefert nichts, obwohl Daten kommen → nächste Codec-Stufe (neu verbinden)
        if codecStufe < 1, seit >= 10, d.pakete > 300, d.dekodiert == 0, bilder == 0, dekodiertSeitStart == 0 {
            codecStufe += 1
            protokoll("Xbox-Video: Decoder (\(d.decoder), \(d.codec)) liefert nach \(Int(seit)) s kein Bild bei \(d.pakete) Paketen – verbinde neu mit Codec-Stufe \(codecStufe) (\(codecStufe == 1 ? "nur H.264 Baseline" : "WebRTC wählt frei"))")
            meldung?("No picture from the Xbox – reconnecting with a different video format")
            trenne()
            rueckfallVerbindung = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, !self.beendet, !self.verbunden else { return }
                self.verbinde()
            }
        }
    }

    // MARK: Bild-Wächter (Keyframe bei Paketverlust oder Standbild)

    private func keyframeAnfordern(grund: String?) {
        letzteKeyframeAnfrage = CACurrentMediaTime()
        sendeJSON("control", ["message": "videoKeyframeRequested", "ifrRequested": true])
        if let grund { protokoll("Xbox: Keyframe angefordert (\(grund))") }
    }

    private func starteWaechter() {
        waechter?.invalidate()
        waechterVerloren = 0; waechterVerworfen = 0; waechterBilder = bilder; waechterStandSeit = nil
        waechter = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.netzMessen() }
    }

    /// nach jeder Messung (Hauptfaden): neue Verluste → Keyframe; Bild steht > 1,5 s → Keyframe (höchstens alle 2 s)
    private func waechterPruefen() {
        guard verbunden else { return }
        let jetzt = CACurrentMediaTime()
        let neuVerloren = netz.verloren - waechterVerloren, neuVerworfen = netz.verworfen - waechterVerworfen
        let erst = waechterVerloren == 0 && waechterVerworfen == 0
        waechterVerloren = netz.verloren; waechterVerworfen = netz.verworfen
        var grund: String?
        if !erst && (neuVerloren >= 3 || neuVerworfen >= 3) { grund = "\(neuVerloren) Pakete verloren, \(neuVerworfen) Bilder verworfen" }
        if bilder == waechterBilder {
            if waechterStandSeit == nil { waechterStandSeit = jetzt }
            if let s = waechterStandSeit, jetzt - s >= 1.5 { grund = grund ?? "Standbild" }
        } else { waechterStandSeit = nil }
        waechterBilder = bilder
        if let grund, jetzt - letzteKeyframeAnfrage >= 2 { keyframeAnfordern(grund: grund) }
    }
}

// MARK: Prüfstand (Bypass --xbox-tontest) – ohne Netz, ohne Oberfläche, ohne Lautsprecher/Mikrofon
// 1) Fabrik mit eigenem Tongerät + zwei PeerConnections im selben Prozess (Angebot/Antwort lokal getauscht,
//    ICE-Richtlinie „none“ → keine Kandidaten, kein Paket verlässt den Prozess). Prüft, dass WebRTC das Gerät
//    einrichtet, die Wiedergabe startet und getPlayoutData im 5-ms-Takt liefert; danach Stopp beim Schließen.
// 2) Tonweg-Ring + AusgabeLeser mit simulierter Uhr: Tongerät schreibt 240 Frames alle 5 ms (mit Zittern),
//    Ausgabe holt 512 Frames mit 50 ppm abweichender Uhr – misst Vorlauf (= zusätzliche Verzögerung) und Aussetzer.
func xboxTonTestLaufen() {
    setvbuf(stdout, nil, _IOLBF, 0)
    XboxTongeraet.test = true
    var ok = true
    func pruefe(_ b: Bool, _ t: String) { print((b ? "OK    " : "FEHLER ") + t); if !b { ok = false } }
    func warte(_ s: Double, bis: () -> Bool = { false }) {
        let ende = Date().addingTimeInterval(s)
        while Date() < ende && !bis() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }
    let frames = Atomic<Int>(0), aufMain = Atomic<Int>(0), kanaeleFalsch = Atomic<Int>(0)
    let senke: (UnsafePointer<Int16>, Int, Int) -> Void = { _, n, k in
        frames.add(n, ordering: .relaxed)
        if Thread.isMainThread { aufMain.add(1, ordering: .relaxed) }
        if k != 2 || n != XboxTongeraet.block { kanaeleFalsch.add(1, ordering: .relaxed) }
    }
    RTCInitializeSSL()
    let gA = XboxTongeraet(senke: senke)
    let gB = XboxTongeraet(senke: { _, _, _ in })
    var startMeldung = false
    gA.wiedergabe = { an in if an { startMeldung = true } }
    let fA = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory(), audioDevice: gA)
    let fB = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory(), audioDevice: gB)
    let konf = RTCConfiguration()
    konf.iceServers = []
    konf.iceTransportPolicy = .none
    konf.sdpSemantics = .unifiedPlan
    let leer = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    final class Still: NSObject, RTCPeerConnectionDelegate {
        func peerConnection(_ p: RTCPeerConnection, didChange s: RTCSignalingState) {}
        func peerConnection(_ p: RTCPeerConnection, didAdd s: RTCMediaStream) {}
        func peerConnection(_ p: RTCPeerConnection, didRemove s: RTCMediaStream) {}
        func peerConnectionShouldNegotiate(_ p: RTCPeerConnection) {}
        func peerConnection(_ p: RTCPeerConnection, didChange s: RTCIceConnectionState) {}
        func peerConnection(_ p: RTCPeerConnection, didChange s: RTCIceGatheringState) {}
        func peerConnection(_ p: RTCPeerConnection, didGenerate c: RTCIceCandidate) { print("WARNUNG ICE-Kandidat erzeugt: \(c.sdp)") }
        func peerConnection(_ p: RTCPeerConnection, didRemove c: [RTCIceCandidate]) {}
        func peerConnection(_ p: RTCPeerConnection, didOpen d: RTCDataChannel) {}
    }
    let still = Still()
    guard let a = fA.peerConnection(with: konf, constraints: leer, delegate: still),
          let b = fB.peerConnection(with: konf, constraints: leer, delegate: still) else { print("FEHLER PeerConnection"); exit(1) }
    // WebRTC richtet das Tongerät erst mit der ersten PeerConnection ein (und startet die Wiedergabe gleich mit)
    warte(1.0, bis: { gA.aufrufe.contains("initialize") })
    pruefe(gA.aufrufe.contains("initialize"), "WebRTC ruft initializeWithDelegate: (Aufrufe: \(gA.aufrufe))")
    // A = Bypass (wie xbox.swift: Ton sendrecv), B = „Xbox“ mit eigener Tonspur
    let ti = RTCRtpTransceiverInit(); ti.direction = .sendRecv
    _ = a.addTransceiver(of: .audio, init: ti)
    let spur = fB.audioTrack(with: fB.audioSource(with: leer), trackId: "xbox-ton")
    _ = b.add(spur, streamIds: ["s"])
    func sdp(_ f: (@escaping (RTCSessionDescription?, Error?) -> Void) -> Void) -> RTCSessionDescription? {
        var r: RTCSessionDescription?; var fertig = false
        f { d, e in if let e { print("SDP-Fehler: \(e)") }; r = d; fertig = true }
        warte(5, bis: { fertig }); return r
    }
    func setze(_ f: (@escaping (Error?) -> Void) -> Void) {
        var fertig = false
        f { e in if let e { print("SDP setzen: \(e)") }; fertig = true }
        warte(5, bis: { fertig })
    }
    guard let angebot = sdp({ a.offer(for: leer, completionHandler: $0) }) else { print("FEHLER Angebot"); exit(1) }
    setze { a.setLocalDescription(angebot, completionHandler: $0) }
    setze { b.setRemoteDescription(angebot, completionHandler: $0) }
    guard let antwort = sdp({ b.answer(for: leer, completionHandler: $0) }) else { print("FEHLER Antwort"); exit(1) }
    setze { b.setLocalDescription(antwort, completionHandler: $0) }
    setze { a.setRemoteDescription(antwort, completionHandler: $0) }
    print("Angebot/Antwort getauscht – Ton-Zeile: " + (antwort.sdp.components(separatedBy: "\r\n").first { $0.hasPrefix("m=audio") } ?? "?"))
    warte(1.5, bis: { gA.aufrufe.contains("startPlayout") })
    pruefe(gA.aufrufe.contains("initializePlayout"), "WebRTC ruft initializePlayout")
    pruefe(gA.aufrufe.contains("startPlayout"), "WebRTC ruft startPlayout")
    let t0 = CACurrentMediaTime(), a0 = gA.abrufe.load(ordering: .relaxed), f0 = frames.load(ordering: .relaxed)
    warte(2.0)
    let dt = CACurrentMediaTime() - t0
    let hz = Double(gA.abrufe.load(ordering: .relaxed) - a0) / dt
    let fps = Double(frames.load(ordering: .relaxed) - f0) / dt
    pruefe(abs(hz - 200) < 10, String(format: "getPlayoutData im Takt: %.1f Abrufe/s (Soll 200), %.0f Frames/s (Soll 48000)", hz, fps))
    pruefe(gA.fehlAbrufe.load(ordering: .relaxed) == 0, "getPlayoutData ohne Fehlercode (\(gA.fehlAbrufe.load(ordering: .relaxed)) Fehler)")
    pruefe(aufMain.load(ordering: .relaxed) == 0 && kanaeleFalsch.load(ordering: .relaxed) == 0, "Senke nur auf dem Ton-Faden, immer 240 Frames Stereo")
    pruefe(startMeldung, "Start an Bypass gemeldet (Hauptfaden) → main.swift stellt den Tonweg auf xbox:48000")
    print("Hinweis: ohne Pakete liefert NetEq Stille (Spitze \(gA.spitze.load(ordering: .relaxed))) – Ton selbst nur mit echter Xbox prüfbar")
    print("Aufrufe Bypass-Gerät: \(gA.aufrufe)")
    print("Aufrufe Gegenstelle: \(gB.aufrufe)")
    a.close(); b.close()
    warte(1.0, bis: { gA.aufrufe.contains("stopPlayout") })
    pruefe(gA.aufrufe.contains("stopPlayout"), "WebRTC ruft stopPlayout beim Schließen")
    let a1 = gA.abrufe.load(ordering: .relaxed); warte(0.2)
    pruefe(gA.abrufe.load(ordering: .relaxed) == a1, "Wiedergabe-Faden steht danach")

    // 2) Ring + AusgabeLeser, simulierte Zeit (wie Tonweg mit xbox:48000: Reserve 8 ms, Eingangspuffer 240)
    for (name, abruf, ppm, zittern) in [("interne Lautsprecher (512er Abruf)", 512, 50.0, 0.0015), ("USB-Ausgabe (256er Abruf)", 256, -80.0, 0.0015), ("starkes Zittern 3 ms", 512, 50.0, 0.003)] {
        let rate = 48000.0
        let r = Ring(frames: Int(rate))
        let leser = AusgabeLeser(ring: r, rate: rate, reserve: Int(rate * 0.008), netz: false, eingangPuffer: XboxTongeraet.block)
        let tick = 1e9 / machNsJeTick   // Ticks je Sekunde
        let l = UnsafeMutablePointer<Float>.allocate(capacity: abruf), rr = UnsafeMutablePointer<Float>.allocate(capacity: abruf)
        var tEin = 0.0, tAus = 0.0, w = 0, summe = 0.0, n = 0, minF = Int.max
        var zufall = SystemRandomNumberGenerator()
        let dauer = 60.0
        let start = 1_000_000_000.0
        while tAus < dauer {
            let tAusNaechst = tAus + Double(abruf) / (rate * (1 + ppm / 1e6))
            while tEin <= tAusNaechst {
                // Ankunft dieses Blocks (Faden-Zittern: 0 … zittern später)
                let ankunft = tEin + Double.random(in: 0...zittern, using: &zufall)
                if ankunft > tAusNaechst { break }
                for i in 0..<XboxTongeraet.block { let j = (w % r.kap) * 2; r.daten[j] = sinf(Float(w + i) * 0.01); r.daten[j + 1] = 0; w += 1 }
                r.geschrieben.store(w, ordering: .releasing)
                r.eingangZuletzt.store(Int(start + ankunft * tick), ordering: .relaxed)
                r.eingangBlock.store(XboxTongeraet.block, ordering: .relaxed)
                tEin += Double(XboxTongeraet.block) / rate
            }
            tAus = tAusNaechst
            _ = leser.fuelle(l, rr, abruf, jetzt: Int(start + tAus * tick))
            if tAus > 5 { let f = r.fuellung.load(ordering: .relaxed); summe += Double(f); n += 1; minF = min(minF, f) }
        }
        l.deallocate(); rr.deallocate()
        let mittel = summe / Double(max(1, n)) / rate * 1000
        let u = r.unterlaeufe.load(ordering: .relaxed)
        print(String(format: "Tonweg-Simulation %@: Vorlauf im Mittel %.1f ms (kleinster %.1f ms), Aussetzer %d, Zusatzreserve %.1f ms, Gleichlauf %d ppm",
                     name, mittel, Double(minF) / rate * 1000, u, Double(r.reserveZusatz.load(ordering: .relaxed)) / rate * 1000, r.gleichlaufPPM.load(ordering: .relaxed)))
        pruefe(u <= 3, "Tonweg-Simulation \(name): höchstens 3 Aussetzer in 60 s (\(u))")
    }
    // 3) Zeitachse des Karten-Eingangs (EingangsUhr): echte Lücke (Aufrufe ruhen, macOS startet neu) vs. nur Zeitsprung
    do {
        let rate = 48000.0, blk = 128, tps = 1e9 / machNsJeTick
        var uhr = EingangsUhr()
        var t = 0.0, sek = 100.0, faelle: [EingangsUhr.Fall] = []
        func ruf(_ zittern: Double = 0) -> (fall: EingangsUhr.Fall, sprung: Int, ruhe: Int) {
            let e = uhr.aufruf(sampleZeit: t, frames: blk, jetzt: Int((sek + zittern) * tps), rate: rate, ticksJeSek: tps)
            t += Double(blk); sek += Double(blk) / rate
            if e.fall != .ok { faelle.append(e.fall) }
            return e
        }
        for i in 0..<2000 { _ = ruf(i % 7 == 0 ? 0.003 : 0) }
        pruefe(faelle.isEmpty, "Eingangs-Uhr: gleichmäßige Aufrufe mit 3 ms Zittern → kein Ereignis (\(faelle.count))")
        // (b) Sample-Zeit springt zurück, Aufrufe kommen pünktlich weiter
        t = 0; let b = ruf()
        pruefe(b.fall == .ruecksprungNurZeit, "Eingangs-Uhr: Rücksprung bei pünktlichen Aufrufen → nur Zeitsprung, keine Lücke (\(b.fall), Ruhe \(b.ruhe))")
        for _ in 0..<100 { _ = ruf() }
        // (a) Aufrufe ruhen 300 ms, danach Sample-Zeit von vorn (wie am 29.11. im Direktweg 1080p120)
        sek += 0.300; t = 0; let a = ruf()
        let ruheMs = Double(a.ruhe) / rate * 1000
        pruefe(a.fall == .neustartEcht && abs(ruheMs - 300) < 5, "Eingangs-Uhr: 300 ms Ruhe + Sample-Zeit von vorn → echter Neustart (\(a.fall), Ruhe \(String(format: "%.1f", ruheMs)) ms)")
        for _ in 0..<100 { _ = ruf() }
        // Vorwärtssprung bei pünktlichen Aufrufen vs. mit Ruhe
        t += 960; let v1 = ruf()
        pruefe(v1.fall == .lueckeNurZeit, "Eingangs-Uhr: +20 ms Sample-Zeit bei pünktlichen Aufrufen → nur Zeitsprung (\(v1.fall))")
        for _ in 0..<100 { _ = ruf() }
        sek += 0.050; t += 2400; let v2 = ruf()
        pruefe(v2.fall == .lueckeEcht && v2.sprung == 2400, "Eingangs-Uhr: 50 ms Ruhe + 50 ms Vorwärtssprung → echte Lücke (\(v2.fall), \(v2.sprung) Frames)")
        // Ring: Daten kommen lückenlos weiter, egal was die Sample-Zeit tut → die Ausgabe hat keinen Aussetzer
        let r = Ring(frames: Int(rate))
        let leser = AusgabeLeser(ring: r, rate: rate, reserve: Int(rate * 0.004), netz: false, eingangPuffer: blk)
        let l = UnsafeMutablePointer<Float>.allocate(capacity: 256), rr = UnsafeMutablePointer<Float>.allocate(capacity: 256)
        var w = 0, tE = 0.0, tA = 0.0
        let start = 1_000_000_000.0
        while tA < 20 {
            let tAn = tA + 256 / rate
            while tE <= tAn {
                for i in 0..<blk { let j = (w % r.kap) * 2; r.daten[j] = sinf(Float(w + i) * 0.01); r.daten[j + 1] = 0; w += 1 }
                r.geschrieben.store(w, ordering: .releasing)
                r.eingangZuletzt.store(Int(start + tE * tps), ordering: .relaxed); r.eingangBlock.store(blk, ordering: .relaxed)
                tE += Double(blk) / rate
            }
            tA = tAn
            _ = leser.fuelle(l, rr, 256, jetzt: Int(start + tA * tps))
        }
        l.deallocate(); rr.deallocate()
        pruefe(r.unterlaeufe.load(ordering: .relaxed) == 0 && r.stilleFrames.load(ordering: .relaxed) == 0,
               "Ring: lückenlose Daten → keine eingefügte Stille (Aussetzer \(r.unterlaeufe.load(ordering: .relaxed)))")
    }
    print(ok ? "ERGEBNIS: ALLE PRÜFUNGEN BESTANDEN" : "ERGEBNIS: FEHLER")
    exit(ok ? 0 : 1)
}

// MARK: Prüfstand (Bypass --xbox-bildtest) – ohne Netz, ohne Oberfläche: Bilder wie vom WebRTC-Decoder in renderFrame
// einspeisen (1) 420f-CVPixelBuffer mit IOSurface (Hardware-Decoder, direkt), (2) I420 (Software-Decoder), (3) CVPixelBuffer
// ohne IOSurface, (4) beschnittener Puffer – jedes muss als zeichenbares Bild (420v/420f, IOSurface) mit richtigem Inhalt ankommen.
func xboxBildTestLaufen() -> Bool {
    setvbuf(stdout, nil, _IOLBF, 0)
    var ok = true
    func pruefe(_ b: Bool, _ t: String) { print((b ? "OK    " : "FEHLER ") + t); if !b { ok = false } }
    let x = XboxFernspiel()
    var erhalten: [CVPixelBuffer] = []
    x.bildSenke = { sb in if let pb = CMSampleBufferGetImageBuffer(sb) { erhalten.append(pb) } }
    let w = 1280, h = 720
    func wert(_ pb: CVPixelBuffer, ebene: Int, x px: Int, y py: Int, byte: Int = 0) -> UInt8 {
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let b = CVPixelBufferGetBaseAddressOfPlane(pb, ebene)!.assumingMemoryBound(to: UInt8.self)
        return b[py * CVPixelBufferGetBytesPerRowOfPlane(pb, ebene) + px * (ebene == 0 ? 1 : 2) + byte]
    }
    func nv12(_ fmt: OSType, ioSurface: Bool) -> CVPixelBuffer {
        var a: [String: Any] = [:]
        if ioSurface { a[kCVPixelBufferIOSurfacePropertiesKey as String] = [String: Any]() }
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, fmt, a as CFDictionary, &pb)
        CVPixelBufferLockBaseAddress(pb!, [])
        let y = CVPixelBufferGetBaseAddressOfPlane(pb!, 0)!.assumingMemoryBound(to: UInt8.self), ys = CVPixelBufferGetBytesPerRowOfPlane(pb!, 0)
        let uv = CVPixelBufferGetBaseAddressOfPlane(pb!, 1)!.assumingMemoryBound(to: UInt8.self), uvs = CVPixelBufferGetBytesPerRowOfPlane(pb!, 1)
        for z in 0..<h { for s in 0..<w { y[z * ys + s] = UInt8((s + z) & 0xff) } }
        for z in 0..<h / 2 { for s in 0..<w / 2 { uv[z * uvs + 2 * s] = 60; uv[z * uvs + 2 * s + 1] = 200 } }
        CVPixelBufferUnlockBaseAddress(pb!, [])
        return pb!
    }
    // 1) Hardware-Decoder: 420f mit IOSurface → direkt
    let hw = nv12(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, ioSurface: true)
    x.renderFrame(RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: hw), rotation: ._0, timeStampNs: 0))
    pruefe(erhalten.count == 1 && erhalten.last === hw, "Hardware-Bild (420f, IOSurface) geht unverändert durch")
    // 2) Software-Decoder: I420
    var yD = [UInt8](repeating: 0, count: w * h), uD = [UInt8](repeating: 70, count: w * h / 4), vD = [UInt8](repeating: 190, count: w * h / 4)
    for z in 0..<h { for s in 0..<w { yD[z * w + s] = UInt8((3 * s + z) & 0xff) } }
    uD[(h / 2 - 1) * (w / 2) + (w / 2 - 1)] = 11; vD[(h / 2 - 1) * (w / 2) + (w / 2 - 1)] = 22
    let i420 = RTCI420Buffer(width: Int32(w), height: Int32(h), dataY: yD, dataU: uD, dataV: vD)
    x.renderFrame(RTCVideoFrame(buffer: i420, rotation: ._0, timeStampNs: 1))
    if erhalten.count == 2, let pb = erhalten.last {
        pruefe(CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange && CVPixelBufferGetIOSurface(pb) != nil
               && CVPixelBufferGetWidth(pb) == w && CVPixelBufferGetHeight(pb) == h, "I420 (Software-Decoder) → 420v mit IOSurface, \(w)×\(h)")
        pruefe(wert(pb, ebene: 0, x: 17, y: 5) == UInt8((3 * 17 + 5) & 0xff) && wert(pb, ebene: 0, x: w - 1, y: h - 1) == UInt8((3 * (w - 1) + h - 1) & 0xff), "I420: Helligkeit richtig übernommen")
        pruefe(wert(pb, ebene: 1, x: 3, y: 3) == 70 && wert(pb, ebene: 1, x: 3, y: 3, byte: 1) == 190
               && wert(pb, ebene: 1, x: w / 2 - 1, y: h / 2 - 1) == 11 && wert(pb, ebene: 1, x: w / 2 - 1, y: h / 2 - 1, byte: 1) == 22, "I420: Farbe (U/V verschachtelt) richtig")
        pruefe(MetalBild.gezeichneteFormate.contains(CVPixelBufferGetPixelFormatType(pb)), "umgewandeltes Format zeichnet Metal")
    } else { pruefe(false, "I420-Bild kam nicht an (früher stumm verworfen)") }
    // 3) CVPixelBuffer ohne IOSurface → umgewandelt (Metal-Textur bräuchte IOSurface)
    let ohne = nv12(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, ioSurface: false)
    x.renderFrame(RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: ohne), rotation: ._0, timeStampNs: 2))
    if erhalten.count == 3, let pb = erhalten.last {
        pruefe(pb !== ohne && CVPixelBufferGetIOSurface(pb) != nil && wert(pb, ebene: 0, x: 100, y: 7) == UInt8(107), "Puffer ohne IOSurface → umgewandelt, Inhalt richtig")
    } else { pruefe(false, "Puffer ohne IOSurface kam nicht an") }
    // 4) beschnittener Puffer (z. B. 1088 → 1080)
    let besch = RTCCVPixelBuffer(pixelBuffer: hw, adaptedWidth: Int32(w), adaptedHeight: Int32(h - 16), cropWidth: Int32(w), cropHeight: Int32(h - 16), cropX: 0, cropY: 0)
    x.renderFrame(RTCVideoFrame(buffer: besch, rotation: ._0, timeStampNs: 3))
    if erhalten.count == 4, let pb = erhalten.last {
        pruefe(CVPixelBufferGetHeight(pb) == h - 16 && CVPixelBufferGetIOSurface(pb) != nil, "beschnittener Puffer → \(w)×\(h - 16) umgewandelt")
    } else { pruefe(false, "beschnittener Puffer kam nicht an") }
    // 5) SDP-Auswertung fürs Protokoll
    let sdp = "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nm=video 9 UDP/TLS/RTP/SAVPF 102 103\r\na=sendonly\r\na=rtpmap:102 H264/90000\r\na=fmtp:102 profile-level-id=4d0029;packetization-mode=1\r\na=rtpmap:103 ulpfec/90000\r\n"
    let s = XboxFernspiel.videoAusSDP(sdp)
    pruefe(s.contains("H264/90000 [profile-level-id=4d0029") && s.contains("sendonly") && s.hasPrefix("Port 9,"), "SDP-Zusammenfassung: \(s)")
    pruefe(XboxFernspiel.videoAusSDP("v=0\r\nm=video 0 UDP 102\r\n").contains("ABGELEHNT"), "SDP: abgelehntes Video erkannt")
    pruefe(XboxFernspiel.videoKurz(XboxFernspiel.videoAusSDP("v=0\r\nm=video 0 UDP 102\r\n")) == "refused", "SDP kurz: refused")
    pruefe(XboxFernspiel.videoKurz(XboxFernspiel.videoAusSDP("v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 102\r\na=sendonly\r\na=rtpmap:102 H264/90000\r\na=fmtp:102 profile-level-id=42e01f\r\n")) == "H264 sendonly", "SDP kurz: H264 sendonly")
    let bg = XboxFernspiel.mitBildgrenze("v=0\r\nm=audio 9 X 111\r\na=fmtp:111 minptime=10\r\nm=video 9 X 102\r\na=rtpmap:102 H264/90000\r\na=fmtp:102 profile-level-id=4d001f\r\n", breite: 1920, hoehe: 1080)
    pruefe(bg.contains("a=fmtp:102 profile-level-id=4d001f\r\na=imageattr:102 recv [x=[0:1920],y=[0:1080],fps=[0:60]]") && !bg.contains("imageattr:111"), "SDP: Bildgrenze 1080p nur im Video-Abschnitt")
    let um = XboxFernspiel.h264Zuerst("v=0\r\nm=audio 9 X 111\r\na=fmtp:111 x\r\nm=video 9 UDP/TLS/RTP/SAVPF 96 102 104\r\na=fmtp:102 profile-level-id=42e01f\r\na=fmtp:104 profile-level-id=4d001f\r\n", profil: "4d")
    pruefe(um.contains("m=video 9 UDP/TLS/RTP/SAVPF 104 96 102\r\n"), "SDP: H.264 Main nach vorn, nichts entfernt")
    pruefe(XboxFernspiel.kandidatAdresse("a=candidate:1 1 UDP 100 192.0.2.20 9002 typ host ") == "192.0.2.20"
           && XboxFernspiel.kandidatAdresse("candidate:2 1 udp 2122 fd00::1 50000 typ host generation 0") == "fd00::1", "ICE: Adresse aus Kandidat (IPv4/IPv6)")
    let fab = XboxDekoderFabrik().supportedCodecs().map { $0.name + "/" + ($0.parameters["profile-level-id"] ?? "") }
    pruefe(fab.contains { $0.lowercased().hasPrefix("h264/4d") }, "Decoder-Fabrik bietet H.264 Main an (\(fab.joined(separator: ", ")))")
    // Zeitmessung Umwandlung 1080p (Software-Decoder-Weg muss 60 Bilder/s schaffen)
    let gross = RTCI420Buffer(width: 1920, height: 1080)
    let t0 = CACurrentMediaTime()
    for i in 0..<120 { x.renderFrame(RTCVideoFrame(buffer: gross, rotation: ._0, timeStampNs: Int64(10 + i))); erhalten.removeAll() }
    let ms = (CACurrentMediaTime() - t0) / 120 * 1000
    pruefe(ms < 8, String(format: "Umwandlung 1080p I420 → 420v: %.2f ms je Bild", ms))
    print(ok ? "ALLE SAUBER" : "FEHLER GEFUNDEN")
    return ok
}


// MARK: Schleifentest (Bypass --xbox-schleife-test) – nachgebaute „Xbox“ auf diesem Mac: zweite PeerConnection antwortet auf
// Bypass’ Angebot (gleiche Kanäle, gleiches SDP-Umschreiben), schickt echtes H.264-Video + Ton; ihre Kandidaten laufen durch
// xstreamingKandidaten. Prüft: Verbindung, alle 4 Kanäle offen, Video-Pakete kommen an, eigener Decoder liefert Bilder.
// Varianten: alle Kandidaten / nur IPv4 / nur IPv6 / mit Bitrate-Grenze. Verhalten der echten Konsole ist so NICHT prüfbar.
func xboxSchleifeTestLaufen() -> Bool {
    setvbuf(stdout, nil, _IOLBF, 0)
    var ok = true
    func pruefe(_ b: Bool, _ t: String) { print((b ? "OK    " : "FEHLER ") + t); if !b { ok = false } }
    func warte(_ s: Double, bis: () -> Bool = { false }) {
        let ende = Date().addingTimeInterval(s)
        while Date() < ende && !bis() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }
    RTCInitializeSSL()
    final class Beobachter: NSObject, RTCPeerConnectionDelegate, RTCVideoRenderer {
        var kandidaten: [RTCIceCandidate] = []
        var offeneKanaele: [String] = []
        var ice: RTCIceConnectionState = .new
        func peerConnection(_ p: RTCPeerConnection, didChange s: RTCSignalingState) {}
        func peerConnection(_ p: RTCPeerConnection, didAdd s: RTCMediaStream) {}
        func peerConnection(_ p: RTCPeerConnection, didRemove s: RTCMediaStream) {}
        func peerConnectionShouldNegotiate(_ p: RTCPeerConnection) {}
        func peerConnection(_ p: RTCPeerConnection, didChange s: RTCIceConnectionState) { DispatchQueue.main.async { self.ice = s } }
        func peerConnection(_ p: RTCPeerConnection, didChange s: RTCIceGatheringState) {}
        func peerConnection(_ p: RTCPeerConnection, didGenerate c: RTCIceCandidate) { DispatchQueue.main.async { self.kandidaten.append(c) } }
        func peerConnection(_ p: RTCPeerConnection, didRemove c: [RTCIceCandidate]) {}
        func peerConnection(_ p: RTCPeerConnection, didOpen d: RTCDataChannel) { let l = d.label; DispatchQueue.main.async { self.offeneKanaele.append(l) } }
        // wie die App (nimmVideo): Spur aus didAdd rtpReceiver
        var spuren: [RTCVideoTrack] = []
        func peerConnection(_ p: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams: [RTCMediaStream]) {
            if let v = rtpReceiver.track as? RTCVideoTrack { DispatchQueue.main.async { self.spuren.append(v); v.add(self); print("  didAdd Video-Spur \(v.trackId) enabled=\(v.isEnabled) state=\(v.readyState.rawValue)") } }
        }
        let groessen = Atomic<Int>(0)
        func setSize(_ size: CGSize) { groessen.add(1, ordering: .relaxed) }
        private let zaehler = Atomic<Int>(0)
        var bilder: Int { zaehler.load(ordering: .relaxed) }
        func renderFrame(_ frame: RTCVideoFrame?) { if frame != nil { zaehler.add(1, ordering: .relaxed) } }
    }
    func sdp(_ f: (@escaping (RTCSessionDescription?, Error?) -> Void) -> Void) -> RTCSessionDescription? {
        var r: RTCSessionDescription?; var fertig = false
        f { d, e in if let e { print("SDP-Fehler: \(e.localizedDescription)") }; r = d; fertig = true }
        warte(5, bis: { fertig }); return r
    }
    func setze(_ f: (@escaping (Error?) -> Void) -> Void) -> Bool {
        var fertig = false, fehler = false
        f { e in if let e { print("SDP setzen: \(e.localizedDescription)"); fehler = true }; fertig = true }
        warte(5, bis: { fertig }); return fertig && !fehler
    }
    // Testbild 1280×720 NV12 mit IOSurface, wandernder Balken (damit der Encoder echte Daten hat)
    func bild(_ n: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attr: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        CVPixelBufferCreate(nil, 1280, 720, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attr as CFDictionary, &pb)
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        if let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0) {
            let bpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0), z = y.assumingMemoryBound(to: UInt8.self)
            for r in 0..<720 { for x in 0..<1280 { z[r * bpr + x] = UInt8(truncatingIfNeeded: (x + n * 8) % 256 > 128 ? 200 : 40 + (r % 64)) } }
        }
        if let uv = CVPixelBufferGetBaseAddressOfPlane(pb, 1) { memset(uv, 128, CVPixelBufferGetBytesPerRowOfPlane(pb, 1) * 360) }
        CVPixelBufferUnlockBaseAddress(pb, [])
        return pb
    }

    for (variante, filter, bitrate) in [("alle Kandidaten", 0, 0), ("nur IPv4", 4, 0), ("nur IPv6", 6, 0), ("Bitrate 20 Mbit", 0, 20)] {
        print("— \(variante)")
        let tonA = XboxTongeraet(senke: { _, _, _ in }), tonB = XboxTongeraet(senke: { _, _, _ in })
        let fA = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: XboxDekoderWahl.fabrik(), audioDevice: tonA)
        let fB = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory(), audioDevice: tonB)
        let konf = RTCConfiguration()
        konf.iceServers = []
        konf.sdpSemantics = .unifiedPlan
        konf.continualGatheringPolicy = .gatherOnce
        let leer = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let bA = Beobachter(), bB = Beobachter()
        guard let a = fA.peerConnection(with: konf, constraints: leer, delegate: bA),
              let b = fB.peerConnection(with: konf, constraints: leer, delegate: bB) else { pruefe(false, "PeerConnections"); return false }
        // A = Bypass: Kanäle wie xbox.swift (Reihenfolge XStreaming), Ton sendrecv, Video recvonly
        var kanaeleA: [RTCDataChannel] = []
        for (name, proto) in [("input", "1.0"), ("chat", "chatV1"), ("control", "controlV1"), ("message", "messageV1")] {
            let k = RTCDataChannelConfiguration(); k.isOrdered = true; k.`protocol` = proto
            if let c = a.dataChannel(forLabel: name, configuration: k) { kanaeleA.append(c) }
        }
        let ti = RTCRtpTransceiverInit(); ti.direction = .sendRecv
        _ = a.addTransceiver(of: .audio, init: ti)
        let vi = RTCRtpTransceiverInit(); vi.direction = .recvOnly
        _ = a.addTransceiver(of: .video, init: vi)
        guard let angebot = sdp({ a.offer(for: leer, completionHandler: $0) }) else { pruefe(false, "Angebot"); return false }
        // gleiches Umschreiben wie xbox.swift
        var s = angebot.sdp
        if let r = s.range(of: "useinbandfec=1") { s.replaceSubrange(r, with: "useinbandfec=1; stereo=1") }
        if bitrate > 0 { s = XboxFernspiel.mitBitrate(s, kbps: bitrate * 1024) }
        s = XboxFernspiel.h264Zuerst(s, profil: "4d")
        let neu = RTCSessionDescription(type: .offer, sdp: s)
        pruefe(setze { a.setLocalDescription(neu, completionHandler: $0) }, "Bypass-Angebot (umgeschrieben) lokal akzeptiert")
        pruefe(setze { b.setRemoteDescription(neu, completionHandler: $0) }, "„Xbox“ nimmt das Angebot an")
        // B = „Xbox“: Video senden, Ton senden
        let quelle = fB.videoSource()
        let spur = fB.videoTrack(with: quelle, trackId: "xbox-video")
        let erfasser = RTCVideoCapturer(delegate: quelle)
        for t in b.transceivers where t.mediaType == .video { t.setDirection(.sendOnly, error: nil); t.sender.track = spur }
        let ton = fB.audioTrack(with: fB.audioSource(with: leer), trackId: "xbox-ton")
        for t in b.transceivers where t.mediaType == .audio { t.setDirection(.sendRecv, error: nil); t.sender.track = ton }
        guard let antwort = sdp({ b.answer(for: leer, completionHandler: $0) }) else { pruefe(false, "Antwort"); return false }
        _ = setze { b.setLocalDescription(antwort, completionHandler: $0) }
        pruefe(setze { a.setRemoteDescription(antwort, completionHandler: $0) }, "Bypass nimmt die Antwort an")
        let videoText = XboxFernspiel.videoAusSDP(antwort.sdp)
        print("  Antwort Video: \(videoText)")
        // Video vom Encoder auf B → als Empfänger-Spur an A hängen
        print("  Spuren über didAdd: \(bA.spuren.count)")
        // Kandidaten sammeln, B → A über xstreamingKandidaten, A → B direkt
        warte(2.0)
        var vonB = bB.kandidaten.map { ["candidate": "a=" + $0.sdp, "sdpMid": $0.sdpMid ?? "0", "sdpMLineIndex": Int($0.sdpMLineIndex)] as [String: Any] }
        if filter == 4 { vonB.removeAll { XboxFernspiel.kandidatAdresse($0["candidate"] as! String).contains(":") } }
        if filter == 6 { vonB.removeAll { !XboxFernspiel.kandidatAdresse($0["candidate"] as! String).contains(":") } }
        let (umgebaut, erster) = XboxFernspiel.xstreamingKandidaten(vonB, ipv6: false)
        print("  „Xbox“-Kandidaten: \(vonB.count) → \(umgebaut.count) umgebaut, Platz 1: \(erster)")
        if vonB.isEmpty { print("  (keine passenden Kandidaten auf diesem Mac – Variante übersprungen)"); a.close(); b.close(); continue }
        for k in umgebaut { a.add(RTCIceCandidate(sdp: k, sdpMLineIndex: 0, sdpMid: "0")) { e in if let e { print("  Kandidat abgelehnt: \(e.localizedDescription)") } } }
        for k in bA.kandidaten { b.add(k) { _ in } }
        // Bilder schicken (30/s) und warten
        var n = 0
        let start = Date()
        while Date().timeIntervalSince(start) < 8 && bA.bilder < 60 {
            if let pb = bild(n) {
                let f = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pb), rotation: ._0, timeStampNs: Int64(CACurrentMediaTime() * 1e9))
                quelle.capturer(erfasser, didCapture: f)
            }
            n += 1
            warte(1.0 / 30)
        }
        // Stats auf A
        var pakete = 0, dekodiert = 0, codec = "?", weg = "?"
        var fertig = false
        a.statistics { r in
            var paar: String?
            for st in r.statistics.values {
                let v = st.values
                if st.type == "inbound-rtp", (v["kind"] as? String ?? v["mediaType"] as? String) == "video" {
                    pakete = (v["packetsReceived"] as? NSNumber)?.intValue ?? 0
                    dekodiert = (v["framesDecoded"] as? NSNumber)?.intValue ?? 0
                    if let cid = v["codecId"] as? String, let c = r.statistics[cid] { codec = (c.values["mimeType"] as? String ?? "?") + " " + (c.values["sdpFmtpLine"] as? String ?? "") }
                }
                if st.type == "transport" { paar = v["selectedCandidatePairId"] as? String ?? paar }
            }
            if let paar, let pv = r.statistics[paar]?.values,
               let l = (pv["localCandidateId"] as? String).flatMap({ r.statistics[$0]?.values }),
               let rr = (pv["remoteCandidateId"] as? String).flatMap({ r.statistics[$0]?.values }) {
                let ra = rr["address"] as? String ?? rr["ip"] as? String ?? ""
                weg = "\(l["candidateType"] as? String ?? "?")>\(rr["candidateType"] as? String ?? "?")/\(ra.contains(":") ? 6 : 4) \(ra)"
            }
            fertig = true
        }
        warte(3, bis: { fertig })
        let offenA = kanaeleA.filter { $0.readyState == .open }.map(\.label)
        print("  setSize-Aufrufe \(bA.groessen.load(ordering: .relaxed))")
        print("  Weg \(weg) · Codec \(codec) · Pakete \(pakete) · dekodiert \(dekodiert) · gezeigt \(bA.bilder) · ICE \(bA.ice.rawValue)")
        pruefe(offenA.count == 4 && Set(bB.offeneKanaele).count == 4, "\(variante): alle 4 Kanäle offen (Bypass \(offenA), „Xbox“ \(bB.offeneKanaele))")
        pruefe(pakete > 30, "\(variante): Video-Pakete kommen an (\(pakete))")
        pruefe(dekodiert > 30 && bA.bilder > 30, "\(variante): eigener Decoder liefert Bilder (dekodiert \(dekodiert), gezeigt \(bA.bilder))")
        a.close(); b.close()
        warte(0.5)
    }
    print(ok ? "SCHLEIFENTEST OK" : "SCHLEIFENTEST FEHLER")
    return ok
}
