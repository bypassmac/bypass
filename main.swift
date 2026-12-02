// Bypass – zeigt die Konsole (Capture Card oder Remote Play) mit möglichst wenig Verzögerung.
// Kein Puffer: jedes Bild wird sofort angezeigt, verspätete Bilder werden verworfen.
import AppKit
import IOKit.hid
import AVFoundation
import CoreMedia
import CoreAudio
import CoreImage

/// Prüf- und Vorschaumodi (`--…` auf der Befehlszeile, 29.11.): eigenes Protokoll und eigene Einstellungen, damit Testläufe
/// weder das echte Bypass.log noch die gespeicherten Einstellungen des Nutzers verändern
let testLauf = CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }
#if OBSPLUGIN
/// OBS-Erweiterung (Kern-Bibliothek mit -D STUDIO -D OBSPLUGIN, läuft im OBS-Prozess): eigene Domäne, nie die von OBS
let ud = UserDefaults(suiteName: "local.bypass.obs") ?? .standard
#elseif STUDIO
/// Bypass Studio (eigener Bau mit -D STUDIO): eigene Test-Domäne, die normale Domäne ist von selbst local.bypass.studio
let ud = testLauf ? (UserDefaults(suiteName: "local.bypass.studio.test") ?? .standard) : UserDefaults.standard
#else
let ud = testLauf ? (UserDefaults(suiteName: "local.zockfenster.test") ?? .standard) : UserDefaults.standard
#endif
/// Entwickler-Funktionen (Ghosting-Mitschnitt, Testbild, Prüfschalter) nur mit UserDefaults „entwickler“ = true
let entwickler = ud.bool(forKey: "entwickler")

/// eigener Datenordner: ~/Library/Application Support/Bypass (früher „Passthru“ – Umzug in `datenUmziehen`)
#if OBSPLUGIN
let bypassDatenOrdner = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Bypass OBS")
#elseif STUDIO
let bypassDatenOrdner = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Bypass Studio")
#else
let bypassDatenOrdner = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Bypass")
#endif
/// Protokoll: ~/Library/Logs/Bypass.log (bei über 5 MB beim Start → Bypass.old.log)
#if OBSPLUGIN
let protokollDatei = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/BypassOBS.log")
#elseif STUDIO
let protokollDatei = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(testLauf ? "Library/Logs/BypassStudio-Test.log" : "Library/Logs/BypassStudio.log")
#else
let protokollDatei = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(testLauf ? "Library/Logs/Bypass-Test.log" : "Library/Logs/Bypass.log")
#endif
private let protokollQueue = DispatchQueue(label: "zockfenster.protokoll", qos: .utility)
/// Schreibt im Hintergrund – nie im Video- oder Ton-Ablauf auf die Platte warten.
/// oberste offene Ebene der Bedienung (App.offeneEbene): genau eine von ihnen bestimmt, was Tab/E/Q/Esc tun
enum OffeneEbene: String { case keine, menue = "Menü", einstellungen = "Einstellungen", start = "Startbildschirm" }
/// letztes verarbeitetes Ebenen-Tastenereignis (gegen doppeltes Zustellen desselben Drucks)
var tasteZuletzt: (code: UInt16, zeit: TimeInterval) = (0, -1)

func protokoll(_ t: String) {
    let zeile = "\(Date()) \(t)\n"
    protokollQueue.async {
        let url = protokollDatei
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(zeile.data(using: .utf8)!); try? h.close() }
        else { try? zeile.write(to: url, atomically: true, encoding: .utf8) }
    }
}
// MARK: - Hauptfaden-Wächter und Abbruch-Protokoll (29.11.)
// Anlass: Direktweg an/aus → Bypass „stürzt ab“, aber ohne Absturzbericht. Im Protokoll war zu sehen, dass der Hauptfaden
// ab der Übernahme nichts mehr tat (keine Hinweise, kein Ton), der Lesefaden aber weiterlief – ein Hänger, den man nur mit
// „Sofort beenden“ loswird. Solche Hänger stehen jetzt mit Ort und Aufrufkette im Protokoll.

/// Ein eigener Faden fragt alle 0,25 s beim Hauptfaden nach. Antwortet er 1 s lang nicht: „Hauptfaden hängt seit … ms“
/// mit dem zuletzt gemeldeten Ort (Hauptfaden.ort) und der Aufrufkette des Hauptfadens (bei 1 s und 5 s); weitere Zeilen
/// bei 3, 10, 20, 30, 60 s. Sobald er wieder antwortet: „Hauptfaden wieder frei nach … ms“.
enum Hauptfaden {
    private static let sperre = NSLock()
    private static var _ort = "Start", _ortUm = 0.0
    private static var frageNr = 0, antwortNr = 0, frageUm = 0.0, antwortUm = 0.0
    private static var gestartet = false
    private static var machFaden: mach_port_t = 0
    private static var stapelOben: UInt = 0, stapelUnten: UInt = 0
    /// zuletzt bekannter Ort auf dem Hauptfaden (billig: Sperre + Zeitstempel) – erscheint in der Hänger-Meldung
    static func ort(_ s: String) { sperre.lock(); _ort = s; _ortUm = CACurrentMediaTime(); sperre.unlock() }
    /// Datei mit dem letzten Hänger (für „letzter Lauf endete nicht sauber“ beim nächsten Start)
    static let haengerDatei = bypassDatenOrdner.appendingPathComponent("letzter-haenger.txt")

    /// einmal beim Start, auf dem Hauptfaden
    static func starte() {
        guard Thread.isMainThread, !gestartet else { return }
        gestartet = true
        let p = pthread_self()
        machFaden = pthread_mach_thread_np(p)
        let oben = UInt(bitPattern: pthread_get_stackaddr_np(p))
        stapelOben = oben; stapelUnten = oben - UInt(pthread_get_stacksize_np(p))
        let t = Thread { lauf() }
        t.name = "Hauptfaden-Wächter"; t.qualityOfService = .utility
        t.start()
    }

    private static func lauf() {
        let stufen: [Double] = [1, 3, 5, 10, 20, 30, 60]
        var gemeldet = 0
        while true {
            usleep(100_000)
            let jetzt = CACurrentMediaTime()
            sperre.lock(); let fn = frageNr, an = antwortNr, fu = frageUm, au = antwortUm, ort = _ort, ortUm = _ortUm; sperre.unlock()
            if an == fn {
                if gemeldet > 0 {
                    protokoll("Hauptfaden wieder frei nach \(Int(((au - fu) * 1000).rounded())) ms (zuletzt gemeldet: \(ort))")
                    gemeldet = 0
                }
                guard jetzt - fu >= 0.25 else { continue }
                sperre.lock(); frageNr += 1; let nr = frageNr; frageUm = jetzt; sperre.unlock()
                DispatchQueue.main.async {
                    sperre.lock(); if antwortNr < nr { antwortNr = nr; antwortUm = CACurrentMediaTime() }; sperre.unlock()
                }
                continue
            }
            let dauer = jetzt - fu
            guard gemeldet < stufen.count, dauer >= stufen[gemeldet] else { continue }
            let text = "Hauptfaden hängt seit \(Int((dauer * 1000).rounded())) ms – zuletzt gemeldet: \(ort) (vor \(Int(((jetzt - ortUm) * 1000).rounded())) ms)"
            let stapel = gemeldet == 0 || gemeldet == 2 ? hauptStapel() : ""
            protokoll(text + stapel)
            try? ("\(Date()) " + text + stapel + "\n").write(to: haengerDatei, atomically: false, encoding: .utf8)
            gemeldet += 1
        }
    }

    /// Aufrufkette des Hauptfadens: kurz anhalten, Register lesen, Rahmenzeiger-Kette ablaufen, weiterlaufen lassen.
    /// Text wird erst danach gebaut – solange er steht, legt dieser Faden keinen Speicher an (der Hauptfaden könnte
    /// gerade die malloc-Sperre halten).
    private static func hauptStapel() -> String {
        let maxN = 48
        let adr = UnsafeMutablePointer<UInt>.allocate(capacity: maxN)
        defer { adr.deallocate() }
        var n = 0
        guard machFaden != 0, thread_suspend(machFaden) == KERN_SUCCESS else { return "\n    (Aufrufkette nicht lesbar)" }
        var st = arm_thread_state64_t()
        var anzahl = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &st) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(anzahl)) { thread_get_state(machFaden, ARM_THREAD_STATE64, $0, &anzahl) }
        }
        if kr == KERN_SUCCESS {
            let maske: UInt = 0x0000_7FFF_FFFF_FFFF
            adr[0] = UInt(st.__pc) & maske; adr[1] = UInt(st.__lr) & maske; n = 2
            var fp = UInt(st.__fp) & maske
            while n < maxN, fp >= stapelUnten, fp + 16 <= stapelOben, fp & 7 == 0 {
                let naechster = UnsafePointer<UInt>(bitPattern: fp)!.pointee & maske
                let zurueck = UnsafePointer<UInt>(bitPattern: fp + 8)!.pointee & maske
                if zurueck == 0 { break }
                adr[n] = zurueck; n += 1
                if naechster <= fp { break }
                fp = naechster
            }
        }
        thread_resume(machFaden)
        guard n > 0 else { return "\n    (Aufrufkette nicht lesbar: \(kr))" }
        var zeilen: [String] = []
        for k in 0..<n {
            let a = adr[k]
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: a), &info) != 0 else { zeilen.append("\(k) 0x\(String(a, radix: 16))"); continue }
            let bild = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
            var t = "\(k) \(bild)+0x\(String(a &- UInt(bitPattern: info.dli_fbase), radix: 16))"
            if let s = info.dli_sname { t += " " + entmangelt(s) + " + \(a &- UInt(bitPattern: info.dli_saddr))" }
            zeilen.append(t)
        }
        return "\n  Aufrufkette Hauptfaden:\n    " + zeilen.joined(separator: "\n    ")
    }
    private static func entmangelt(_ s: UnsafePointer<CChar>) -> String {
        guard let r = swiftEntmangeln(s, strlen(s), nil, nil, 0) else { return String(cString: s) }
        defer { free(r) }
        return String(cString: r)
    }
}
@_silgen_name("swift_demangle")
private func swiftEntmangeln(_ name: UnsafePointer<CChar>?, _ laenge: Int, _ puffer: UnsafeMutablePointer<CChar>?,
                             _ groesse: UnsafeMutablePointer<Int>?, _ flags: UInt32) -> UnsafeMutablePointer<CChar>?

/// Beenden durch ein Signal (kill, Strg-C, Abmelden, abort): eine Zeile ins Protokoll. Im Signal-Handler nur write(2) –
/// Text und Puffer liegen fertig bereit. Abstürze (SIGSEGV …) schreibt macOS selbst als Bericht; „Sofort beenden“
/// (SIGKILL) lässt sich nicht abfangen – dafür meldet der nächste Start „letzter Lauf endete nicht sauber“.
private var abbruchFD: Int32 = -1
private let abbruchTexte = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: 32)
private let abbruchZeit = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
func abbruchProtokollEinrichten() {
    guard abbruchFD < 0 else { return }
    abbruchFD = open(protokollDatei.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
    abbruchTexte.initialize(repeating: nil, count: 32)
    let signale: [(Int32, String)] = [(SIGTERM, "SIGTERM"), (SIGINT, "SIGINT"), (SIGHUP, "SIGHUP"), (SIGQUIT, "SIGQUIT"), (SIGABRT, "SIGABRT"), (SIGXCPU, "SIGXCPU")]
    for (sig, name) in signale {
        let warum = sig == SIGABRT ? "abort() – Absturzbericht folgt von macOS" : "von außen beendet"
        abbruchTexte[Int(sig)] = strdup(" Bypass endet durch Signal \(name) (\(sig)), \(warum)\n")
        var sa = sigaction()
        sa.__sigaction_u.__sa_handler = abbruchSignal
        sa.sa_flags = SA_RESETHAND
        sigemptyset(&sa.sa_mask)
        sigaction(sig, &sa, nil)
    }
}
private func abbruchSignal(_ sig: Int32) {
    if abbruchFD >= 0, sig > 0, sig < 32, let t = abbruchTexte[Int(sig)] {
        var tv = timeval(); gettimeofday(&tv, nil)
        let n = utcText(Int(tv.tv_sec), abbruchZeit)
        _ = write(abbruchFD, abbruchZeit, n)
        _ = write(abbruchFD, t, strlen(t))
    }
    // SA_RESETHAND: Standard-Aktion ist wieder gesetzt. abort() hebt selbst noch einmal aus (Bericht mit echter Kette)
    if sig != SIGABRT { raise(sig) }
}
/// „JJJJ-MM-TT hh:mm:ss +0000“ aus Sekunden seit 1970 – ohne Speicher, ohne Sperren (für den Signal-Handler)
private func utcText(_ sekunden: Int, _ p: UnsafeMutablePointer<UInt8>) -> Int {
    let tage = sekunden / 86400, rest = sekunden % 86400
    let z = tage + 719468, era = (z >= 0 ? z : z - 146096) / 146097, doe = z - era * 146097
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365, doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153, tag = doy - (153 * mp + 2) / 5 + 1, monat = mp < 10 ? mp + 3 : mp - 9
    let jahr = yoe + era * 400 + (monat <= 2 ? 1 : 0)
    var i = 0
    i = ziffern(jahr, 4, p, i); p[i] = 45; i += 1; i = ziffern(monat, 2, p, i); p[i] = 45; i += 1; i = ziffern(tag, 2, p, i); p[i] = 32; i += 1
    i = ziffern(rest / 3600, 2, p, i); p[i] = 58; i += 1; i = ziffern(rest % 3600 / 60, 2, p, i); p[i] = 58; i += 1; i = ziffern(rest % 60, 2, p, i)
    p[i] = 32; p[i + 1] = 43; p[i + 2] = 48; p[i + 3] = 48; p[i + 4] = 48; p[i + 5] = 48; i += 6
    return i
}
private func ziffern(_ v: Int, _ stellen: Int, _ p: UnsafeMutablePointer<UInt8>, _ ab: Int) -> Int {
    var t = 1
    for _ in 1..<stellen { t *= 10 }
    var i = ab
    while t > 0 { p[i] = UInt8(48 + (v / t) % 10); i += 1; t /= 10 }
    return i
}

/// Beim Start: zu großes Protokoll beiseitelegen und den alten „Passthru“-Datenordner übernehmen
func datenUmziehen() {
    let fm = FileManager.default
    if let g = (try? fm.attributesOfItem(atPath: protokollDatei.path))?[.size] as? NSNumber, g.intValue > 5_000_000 {
        let alt = protokollDatei.deletingLastPathComponent().appendingPathComponent("Bypass.old.log")
        try? fm.removeItem(at: alt)
        try? fm.moveItem(at: protokollDatei, to: alt)
    }
    let frueher = bypassDatenOrdner.deletingLastPathComponent().appendingPathComponent("Passthru")
    if fm.fileExists(atPath: frueher.path) && !fm.fileExists(atPath: bypassDatenOrdner.path) {
        do { try fm.moveItem(at: frueher, to: bypassDatenOrdner); protokoll("Datenordner „Passthru“ nach „Bypass“ umgezogen") }
        catch { protokoll("Datenordner-Umzug ging nicht: \(error.localizedDescription) – der alte Ort bleibt in Gebrauch") }
    }
}

func fpsText(_ d: AVCaptureDevice) -> String {
    let dim = CMVideoFormatDescriptionGetDimensions(d.activeFormat.formatDescription)
    let mn = CMTimeGetSeconds(d.activeVideoMinFrameDuration), mx = CMTimeGetSeconds(d.activeVideoMaxFrameDuration)
    return "\(dim.width)x\(dim.height) min \(String(format: "%.1f", 1/mn)) Hz / max \(String(format: "%.1f", 1/mx)) Hz"
}

// MARK: - Bildformat

struct Modus: Equatable {
    let breite: Int32, hoehe: Int32, fps: Double, pixel: FourCharCode
    var fpsGanz: Int { Int(fps.rounded()) }
    var aufloesung: String { "\(breite)×\(hoehe)" }
    var pixelName: String { pixel == kCVPixelFormatType_422YpCbCr8_yuvs ? "YUY2 (4:2:2)" : "NV12 (4:2:0)" }
    var titel: String { "\(aufloesung) @ \(fpsGanz) Hz" + (pixel == kCVPixelFormatType_422YpCbCr8_yuvs ? " (YUY2)" : "") }
    var schluessel: String { "\(breite)x\(hoehe)@\(fpsGanz)/\(pixel)" }
}

func modi(von geraet: AVCaptureDevice) -> [(Modus, AVCaptureDevice.Format)] {
    var liste: [(Modus, AVCaptureDevice.Format)] = []
    let tausch = Set(ud.stringArray(forKey: "varianteTausch") ?? [])
    for f in geraet.formats {
        let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        let px = CMFormatDescriptionGetMediaSubType(f.formatDescription)
        for r in f.videoSupportedFrameRateRanges where r.maxFrameRate >= 24 {
            let m = Modus(breite: d.width, hoehe: d.height, fps: r.maxFrameRate, pixel: px)
            // Die Karte meldet manche Modi doppelt. Gemessen:
            // 4K60: spätere Variante 0 Aussetzer, ~25 ms (frühere bis 5 Aussetzer/s, ~45 ms)
            // 1080p120: frühere Variante ~10 ms, spätere ~13,5 ms
            // 1440p120: frühere Variante nur 60 Bilder/s, spätere 120
            // 1440p60: frühere Variante 15 ms, spätere 24 ms Karte→App (gemessen 12.11.) → bei 60 Hz die frühere
            // → ab 1440p die spätere, darunter die frühere. Hängt eine Variante, tauscht der Wächter sie (varianteTausch).
            if let i = liste.firstIndex(where: { $0.0.schluessel == m.schluessel }) { let spaeter = m.hoehe >= 2160 || (m.hoehe >= 1440 && m.fpsGanz > 60); if spaeter != tausch.contains(m.schluessel) { liste[i] = (m, f) } }
            else { liste.append((m, f)) }
        }
    }
    return liste.sorted {
        if $0.0.hoehe != $1.0.hoehe { return $0.0.hoehe < $1.0.hoehe }
        if $0.0.breite != $1.0.breite { return $0.0.breite < $1.0.breite }
        if $0.0.fpsGanz != $1.0.fpsGanz { return $0.0.fps > $1.0.fps }
        return $0.0.pixel != kCVPixelFormatType_422YpCbCr8_yuvs && $1.0.pixel == kCVPixelFormatType_422YpCbCr8_yuvs
    }
}

// MARK: - Audio-Geräte

/// Tongerät der Liste (früher ein AVCaptureDevice aus AVFoundation – Name und Kennung sind dieselben wie in Core Audio:
/// `uniqueID` = Core-Audio-UID, `localizedName` = Gerätename; geprüft 29.11. mit allen Eingängen dieses Macs)
struct TonEingang: Equatable {
    let uniqueID: String
    let localizedName: String
}

/// Geräte nur AUFZÄHLEN, nie öffnen – und nie auf dem Hauptfaden (29.11.): Core Audio und AVFoundation fragen das Gerät
/// dabei selbst, und während sich die Karte am USB neu anmeldet (Direktweg) hängt so eine Frage Sekunden lang.
/// Ton: eigene Liste aus Core Audio auf einer eigenen Warteschlange, neu gelesen, sobald Core Audio „Geräte geändert“
/// meldet (Lauscher auf `tonLauscherQ`, nie .main). Die Oberfläche liest nur das gemerkte Ergebnis.
/// Bild: eine bleibende AVFoundation-Suche, deren Liste per KVO in den Merker kommt (macOS hält sie selbst aktuell).
enum Geraetelisten {
    private static let q = DispatchQueue(label: "zockfenster.geraetelisten", qos: .userInitiated)
    private static let sperre = NSLock()
    private static var _ein: [TonEingang] = []
    private static var _aus: [(uid: String, name: String)] = []
    private static var _video: [AVCaptureDevice] = []
    private static var tonGelesen = false, videoGelesen = false
    private static var gestartet = false
    private static var videoSuche: AVCaptureDevice.DiscoverySession?
    private static var videoBeobachter: NSKeyValueObservation?
    private static var tonLauscher: AudioObjectPropertyListenerBlock?
    /// einmal beim Start (Hauptfaden, kehrt sofort zurück): Listen im Hintergrund lesen und aktuell halten
    static func starte() {
        sperre.lock(); let schon = gestartet; gestartet = true; sperre.unlock()
        guard !schon else { return }
        q.async {
            liesTon(erstes: true)
            var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let b: AudioObjectPropertyListenerBlock = { _, _ in q.async { liesTon(erstes: false) } }
            tonLauscher = b
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, tonLauscherQ, b)
            let s = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified)
            videoSuche = s
            videoBeobachter = s.observe(\.devices, options: [.initial, .new]) { _, c in
                guard let neu = c.newValue else { return }
                sperre.lock(); _video = neu; videoGelesen = true; sperre.unlock()
            }
            if !videoGelesen { let v = s.devices; sperre.lock(); _video = v; videoGelesen = true; sperre.unlock() }
        }
    }
    private static func liesTon(erstes: Bool) {
        let t0 = CACurrentMediaTime()
        let (ein, aus) = caGeraete()
        let ms = (CACurrentMediaTime() - t0) * 1000
        sperre.lock(); let altEin = _ein; _ein = ein; _aus = aus; tonGelesen = true; sperre.unlock()
        if ms > 250 { protokoll("Ton-Protokoll: Geräteliste lesen dauerte \(Int(ms)) ms (Core Audio beschäftigt – Oberfläche lief weiter)") }
        guard !erstes else { return }
        // An- und Abmelden der Tongeräte (z. B. Karte beim Direktweg) – je Gerät eine Zeile
        for w in altEin where !ein.contains(where: { $0.uniqueID == w.uniqueID }) { protokoll("Ton-Protokoll: Tongerät abgemeldet – \(w.localizedName)") }
        for n in ein where !altEin.contains(where: { $0.uniqueID == n.uniqueID }) { protokoll("Ton-Protokoll: Tongerät angemeldet – \(n.localizedName)") }
    }
    static var tonEingaenge: [TonEingang] { sperre.lock(); defer { sperre.unlock() }; return _ein }
    static var tonAusgaenge: [(uid: String, name: String)] { sperre.lock(); defer { sperre.unlock() }; return _aus }
    /// Ausgabeliste schon einmal gelesen? (vorher ist „fehlt in der Liste“ keine Aussage)
    static var tonBekannt: Bool { sperre.lock(); defer { sperre.unlock() }; return tonGelesen }
    static var video: [AVCaptureDevice] {
        sperre.lock(); let v = _video, da = videoGelesen; sperre.unlock()
        if da { return v }
        // nur ganz am Anfang (Hintergrund-Lesen noch nicht fertig, Karte noch bei macOS): einmal selbst fragen
        starte()
        let s = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified).devices
        sperre.lock(); if !videoGelesen { _video = s }; let w = _video; sperre.unlock()
        return w
    }
}

func tonEingaenge() -> [TonEingang] { Geraetelisten.tonEingaenge }

func caString(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
    var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var s = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    var v: Unmanaged<CFString>?
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &s, &v) == noErr, let w = v else { return nil }
    return w.takeRetainedValue() as String
}

/// Ausgabegeräte (Core-Audio-UID, Name) – gemerkt, siehe Geraetelisten
func tonAusgaenge() -> [(uid: String, name: String)] { Geraetelisten.tonAusgaenge }

/// Ein- und Ausgabegeräte direkt aus Core Audio – NUR auf der Warteschlange der Gerätelisten aufrufen
private func caGeraete() -> (ein: [TonEingang], aus: [(uid: String, name: String)]) {
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var s: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &s)
    var ids = [AudioDeviceID](repeating: 0, count: Int(s) / MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &s, &ids)
    var ein: [TonEingang] = [], aus: [(String, String)] = []
    func hat(_ id: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Bool {
        var sa = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var ss: UInt32 = 0
        AudioObjectGetPropertyDataSize(id, &sa, 0, nil, &ss)
        return ss > 0
    }
    for id in ids {
        guard let uid = caString(id, kAudioDevicePropertyDeviceUID), let name = caString(id, kAudioObjectPropertyName) else { continue }
        if hat(id, kAudioDevicePropertyScopeInput) { ein.append(TonEingang(uniqueID: uid, localizedName: name)) }
        if hat(id, kAudioDevicePropertyScopeOutput) { aus.append((uid, name)) }
    }
    // wie früher bei AVFoundation: eingebautes Mikrofon zuerst
    ein.sort { ($0.uniqueID == "BuiltInMicrophoneDevice" ? 0 : 1) < ($1.uniqueID == "BuiltInMicrophoneDevice" ? 0 : 1) }
    return (ein, aus)
}

// MARK: - Aufnahme

final class Aufnahme: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let anzeige = AVSampleBufferDisplayLayer()
    /// Wurzel-Ebene ohne Hintergrund: im Metal-Weg ist nur die Metal-Ebene sichtbar,
    /// damit macOS im Vollbild direkt auf den Bildschirm ausgeben kann (ohne Zusammensetzen).
    let wurzel = CALayer()
    let metal = MetalBild()
    /// "system" = macOS zeichnet, "metal" = eigener Metal-Weg mit VSync, "metal-frei" = Metal ohne VSync
    private(set) var darstellung = "system"
    private(set) var bildschirmMs = 0.0
    private(set) var bildschirmTakt = ""
    private let ausgabe = AVCaptureVideoDataOutput()
    private let ton = Tonweg()
    /// Video aufnehmen und Clips (aufnahmevideo.swift): bekommt jedes Bild nach dem Anzeigen
    let video = Videoaufnahme()
    /// Weitergabe an Bypass Studio (bildbruecke.swift): ohne Abnehmer je Bild nur eine atomare Abfrage
    let weitergabe = Bildweitergabe()
    func tonMitschnitt(_ z: inout (ring: ObjectIdentifier?, pos: Int)) -> (daten: [Float], rate: Double) { ton.mitschnittLesen(&z) }
    private let warteschlange = DispatchQueue(label: "zockfenster.video", qos: .userInteractive)
    private var videoEingang: AVCaptureDeviceInput?

    private(set) var geraet: AVCaptureDevice?
    private(set) var tonGeraet: TonEingang?
    private(set) var modus: Modus?
    var farbkorrektur = ud.object(forKey: "farbkorrektur") as? Bool ?? true

    private var bilderInSekunde = 0
    /// Kartentest: Bilder zählen und größte Lücke (geschrieben auf der Video-Warteschlange, gelesen vom Hauptfaden)
    private(set) var testBilder = 0
    /// macOS-Weg: Modus wird gerade umgestellt, das erste neue Bild fehlt noch (0 = nichts offen) – für die Ladeanzeige
    private(set) var umstellungSeit = 0.0
    private(set) var testLuecke = 0.0
    private var testLetztes = 0.0
    func testLueckeZuruecksetzen() { warteschlange.async { self.testLuecke = 0; self.testLetztes = 0 } }
    /// während des Kartentests keine Neustarts durch den Wächter
    var testLaeuft = false
    private var sekundenStart = CACurrentMediaTime()
    private var verzoegerungSumme = 0.0
    var messung: ((Int, Double) -> Void)?
    /// Spiel-Bildrate aus den Kartenbildern (metalbild.swift SpielTakt); läuft nur, solange die Anzeige im Bild an ist
    let spielTakt = SpielTakt()
    var spielTaktAn = false

    override init() {
        super.init()
        anzeige.videoGravity = .resizeAspect
        anzeige.backgroundColor = NSColor.black.cgColor
        anzeige.preventsDisplaySleepDuringVideoPlayback = true
        anzeige.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        wurzel.addSublayer(anzeige)
        if let m = metal { wurzel.addSublayer(m.schicht) }
        metal?.debanding = ud.object(forKey: "debanding") as? Bool ?? true
        metal?.bildkurve = ud.string(forKey: "bildkurve") ?? "2.2"
        metal?.farbraum = ud.string(forKey: "farbraum") ?? "srgb"
        setzeDarstellung(ud.string(forKey: "darstellung") ?? "metal-frei")
        // Farbbereich/Matrix/Kurve erkennt Metal selbst (metalbild.swift FarbErkennung, mit Hysterese) und meldet hier
        metal?.farbGeaendert = { [weak self] info in
            guard let self else { return }
            if info.bereich != self.erkannterBereich {
                self.erkannterBereich = info.bereich
                protokoll("Farbbereich: \(info.bereich) (\(info.bereichQuelle)) · \(info.matrix) · \(info.kurve) · \(info.bits) Bit" + (self.farbbereich == "auto" ? " (automatisch)" : ", eingestellt: \(self.farbbereich)"))
            }
            self.wendeBereichAn()
            self.farbMeldung?(info)
        }
        wendeBereichAn()
        wendeBitAn()
        ausgabe.alwaysDiscardsLateVideoFrames = true
        ausgabe.setSampleBufferDelegate(self, queue: warteschlange)
        session.beginConfiguration()
        if session.canAddOutput(ausgabe) { session.addOutput(ausgabe) }
        session.commitConfiguration()
        ton.lautstaerke = ud.object(forKey: "lautstaerke") as? Float ?? 1.0
        // Liste wird im Hintergrund gelesen (Geraetelisten) – noch unbekannt: gemerkte Ausgabe übernehmen; fehlt das Gerät
        // wirklich, spielt der Tonweg auf der Systemausgabe und wechselt, sobald es wieder da ist
        Geraetelisten.starte()
        if let uid = ud.string(forKey: "tonAusgabe"), !Geraetelisten.tonBekannt || tonAusgaenge().contains(where: { $0.uid == uid }) { gewaehlteAusgabe = uid }
    }

    static func videoGeraete() -> [AVCaptureDevice] { Geraetelisten.video }

    static func passenderTon(zu video: AVCaptureDevice) -> TonEingang? {
        let stamm = video.localizedName.replacingOccurrences(of: "-Video", with: "")
        return tonEingaenge().first { $0.localizedName.hasPrefix(stamm) }
    }

    /// Karte ist weg (abgesteckt/USB-Aussetzer): Eingänge lösen, damit sie beim Einstecken neu geöffnet wird
    /// (29.11.: auf der Sitzungs-Warteschlange – im Moment des Abmeldens wartet AVFoundation dabei auf den Treiber)
    func geraetWeg() {
        let v = videoEingang
        videoEingang = nil; geraet = nil
        setzeTon(nil)
        warteschlange.async { self.qZiel = nil }
        guard let v else { return }
        warteschlange.async { self.session.beginConfiguration(); self.session.removeInput(v); self.session.commitConfiguration() }
    }

    /// Direktweg übernimmt die Karte (29.11.): Sitzung anhalten und Eingang lösen – beides auf der Sitzungs-Warteschlange,
    /// nicht auf dem Hauptfaden (AVFoundation wartet dabei auf den Kartentreiber). Reihenfolge wie beim Abziehen:
    /// erst den Strom anhalten, dann den Eingang lösen (gibt das Gerät bei macOS frei), dann `fertig` auf dem Hauptfaden.
    func freigebenFuerDirekt(_ fertig: @escaping () -> Void) {
        let v = videoEingang
        videoEingang = nil; geraet = nil
        // Ton der Karte zuerst schließen (Ton-Steuerung, nicht der Hauptfaden), erst dann die Sitzung anhalten und
        // übernehmen: die Übernahme meldet die Karte am USB neu an, dabei verschwindet auch ihr Tongerät
        tonGeraet = nil; netzTonRate = nil
        ton.stoppe {
            self.warteschlange.async {
                self.qZiel = nil
                self.session.stopRunning()
                if let v { self.session.beginConfiguration(); self.session.removeInput(v); self.session.commitConfiguration() }
                DispatchQueue.main.async(execute: fertig)
            }
        }
    }
    /// 10 Bit: AVFoundation-Sitzung ganz anhalten, damit macOS die Karte nach dem Neuanmelden nicht sofort wieder öffnet
    func sitzungAnhalten(_ fertig: @escaping () -> Void) {
        warteschlange.async { self.session.stopRunning(); DispatchQueue.main.async(execute: fertig) }
    }
    func starte(geraet neu: AVCaptureDevice, modus gewuenscht: Modus?) throws {
        let gleichesGeraet = neu.uniqueID == geraet?.uniqueID
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if neu.uniqueID != geraet?.uniqueID {
            if let v = videoEingang { session.removeInput(v); videoEingang = nil }
            let eingang = try AVCaptureDeviceInput(device: neu)
            guard session.canAddInput(eingang) else { throw NSError(domain: "Bypass", code: 1, userInfo: [NSLocalizedDescriptionKey: "The device can’t be opened."]) }
            session.addInput(eingang)
            videoEingang = eingang
            geraet = neu
            letztesBild = CACurrentMediaTime(); neustartAb = letztesBild + 5; zuWenig = 0   // Anlaufzeit für den Wächter
        }

        let liste = modi(von: neu)
        let ziel = liste.first { $0.0 == gewuenscht }
            ?? liste.first { $0.0.breite == 1920 && $0.0.hoehe == 1080 && $0.0.fpsGanz == 120 }
            ?? liste.first { $0.0.breite == 1920 && $0.0.hoehe == 1080 && $0.0.fpsGanz == 60 }
            ?? liste.last
        if let (m, f) = ziel {
            // Leere Einstellungen = Bild genau so, wie die Karte es liefert.
            // (Ein Pixelformat hier lässt macOS sonst selbst ein anderes Kartenformat wählen.)
            ausgabe.videoSettings = [:]
            // zeichnet Metal das Format der Karte nicht: macOS auf 420v umrechnen lassen (sonst bliebe das Bild schwarz)
            let fd = f.formatDescription
            if darstellung != "system", !MetalBild.gezeichneteFormate.contains(CMFormatDescriptionGetMediaSubType(fd)) {
                ausgabe.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            }
            let nurModus = gleichesGeraet && session.isRunning
            modus = m
            metal?.farbErkennung.zuruecksetzen(); systemFarbe.zuruecksetzen()
            // eigene Kopie für die Video-Warteschlange (29.11.: vorher lasen Warteschlange und Hauptfaden dieselben Felder ohne Sperre)
            let z = (g: neu, m: m, f: f)
            if nurModus {
                // nur der Modus ändert sich (Einstellungen, Kartentest): Format auf der Sitzungs-Warteschlange setzen – das
                // Umschalten der Karte dauert bis über 1 s und blockierte sonst die Oberfläche (29.11.: im Kartentest 260–780 ms
                // je Modus, Seite „Quelle“). Der Kartentest wartet über `umstellungSeit`, bis der neue Modus wirklich Bilder liefert.
                let ab = CACurrentMediaTime(), titel = m.titel
                umstellungSeit = ab
                warteschlange.async {
                    self.qZiel = z; self.qUmstellen = true
                    do { try self.stelleEin() } catch { protokoll("Fehler beim Umstellen auf \(titel): \(error.localizedDescription)") }
                    self.meldeWirksam(ab: ab, nach: self.testBilder, titel: titel)
                }
            } else {
                try Aufnahme.stelleEin(z)
                warteschlange.async { self.qZiel = z }
            }
            aktualisiereVsync()
        }
        anzeige.sampleBufferRenderer.flush()
        if !session.isRunning {
            warteschlange.async {
                self.session.startRunning()
                // macOS setzt beim Start gern die Bildrate zurück – danach erneut festlegen
                try? self.stelleEin()
                if let g = self.qZiel?.g { protokoll("nach Start: " + fpsText(g)) }
            }
        }
    }

    /// Gerät, Modus und Format, wie sie die Video-Warteschlange sieht – NUR auf `warteschlange` lesen und schreiben
    private var qZiel: (g: AVCaptureDevice, m: Modus, f: AVCaptureDevice.Format)?
    /// Warteschlange stellt gerade um (bis das erste neue Bild da ist): keine zweite „Bildrate verstellt“-Korrektur
    private var qUmstellen = false
    /// zuletzt „Bildrate verstellt“ (macOS hat die Rate des Formats zurückgesetzt) – der Wächter schiebt das dann nicht der Quelle zu
    private var bildrateVerstelltUm = 0.0
    /// Farbbereich im macOS-Weg ohne Metal (Metal misst selbst, metalbild.swift FarbErkennung)
    private let systemFarbe = FarbErkennung()
    private var vrrWaechter = VrrWaechter()
    /// Zeitlog: erstes Bild nach dem Umstellen (läuft auf der Warteschlange, wo auch die Bilder gezählt werden)
    private func meldeWirksam(ab: Double, nach n: Int, titel: String) {
        func fertig() { qUmstellen = false; DispatchQueue.main.async { if self.umstellungSeit == ab { self.umstellungSeit = 0 } } }
        if testBilder > n { protokoll("Einstellung wirksam nach \(Int(((CACurrentMediaTime() - ab) * 1000).rounded())) ms (macOS-Weg, \(titel))"); fertig(); return }
        if CACurrentMediaTime() - ab > 6 { fertig(); return }
        warteschlange.asyncAfter(deadline: .now() + 0.01) { self.meldeWirksam(ab: ab, nach: n, titel: titel) }
    }
    private var statusZaehler = 0
    /// an den Zeichenweg weitergeben: der Apple-Zeitplan rechnet nur im Fenster die Fenster-Reserve dazu (30.11.)
    var vollbild = false { didSet { metal?.vollbild = vollbild } }
    /// vom Fenster gesetzt: Bildschirm hat VRR-Bereich und Fenster ist im Vollbild
    var vrrAktiv = false { didSet { aktualisiereVsync() } }
    /// höchste Bildwiederholrate des Bildschirms (vom Fenster gesetzt)
    var bildschirmMaxHz = 120.0
    /// Meldung an die Oberfläche (Hinweis im Bild)
    var meldung: ((String) -> Void)?
    /// erkannte Farbe hat sich geändert (Hauptfaden) – für die Einstellungen
    var farbMeldung: ((FarbInfo) -> Void)?
    /// nach Modus-/Formatwechsel oder Bildraten-Einbruch: Farbe neu messen
    func farbeNeuMessen() { metal?.farbErkennung.zuruecksetzen(); systemFarbe.zuruecksetzen() }
    /// Karte ganz neu öffnen (Eingang lösen und neu anlegen) – wenn ein Neustart der Session nicht hilft
    var neuOeffnen: (() -> Void)?
    private var keinBildNeustarts = 0
    /// Wächter hat „kein Signal, warte ruhig“ schon gemeldet (je Ausfall einmal)
    private var ruheGemeldet = false
    private var laufNeustarts = 0
    private var laufNeustartAb = 0.0
    var tonMeldung: ((String) -> Void)? { get { ton.meldung } set { ton.meldung = newValue } }
    /// VSync nur mit echtem VRR. „Automatisch“: VRR nur, wenn die Quelle unter der Obergrenze des Bildschirms
    /// liegt (z. B. 60 Hz) – bei 120 Hz an der Grenze staut VSync (gemessen +13 ms), dann direkt.
    func aktualisiereVsync() {
        // Direktweg: kein macOS-Modus → Bildrate der Quelle aus dem Zeichenweg (vom Direktweg gesetzt)
        // Fortnite-120 (Log 1.12. 14:51:54–14:59:50, alle 2 s „Karte liefert 59.9 Bilder/s“): `modus` stammt vom macOS-Weg und
        // bleibt nach dem Wechsel in den Direktweg stehen – er überschrieb dann die Bildrate des Direktwegs (120 statt 60).
        // Nur gelten lassen, solange der macOS-Weg das Gerät wirklich hat.
        let macModus = geraet != nil ? modus : nil
        let quelle = macModus?.fps ?? metal?.quelleHz ?? 60
        let unterGrenze = quelle < bildschirmMaxHz - 2
        if let m = macModus { metal?.quelleHz = m.fps }
        // „Metal direkt“ auch ohne Risse: liegt die Quelle unter der Obergrenze und ist VRR da, zeigt der Bildschirm
        // jedes Bild sofort, wenn es fertig ist – Synchronisation kostet dann praktisch nichts. Nur an der Obergrenze (120 Hz) bleibt es frei.
        metal?.vsync = vrrAktiv && (darstellung == "metal-vrr" || ((darstellung == "metal-auto" || darstellung == "metal-frei") && unterGrenze))
    }
    /// "auto", "begrenzt", "voll"
    var farbbereich = ud.string(forKey: "farbbereich") ?? "auto"
    private(set) var erkannterBereich = "begrenzt"

    /// 10 Bit: "auto" = nur im Vollbild, "an", "aus"
    func wendeBitAn() {
        let w = ud.string(forKey: "zehnBit") ?? "auto"
        metal?.zehnBit = w == "an" || (w == "auto" && vollbild)
    }
    func wendeBereichAn() {
        metal?.vollerBereich = (bereichFest ?? (farbbereich == "auto" ? erkannterBereich : farbbereich)) == "voll"
    }
    private var letztesBild = CACurrentMediaTime()
    private var zuWenig = 0
    private var neustartsWenig = 0
    private var tauschVersuche: [String: Int] = [:]
    private var quelleBegrenzt: Set<String> = []
    private var letzteFps = 0
    private var neustartAb = 0.0

    /// Wächter: kommt kein Bild mehr oder viel zu wenige, Karte neu anstoßen.
    func pruefe() {
        // Auch wenn die Session nach einem Neustart gar nicht mehr läuft, weiter versuchen
        guard geraet != nil, let m = modus, !testLaeuft else { return }
        let jetzt = CACurrentMediaTime()
        guard jetzt > neustartAb else { return }
        if !session.isRunning {
            // läuft sie nach einem Neustart immer noch nicht: mit wachsendem Abstand (5 · 10 · 20 · 40 · 60 s) statt alle 5 s
            guard jetzt > laufNeustartAb else { return }
            laufNeustarts += 1
            laufNeustartAb = jetzt + min(60, 5 * pow(2, Double(laufNeustarts - 1)))
            protokoll("Wächter: Session läuft nicht – neu starten (Versuch \(laufNeustarts))")
            neustart(); return
        }
        laufNeustarts = 0
        if jetzt - letztesBild < 1 { keinBildNeustarts = 0; ruheGemeldet = false }
        if jetzt - letztesBild > 2 {
            // Kein Bild heißt fast immer: kein Signal (Konsole aus/Ruhemodus, anderer HDMI-Eingang). Das ist kein Defekt –
            // die Karte bleibt offen und Bypass wartet ruhig, bis wieder Bilder kommen. Nur EINMAL je Ausfall die Session
            // neu anstoßen (falls USB sich verschluckt hat). Früher: alle paar Sekunden Neustart und Karte neu öffnen →
            // Kamera-/Mikrofon-Symbol von macOS sprang dauernd an und aus. Echte Fehler melden sich über
            // runtimeErrorNotification bzw. wasDisconnected und werden dort neu verbunden.
            if keinBildNeustarts == 0 {
                keinBildNeustarts = 1
                protokoll("Wächter: seit \(String(format: "%.1f", jetzt - letztesBild)) s kein Bild – Session einmal neu anstoßen")
                DispatchQueue.main.async { self.meldung?("No picture – restarting the card …") }
                neustart()
            } else if !ruheGemeldet {
                ruheGemeldet = true
                protokoll("Wächter: weiter kein Bild – vermutlich kein Signal. Karte bleibt offen, keine weiteren Neustarts bis wieder Bilder kommen")
            }
            return
        } else if zuWenig >= 3 {
            if quelleBegrenzt.contains(m.schluessel) { zuWenig = 0; return }   // Quelle schickt weniger – nichts zu reparieren
            neustartsWenig += 1
            if neustartsWenig >= 2, let g = geraet {
                tauschVersuche[m.schluessel, default: 0] += 1
                // Beide Varianten probiert und es kommt stabil etwa die Hälfte → die Quelle (PS5) schickt selbst weniger
                let anteil = Double(letzteFps) / Double(max(1, m.fpsGanz))
                // Fortnite-120 (Log 1.12. 14:50–14:51): macOS setzte 1080p120 immer wieder auf 30 Hz zurück, der Wächter hielt das
                // für „Quelle schickt nur 68 Hz“ – der Direktweg bekam von derselben Quelle danach 119,9 Bilder/s
                if tauschVersuche[m.schluessel, default: 0] > 2 && anteil < 0.9 && jetzt - bildrateVerstelltUm < 60 {
                    quelleBegrenzt.insert(m.schluessel)
                    protokoll("Wächter: macOS stellt die Bildrate von \(m.titel) immer wieder zurück (nicht die Quelle) – keine weiteren Neustarts, Direktweg empfohlen")
                    let hz = m.fpsGanz
                    DispatchQueue.main.async { self.meldung?("macOS limits \(hz) Hz – try Direct mode") }
                    zuWenig = 0; neustartsWenig = 0
                    return
                }
                if tauschVersuche[m.schluessel, default: 0] > 2 && anteil > 0.4 && anteil < 0.9 {
                    quelleBegrenzt.insert(m.schluessel)
                    protokoll("Wächter: Quelle liefert nur \(letzteFps) Hz bei \(m.titel) – keine weiteren Neustarts")
                    let fps = letzteFps, soll = m.fpsGanz
                    DispatchQueue.main.async {
                        if anteil < 0.6 { self.meldung?("Console sends only \(fps) Hz") }
                        else { self.meldung?("Card delivers \(fps) of \(soll) fps – check console output") }
                    }
                    zuWenig = 0; neustartsWenig = 0
                    return
                }
                // Neustart hilft nicht → andere Variante der Karte für diesen Modus nehmen
                var t = Set(ud.stringArray(forKey: "varianteTausch") ?? [])
                if t.contains(m.schluessel) { t.remove(m.schluessel) } else { t.insert(m.schluessel) }
                ud.set(Array(t), forKey: "varianteTausch")
                protokoll("Wächter: \(m.titel) bleibt zu langsam – wechsle auf die andere Kartenvariante")
                DispatchQueue.main.async { self.meldung?("Too few frames – switching mode") }
                neustartsWenig = 0; zuWenig = 0; neustartAb = jetzt + 5
                try? starte(geraet: g, modus: m)
            } else {
                protokoll("Wächter: zu wenige Bilder für \(m.titel) – Karte neu starten")
                DispatchQueue.main.async { self.meldung?("Too few frames – restarting the card …") }
                neustart()
            }
        }
    }
    private func neustart() {
        neustartAb = CACurrentMediaTime() + 5; zuWenig = 0
        warteschlange.async {
            self.session.stopRunning()
            self.session.startRunning()
            try? self.stelleEin()
            self.letztesBild = CACurrentMediaTime()
        }
    }
    private var letztePts = CMTime.invalid
    private var aussetzer = 0
    private var groessteLuecke = 0.0
    /// nur auf der Video-Warteschlange (liest die eigene Kopie)
    func stelleEin() throws {
        guard let z = qZiel else { return }
        try Aufnahme.stelleEin(z)
    }
    private static func stelleEin(_ z: (g: AVCaptureDevice, m: Modus, f: AVCaptureDevice.Format)) throws {
        let (g, m, f) = z
        try g.lockForConfiguration()
        if g.activeFormat != f { g.activeFormat = f }
        // genau die Bildrate aus der Liste der Karte nehmen
        if let r = f.videoSupportedFrameRateRanges.first(where: { Int($0.maxFrameRate.rounded()) == m.fpsGanz }) {
            g.activeVideoMinFrameDuration = r.minFrameDuration
            g.activeVideoMaxFrameDuration = r.minFrameDuration
        }
        g.unlockForConfiguration()
        protokoll("eingestellt \(m.titel): " + fpsText(g))
    }

    func setzeDarstellung(_ d: String) {
        // "Metal mit VSync" staute gemessen die Bilder (bis 59 ms) – deshalb gibt es nur noch Metal direkt
        let neu = metal == nil ? "system" : (["system", "metal-frei", "metal-vrr", "metal-auto"].contains(d) ? d : "metal-frei")
        darstellung = neu
        ud.set(neu, forKey: "darstellung")
        CATransaction.begin(); CATransaction.setDisableActions(true)
        metal?.schicht.isHidden = neu == "system"
        anzeige.isHidden = neu != "system"
        anzeige.frame = wurzel.bounds
        metal?.schicht.frame = wurzel.bounds
        CATransaction.commit()
        // VSync nur, wenn VRR wirklich geht – sonst staut VSync die Bilder (gemessen 36–38 ms statt 12)
        aktualisiereVsync()
        if neu != "system" { anzeige.sampleBufferRenderer.flush() }
        protokoll("Darstellung: \(neu)")
    }

    /// Einstellungen offen: Spielbild dahinter neutral unscharf (keine Sättigung, keine Tönung; die Abdunklung kommt
    /// weiter von passeGrundAn). Metal-Weg: MPS-Gauß im eigenen Zeichnen (metalbild.swift).
    /// macOS-Weg (AVSampleBufferDisplayLayer, kein eigenes Zeichnen): privater CoreAnimation-Filter „gaussianBlur“ direkt
    /// auf der Video-Ebene – nur Weichzeichnen, kein Vibrancy-Material (privat, für diese App in Ordnung).
    private(set) var hintergrundUnscharf = false
    func setzeHintergrundUnscharf(_ an: Bool) {
        guard an != hintergrundUnscharf else { return }
        hintergrundUnscharf = an
        let sofort = Bewegung.ruhig
        metal?.setzeHintergrundUnscharf(an, sofort: sofort)
        systemUnschaerfe(an && darstellung == "system", sofort: sofort)
    }
    private func systemUnschaerfe(_ an: Bool, sofort: Bool) {
        let pfad = "filters.weich.inputRadius"
        let radius = CGFloat(MetalBild.weichSigmaPunkte)
        let hat = anzeige.filters?.isEmpty == false
        if an {
            anzeige.removeAnimation(forKey: "weich")
            guard let klasse = NSClassFromString("CAFilter") as? NSObject.Type,
                  let f = klasse.perform(NSSelectorFromString("filterWithType:"), with: "gaussianBlur")?.takeUnretainedValue() as? NSObject else { return }
            f.setValue("weich", forKey: "name")
            f.setValue(radius, forKey: "inputRadius")
            f.setValue(true, forKey: "inputNormalizeEdges")   // Ränder nicht dunkel
            CATransaction.begin(); CATransaction.setDisableActions(true)
            anzeige.filters = [f]
            CATransaction.commit()
            if !sofort {
                let a = CABasicAnimation(keyPath: pfad)
                a.fromValue = 0; a.toValue = radius; a.duration = 0.22; a.timingFunction = Bewegung.kurve
                anzeige.add(a, forKey: "weich")
            }
        } else if !an && hat {
            let gen = anzeige.filters?.first.map { ObjectIdentifier($0 as AnyObject) }
            let weg = { [weak self] in
                guard let self, self.anzeige.filters?.first.map({ ObjectIdentifier($0 as AnyObject) }) == gen, !self.hintergrundUnscharf else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true); self.anzeige.filters = nil; self.anzeige.removeAnimation(forKey: "weich"); CATransaction.commit()
            }
            if sofort { weg(); return }
            CATransaction.begin()
            CATransaction.setCompletionBlock(weg)
            let a = CABasicAnimation(keyPath: pfad)
            a.fromValue = radius; a.toValue = 0; a.duration = 0.18; a.timingFunction = Bewegung.weg
            a.fillMode = .forwards; a.isRemovedOnCompletion = false
            anzeige.add(a, forKey: "weich")
            CATransaction.commit()
        }
    }

    /// nil = Ton aus
    private var gewaehlteAusgabe: String?

    func setzeTon(_ g: TonEingang?) {
        tonGeraet = g; netzTonRate = nil
        // läuft derselbe Eingang schon: nicht schließen und neu öffnen (sonst springt das Mikrofon-Symbol von macOS) –
        // geprüft wird auf der Ton-Steuerung (Core Audio), nicht hier auf dem Hauptfaden
        ton.starteWennNoetig(eingabe: g?.uniqueID, ausgabe: gewaehlteAusgabe)
    }
    /// Fernspiel: Ton kommt vom Netz (PCM über netzTon) statt von einem Gerät; nil = aus
    private(set) var netzTonRate: Double?
    /// "netz" = PS (Opus vom Netz), "xbox" = eigenes WebRTC-Tongerät (xbox.swift, lokal getaktet), "usb" = Direktweg-USB-Ton
    private var netzTonArt = "netz"
    func setzeNetzTon(_ rate: Double?, xbox: Bool = false) {
        tonGeraet = nil; netzTonRate = rate; netzTonArt = xbox ? "xbox" : "netz"
        ton.starte(eingabe: tonQuelle, ausgabe: gewaehlteAusgabe)
    }
    func netzTon(_ p: UnsafePointer<Int16>, frames: Int, kanaele: Int) { ton.netzSchreiben(p, frames: frames, kanaele: kanaele) }
    /// Direktweg mit USB-Ton (usbton.swift): Ton kommt selbst gelesen von der Karte („usb:48000“), kein Core-Audio-Eingang
    func setzeUsbTon(rate: Double) {
        tonGeraet = nil; netzTonRate = rate; netzTonArt = "usb"
        ton.starte(eingabe: tonQuelle, ausgabe: gewaehlteAusgabe)
    }
    /// läuft auf der USB-Ton-Warteschlange (nicht dem Hauptfaden)
    func usbTon(_ p: UnsafePointer<Float>, frames: Int, zeit: UInt64) { ton.usbSchreiben(p, frames: frames, zeit: zeit) }
    /// "netz", "xbox", "usb" oder nil (Gerät bzw. aus)
    var tonQuelleArt: String? { netzTonRate == nil ? nil : netzTonArt }
    private var tonQuelle: String? { netzTonRate.map { "\(netzTonArt):\(Int($0))" } ?? tonGeraet?.uniqueID }
    /// fester Farbbereich (Fernspiel: Videostrom ist immer begrenzt) – sonst automatisch erkannt
    var bereichFest: String? { didSet { wendeBereichAn() } }

    var tonAusgabe: String? {
        get { gewaehlteAusgabe }
        set { gewaehlteAusgabe = newValue; ud.set(newValue, forKey: "tonAusgabe"); ton.starte(eingabe: tonQuelle, ausgabe: newValue) }
    }

    func setzeTonStufe(_ stufe: Int, gleicheRate: Bool) {
        ton.stufe = stufe; ton.gleicheRate = gleicheRate
        ud.set(stufe, forKey: "tonStufe"); ud.set(gleicheRate, forKey: "tonGleicheRate")
        ton.starte(eingabe: tonQuelle, ausgabe: gewaehlteAusgabe)
    }
    var tonStufe: Int { ton.stufe }
    var tonVerzoegerung: Double {
        get { ton.verzoegerungMs }
        set { ton.verzoegerungMs = max(0, min(100, newValue)); ud.set(ton.verzoegerungMs, forKey: "tonVerzoegerung") }
    }
    var tonGleicheRate: Bool { ton.gleicheRate }
    /// Spitzenpegel links/rechts seit dem letzten Abruf (für die Pegel-Anzeige in den Einstellungen)
    var tonPegel: (links: Float, rechts: Float) { ton.holePegel() }

    func tonBeenden() { ton.beenden(frist: 0.5) }
    /// Equalizer (tonweg.swift): Setzen speichert selbst („tonEQ“) und wirkt weich auf allen Quellen
    var tonEQ: TonEQEinstellung { get { ton.eq } set { ton.eq = newValue } }
    var tonSpektrumAn: Bool { get { ton.spektrumAn } set { ton.spektrumAn = newValue } }
    func tonSpektrum() -> [Float] { ton.spektrum() }
    func tonPegelminderung() -> Float { ton.holePegelminderung() }
    var lautstaerke: Float {
        get { ton.lautstaerke }
        set { ton.lautstaerke = max(0, min(4, (newValue * 20).rounded() / 20)); ud.set(ton.lautstaerke, forKey: "lautstaerke") }
    }

    /// Sekunden seit dem letzten Kartenbild (für „Warte auf Bild …“)
    var sekundenOhneBild: Double { CACurrentMediaTime() - letztesBild }
    /// Bildschirmfoto im direkten Weg: das nächste Kartenbild (nur auf der Video-Warteschlange benutzt)
    private var fotoWunsch: ((CGImage?) -> Void)?
    /// Bildschirmfoto vom nächsten echten Bild. Im verbesserten Metal-Weg das RGB-Bild von dort, sonst das Kartenbild.
    func bildschirmfoto(_ fertig: @escaping (CGImage?) -> Void) {
        // nur das erste Ergebnis zählt (verbesserter Weg oder Kartenbild als Ersatz)
        let sperre = NSLock(); var fertigSchon = false
        let einmal: (CGImage?) -> Void = { bild in
            sperre.lock(); let erst = !fertigSchon; fertigSchon = true; sperre.unlock()
            if erst { fertig(bild) }
        }
        if darstellung != "system", let m = metal, m.nimmBildschirmfoto(einmal) {
            // Standbild mit Zwischenbildern: alle Kartenbilder sind Doppel, es kommt kein echtes Bild → dann das Kartenbild
            warteschlange.asyncAfter(deadline: .now() + 0.4) {
                sperre.lock(); let offen = !fertigSchon; sperre.unlock()
                if offen { self.fotoWunsch = einmal }
            }
            return
        }
        warteschlange.async { self.fotoWunsch = einmal }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        bildEmpfangen(sb)
    }
    /// Testbild statt Karte: Bilder laufen genau den gleichen Weg wie die der Karte
    func testbildEmpfangen(_ sb: CMSampleBuffer) { warteschlange.async { self.bildEmpfangen(sb) } }
    var testbildAn = false
    /// Name der Quelle in der Messzeile ohne macOS-Modus („Direktweg … (Modus, HDR)“, „Remote Play“, „Testbild“) – vom Hauptfaden gesetzt
    private let messNameSperre = NSLock()
    private var _messName = "Testbild"
    var messName: String {
        get { messNameSperre.lock(); defer { messNameSperre.unlock() }; return _messName }
        set { messNameSperre.lock(); _messName = newValue; messNameSperre.unlock() }
    }
    func bildEmpfangen(_ sb: CMSampleBuffer) {
        if let f = fotoWunsch, let pb = CMSampleBufferGetImageBuffer(sb) {
            fotoWunsch = nil
            let bild = CIImage(cvPixelBuffer: pb)
            DispatchQueue.global(qos: .utility).async { f(CIContext().createCGImage(bild, from: bild.extent)) }
        }
        // Die Karte meldet SMPTE-240M als Kurve – für Spiele ist Rec.709 richtig
        let istZehn = CMSampleBufferGetImageBuffer(sb).map { CVPixelBufferGetPixelFormatType($0) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange } ?? false
        if farbkorrektur, !istZehn, let pb = CMSampleBufferGetImageBuffer(sb) {
            CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        }
        // Sofort anzeigen, ohne Zeitplan
        if let anh = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true), CFArrayGetCount(anh) > 0 {
            let d = unsafeBitCast(CFArrayGetValueAtIndex(anh, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        if darstellung != "system", let m = metal {
            m.zeichne(sb)
        } else {
            let r = anzeige.sampleBufferRenderer
            if r.status == .failed { r.flush() }
            r.enqueue(sb)
        }
        // erst angezeigt, dann an die Aufnahme (die reicht nur weiter, kodiert auf eigener Warteschlange)
        if let pb = CMSampleBufferGetImageBuffer(sb) { video.bild(pb); weitergabe.bild(pb, CMSampleBufferGetPresentationTimeStamp(sb)) }
        // Spiel-Bildrate (neue Bilder statt Signalrate) – erst nach der Übergabe an die Anzeige, nur mit Anzeige im Bild
        if spielTaktAn, let pb = CMSampleBufferGetImageBuffer(sb) {
            spielTakt.bild(pb, pts: CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)), signalHz: qZiel?.m.fps ?? metal?.quelleHz ?? 60)
        }

        letztesBild = CACurrentMediaTime()
        if testLetztes > 0 { testLuecke = max(testLuecke, letztesBild - testLetztes) }
        testLetztes = letztesBild; testBilder += 1
        // macOS-Weg ohne Metal: Farbbereich hier messen (Metal misst im eigenen Zeichnen und meldet über farbGeaendert)
        if darstellung == "system", bereichFest == nil, let pb = CMSampleBufferGetImageBuffer(sb), let neu = systemFarbe.beobachte(pb) {
            DispatchQueue.main.async {
                guard neu.bereich != self.erkannterBereich else { return }
                self.erkannterBereich = neu.bereich
                protokoll("Farbbereich: \(neu.bereich) (\(neu.bereichQuelle), macOS-Weg)" + (self.farbbereich == "auto" ? " (automatisch)" : ", eingestellt: \(self.farbbereich)"))
                self.wendeBereichAn()
            }
        }
        let ptsJetzt = CMSampleBufferGetPresentationTimeStamp(sb)
        let qm = qZiel?.m
        if letztePts.isValid, let m = qm {
            let luecke = CMTimeGetSeconds(CMTimeSubtract(ptsJetzt, letztePts))
            if luecke > 1.5 / m.fps { aussetzer += 1 }
            groessteLuecke = max(groessteLuecke, luecke)
        }
        letztePts = ptsJetzt
        let jetzt = CMClockGetTime(CMClockGetHostTimeClock())
        let ms = CMTimeGetSeconds(CMTimeSubtract(jetzt, CMSampleBufferGetPresentationTimeStamp(sb))) * 1000
        if ms.isFinite && ms >= 0 && ms < 1000 { verzoegerungSumme += ms }
        bilderInSekunde += 1
        let t = CACurrentMediaTime()
        if t - sekundenStart >= 1 {
            let fps = bilderInSekunde, mittel = verzoegerungSumme / Double(max(1, bilderInSekunde))
            bilderInSekunde = 0; verzoegerungSumme = 0; sekundenStart = t
            if spielTaktAn { spielTakt.sekunde(signalHz: qm?.fps ?? metal?.quelleHz ?? 60) }
            if let mb = metal, darstellung != "system" {
                let w = mb.messwert(); bildschirmMs = w.ms; bildschirmTakt = "gezeigt \(w.gezeigt), übersprungen \(w.verworfen), Takt \(w.takt)" + (mb.zwischenbilderAn ? ", echtes Bild \(String(format: "%.1f", mb.echtMs)) ms, Spiel \(mb.spielFPS), \(mb.planStatistik)" : "")
                // VRR rastet manchmal in ein Ruckel-Muster ein (z. B. 18/9,5 ms statt gleichmäßig 16,7).
                // Erkennen und VRR kurz aus- und wieder einschalten → rastet neu ein.
                // höchstens 3 Versuche mit wachsendem Abstand, Erfolg wird geprüft (VrrWaechter, metalbild.swift)
                let schl = "\(qm?.titel ?? "-")|\(darstellung)|\(Int(mb.quelleHz.rounded()))|\(Int(bildschirmMaxHz.rounded()))|\(vollbild)"
                let (neu, meldung) = vrrWaechter.sekunde(sync: mb.syncAktiv, gezeigt: w.gezeigt, ungleich: w.ungleich, schluessel: schl, jetzt: CACurrentMediaTime())
                if let meldung { protokoll(meldung) }
                if neu {
                    DispatchQueue.main.async {
                        mb.vsync = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.aktualisiereVsync() }
                    }
                }
                if statusZaehler % 10 == 9 && !mb.aufteilung.isEmpty { protokoll("Metal: " + mb.aufteilung) }
            } else { bildschirmMs = 0; bildschirmTakt = "" }
            if let g = qZiel?.g, let m = qm {
                let ist = 1 / CMTimeGetSeconds(g.activeVideoMinFrameDuration)
                if Int(ist.rounded()) != m.fpsGanz && !qUmstellen { bildrateVerstelltUm = CACurrentMediaTime(); protokoll("Bildrate verstellt (\(fpsText(g))) – stelle neu ein"); try? stelleEin() }
                statusZaehler += 1
                // 4K über 60 Hz (MJPEG-Modus nach „4K144“): die Karte schickt nur so viele Bilder, wie die Konsole liefert
                let folgtQuelle = m.hoehe >= 2160 && m.fpsGanz > 60
                // unter 90 %: auch „hängt bei 25 statt 30“ (gemessen 24.11.: 25 Bilder/s, Karte→App 42 statt 11 ms; Neustart → wieder 30)
                zuWenig = fps < m.fpsGanz * 9 / 10 && !folgtQuelle ? zuWenig + 1 : 0
                letzteFps = fps
                if fps >= m.fpsGanz * 9 / 10 { neustartsWenig = 0 }
                if fps < m.fpsGanz * 9 / 10 || statusZaehler % 10 == 0 { protokoll("gemessen \(fps) Bilder/s bei \(m.titel), Karte→App \(String(format: "%.1f", mittel)) ms, Aussetzer \(aussetzer), größte Lücke \(String(format: "%.1f", groessteLuecke * 1000)) ms, Darstellung \(darstellung)\(vollbild ? " Vollbild" : " Fenster") \(metal?.zehnBit == true ? "10 Bit" : "8 Bit")" + (bildschirmMs > 0 ? ", Karte→Bildschirm \(String(format: "%.1f", bildschirmMs)) ms, \(bildschirmTakt)" : "")) }
                aussetzer = 0; groessteLuecke = 0
            } else if testbildAn {
                statusZaehler += 1
                if statusZaehler % 5 == 0 { protokoll(messName + " gemessen \(fps) Bilder/s, Darstellung \(darstellung)\(vollbild ? " Vollbild" : " Fenster"), Karte→Bildschirm \(String(format: "%.1f", bildschirmMs)) ms, \(bildschirmTakt)") }
            }
            DispatchQueue.main.async { self.messung?(fps, mittel) }
        }
    }
}

// MARK: - Fenster

final class BildAnsicht: NSView {
    var doppelklick: (() -> Void)?
    override func mouseDown(with e: NSEvent) { if e.clickCount == 2 { doppelklick?() } }
    override var acceptsFirstResponder: Bool { true }
}

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let aufnahme = Aufnahme()
    var fenster: NSWindow!
    /// Statistik im macOS-Weg: dieselbe Bild-Tafel wie im Metal-Bild, als Ebenen-Inhalt
    let info = CALayer()
    /// 0 aus, 1 kompakt (Latenz-Abzeichen), 2 voll (Ringe + Status); früher nur an/aus
    var statistikStufe = ud.object(forKey: "statistikStufe") as? Int ?? ((ud.object(forKey: "info") as? Bool ?? true) ? 2 : 0)
    var statistikRechts = ud.bool(forKey: "statistikRechts")
    let anzeigeAblauf = AnzeigeAblauf()
    /// Taste I: gedrückt seit (Punkt-Modus: kurz = weiter zu Voll, gehalten = Zahlen zeigen)
    var iGedrueckt = 0.0
    var aktivitaet: NSObjectProtocol?
    /// Zeiger-Wächter (1.12.): prüft alle 0,5 s, ob der Zeiger im Vollbild versteckt werden soll (früher ein einmaliger
    /// 2-s-Timer – lief er ab, während ein Overlay offen war, blieb der Zeiger stehen, bis die Maus wieder bewegt wurde)
    var mausTimer: Timer?
    private var letzteMausbewegung = 0.0
    private var letzterZeigerOrt = NSPoint(x: -1, y: -1)
    /// Fensterinhalt: Bildansicht + (nur wenn offen) Overlay darüber
    var buehne: NSView!
    /// eckige Fensterknöpfe oben links (nur im Fenster-Modus, fensterknoepfe.swift)
    var fensterKnoepfe: FensterKnopfSteuerung!
    lazy var overlay = Overlay(daten: OverlayAnbindung(app: self), wirt: buehne)
    private var warteteZuletzt = false
    private(set) var letzteFps = 0
    private(set) var letzteMs = 0.0
    // Zustands-Bildschirme (statusbilder.swift)
    /// Karte abgesteckt (abgesteckt = true) oder beim Start nicht gefunden – seit wann
    var karteWeg: (um: Double, abgesteckt: Bool)?
    var ohneKarteSeit: Double?
    var statusUSBZeit = 0.0
    var statusUSBDa = true
    /// Bildrate der letzten 30 s (Anzeige im Bild) und Netz-Zähler bei Remote Play (verloren, repariert/zu spät)
    var fpsVerlauf: [Int] = []
    /// Spiel-Bilder/s und Verzögerung der letzten 60 s (Anzeige voll)
    var spielVerlauf: [Int] = []
    var latenzVerlauf: [Double] = []
    var netzZaehler: [(Int, Int)] = []
    /// Bildhöhe des Remote-Play-Stroms (aus dem ersten Bild)
    var netzHoehe = 0
    // Ladeanzeige (statusbilder.swift): gewählte Quelle, Startbildschirm beim Verbinden, Hinweis im Spiel
    var ladeKlick: (id: String, um: Double, bilder: Int)?
    /// Startbildschirm nach dem Klick: zeigt den Fortschritt in der Zeile, bis Bild oder Zustands-Bildschirm übernehmen
    var startAbgang: StartKarte?
    /// je Bild: ist das erste Bild da? (nur solange startAbgang steht)
    var uebergabeTakt: Timer?
    /// macOS-Weg: Karte geöffnet, erstes Bild fehlt noch
    var macStartLade: (um: Double, ab: Int)?
    var ladeHinweis: LadeHinweis?
    /// HDR-Schalter im Direktweg: seit wann die Anzeige läuft (0 = nicht)
    var hdrLadeSeit = 0.0
    /// Hinweis, der kam, während die Einstellungen offen waren (Text, gültig bis, Art)
    var hinweisGeparkt: (text: String, bis: Double, art: HinweisArt)?

    func applicationDidFinishLaunching(_ n: Notification) {
        datenUmziehen()
        protokoll("Bypass \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?")) startet")
        // ohne applicationWillTerminate zu Ende gegangen (Absturz, Hänger + „Sofort beenden“, kill -9): beim nächsten Start sagen
        if ud.object(forKey: "laufSauber") as? Bool == false {
            let haenger = (try? String(contentsOf: Hauptfaden.haengerDatei, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
            protokoll("Letzter Lauf endete nicht sauber (Absturz, Hänger mit „Sofort beenden“ oder kill)" + (haenger.map { " – letzter Hänger: " + $0 } ?? " – kein Hänger gemeldet"))
        }
        try? FileManager.default.removeItem(at: Hauptfaden.haengerDatei)
        ud.set(false, forKey: "laufSauber")
        Hauptfaden.starte()
        zuspielerEinrichten()   // Bild/Ton an Bypass Studio, nur solange Studio läuft (zuspieler.swift)
        Raster.vorladen()   // Sprite-Bögen im Hintergrund dekodieren (kein Ruckler beim ersten Zeigen)
        abbruchProtokollEinrichten()
        baueMenue()
        if ladeschutzAn {
            ladeschutzStarten()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.hinweis("Charge only is on (controller)", sekunden: 6) }
        }
        let ansicht = BildAnsicht(frame: NSRect(x: 0, y: 0, width: 1280, height: 720))
        ansicht.layer = aufnahme.wurzel
        ansicht.wantsLayer = true
        ansicht.doppelklick = { [weak self] in self?.schalteVollbild() }

        info.contentsGravity = .resize
        info.isHidden = true   // wird beim ersten Messwert passend gesetzt
        aufnahme.wurzel.addSublayer(info)

        // eckiges, randloses Fenster (fensterknoepfe.swift): keine runden macOS-Ecken, eigene Raster-Knöpfe oben links;
        // ziehen überall im Bild, Größe an den Kanten, fürs Vollbild kurz mit (unsichtbarer) Titelleiste
        fenster = BypassFenster(contentRect: ansicht.frame)
        fenster.title = "Bypass"
        fenster.isMovableByWindowBackground = true
        // Bühne ohne eigenen Inhalt: das Overlay hängt nur hier, solange es offen ist
        buehne = NSView(frame: ansicht.frame)
        ansicht.autoresizingMask = [.width, .height]
        buehne.addSubview(ansicht)
        fenster.contentView = buehne
        fensterKnoepfe = FensterKnopfSteuerung(wirt: buehne)
        fensterKnoepfe.gesperrt = { [weak self] in guard let self else { return false }; return self.setup != nil || self.intro != nil || self.erststart != nil }
        fensterKnoepfe.vollbild = { [weak self] in self?.schalteVollbild() }
        fenster.backgroundColor = .black
        fenster.contentAspectRatio = NSSize(width: 16, height: 9)
        fenster.collectionBehavior = [.fullScreenPrimary]
        fenster.delegate = self
        fenster.setFrameAutosaveName("Bypass")
        if !fenster.setFrameUsingName("Bypass") { fenster.center() }
        setzeVordergrund(ud.bool(forKey: "vordergrund"))
        wendeSkalierungAn()
        fenster.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        uebernimmBildschirmHz()
        // Bildwiederholrate am selben Bildschirm umgestellt (ProMotion → 60 Hz, 144 → 60 Hz): Werte nachführen
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let pruefe = {
                let alt = self.aufnahme.bildschirmMaxHz
                self.uebernimmBildschirmHz()
                self.aufnahme.vrrAktiv = self.vrrMoeglich()
                if abs(self.aufnahme.bildschirmMaxHz - alt) > 0.5 { protokoll("Bildschirm-Rate geändert: \(Int(alt)) → \(Int(self.aufnahme.bildschirmMaxHz)) Hz"); self.aufnahme.aktualisiereVsync() }
            }
            pruefe()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { pruefe() }   // minimumRefreshInterval ist direkt danach manchmal noch alt
        }
        // Freigaben können sich in den Systemeinstellungen ändern, während Bypass läuft
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.kameraErlaubt = ![.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video))
            // per Dock/⌘-Tab zurück: selbst verkleinertes Fenster wieder holen (⌘-Tab holt minimierte Fenster sonst nicht)
            if self.autoMinimiert { self.autoMinimiert = false; if self.fenster.isMiniaturized { self.fenster.deminiaturize(nil) } }
            if self.overlay.feldOffen && self.overlay.einstellungsFenster.seite == "Mac & Controller" { self.overlay.einstellungsFenster.baue() }
        }
        // 1.12. (Nutzer): andere App im Dock / per ⌘-Tab gewählt → Bypass wird klein (Fenstermodus; im Vollbild wechselt macOS den Space)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let neu = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.andereAppAktiv(neu)
        }
        if ud.bool(forKey: "vollbildStart") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if !self.fenster.styleMask.contains(.fullScreen) { self.schalteVollbild() } }
        }

        aktivitaet = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .latencyCritical, .userInitiated], reason: "Zocken über Capture Card")

        aufnahmeEinrichten()
        controllerMenueEinrichten()
        aufnahme.messung = { [weak self] fps, ms in self?.merkeMessung(fps: fps, ms: ms); self?.zeigeInfo(fps: fps, ms: ms) }
        // Anzeige im Bild (Board H01 C / H02): Ablauf mit Punktsignal und voller Tafel; Ruckler kommen vom Bildvergleich
        anzeigeAblauf.ausgeben = { [weak self] bild in self?.gibAnzeigeAus(bild) }
        anzeigeAblauf.werte = { [weak self] in self?.liveWerte() ?? OverlayLive() }
        anzeigeAblauf.skala = { [weak self] in self?.fenster?.backingScaleFactor ?? 2 }
        anzeigeAblauf.rechts = { [weak self] in self?.statistikRechts ?? false }
        aufnahme.spielTakt.ruckler = { [weak self] in self?.anzeigeAblauf.ruckler() }
        aufnahme.spielTaktAn = statistikStufe > 0
        anzeigeAblauf.setzeStufe(statistikStufe)
        overlay.statusKnopf = { [weak self] id in self?.statusKnopf(id) }
        overlay.startGrund = { [weak self] in
            guard let self else { return nil }
            // Boot-Intro beim ersten Start: zeichnet sein eigenes Schwarz und Raster, bis das Setup ganz offen ist
            if let e = self.erststart, !e.grundDa { return nil }
            return self.setup != nil ? 1 : (self.startwahl ?? self.startAbgang)?.deckkraft
        }
        overlay.startRahmen = { [weak self] in self?.startRahmen() }
        overlay.startFuss = { [weak self] in self?.startwahlUeberSpiel == true ? "Q / Esc to close" : nil }
        overlay.startPanelKommt = { [weak self] von in
            guard let self, !self.startwahlKommtNeu, let s = self.startwahl else { return }
            Bewegung.gleiteRein(s, inhalt: s.gleitInhalt, rahmenAus: { [weak s] in s?.gleitRahmen($0) }, von: von, wirt: self.buehne, eigeneDeckkraft: true)
        }
        // Live-Ansicht von Bild/Farbe: Spiel scharf und ohne Abdunklung, solange das schmale Panel rechts steht
        overlay.kompaktWechsel = { [weak self] in
            guard let self, self.overlay.feldOffen else { return }
            self.aufnahme.setzeHintergrundUnscharf(!self.overlay.feldKompakt || self.startwahlUeberSpiel)
        }
        overlay.feldWechsel = { [weak self] offen in
            guard let self else { return }
            // Startbildschirm über laufendem Spiel bleibt weich hinterlegt (kein Aus/An beim Wechsel)
            self.aufnahme.setzeHintergrundUnscharf((offen && !self.overlay.feldKompakt) || self.startwahlUeberSpiel)
            // Startbildschirm hinter den Einstellungen: so gedämpft wie früher unter deren Schwarz (0,55), danach wieder ganz da
            // (nicht der eben neu kommende Startbildschirm: den blendet zeigeStartwahl selbst ein – sonst liefen zwei Deckkraft-
            // Bewegungen auf ihm, 28.11. abends)
            if !self.startwahlKommtNeu, let s = self.startwahl ?? self.startAbgang { Bewegung.blende(s, auf: offen ? 0.45 : 1) }
            if offen { self.hinweisGeparkt = nil; self.aufnahme.metal?.hinweisWeg(); return }
            if let h = self.hinweisGeparkt {
                self.hinweisGeparkt = nil
                let rest = h.bis - CACurrentMediaTime()
                if rest > 0.8 { self.hinweis(h.text, sekunden: rest, art: h.art) }
            }
        }
        aufnahme.meldung = { [weak self] t in self?.hinweis(t) }
        aufnahme.tonMeldung = { [weak self] t in self?.hinweis(t, sekunden: 5) }
        aufnahme.neuOeffnen = { [weak self] in self?.karteVerloren = true; self?.aufnahme.geraetWeg() }   // die Suche unten verbindet neu
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Hauptfaden.ort("Takt 1 s (Wächter, Kartensuche)"); self?.aufnahme.pruefe(); self?.sucheKarte(); self?.direktNachholen() }
        // HDR an, Spiel in SDR → 8 Bit (Eingang alle 3 s nur lesen, auf der AT-Warteschlange)
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.sdrSpielPruefen() }
        // Session bricht mit Fehler ab (USB-Aussetzer) → Karte lösen, die Suche verbindet sie neu
        NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: aufnahme.session, queue: .main) { [weak self] n in
            guard let self else { return }
            let f = n.userInfo?[AVCaptureSessionErrorKey] as? NSError
            protokoll("Session-Fehler: \(f?.localizedDescription ?? "?") (\(f?.code ?? 0)) – Karte wird neu verbunden")
            if self.aufnahme.geraet != nil { self.karteVerloren = true; self.aufnahme.geraetWeg(); self.hinweis("Capture card stalled – reconnecting …") }
        }
        NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] e in self?.mausBewegt(e); return e }
        zeigerWaechterStarten()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.taste(e) ?? e }
        NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] e in
            if e.keyCode == 31, let mb = self?.aufnahme.metal, mb.original { mb.original = false; mb.neuZeichnenOeffentlich() }
            if e.keyCode == 34, let self, self.iGedrueckt > 0 {
                // kurz getippt → weiter zu Voll; länger gehalten → nur die Zahlen gezeigt (klappen gleich wieder zu)
                let kurz = CACurrentMediaTime() - self.iGedrueckt < 0.35
                self.iGedrueckt = 0; self.anzeigeAblauf.gehalten = false
                if kurz && self.statistikStufe == 1 { self.overlay.statistikWeiter() }
            }
            return e
        }
        fenster.acceptsMouseMovedEvents = true
        // Zustands-Bildschirm (statusbilder.swift): Warten auf Bild, Karte getrennt, Remote Play verbinden
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            Hauptfaden.ort("Statustakt 0,5 s")
            let wartet = self.startwahl == nil && ((self.aufnahme.geraet == nil && !self.aufnahme.testbildAn) || self.aufnahme.sekundenOhneBild > 1.5)
            self.overlay.setzeStatus(self.statusInhalt())
            self.rpEinstellungenPruefen()
            // ohne Bild kommt keine Messung: Statistik dann selbst auf „Kein Bild“ stellen
            if wartet != self.warteteZuletzt { self.warteteZuletzt = wartet; self.zeigeInfo(fps: wartet ? 0 : self.letzteFps, ms: self.letzteMs) }
        }
        // Ladeanzeige (Startzeile, Hinweis im Spiel): schnell genug, dass sie mit dem ersten Bild verschwindet
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.ladeAnzeigenPruefen() }
        // Prüfschalter (nur Entwickler): Einstellungen (Quelle) gleich offen
        if entwickler && ud.bool(forKey: "overlayPruefen") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.overlay.oeffneFeld("Quelle", animiert: false) }
        }

        // Kamera/Mikrofon erst fragen, wenn die Capture Card gewählt wird (Remote Play braucht beides nicht)
        kameraErlaubt = ![.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video))
        if entwickler, let art = ud.string(forKey: "testbild"), !art.isEmpty { starteTestbild(art) }
        // allererster Start (29.11.): Boot-Intro, aus dessen Linie Kapitel 01 des Setups aufgeht (erststart.swift)
        else if !App.setupFertig { zeigeErststart() }
        else {
            zeigeStartwahl()
            // Intro (intro.swift) bei jedem Start über dem Startbildschirm; abschaltbar (ud „introZeigen“)
            if startwahl != nil && (ud.object(forKey: "introZeigen") as? Bool ?? true) { zeigeIntro() }
        }
        NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: .main) { [weak self] n in
            guard let self else { return }
            Hauptfaden.ort("AVFoundation: Gerät angemeldet")
            self.direktZielCache = nil; self.videoGeraeteVergessen()
            // nur auf die eigene Karte reagieren (nicht auf Mikrofone, Kameras oder die zweite Karte)
            let neu = n.object as? AVCaptureDevice
            let name = ud.string(forKey: "geraet")
            let passt = neu.map { $0.hasMediaType(.video) && (name != nil ? $0.localizedName == name : Kartenwissen.istKarte($0)) } ?? false
            // Wartezeit wird hier NICHT aufgehoben: nach dem Direktweg meldet sich die Karte per Neuanmeldung selbst neu
            // (je nach USB auch erst nach >15 s) – das wäre sonst eine Endlosschleife aus Versuch und Rückfall.
            // Echtes Ab- und Anstecken im macOS-Weg hebt sie im wasDisconnected-Zweig unten auf.
            if self.aufnahme.geraet == nil && self.karte10 == nil && self.fern == nil && self.xbox == nil && self.startwahl == nil && self.kartenZugriffGeklaert && passt && (self.karteVerloren || ud.object(forKey: "autoVerbinden") as? Bool ?? true) {
                // kurz warten, bis Bild- und Tongerät der Karte beide da sind
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    guard self.aufnahme.geraet == nil else { return }
                    protokoll("Karte wieder da – starte neu")
                    if (self.direktweg || self.hdrAn) && CACurrentMediaTime() > self.direktSperreBis { self.starteDirekt(); return }
                    self.starteStandard()
                    self.hinweis("Capture card reconnected")
                }
            }
            USBMerker.vergiss()
            if self.overlay.feldOffen { self.overlay.aktualisiere() }
        }
        NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main) { [weak self] n in
            guard let self else { return }
            Hauptfaden.ort("AVFoundation: Gerät abgemeldet")
            self.direktZielCache = nil; self.videoGeraeteVergessen()
            if let weg = n.object as? AVCaptureDevice, weg.uniqueID == self.aufnahme.geraet?.uniqueID {
                protokoll("Karte abgesteckt: \(weg.localizedName) – warte auf Wiederkehr")
                self.direktSperreLoesen()
                self.karteVerloren = true
                self.aufnahme.geraetWeg()
                // statt kurzem Hinweis: ganzer Bildschirm „Capture Card getrennt“ (W14), bis sie wieder da ist
                self.karteWeg = (CACurrentMediaTime(), true)
                self.overlay.setzeStatus(self.statusInhalt())
            }
            USBMerker.vergiss()
            if self.overlay.feldOffen { self.overlay.aktualisiere() }
        }
    }

    /// Solange keine Karte offen ist: jede Sekunde nachsehen und verbinden, sobald sie 2 s stabil da ist.
    /// (Auf „wasConnected“ allein ist nach USB-Aussetzern kein Verlass – die Meldung kommt manchmal nicht.)
    private var kartenTreffer = 0
    /// Karte ist im Betrieb weggefallen → immer neu verbinden (der Schalter „automatisch verbinden“ gilt nur fürs Einstecken)
    var karteVerloren = false
    func sucheKarte() {
        if aufnahme.geraet != nil { karteVerloren = false }
        if testbild != nil || karte10 != nil || fern != nil || xbox != nil || startwahl != nil || setup != nil || !kartenZugriffGeklaert || karteNeustartLaeuft { return }
        // Karte meldet sich nach dem Direktweg gerade neu an: einen Moment warten, dann erst AVFoundation fragen
        if karteImUmbruch { kartenTreffer = 0; return }
        guard aufnahme.geraet == nil, karteVerloren || ud.object(forKey: "autoVerbinden") as? Bool ?? true else { kartenTreffer = 0; return }
        let alle = Aufnahme.videoGeraete()
        let name = ud.string(forKey: "geraet")
        let da = waehleKarte(alle, gemerkt: name) != nil
        kartenTreffer = da ? kartenTreffer + 1 : 0
        if kartenTreffer >= 2 {
            kartenTreffer = 0
            protokoll("Suche: Karte ist da – verbinde")
            if (direktweg || hdrAn) && CACurrentMediaTime() > direktSperreBis { starteDirekt(); return }
            leiseFehler = true
            starteStandard()
            leiseFehler = false
            if aufnahme.geraet != nil { hinweis("Capture card reconnected") }
            else { kartenTreffer = -4 }   // klappt noch nicht → in ein paar Sekunden wieder
        }
    }

    /// Der Ton der Karte meldet sich nach dem Einstecken oft später als das Bild → einige Sekunden nachsehen
    func tonNachholen(_ g: AVCaptureDevice, rest: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.aufnahme.geraet?.uniqueID == g.uniqueID, self.aufnahme.tonGeraet == nil else { return }
            let gemerkt = ud.string(forKey: "tonEingang")
            if let t = tonEingaenge().first(where: { $0.localizedName == gemerkt }) ?? Aufnahme.passenderTon(zu: g) {
                protokoll("Ton der Karte ist jetzt da – verbinde")
                self.aufnahme.setzeTon(t)
            } else if rest > 0 { self.tonNachholen(g, rest: rest - 1) }
            else { protokoll("Ton der Karte nicht gefunden") }
        }
    }

    // MARK: Direktweg (karte10.swift): Bypass steuert die Karte selbst, an macOS vorbei – alle Formate, HDR, 4K120
    var karte10: Karte10?
    /// Kartentest (kartentest.swift): läuft gerade / Fortschritt für die Einstellungen
    var kartentester: Kartentester?
    var kartentestText: String?
    /// Direktweg je Karte: Live Gamer Ultra 2.1 als Standard an (ud „direktweg“), andere Karten nur auf Wunsch (Versuch)
    var direktweg: Bool { direktZiel().map(direktAn) ?? false }
    var hdrAn: Bool { direktZiel().map(hdrFuer) ?? false }
    func direktAn(_ z: DirektZiel) -> Bool { z.istUltra21 ? (ud.object(forKey: "direktweg") as? Bool ?? (z.faehigkeit?.direktStandard ?? true)) : (ud.object(forKey: "direktweg:" + z.kennung) as? Bool ?? (z.faehigkeit?.direktStandard ?? false)) }
    func hdrFuer(_ z: DirektZiel) -> Bool { ud.bool(forKey: z.istUltra21 ? "hdr10" : "hdr10:" + z.kennung) }
    func direktModusSchluessel(_ z: DirektZiel) -> String { z.istUltra21 ? "direktModus" : "direktModus:" + z.kennung }
    private var direktTonVersuche = 0
    /// Ton wird gesucht, sobald die Karte ihren ersten Modus meldet
    private var direktTonWartet = false
    /// direktZiel() liest USB und AVFoundation – kurz merken, weil Einstellungen und Statuszeile es oft abfragen
    var direktZielCache: (wert: DirektZiel?, um: Double)?
    /// nach einem Rückfall auf den macOS-Weg: frühestens dann wieder versuchen (Abstand wächst: 1, 2, 4 … 30 min)
    private var direktSperreBis = 0.0
    private var direktRueckfaelle = 0
    private var direktStartUm = 0.0
    private var direktKurzFehl = 0
    private var direktStartMitBild = true
    /// dauerhaft gemerkt (UserDefaults „direktFehl:<kennung>“ = Zeitpunkt): Karte kann den Direktweg wirklich nicht →
    /// nicht bei jedem Start neu versuchen; nach 7 Tagen, beim Einschalten von Hand oder nach einem Kartentest wieder
    private func direktFehlSchluessel(_ z: DirektZiel) -> String { "direktFehl:" + z.kennung }
    /// 29.11. (Idee 2): nicht mehr 7 Tage still sperren – bei jedem Start der App EIN neuer Versuch; scheitert er, gilt die
    /// Sperre für diesen Lauf (die Einstellungen zeigen den Grund und „Retry“)
    func direktFehlGemerkt(_ z: DirektZiel) -> Bool {
        let t = ud.double(forKey: direktFehlSchluessel(z))
        guard t > 0 && Date().timeIntervalSince1970 - t < 7 * 86400 else { return false }
        return t >= App.prozessStart || direktFehlNeuVersucht.contains(z.kennung)
    }
    static let prozessStart = Date().timeIntervalSince1970
    private var direktFehlNeuVersucht: Set<String> = []
    func direktFehlVergessen(_ z: DirektZiel) {
        guard ud.object(forKey: direktFehlSchluessel(z)) != nil else { return }
        ud.removeObject(forKey: direktFehlSchluessel(z)); direktKurzFehl = 0
        protokoll("Direktweg: gemerkter Fehler für \(z.name) vergessen")
    }
    /// Direktweg ist eingeschaltet, läuft aber gerade nicht (Rückfall auf den macOS-Weg) – für die Einstellungen
    var direktWartet: Bool { karte10 == nil && fern == nil && xbox == nil && testbild == nil && aufnahme.geraet != nil && (direktweg || hdrAn) }
    /// nach einem Rückfall läuft eine Wartezeit (sonst versucht Bypass es erst beim nächsten Verbinden wieder)
    var direktWartezeitLaeuft: Bool { direktSperreBis > 0 }
    /// Sekunden bis zum nächsten Versuch (0 = sofort möglich)
    var direktNaechsterVersuch: Int { max(0, Int((direktSperreBis - CACurrentMediaTime()).rounded(.up))) }
    /// neuer Anlauf ohne Wartezeit: Karte neu eingesteckt, Quelle neu gestartet oder Schalter neu eingeschaltet
    func direktSperreLoesen() {
        if direktSperreBis > 0 || direktRueckfaelle > 0 { protokoll("Direktweg: Wartezeit aufgehoben") }
        direktSperreBis = 0; direktRueckfaelle = 0
    }
    /// läuft nach einem Rückfall der macOS-Weg, obwohl der Direktweg an ist: nach der Wartezeit von selbst wieder versuchen
    func direktNachholen() {
        guard direktSperreBis > 0, CACurrentMediaTime() > direktSperreBis, karte10 == nil, startwahl == nil, kartentester == nil else { return }
        // Schalter inzwischen aus oder andere Quelle → nichts mehr nachzuholen
        guard direktWartet else { if fern != nil || xbox != nil || !(direktweg || hdrAn) { direktSperreBis = 0 }; return }
        // ohne Bild (kein Signal) nicht hin- und herwechseln: der Wechsel schließt die Karte bei macOS und meldet sie neu an
        // (Kamera-/Mikrofon-Symbol springen). Erst versuchen, wenn der macOS-Weg wieder Bilder bekommt.
        guard aufnahme.sekundenOhneBild < 2 else { return }
        guard let g = aufnahme.geraet, let z = direktZiel(), let k = usbKennung(g), k.vid == z.vid, k.pid == z.pid else { return }
        // Fehler dauerhaft gemerkt: starteDirekt würde sofort abbrechen – Wartezeit beenden statt es jede Sekunde neu zu versuchen
        if direktFehlGemerkt(z) { direktSperreBis = 0; return }
        protokoll("Direktweg: neuer Versuch nach Rückfall \(direktRueckfaelle)")
        starteDirekt()
    }
    func starteDirekt(schnell: Bool = false, ziel festesZiel: DirektZiel? = nil) {
        Hauptfaden.ort("starteDirekt")
        guard karte10 == nil, testbild == nil, fern == nil, xbox == nil, let mb = aufnahme.metal else { return }
        guard CACurrentMediaTime() > direktSperreBis else { return }
        // Direktweg nur für Karten, die ihr Bild per Bulk schicken (Live Gamer Ultra 2.1 erprobt, andere als Versuch)
        guard let ziel = festesZiel ?? direktZiel() else { if aufnahme.geraet == nil { starteStandard() }; return }
        if direktFehlGemerkt(ziel) {
            protokoll("Direktweg: \(ziel.name) ist zuletzt gescheitert – macOS-Weg (neuer Versuch nach 7 Tagen oder Schalter neu einschalten)")
            if aufnahme.geraet == nil { starteStandard() }
            return
        }
        if ud.double(forKey: direktFehlSchluessel(ziel)) > 0 && !direktFehlNeuVersucht.contains(ziel.kennung) {
            direktFehlNeuVersucht.insert(ziel.kennung)
            protokoll("Direktweg: \(ziel.name) scheiterte zuletzt – ein neuer Versuch bei diesem Start")
        }
        if aufnahme.darstellung == "system" { aufnahme.setzeDarstellung("metal-frei") }
        protokoll("Direktweg: starte – \(ziel.name) (\(ziel.kennung)) wird von macOS übernommen" + (ziel.erprobt ? "" : " (Versuch)"))
        hinweis(ziel.erprobt ? "Taking over the card …" : "Trying Direct …", sekunden: 4)
        direktStartUm = CACurrentMediaTime()
        // lief vorher der macOS-Weg ohne Bild (kein Signal), zählt ein Scheitern nicht fürs dauerhafte Merken
        direktStartMitBild = aufnahme.geraet == nil || aufnahme.sekundenOhneBild < 2
        let k = Karte10(ziel: ziel) { [weak self] sb in self?.aufnahme.testbildEmpfangen(sb) }
        k.meldung = { [weak self] t in guard let self, self.kartentester == nil else { return }; self.hinweis(t, sekunden: t.hasPrefix("MJPEG didn’t work") ? 6 : 3) }
        k.beendet = { [weak self] fehler in self?.direktBeendet(fehler) }
        hdrFormatPruefen = true
        sdrSpiel.zuruecksetzen()
        k.modusNeu = { [weak self] m in
            guard let self, let mb = self.aufnahme.metal else { return }
            if self.hdrFormatPruefen && self.karte10 === k {
                self.hdrFormatPruefen = false
                if self.hdrFuer(k.ziel) && m.art != .p010 && self.hdrFormatAngleichen(k, an: true, melden: false) { protokoll("Direktweg: HDR an → automatisch P010") }
            }
            mb.hdrAcht = m.art != .p010
            // ohne AT-Befehle ist nur P010 echtes HDR
            if !k.hatAT { mb.hdr = self.hdrFuer(k.ziel) && m.art == .p010 }
            mb.quelleHz = Double(m.fps)
            // Fortnite-120: neuer Modus / Neustart → 120-Deckel der Frame-Gen-Automatik aufheben
            mb.fgNeuerModus()
            // 1440p120 unkomprimiert füllt den USB-Bildabstand fast ganz (Log 1.12.: 7,5 von 8,3 ms) – einmal je Sitzung kurz sagen
            if m.art == .nv12 || m.art == .yuy2 || m.art == .p010, m.w * m.h >= 2560 * 1440, m.fps >= 100, !self.hinweisUsbVollGezeigt,
               k.modi.contains(where: { $0.art == .mjpeg && $0.w == m.w && $0.h == m.h && $0.fps >= m.fps }) {
                self.hinweisUsbVollGezeigt = true
                protokoll("Direktweg: \(m.schluessel) unkomprimiert füllt fast den ganzen USB-Bildabstand – Hinweis auf MJPEG")
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.hinweis("\(m.h)p\(m.fps) uncompressed fills USB – try MJPEG", sekunden: 5) }
            }
            // Schonzeit: die ersten Sekunden nach einem Wechsel (Umschalten, Decoder-Start) nicht als Bildrate werten
            self.direktTaktRuheBis = CACurrentMediaTime() + 2.5
            self.aufnahme.aktualisiereVsync()
            self.aufnahme.farbeNeuMessen()
            self.aufnahme.messName = "Direktweg (\(k.modusText), \(mb.hdr ? "HDR" : "SDR"))"
            // Ton: erst nach der Übernahme suchen (vorher ist noch das alte Tongerät von vor der Neuanmeldung da)
            if self.direktTonWartet && self.karte10 === k { self.direktTonWartet = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.direktTonHolen() } }
            if self.overlay.istOffen { self.overlay.aktualisiere() }
            if self.kartentester == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.kartentestAutomatisch() } }
        }
        // nur die Wahl des Nutzers merken – automatisch gewählte Modi (passend zum Eingang, Rückfall, Ausweichmodus) nicht
        k.modusGewechselt = { [weak self] m, automatisch in
            guard let self, self.karte10 === k, !automatisch else { return }
            ud.set(m.schluessel, forKey: self.direktModusSchluessel(k.ziel))
        }
        k.erkanntNeu = { [weak self] _ in if let o = self?.overlay, o.feldOffen { o.einstellungsFenster.erkanntGeaendert() } }
        k.bereit = { [weak self] ms in self?.direktBereit(ms) }
        k.schnell = schnell
        // USB-Ton: Ton der Karte selbst über USB lesen (an Core Audio vorbei – keine Neustarts durch usbaudiod, kein
        // Mikrofon-Symbol). Aus mit: defaults write local.zockfenster direktUsbTon -bool NO. Ton ganz aus („-“) → nicht greifen.
        // Ist ein anderes, vorhandenes Gerät als Eingang gewählt (z. B. ein Mikrofon), nicht greifen – sonst nähme Bypass
        // macOS den Kartenton weg, ohne ihn zu nutzen (gleiche Regel wie in direktTonHolen)
        let tonGemerkt = ud.string(forKey: "tonEingang")
        let tonStamm = ziel.tonStamm
        let tonAnderes = tonGemerkt.map { g in g != "-" && !g.localizedCaseInsensitiveContains(tonStamm) && tonEingaenge().contains { $0.localizedName == g } } ?? false
        k.usbTonErlaubt = UsbTon.erlaubt(ziel) && tonGemerkt != "-" && !tonAnderes
        if k.usbTonErlaubt {
            let a = aufnahme
            k.usbTonSenke = { p, n, t in a.usbTon(p, frames: n, zeit: t) }
            k.usbTonMeldung = { [weak self, weak k] z in
                guard let self, let k, self.karte10 === k else { return }
                switch z {
                case .laeuft:
                    // Fortnite-120: lief der Ton der Karte schon über Core Audio (Greifen kam später durch, z. B. nach einer
                    // Neuanmeldung), jetzt auf USB umschalten – sonst blieben die ~300-ms-Lücken von usbaudiod
                    if let g = self.aufnahme.tonGeraet, g.localizedName.localizedCaseInsensitiveContains(k.ziel.tonStamm) {
                        protokoll("Direktweg: USB-Ton läuft – Ton der Karte von Core Audio zurück auf USB")
                        self.aufnahme.setzeUsbTon(rate: k.usbTonRate)
                        return
                    }
                    // Ton-Suche lief schon (oder wartet gerade auf den USB-Ton) → jetzt verbinden
                    if !self.direktTonWartet { self.direktTonVersuche = 0; self.direktTonHolen() }
                case .gescheitert, .aus:
                    if self.aufnahme.tonQuelleArt == "usb" {
                        protokoll("Direktweg: USB-Ton endete – Ton der Karte wieder über Core Audio")
                        self.aufnahme.setzeTon(nil)
                    }
                    if !self.direktTonWartet && !k.stoppt { self.direktTonVersuche = 0; self.direktTonHolen() }
                case .greift: break
                }
            }
        }
        karte10 = k
        direktZielCache = nil
        direktWiederAn = false
        aufnahme.testbildAn = true
        aufnahme.messName = "Direktweg"
        // HDR je Bild aus der Kennzeichnung (Karten mit AT-Befehlen): die ersten SDR-Bilder nach einem Wechsel bleiben SDR
        mb.hdrAusBild = k.hatAT
        if !k.hatAT { mb.hdr = false }
        // Fortnite-120 (1.12.): einmalig einen gemerkten P010-Modus vergessen – er stammte fast immer vom stillen HDR-Wechsel
        // (P010 kann höchstens 1440p60/4K30) und hielt jeden Start unter 120 Hz; die automatische Wahl folgt jetzt der Quelle
        if ud.string(forKey: direktModusSchluessel(ziel))?.hasSuffix("/P010") == true && !ud.bool(forKey: "p010GemerktBereinigt") {
            protokoll("Direktweg: gemerkter Modus \(ud.string(forKey: direktModusSchluessel(ziel)) ?? "") war P010 (vom HDR-Schalter) – einmalig vergessen, automatische Wahl")
            ud.removeObject(forKey: direktModusSchluessel(ziel))
        }
        ud.set(true, forKey: "p010GemerktBereinigt")
        let gemerkt = ud.string(forKey: direktModusSchluessel(ziel))
        // gemerkter Modus wird in der Karte gegen ihre Liste geprüft (Schlüssel reicht)
        let wunsch = gemerkt.flatMap { s -> DirektModus? in
            let t = s.split(separator: "/"); guard t.count == 2, let a = DirektModus.Art(rawValue: String(t[1])) else { return nil }
            let r = t[0].split(separator: "@"); guard r.count == 2, let f = Int(r[1]) else { return nil }
            let wh = r[0].split(separator: "x"); guard wh.count == 2, let w = Int(wh[0]), let h = Int(wh[1]) else { return nil }
            return DirektModus(art: a, formatIndex: 0, frameIndex: 0, w: w, h: h, fps: f)
        }
        let hdr = hdrFuer(ziel)
        // macOS-Weg vollständig lösen (Sitzung aus, Eingang weg), erst dann übernimmt der Lesefaden die Karte
        aufnahme.freigebenFuerDirekt { k.starte(modus: wunsch, hdr: hdr) }
        // Ton: die Karte meldet sich nach dem Neuanmelden auch als Tongerät neu → gesucht wird ab dem ersten Modus (modusNeu),
        // dann alle 0,5 s (früher fest 2,5 s nach dem Start, dann jede Sekunde)
        direktTonVersuche = 0
        direktTonWartet = true
        direktTaktNachfuehren(vorher: -1, zeit: CACurrentMediaTime(), karte: k)
    }
    /// bis dann misst direktTaktNachfuehren nicht (frisch gewechselter Modus)
    private var direktTaktRuheBis = 0.0
    /// je Sitzung einmal: Hinweis „unkomprimiert füllt USB“ bzw. „Konsole schickt weniger (VRR?)“
    private var hinweisUsbVollGezeigt = false
    private var hinweisVrrGezeigt = false
    private var direktTaktKaumGemeldet = false
    /// tatsächliche Bildrate messen (z. B. 4K-MJPEG folgt der Konsole) und dem Zeichenweg melden
    /// Messfenster beginnt erst nach der Schonzeit eines Moduswechsels; liefert die Karte weniger als der Modus
    /// (z. B. 4K120-MJPEG, Konsole schickt 60), gilt die echte Rate – das ist kein Fehler und löst nichts aus.
    /// Fortnite-120 (Log 1.12. 14:33:56 „-24849.8/s“): die Schleife gehört zu GENAU einer Karten-Instanz – nach einem Neustart
    /// lief die alte mit dem Zähler der alten Karte weiter (negative Raten), und jeder Neustart fügte eine weitere hinzu
    private func direktTaktNachfuehren(vorher: Int, zeit: Double, karte: Karte10) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak karte] in
            guard let karte, let k = self.karte10, k === karte, let mb = self.aufnahme.metal else { return }
            let jetzt = CACurrentMediaTime(), n = k.bilder
            if jetzt < self.direktTaktRuheBis || zeit < self.direktTaktRuheBis { self.direktTaktKaumGemeldet = false; self.direktTaktNachfuehren(vorher: -1, zeit: jetzt, karte: k); return }
            if vorher >= 0 {
                let hz = Double(n - vorher) / (jetzt - zeit)
                let soll = Double(k.aktuell?.fps ?? 60)
                if hz > 5 && abs(hz - mb.quelleHz) > 1.5 {
                    protokoll("Direktweg: Karte liefert \(String(format: "%.1f", hz)) Bilder/s" + (hz < soll - 1.5 ? " (Modus \(Int(soll)) Hz – die Quelle schickt weniger)" : ""))
                    // Fortnite-120 (Log 1.12. 15:07–15:12: 49–117 Bilder/s im 120-Hz-Modus, Lücken schon in der Erfassung der Karte):
                    // meist VRR an der Konsole – einmal je Sitzung kurz sagen
                    if soll >= 100 && hz < soll * 0.92 && hz > soll * 0.55 && !self.hinweisVrrGezeigt {   // ~60 im 120-Modus = Quelle schickt 60, kein VRR
                        self.hinweisVrrGezeigt = true
                        self.hinweis("Console VRR on? Turn it off for capture", sekunden: 5)
                    }
                    mb.quelleHz = min(soll, hz.rounded()); self.aufnahme.aktualisiereVsync()
                } else if hz <= 5 && !self.direktTaktKaumGemeldet {
                    self.direktTaktKaumGemeldet = true
                    protokoll("Direktweg: Karte liefert kaum Bilder (\(String(format: "%.1f", hz))/s)")
                }
                if hz > 5 { self.direktTaktKaumGemeldet = false }
            }
            self.direktTaktNachfuehren(vorher: n, zeit: jetzt, karte: k)
        }
    }
    private func direktTonHolen() {
        guard let k = karte10, aufnahme.tonGeraet == nil, aufnahme.tonQuelleArt != "usb" else { return }
        let gemerkt = ud.string(forKey: "tonEingang")
        if gemerkt == "-" { return }
        let stamm = k.ziel.tonStamm
        // USB-Ton (usbton.swift): gilt, solange kein anderes Gerät als die Karte gewählt ist, das gerade da ist
        let anderesGeraet = gemerkt.map { g in !g.localizedCaseInsensitiveContains(stamm) && tonEingaenge().contains { $0.localizedName == g } } ?? false
        if !anderesGeraet {
            switch k.usbTonZustand {
            case .laeuft:
                protokoll("Direktweg: Ton direkt über USB verbunden (an Core Audio vorbei, \(Int(k.usbTonRate)) Hz)")
                aufnahme.setzeUsbTon(rate: k.usbTonRate)
                return
            case .greift:
                // Ton-Interface wird noch gegriffen (höchstens ~2 s) – noch nicht auf Core Audio ausweichen;
                // nach ~7,5 s ohne Ergebnis doch Core Audio (vorher: gar kein Ton, bis eine Meldung kam)
                if direktTonVersuche < 30 { direktTonVersuche += 1; DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.direktTonHolen() }; return }
                protokoll("Direktweg: USB-Ton greift seit ~7 s noch – Ton vorerst über Core Audio")
            case .gescheitert, .aus: break
            }
        }
        if let t = tonEingaenge().first(where: { $0.localizedName == gemerkt }) ?? tonEingaenge().first(where: { $0.localizedName.localizedCaseInsensitiveContains(stamm) }) {
            protokoll("Direktweg: Ton verbunden (\(t.localizedName))")
            aufnahme.setzeTon(t)
        } else if direktTonVersuche < 30 {
            direktTonVersuche += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.direktTonHolen() }
        }
    }
    /// HDR an/aus: im Direktweg sofort (Umrechnung der Karte + Anzeige), sonst Direktweg starten
    func setzeHDR(_ an: Bool) {
        guard let z = direktZiel() else { hinweis("HDR needs Direct mode", sekunden: 4); return }
        sdrSpiel.zuruecksetzen()
        ud.set(an, forKey: z.istUltra21 ? "hdr10" : "hdr10:" + z.kennung)
        guard let k = karte10 else { if an { direktFehlVergessen(z); direktSperreLoesen(); starteDirekt() }; return }
        k.hdr = an
        if k.hatAT {
            // die Anzeige folgt der Kennzeichnung der Bilder (hdrAusBild) – nur der Karte den Befehl schicken
            if !hdrFormatAngleichen(k, an: an, melden: true) { hinweis(an ? "HDR on" : "HDR off", sekunden: 2) }
            return
        }
        // Karte ohne Umschalt-Befehl: echtes HDR nur im 10-Bit-Format P010 → Format wechseln
        let jetzt = k.aktuell
        if an {
            let p = k.modi.filter { $0.art == .p010 }
            guard let ziel = p.filter({ $0.w == jetzt?.w && $0.h == jetzt?.h }).max(by: { $0.fps < $1.fps }) ?? p.last else {
                ud.set(false, forKey: "hdr10:" + z.kennung); k.hdr = false
                hinweis("No HDR on this card", sekunden: 5)
                return
            }
            hinweis("HDR on", sekunden: 3)
            // 1.12.: automatisch, nicht als Wahl merken (sonst P010 gespeichert → jeder Start höchstens 60 Hz)
            direktModusAutomatisch(ziel, grund: "HDR on – 10-bit")
        } else {
            aufnahme.metal?.hdr = false
            hinweis("HDR off", sekunden: 2)
            if jetzt?.art == .p010, let ziel = k.modi.filter({ $0.art == .nv12 && $0.w == jetzt?.w && $0.h == jetzt?.h }).max(by: { $0.fps < $1.fps }) { direktModusAutomatisch(ziel, grund: "HDR off") }
        }
    }
    /// Format ausdrücklich in den Einstellungen gewählt (1.12., Nutzer): HDR folgt dem Format.
    /// P010 → HDR an (automatisch, P010 wird NIE als direktModus gemerkt – gemerkt wird dieselbe Auflösung in 8 Bit,
    /// beim nächsten Start holt die HDR-Prüfung nach dem ersten Bild P010 von selbst). Anderes Format bei HDR → HDR aus.
    func direktFormatGewaehlt(_ m: DirektModus) {
        guard let k = karte10 else { return }
        let z = k.ziel
        let e = FormatHDRKopplung.entscheide(art: m.art, hdrAn: hdrFuer(z), achtBitHDR: Karte10.hdrAchtBitVoll && k.hatAT)
        // erst HDR setzen, dann den Wunsch: die Karte liest hdr beim Aushandeln
        if let an = e.hdrNeu {
            ud.set(an, forKey: z.istUltra21 ? "hdr10" : "hdr10:" + z.kennung)
            k.hdr = an
            if !an && !k.hatAT { aufnahme.metal?.hdr = false }
            hinweis(an ? "HDR on" : "HDR off", sekunden: 2)
        }
        if e.automatisch {
            if let n = FormatHDRKopplung.merkModus(fuer: m, modi: k.modi) { ud.set(n.schluessel, forKey: direktModusSchluessel(z)) }
            direktModusAutomatisch(m, grund: "P010 – HDR on")
        } else {
            direktModusWaehlen(m)
        }
    }
    /// Direktweg ein/aus (aus = macOS-Weg wie früher, ohne HDR/4K120 aus eigener Hand)
    func setzeDirektweg(_ an: Bool) {
        Hauptfaden.ort(an ? "Direktweg an (Schalter)" : "Direktweg aus (Schalter)")
        protokoll("Direktweg: Schalter " + (an ? "an" : "aus") + (karte10 == nil ? "" : karte10!.uebernommen ? " (Karte übernommen)" : " (Übernahme läuft)"))
        if let z = karte10?.ziel ?? direktZiel() { ud.set(an, forKey: z.istUltra21 ? "direktweg" : "direktweg:" + z.kennung); if an { direktFehlVergessen(z) } }
        if an {
            direktSperreLoesen()
            if karte10 == nil { starteDirekt() }
            // der vorige Direktweg hält gerade erst an (schnell aus und wieder an): sobald er fertig ist, neu übernehmen
            else if karte10?.stoppt == true { direktWiederAn = true; protokoll("Direktweg: hält noch an – übernimmt danach neu") }
        } else {
            direktWiederAn = false
            direktNeustartDanach = false   // ein laufender Neustart darf die Karte danach nicht wieder übernehmen
            if let k = karte10, !k.stoppt { hinweis("Handing the card back to macOS …", sekunden: 4); aufnahme.setzeTon(nil); k.stoppe() }
        }
    }
    /// Schalter wurde wieder eingeschaltet, während der Direktweg noch anhielt
    private var direktWiederAn = false
    /// bis dann meldet sich die Karte nach dem Ende des Direktwegs bei macOS neu an
    private var direktUmbruchBis = 0.0
    /// Karte wird gerade am USB neu angemeldet (Übernahme, Rückgabe, volle Neuübernahme) – AVFoundation ordnet dann
    /// seine Geräteliste um. Verdacht 29.11.: der Hänger kam genau dann, als die offenen Einstellungen (Takt 0,5 s und
    /// die An-/Abmelde-Meldungen) AVFoundation nach den Geräten fragten.
    var karteImUmbruch: Bool {
        if let k = karte10, k.seitUebernahme < 2.5 { return true }
        return CACurrentMediaTime() < direktUmbruchBis
    }
    private var videoGeraeteGemerkt: [AVCaptureDevice] = []
    /// Geräteliste für Anzeigen und Abfragen auf dem Hauptfaden: im Umbruch die zuletzt gelesene statt AVFoundation zu fragen
    /// 29.11.: höchstens alle 5 s neu suchen (die Seite Quelle fragt im 0,5-s-Takt; die Gerätesuche von AVFoundation kostete
    /// auf dem Hauptfaden 8–20 ms) – An- und Abmelden leeren den Stand sofort (videoGeraeteVergessen)
    func videoGeraeteRuhig() -> [AVCaptureDevice] {
        let t = CACurrentMediaTime()
        if !karteImUmbruch && (videoGeraeteUm == 0 || t - videoGeraeteUm > 5) { videoGeraeteGemerkt = Aufnahme.videoGeraete(); videoGeraeteUm = t }
        return videoGeraeteGemerkt
    }
    private var videoGeraeteUm = 0.0
    func videoGeraeteVergessen() { videoGeraeteUm = 0 }
    /// HDR an, Spiel liefert SDR → vorübergehend 8 Bit (siehe SdrSpielWaechter)
    private(set) var sdrSpiel = SdrSpielWaechter()
    private var sdrSpielFragt = false
    func sdrSpielPruefen() {
        guard let k = karte10, k.hatAT, k.uebernommen, !k.stoppt, k.aktuell != nil, hdrFuer(k.ziel), !sdrSpielFragt,
              kartentester == nil, CACurrentMediaTime() - direktStartUm > 6 else { return }
        sdrSpielFragt = true
        let z = k.ziel
        Karte10.imHintergrund({ karteAT(0x37, ziel: z).map { KartenEingangInfo.deuten($0) } }) { [weak self] info in
            guard let self else { return }
            self.sdrSpielFragt = false
            guard self.karte10 === k, self.hdrFuer(k.ziel), let info else { return }
            switch self.sdrSpiel.melde(info.hdrVermutet) {
            case .aufAchtBit?:
                protokoll("Direktweg: HDR an, Spiel liefert SDR (Eingang: \(info.text)) – vorübergehend 8 Bit, HDR-Einstellung bleibt")
                k.hdr = false
                if let jetzt = k.aktuell, jetzt.art == .p010, let ziel = SdrSpielWaechter.achtBitZiel(jetzt, modi: k.modi) {
                    self.direktModusAutomatisch(ziel, grund: "game in SDR – 8-bit")
                }
                self.hinweis("Game in SDR – 8-bit", sekunden: 3)
            case .zurueckAufHDR?:
                protokoll("Direktweg: Spiel liefert wieder HDR (Eingang: \(info.text)) – zurück auf 10 Bit")
                k.hdr = true
                if !self.hdrFormatAngleichen(k, an: true, melden: false) { protokoll("Direktweg: kein P010 für den jetzigen Modus – HDR in 8 Bit") }
                self.hinweis("Game in HDR – 10-bit", sekunden: 3)
            case nil: break
            }
        }
    }
    /// HDR an → passendes P010-Format (gleiche Auflösung, höchste Hz bis zur jetzigen), HDR aus → NV12 zurück
    private var hdrFormatPruefen = false
    @discardableResult func hdrFormatAngleichen(_ k: Karte10, an: Bool, melden: Bool) -> Bool {
        guard let jetzt = k.aktuell else { return false }
        if an {
            guard jetzt.art != .p010 else { return false }
            let p = k.modi.filter { $0.art == .p010 && $0.w == jetzt.w && $0.h == jetzt.h }
            // Option „HDR in 8 Bit mit voller Bildrate“ (1.12., defaults hdrAchtBitVoll): mit AT-Befehlen kommt PQ auch in 8 Bit an –
            // nicht auf P010 mit weniger Hz wechseln (4K: 30 statt 60 Hz = doppelte Übertragungszeit je Bild)
            if Karte10.hdrAchtBitVoll, k.hatAT, !p.contains(where: { $0.fps >= jetzt.fps }) {
                protokoll("Direktweg: HDR an in 8 Bit (\(jetzt.schluessel)) – Option hdrAchtBitVoll, kein Wechsel auf P010 mit weniger Hz")
                return false
            }
            guard let ziel = p.filter({ $0.fps <= jetzt.fps }).max(by: { $0.fps < $1.fps }) ?? p.max(by: { $0.fps < $1.fps }) else { return false }
            if melden { hinweis("HDR on", sekunden: 3) }
            direktModusAutomatisch(ziel, grund: "HDR on – 10-bit"); return true
        } else {
            guard jetzt.art == .p010 else { return false }
            let n = k.modi.filter { $0.art != .p010 && $0.w == jetzt.w && $0.h == jetzt.h }
            guard let ziel = n.filter({ $0.art == .nv12 }).max(by: { $0.fps < $1.fps }) ?? n.max(by: { $0.fps < $1.fps }) else { return false }
            direktModusAutomatisch(ziel, grund: "HDR off"); return true
        }
    }
    func direktModusWaehlen(_ m: DirektModus) {
        guard let k = karte10 else { return }
        protokoll("Direktweg: Wechsel auf \(m.schluessel)")
        k.wunsch = m
    }
    /// automatischer Wechsel (HDR-Format) – wird nicht als direktModus gespeichert
    func direktModusAutomatisch(_ m: DirektModus, grund: String) {
        guard let k = karte10 else { return }
        protokoll("Direktweg: Wechsel auf \(m.schluessel) (automatisch, \(grund))")
        k.wunschAutomatisch(m, grund: grund)
    }
    func stoppeDirekt() { if let k = karte10 { aufnahme.setzeTon(nil); k.stoppe() } }

    // MARK: Capture Card neu starten (Einstellungen › Quelle, ⇧⌘R, „Neu verbinden“)
    private(set) var karteNeustartLaeuft = false
    private var neustartFertig: ((Bool, String) -> Void)?
    private(set) var neustartUm = 0.0
    private var neustartNr = 0
    /// Direktweg wurde für einen Neustart angehalten → in direktBeendet sofort wieder übernehmen
    private(set) var direktNeustartDanach = false
    /// sauberer Neustart des laufenden Kartenwegs samt Ton. Direktweg: anhalten, Karte freigeben, wieder übernehmen
    /// (ohne Umweg über macOS) und den Modus neu aushandeln. macOS-Weg: Sitzung anhalten, Eingang neu anlegen, starten.
    func karteNeuStarten(_ fertig: ((Bool, String) -> Void)? = nil) {
        Hauptfaden.ort("karteNeuStarten")
        guard !karteNeustartLaeuft else { return }
        guard fern == nil, xbox == nil, testbild == nil, startwahl == nil else { fertig?(false, "No capture card is running"); return }
        karteNeustartLaeuft = true; neustartFertig = fertig; neustartUm = CACurrentMediaTime(); neustartNr += 1
        let nr = neustartNr
        // nie ewig „Startet neu …“: ohne Bild (kein Signal) nach 12 s trotzdem fertig melden
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, self.karteNeustartLaeuft, self.neustartNr == nr else { return }
            self.neustartEnde(true, self.karte10 != nil || self.aufnahme.geraet != nil
                ? "Restarted – no picture yet"
                : "Card not back yet")
        }
        if let k = karte10, !k.uebernommen {
            // die Übernahme läuft gerade erst (Karte wird neu angemeldet): nicht abbrechen – das ließ den Neustart
            // scheitern („Übernahme gescheitert“) und fiel auf macOS zurück. Fertig meldet direktBereit / direktBeendet.
            protokoll("Neustart: Capture Card (Direktweg) wird gerade übernommen – kein zweiter Anlauf, warte auf das erste Bild")
            hinweis("Restarting capture card …", sekunden: 3)
            return
        }
        if let k = karte10 {
            protokoll("Neustart: Capture Card (Direktweg) – anhalten, neu übernehmen, Modus neu aushandeln")
            hinweis("Restarting capture card …", sekunden: 3)
            direktNeustartDanach = true
            aufnahme.setzeTon(nil)
            k.behalten = true
            k.stoppe()
            return
        }
        if let g = aufnahme.geraet {
            protokoll("Neustart: Capture Card (macOS-Weg) – Sitzung anhalten, Eingang neu anlegen")
            hinweis("Restarting capture card …", sekunden: 3)
            let m = aufnahme.modus
            aufnahme.geraetWeg()          // Eingang lösen, Ton aus
            aufnahme.sitzungAnhalten { [weak self] in
                guard let self, self.karteNeustartLaeuft, self.neustartNr == nr else { return }
                self.wechsle(zu: g, modus: m, tonMit: true)
                if self.aufnahme.geraet == nil { self.neustartEnde(false, "Couldn’t reopen – replug the card"); return }
                self.neustartAufBild(nr: nr, ab: self.aufnahme.testBilder)
            }
            return
        }
        // keine Karte offen: so verbinden wie beim Einstecken
        protokoll("Neustart: keine Karte offen – verbinde neu")
        direktSperreLoesen()
        direktZielCache = nil
        if direktweg || hdrAn { starteDirekt() }
        if karte10 == nil && aufnahme.geraet == nil { leiseFehler = true; starteStandard(); leiseFehler = false }
        if karte10 != nil { return }            // Ende kommt über direktBereit / direktBeendet
        if aufnahme.geraet != nil { neustartAufBild(nr: nr, ab: aufnahme.testBilder); return }
        neustartEnde(false, "No capture card found")
    }
    /// macOS-Weg: warten, bis wieder Bilder kommen
    private func neustartAufBild(nr: Int, ab n: Int) {
        guard karteNeustartLaeuft, neustartNr == nr else { return }
        if aufnahme.testBilder > n {
            let ms = (CACurrentMediaTime() - neustartUm) * 1000
            protokoll("Karte bereit nach \(Int(ms.rounded())) ms (macOS-Weg, Neustart)")
            neustartEnde(true, "Restarted · picture after \(String(format: "%.1f", ms / 1000)) s")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in self?.neustartAufBild(nr: nr, ab: n) }
    }
    private func neustartEnde(_ ok: Bool, _ text: String) {
        guard karteNeustartLaeuft else { return }
        karteNeustartLaeuft = false; direktNeustartDanach = false
        protokoll("Neustart: " + (ok ? "fertig" : "gescheitert") + " nach \(Int(((CACurrentMediaTime() - neustartUm) * 1000).rounded())) ms – \(text)")
        hinweis(text, sekunden: ok ? 3 : 6)
        let f = neustartFertig; neustartFertig = nil
        f?(ok, text)
        if overlay.istOffen { overlay.aktualisiere() }
    }
    /// erstes Bild des Direktwegs nach dem Start
    private func direktBereit(_ ms: Double) {
        guard karteNeustartLaeuft else { return }
        let s = (CACurrentMediaTime() - neustartUm)
        neustartEnde(true, "Restarted · picture after \(String(format: "%.1f", s)) s")
    }

    private func direktBeendet(_ fehler: String?) {
        Hauptfaden.ort("direktBeendet")
        let ziel = karte10?.ziel
        karte10 = nil
        direktZielCache = nil
        // Neustart: gleich wieder übernehmen (Karte wurde nicht an macOS zurückgegeben)
        if direktNeustartDanach && fehler == nil && (direktweg || hdrAn) && startwahl == nil {
            direktNeustartDanach = false
            direktSperreLoesen()
            starteDirekt(schnell: true, ziel: ziel)
            if karte10 == nil {
                // ließ sich nicht starten (z. B. Fehler gemerkt): Karte an macOS zurück, die Suche verbindet sie dann normal
                if let ziel { Karte10.zurueckgeben(ziel) }
                aufnahme.testbildAn = false; aufnahme.metal?.hdr = false; aufnahme.metal?.hdrAusBild = false
                karteVerloren = true
                neustartEnde(false, "Direct failed – using macOS")
            }
            return
        }
        // Neustart lief, Schalter inzwischen aus: wegen `behalten` wurde die Karte nicht zurückgegeben → jetzt an macOS
        if direktNeustartDanach && fehler == nil, let ziel { Karte10.zurueckgeben(ziel) }
        direktNeustartDanach = false
        aufnahme.testbildAn = false
        aufnahme.metal?.hdrAusBild = false
        aufnahme.metal?.hdr = false
        // beim Neustart gescheitert: nie als dauerhaften Fehler der Karte merken, nur der normale Rückfall
        let warNeustart = karteNeustartLaeuft
        if warNeustart {
            neustartEnde(false, (fehler ?? "Direct mode ended") + " – picture now comes through macOS")
        }
        if let fehler {
            // Rückfall auf den macOS-Weg – der Schalter bleibt an (meist nur ein USB-Aussetzer). Später neuer Versuch,
            // mit wachsendem Abstand, damit eine Karte, die es wirklich nicht kann, nicht dauernd das Bild unterbricht.
            // lief er lange gut, war es ein einzelner Aussetzer → wieder mit kurzer Wartezeit anfangen
            let lief = CACurrentMediaTime() - direktStartUm
            if lief > 600 { direktRueckfaelle = 0 }
            // Dauerhaft gemerkt wird nur, wenn die volle Übernahme bzw. der Start mehrmals hintereinander gleich scheitert,
            // die Karte dabei die ganze Zeit am USB hing und vor dem Start ein Bild da war. Nicht gezählt: Neustart,
            // fehlendes Signal (macOS-Weg ohne Bild), Karte zwischendurch weg.
            let zaehlt = !warNeustart && direktStartMitBild && (ziel.map { direktKarteDa($0) } ?? false)
            if lief >= 45 { direktKurzFehl = 0 } else if zaehlt { direktKurzFehl += 1 }
            if !zaehlt { protokoll("Direktweg: Fehlschlag zählt nicht für das Merken (" + (warNeustart ? "Neustart" : !direktStartMitBild ? "kein Bild/Signal vor dem Start" : "Karte war weg") + ")") }
            if let ziel, direktKurzFehl >= 3 || fehler.contains("isochron") {
                ud.set(Date().timeIntervalSince1970, forKey: direktFehlSchluessel(ziel))
                protokoll("Direktweg: Fehler für \(ziel.name) gemerkt – kein automatischer Versuch für 7 Tage")
            }
            // Karte war wirklich weg (abgesteckt / von Hand zurückgesetzt), nachdem der Direktweg lange lief: kommt sie wieder,
            // gleich wieder den Direktweg nehmen (Log 1.12. 14:23: 60 s Sperre → macOS-Weg mit 1080p60 bei einer 4K30-Quelle)
            let abgesteckt = fehler == "The capture card was disconnected" && lief >= 30
            if !abgesteckt { direktRueckfaelle += 1 }
            let warte = abgesteckt ? 2.0 : min(1800.0, 60 * pow(2, Double(direktRueckfaelle - 1)))
            direktSperreBis = CACurrentMediaTime() + warte
            let versuch = ziel.map { $0.erprobt ? "" : " (trying \($0.name))" } ?? ""
            protokoll("Direktweg: \(fehler)\(versuch) – macOS-Weg als Rückfall, neuer Versuch in \(Int(warte)) s")
            hinweis(fehler + " – using the macOS path, Bypass will try again later", sekunden: 6)
        }
        // macOS bekommt die Karte zurück → die Suche verbindet sie wie nach dem Einstecken
        karteVerloren = true
        direktUmbruchBis = CACurrentMediaTime() + 2.5
        // Schalter inzwischen wieder an (schnell aus/an): Karte gleich wieder übernehmen statt über den macOS-Weg
        if direktWiederAn {
            direktWiederAn = false
            if fehler == nil && (direktweg || hdrAn) && startwahl == nil { protokoll("Direktweg: Schalter war wieder an – übernehme neu"); starteDirekt() }
        }
        if karte10 == nil && fehler == nil { protokoll("Direktweg: aus – macOS-Weg verbindet die Karte, sobald macOS sie wieder meldet") }
        if overlay.istOffen { overlay.aktualisiere() }
    }

    // MARK: Startmenü (glasstart.swift): Capture Card, PlayStation oder Xbox
    var startwahl: StartKarte?
    /// Intro beim Start (intro.swift); Klick oder Taste überspringt
    var intro: IntroAnsicht?
    /// Setup beim ersten Start (einrichtung.swift)
    var setup: SetupAnsicht?
    /// Boot-Intro beim allerersten Start (erststart.swift)
    var erststart: ErststartAnsicht?
    let setupHilfe = SetupHilfe()
    func zeigeIntro() {
        guard intro == nil else { return }
        // das „b“ des Intros endet genau auf dem des Startbildschirms; der baut sich danach um es herum auf
        let i = IntroAnsicht(frame: buehne.bounds, start: startwahl)
        startwahl?.aufbauVorbereiten()
        i.autoresizingMask = [.width, .height]
        // danach beim ersten Mal das Setup (einrichtung.swift): der Startbildschirm geht in sein Panel über
        i.fertig = { [weak self] in self?.intro?.removeFromSuperview(); self?.intro = nil; self?.setupBeimStart() }
        buehne.addSubview(i)
        intro = i
    }
    var kameraErlaubt = true
    /// Kamera/Mikrofon wurden schon einmal gefragt (sonst startet die Kartensuche nicht von selbst – Remote-Play-Nutzer
    /// sollen beim ersten Start keine Abfrage sehen)
    var kartenZugriffGeklaert: Bool { AVCaptureDevice.authorizationStatus(for: .video) != .notDetermined }
    private var mikroHinweisGezeigt = false
    /// vor dem Start der Capture Card: Kamera und Mikrofon erfragen (nur beim ersten Mal sichtbar), dann `weiter`
    func kartenZugriff(_ weiter: @escaping () -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { ok in
            AVCaptureDevice.requestAccess(for: .audio) { tonOk in
                DispatchQueue.main.async {
                    self.kameraErlaubt = ok
                    if ok && !tonOk { self.mikroHinweis() }
                    // hält Bypass Studio die Karte, gibt es sie zuerst frei (zuspieler.swift)
                    self.studioQuelleFreigeben(weiter)
                }
            }
        }
    }
    /// ohne Mikrofon-Freigabe bleibt die Capture Card stumm – einmal je Start deutlich sagen, mit Weg in die Systemeinstellungen
    func mikroHinweis() {
        guard !mikroHinweisGezeigt else { return }
        mikroHinweisGezeigt = true
        protokoll("Mikrofon nicht erlaubt – Capture Card ohne Ton")
        datenschutzDialog("Capture card audio needs microphone access. Without it, the game stays silent.\n\nSystem Settings → Privacy & Security → Microphone → turn on “Bypass”.", bereich: "Privacy_Microphone")
    }
    /// Hinweis mit Knopf, der den passenden Bereich in den Systemeinstellungen öffnet
    func datenschutzDialog(_ text: String, bereich: String) {
        let a = NSAlert(); a.messageText = "Bypass"; a.informativeText = text
        a.addButton(withTitle: "Open System Settings")
        a.addButton(withTitle: "Later")
        if a.runModal() == .alertFirstButtonReturn, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + bereich) {
            NSWorkspace.shared.open(url)
        }
    }
    @objc func startwahlZeigen() { guard !kamPerTaste() else { return }; tasteQ(von: "Menüleiste Q") }
    @objc func karteNeuStartenMenue() { karteNeuStarten() }
    /// Tastenkürzel ohne Sondertaste (E, F, I, V, P, T, Q, M …) nur im Hauptfenster und nicht beim Tippen –
    /// sonst landen Buchstaben aus dem PSN-Anmeldefenster oder Dialogen als Befehl statt als Text
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if setup != nil || intro != nil || erststart != nil, let a = item.action,
           [#selector(zeigeEinstellungen), #selector(startwahlZeigen), #selector(overlayUmschalten), #selector(setupZeigen)].contains(a) { return false }
        if !item.keyEquivalent.isEmpty && item.keyEquivalentModifierMask.intersection([.command, .control, .option]).isEmpty {
            if NSApp.keyWindow !== fenster || NSApp.modalWindow != nil { return false }
            if fenster.firstResponder is NSTextView { return false }
        }
        return true
    }
    func zeigeStartwahl(ausSetup: SetupAnsicht? = nil) {
        guard startwahl == nil else { return }
        guard setup == nil || ausSetup != nil else { return }
        if let a = startAbgang { a.halt(); a.removeFromSuperview(); startAbgang = nil; uebergabeTaktHalt(); overlay.statusFreigeben(von: nil, zeigen: false) }
        let letzte = ud.string(forKey: "letzteQuelle")
        let laeuft = karte10 != nil || aufnahme.geraet != nil || fern != nil || xbox != nil
        let karte = startKarteGefunden()
        let s = StartKarte(letzte: letzte, bildLaeuft: laeuft, zustand: startZustand(), kartenGbit: karte.flatMap { $0.gbit > 0 ? $0.gbit : nil })
        s.frame = buehne.bounds
        s.autoresizingMask = [.width, .height]
        s.resizeSubviews(withOldSize: s.bounds.size)
        s.bildZaehler = { [weak self] in self?.aufnahme.testBilder ?? 0 }
        s.gewaehlt = { [weak self] id, profil in self?.startwahlFertig(id, profil: profil) }
        s.einstellungen = { [weak self] in
            guard let self else { return }
            self.overlay.oeffneFeld(von: self.startRahmen(sichtbar: true))
            self.startPanelGeht()   // Startbildschirm bleibt dahinter: nur sein Panel-Inhalt gleitet hinaus
        }
        s.aktion = { [weak self] a in self?.startAktion(a) }
        s.zustandHolen = { [weak self] in self?.startZustand() ?? StartZustand() }
        // läuft schon eine Quelle → zurück ohne Wechsel möglich
        if laeuft {
            s.zurueck = { [weak self] in self?.startwahlWeg() }
        }
        // E/Tab → Q: das offene Panel (Einstellungen oder Tab-Menü) verwandelt sich in das Panel des Startbildschirms
        let aus = overlay.offenerRahmen()
        // Zustand → Q (28.11. spät): „Verbinde …“ und Start haben dasselbe Panel – EINE Hülle, die Inhalte gleiten (wie E ↔ Q)
        // (Setup → Start, 29.11.: kein gemeinsames Panel mehr – das Kapitel wischt hinaus, der Startbildschirm geht danach auf)
        let ausStatus = ausSetup == nil && aus == nil && overlay.statusSichtbar ? overlay.statusRahmen(sichtbar: true) : nil
        if ausSetup != nil { setup = nil }   // Grund: ab jetzt trägt ihn der Startbildschirm
        s.alphaValue = 0   // die Bewegung blendet ihn ein
        buehne.addSubview(s)
        s.layoutSubtreeIfNeeded()
        startwahl = s
        overlay.grundAbgleichen()   // gemeinsamer Grund: blendet ein bzw. bleibt beim Wechsel E → Q stehen
        if laeuft { aufnahme.setzeHintergrundUnscharf(true) }   // Q über laufendem Spiel: Bild dahinter weich
        // erst jetzt Einstellungen/Menü schließen: so bleibt die Unschärfe beim Wechsel E → Q durchgehend an
        // (sie laufen dabei in startRahmen hinein)
        let ausFeld = overlay.feldOffen
        startwahlKommtNeu = true   // die Einstellungen sollen nicht zusätzlich das Panel hereingleiten lassen (macht unten gleiteRein)
        if overlay.istOffen { overlay.schliesse() }
        startwahlKommtNeu = false
        // E → Q: EIN Rahmen ändert seine Größe, die Inhalte gleiten; Tab → Q: das Menü-Panel verwandelt sich
        if let su = ausSetup {
            setup = su; setupWeg()
            DispatchQueue.main.asyncAfter(deadline: .now() + (Bewegung.ruhig ? 0 : SetupAnsicht.startNachWeg)) { [weak self, weak s] in
                guard let s, self?.startwahl === s else { return }
                Bewegung.oeffne(s)
            }
            wechselProtokoll("Setup→Q", "Wischen + Öffnen")
        }
        else if let ausStatus, let nach = startRahmen() {
            Bewegung.gleiteRein(s, inhalt: s.gleitInhalt, rahmenAus: { [weak s] in s?.gleitRahmen($0) }, von: ausStatus, wirt: buehne)
            overlay.statusWeg(nach: nach); wechselProtokoll("Status→Q", "Hülle+Gleiten")
        }
        else if let aus, ausFeld { Bewegung.gleiteRein(s, inhalt: s.gleitInhalt, rahmenAus: { [weak s] in s?.gleitRahmen($0) }, von: aus, wirt: buehne); wechselProtokoll("E→Q", "Hülle+Gleiten (neuer Startbildschirm, Einstellungen gleiten hinaus)") }
        else if let aus { Bewegung.entfalte(s, skaliert: s.karteAnsicht, mit: s.karteBegleiter, von: aus, wirt: buehne); wechselProtokoll("Tab→Q", "Entfalten") }
        else { Bewegung.oeffne(s); wechselProtokoll("nichts→Q", "Öffnen") }
        overlay.setzeStatus(nil)
        protokoll("Startmenü: Quelle wählen")
    }
    /// zeigeStartwahl schließt gerade die Einstellungen in den NEUEN Startbildschirm hinein (Overlay.startPanelKommt)
    private var startwahlKommtNeu = false
    /// Q → E, Startbildschirm bleibt dahinter stehen: nur der Inhalt seines Panels gleitet hinaus (EIN Rahmen, Bewegung.gleite)
    func startPanelGeht() {
        guard let s = startwahl, overlay.feldOffen, let ziel = overlay.feldRahmen() else { return }
        Bewegung.gleiteRaus(s, inhalt: s.gleitInhalt, rahmenAus: { [weak s] in s?.gleitRahmen($0) }, nach: ziel, wirt: buehne, eigeneDeckkraft: true) {}
    }
    /// Rahmen des Panels des offenen Startbildschirms (Wirt-Koordinaten), für die Wechsel-Bewegung Q ↔ E ↔ Tab
    func startRahmen(sichtbar: Bool = false) -> CGRect? {
        guard let s = startwahl else { return nil }
        return Bewegung.rahmen(s.karteAnsicht, in: buehne, sichtbar: sichtbar)
    }
    /// Startbildschirm weg (blendet kurz aus, danach entfernt). `nach`: Rahmen, in den sein Panel dabei hineinläuft
    /// (Q → E / Q → Tab: es wird zu den Einstellungen bzw. zum Tab-Menü)
    func startwahlWeg(nach: CGRect? = nil, gleitend: Bool = false) {
        guard let s = startwahl else { return }
        s.halt(); startwahl = nil
        if !overlay.feldOffen { aufnahme.setzeHintergrundUnscharf(false) }
        overlay.grundAbgleichen()
        let weg = { [weak self] in if self?.startwahl !== s { s.removeFromSuperview() } }
        if let nach, gleitend { Bewegung.gleiteRaus(s, inhalt: s.gleitInhalt, rahmenAus: { [weak s] in s?.gleitRahmen($0) }, nach: nach, wirt: buehne, fertig: weg) }
        else if let nach { Bewegung.verwandle(s, skaliert: s.karteAnsicht, mit: s.karteBegleiter, nach: nach, wirt: buehne, fertig: weg) }
        else { Bewegung.schliesse(s, fertig: weg) }
    }
    func startwahlFertig(_ id: String, profil: String?) {
        // Startbildschirm bleibt stehen und zeigt in der Zeile, wie weit die Verbindung ist (ladeAnzeigenPruefen nimmt ihn weg)
        ladeKlick = (id, CACurrentMediaTime(), aufnahme.testBilder)
        aufnahme.setzeHintergrundUnscharf(false)
        if let s = startwahl {
            s.halt(); startwahl = nil
            startAbgang?.removeFromSuperview()
            startAbgang = s
            s.zeigeLaden { [weak self] in self?.ladestand() }
            uebergabeTaktStarten()
            // ein Zustands-Bildschirm (Verbinde …) wartet hinter dem Startbildschirm, bis der ihn übergibt (startZuStatus)
            overlay.statusZurueckhalten()
        }
        if overlay.feldOffen { overlay.schliesse() }
        ud.set(id, forKey: "letzteQuelle")
        // „Zuletzt gespielt“: Spielprofil (falls eins gewählt/aktiv) oder Name der Quelle
        let profilJetzt = profil ?? Profilspeicher.aktiv
        let standard = id == "karte" ? (startKarteGefunden()?.name ?? "Capture Card") : (id == "ps" ? "PlayStation" : "Xbox")
        Spielverlauf.merke(quelle: id, name: profilJetzt ?? standard)
        if let profil, let p = Profilspeicher.alle().first(where: { $0.name == profil }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.overlay.ladeProfil(p) }
        }
        protokoll("Startmenü: \(id == "ps" ? "PlayStation Remote Play" : id == "xbox" ? "Xbox Remote Play" : "Capture Card")")
        switch id {
        // 1.12. abends (Nutzer): Remote Play geht direkt in die Remote-Play-Ansicht (Verbinden-Bildschirm → Bild), nicht
        // in die Einstellungen. Die gehen nur auf, wenn wirklich etwas einzurichten ist (nie gekoppelt / nicht angemeldet) –
        // dann auf Source, und sie schließen sich selbst, sobald die Verbindung steht (rpEinstellungenPruefen).
        case "ps":
            if xbox != nil { stoppeXbox(zurKarte: false) }
            if fern == nil { starteFern() }
            if let f = fern, !(f.gewaehlt.map { g in f.konsolen.contains { $0.hostID == g } } ?? false) { rpEinrichtenOeffnen() }
        case "xbox":
            if fern != nil { stoppeFern(zurKarte: false) }
            if xbox == nil { starteXbox() }
            if let x = xbox {
                if x.konto == nil { rpEinrichtenOeffnen() }
                else if !x.verbunden && !x.verbindet { x.gleichVerbinden = true }   // wie PS: gewählte Xbox gleich verbinden
            }
        case "karte":
            if fern != nil { stoppeFern(zurKarte: false) }
            if xbox != nil { stoppeXbox(zurKarte: false) }
            kartenZugriff { [weak self] in self?.karteStarten() }
        default: break
        }
    }
    /// Einstellungen wurden von der Quellenwahl (nicht vom Nutzer per E) geöffnet: schließen, sobald Remote Play Bild hat
    private var rpEinstellungenAuto = false
    private func rpEinrichtenOeffnen() {
        overlay.oeffneFeld("Quelle")
        rpEinstellungenAuto = overlay.feldOffen
    }
    /// im Status-Takt (0,5 s): Verbindung steht und das erste Bild ist da → die automatisch geöffneten Einstellungen zu
    private func rpEinstellungenPruefen() {
        guard rpEinstellungenAuto else { return }
        guard overlay.feldOffen, fern != nil || xbox != nil else { rpEinstellungenAuto = false; return }
        let verbunden = (fern?.verbunden ?? false) || (xbox?.verbunden ?? false)
        let bilder = (fern?.bilder ?? 0) + (xbox?.bilder ?? 0)
        guard verbunden, bilder > 0, aufnahme.sekundenOhneBild < 1 else { return }
        rpEinstellungenAuto = false
        protokoll("Remote Play verbunden: Einstellungen (von der Quellenwahl geöffnet) schließen sich")
        overlay.schliesse()
    }
    /// Capture Card als Quelle starten (nach geklärtem Kamerazugriff); neuer Start = neuer Direktweg-Anlauf
    func karteStarten() {
        // Direktweg liest die Karte selbst über USB – dafür braucht es die Kamerafreigabe nicht
        let direktOhneKamera = !kameraErlaubt && (direktweg || hdrAn)
        guard kameraErlaubt || direktOhneKamera else {
            // Start sauber zurückdrehen (sonst bliebe ein leerer Zustands-Bildschirm ohne Hinweis): zurück zur Quellenwahl,
            // deren Kachel „Camera access missing“ zeigt; den Dialog erst danach
            ladeKlick = nil
            if let s = startAbgang { startAbgang = nil; s.halt(); uebergabeTaktHalt(); s.removeFromSuperview() }
            overlay.statusFreigeben(von: nil, zeigen: false)
            zeigeStartwahl()
            DispatchQueue.main.async { [weak self] in
                self?.datenschutzDialog("Bypass needs camera access to show the capture card’s picture.\n\nSystem Settings → Privacy & Security → Camera → turn on “Bypass”.", bereich: "Privacy_Camera")
            }
            return
        }
        direktSperreLoesen()
        if karte10 == nil && aufnahme.geraet == nil {
            if direktweg || hdrAn { starteDirekt() } else { starteStandard() }
        }
    }

    // MARK: Fernspiel (fernspiel.swift): PlayStation Remote Play statt Capture Card – gleicher Bildweg
    var fern: PSFernspiel?
    private var fernTaktZeit = 0.0, fernTaktBilder = 0
    func starteFern() {
        guard fern == nil, let mb = aufnahme.metal else { return }
        testbild?.stoppe(); testbild = nil
        if karte10 != nil { stoppeDirekt() }
        if aufnahme.geraet != nil { aufnahme.geraetWeg() }
        if aufnahme.darstellung == "system" { aufnahme.setzeDarstellung("metal-frei") }
        // Controller müssen für macOS sichtbar sein (Ladeschutz hält PS-Controller fest)
        ladeschutzStoppen()
        ud.set("ps", forKey: "quelle")
        aufnahme.testbildAn = true
        aufnahme.messName = "Remote Play"
        aufnahme.bereichFest = "begrenzt"
        mb.hdr = false
        mb.quelleHz = 60
        aufnahme.aktualisiereVsync()
        let f = PSFernspiel()
        f.bildSenke = { [weak self] sb in self?.aufnahme.testbildEmpfangen(sb) }
        f.tonFormat = { [weak self] _, rate in self?.aufnahme.setzeNetzTon(Double(rate)) }
        f.tonSenke = { [weak self, weak f] p, n in
            guard let self, let f else { return }
            self.aufnahme.netzTon(p, frames: n, kanaele: f.tonKanaeleOeffentlich)
        }
        f.formatNeu = { [weak self] hdr, zehn, w, h in
            guard let self, let mb = self.aufnahme.metal else { return }
            mb.hdr = hdr
            mb.hdrAcht = hdr && !zehn
            self.netzHoehe = h
            protokoll("Fernspiel: Bild \(w)×\(h)" + (hdr ? " HDR" : " SDR"))
            self.aufnahme.aktualisiereVsync()
            if self.overlay.istOffen { self.overlay.aktualisiere() }
        }
        f.meldung = { [weak self] t in self?.hinweis(t, sekunden: 4) }
        f.geaendert = { [weak self] in if let o = self?.overlay, o.feldOffen { o.aktualisiere() } }
        f.verbundenGeaendert = { [weak self, weak f] an in
            guard let self, let f else { return }
            if an { self.fernTaktZeit = CACurrentMediaTime(); self.fernTaktBilder = f.bilder; self.fernTaktNachfuehren() }
            else { self.aufnahme.setzeNetzTon(nil) }
        }
        fern = f
        netzHoehe = 0; netzZaehler.removeAll(); karteWeg = nil
        protokoll("Fernspiel: PlayStation Remote Play als Quelle")
        hinweis("PlayStation Remote Play", sekunden: 4)
        f.starte()
        if overlay.istOffen { overlay.aktualisiere() }
    }
    /// echte Bildrate des Stroms dem Zeichenweg melden (60 oder 30 je nach Spiel/Netz)
    private func fernTaktNachfuehren() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, let f = self.fern, f.verbunden, let mb = self.aufnahme.metal else { return }
            let jetzt = CACurrentMediaTime(), n = f.bilder
            let hz = Double(n - self.fernTaktBilder) / max(0.5, jetzt - self.fernTaktZeit)
            if hz > 5 { let r = hz > 45 ? 60.0 : 30.0; if mb.quelleHz != r { mb.quelleHz = r; self.aufnahme.aktualisiereVsync() } }
            self.fernTaktZeit = jetzt; self.fernTaktBilder = n
            self.fernTaktNachfuehren()
        }
    }
    func stoppeFern(zurKarte: Bool = true) {
        guard let f = fern else { return }
        fern = nil
        f.stoppeUndWarte()
        aufnahme.setzeNetzTon(nil)
        aufnahme.testbildAn = false
        aufnahme.bereichFest = nil
        aufnahme.metal?.hdr = false
        ud.removeObject(forKey: "quelle")
        protokoll("Fernspiel: beendet")
        if ladeschutzAn { ladeschutzStarten() }
        if zurKarte { karteVerloren = true; kartenZugriff { [weak self] in self?.karteStarten() } }
        if overlay.istOffen { overlay.aktualisiere() }
    }

    // MARK: Xbox Remote Play (xbox.swift)
    var xbox: XboxFernspiel?
    func starteXbox() {
        guard xbox == nil, let mb = aufnahme.metal else { return }
        testbild?.stoppe(); testbild = nil
        if karte10 != nil { stoppeDirekt() }
        if aufnahme.geraet != nil { aufnahme.geraetWeg() }
        aufnahme.setzeTon(nil)
        if aufnahme.darstellung == "system" { aufnahme.setzeDarstellung("metal-frei") }
        ladeschutzStoppen()
        aufnahme.testbildAn = true
        aufnahme.messName = "Remote Play"
        aufnahme.bereichFest = "begrenzt"
        mb.hdr = false; mb.hdrAcht = false
        mb.quelleHz = 60
        aufnahme.aktualisiereVsync()
        let x = XboxFernspiel()
        x.bildSenke = { [weak self] sb in self?.aufnahme.testbildEmpfangen(sb) }
        x.formatNeu = { [weak self] voll, w, h in
            guard let self else { return }
            self.aufnahme.bereichFest = voll ? "voll" : "begrenzt"
            self.netzHoehe = h
            protokoll("Xbox: Bild \(w)×\(h)" + (voll ? " (voller Bereich)" : ""))
            if self.overlay.istOffen { self.overlay.aktualisiere() }
        }
        x.meldung = { [weak self] t in self?.hinweis(t, sekunden: 4) }
        x.geaendert = { [weak self] in if let o = self?.overlay, o.feldOffen { o.aktualisiere() } }
        x.verbundenGeaendert = { _ in }
        // Ton: WebRTC spielt nicht selbst ab – das eigene Tongerät (xbox.swift) liefert PCM in den Tonweg
        // (Lautstärke, Ausgabegerät, Pegel, Aufnahme/Clips wie bei Karte und PS)
        let a = aufnahme
        x.tonSenke = { [weak a] p, n, k in a?.netzTon(p, frames: n, kanaele: k) }
        x.tonStart = { [weak self, weak x] rate in
            guard let self, let x, self.xbox === x else { return }
            self.aufnahme.setzeNetzTon(rate, xbox: true)
        }
        xbox = x
        netzHoehe = 0; netzZaehler.removeAll(); karteWeg = nil
        protokoll("Xbox: Xbox Remote Play als Quelle")
        hinweis("Xbox Remote Play", sekunden: 4)
        x.starte()
        if overlay.istOffen { overlay.aktualisiere() }
    }
    func stoppeXbox(zurKarte: Bool = true) {
        guard let x = xbox else { return }
        xbox = nil
        x.stoppeUndWarte()
        aufnahme.setzeNetzTon(nil)
        aufnahme.testbildAn = false
        aufnahme.bereichFest = nil
        ud.removeObject(forKey: "quelle")
        protokoll("Xbox: beendet")
        if ladeschutzAn { ladeschutzStarten() }
        if zurKarte { karteVerloren = true; kartenZugriff { [weak self] in self?.karteStarten() } }
        if overlay.istOffen { overlay.aktualisiere() }
    }

    // MARK: Testbild (aus PushFPS): ohne Capture Card ausprobieren – „4k“, „1080“, mit „-ungleich“ ungleichmäßiger Takt
    var testbild: Testbild?
    func starteTestbild(_ art: String) {
        testbild?.stoppe()
        if aufnahme.geraet != nil { aufnahme.geraetWeg() }
        let vierK = !art.hasPrefix("1080")
        let tb = Testbild(breite: vierK ? 3840 : 1920, hoehe: vierK ? 2160 : 1080, ungleich: art.hasSuffix("ungleich")) { [weak self] sb in
            self?.aufnahme.testbildEmpfangen(sb)
        }
        if art.contains("menue") { tb.sprungAlle = 24 }   // 0,4 s stehen, dann springen
        testbild = tb
        aufnahme.testbildAn = true
        aufnahme.messName = "Testbild"
        aufnahme.metal?.quelleHz = 60
        tb.starte()
        protokoll("Testbild: \(art) – 30-FPS-Spiel im 60-Hz-Signal" + (art.hasSuffix("ungleich") ? ", ungleichmäßig 1/3" : ""))
        hinweis("Test pattern · T to stop")
    }
    @objc func testbildUmschalten() {
        guard entwickler || testbild != nil else { return }
        if testbild != nil {
            testbild?.stoppe(); testbild = nil; aufnahme.testbildAn = false
            protokoll("Testbild aus – zurück zur Capture Card")
            starteStandard()
        } else { starteTestbild(ud.string(forKey: "testbildArt") ?? "4k") }
    }

    func starteStandard() {
        let alle = Aufnahme.videoGeraete()
        let name = ud.string(forKey: "geraet")
        // Nur die eigene Karte nehmen – nicht still auf eine andere Kamera/Karte ausweichen
        // (sonst lief z. B. die Live Streamer CAP 4K mit 720p30 statt der Live Gamer Ultra).
        guard let g = waehleKarte(alle, gemerkt: name) else {
            if let m = Kartenwissen.nichtMacKarte() {
                protokoll("Karte \(m.hersteller) \(m.name) am USB, aber ohne Bild am Mac")
                fehler("The \(m.hersteller) \(m.name) is plugged in but doesn’t work with Bypass: \(m.hinweis.map { $0.prefix(1).lowercased() + $0.dropFirst() } ?? "it doesn’t show up on the Mac as a camera").")
                return
            }
            protokoll("Capture Card „\(name ?? "Live Gamer")“ nicht gefunden – warte auf sie")
            // statt Meldungsfenster: Bildschirm „Capture Card nicht gefunden“ (W14); die Suche verbindet sie, sobald sie da ist
            if karteWeg == nil { karteWeg = (CACurrentMediaTime(), false) }
            karteVerloren = true
            overlay.setzeStatus(statusInhalt())
            return
        }
        wechsle(zu: g, modus: gespeicherterModus(fuer: g), tonMit: true)
    }

    func gespeicherterModus(fuer g: AVCaptureDevice) -> Modus? {
        guard let s = ud.string(forKey: "modus:" + g.localizedName) else { return nil }
        return modi(von: g).first { $0.0.schluessel == s }?.0
    }

    func wechsle(zu g: AVCaptureDevice, modus: Modus?, tonMit: Bool) {
        let neuesGeraet = aufnahme.geraet?.uniqueID != g.uniqueID, ab = CACurrentMediaTime()
        do {
            let bilderVorher = aufnahme.testBilder
            try aufnahme.starte(geraet: g, modus: modus)
            if neuesGeraet && !karteNeustartLaeuft { meldeBereitMac(ab: ab, nach: aufnahme.testBilder) }
            if neuesGeraet { macStartLade = (ab, bilderVorher) }
            ud.set(g.localizedName, forKey: "geraet")
            if kartentester == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.kartentestAutomatisch() } }
            if let m = aufnahme.modus { ud.set(m.schluessel, forKey: "modus:" + g.localizedName) }
            if tonMit {
                // Gemerkten Toneingang nehmen, sonst den Ton der Karte
                let gemerkt = ud.string(forKey: "tonEingang")
                if gemerkt == "-" { aufnahme.setzeTon(nil) }
                else {
                    aufnahme.setzeTon(tonEingaenge().first { $0.localizedName == gemerkt } ?? Aufnahme.passenderTon(zu: g))
                    if aufnahme.tonGeraet == nil { tonNachholen(g, rest: 15) }
                }
            }
        } catch { fehler(error.localizedDescription) }
        // offene Einstellungen zeigen sofort den neuen Stand (Gerät, Modus, Rückfall) – nur geänderte Zeilen (Live-Abgleich)
        if overlay.feldOffen { overlay.aktualisiere() }
    }

    /// Zeitlog: erstes Bild nach dem Öffnen der Karte über macOS
    private func meldeBereitMac(ab: Double, nach n: Int) {
        if aufnahme.testBilder > n { protokoll("Karte bereit nach \(Int(((CACurrentMediaTime() - ab) * 1000).rounded())) ms (macOS-Weg)"); return }
        if CACurrentMediaTime() - ab > 10 || aufnahme.geraet == nil { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in self?.meldeBereitMac(ab: ab, nach: n) }
    }
    func wendeSkalierungAn() {
        aufnahme.anzeige.videoGravity = ["fill": .resizeAspectFill, "resize": .resize][ud.string(forKey: "skalierung") ?? ""] ?? .resizeAspect
        aufnahme.metal?.skalierung = aufnahme.anzeige.videoGravity
    }
    /// VRR geht nur, wenn der Bildschirm einen Bereich anbietet (ProMotion) und das Fenster im Vollbild ist
    func vrrMoeglich() -> Bool {
        guard let sc = fenster.screen else { return false }
        return sc.maximumRefreshInterval > sc.minimumRefreshInterval + 0.0005 && fenster.styleMask.contains(.fullScreen)
    }
    func setzeVordergrund(_ an: Bool) { fenster.level = an ? .floating : .normal; ud.set(an, forKey: "vordergrund") }
    func setzeStatistik(_ stufe: Int) {
        let alt = statistikStufe
        statistikStufe = max(0, min(2, stufe)); ud.set(statistikStufe, forKey: "statistikStufe")
        aufnahme.spielTaktAn = statistikStufe > 0
        if alt == 0 && statistikStufe > 0 { aufnahme.spielTakt.zuruecksetzen() }
        if alt != statistikStufe { anzeigeAblauf.setzeStufe(statistikStufe) }
        zeigeInfo(fps: letzteFps, ms: letzteMs)
    }

    /// Statistik im Bild: Bild-Tafel aus stil.swift. Im Metal-Weg ins Bild gezeichnet (keine Ebene darüber,
    /// Vollbild bleibt direkt), im macOS-Weg als Inhalt einer Ebene.
    func zeigeInfo(fps: Int, ms: Double) {
        letzteFps = fps; letzteMs = ms
        anzeigeAblauf.aktualisiere()
    }
    /// fertiges Bild der Anzeige (AnzeigeAblauf) ins Metal-Bild oder als Ebene im macOS-Weg
    func gibAnzeigeAus(_ bild: CGImage?) {
        guard bild != nil else { aufnahme.metal?.setzeStatistik(nil); info.isHidden = true; return }
        let sk = fenster?.backingScaleFactor ?? 2
        if aufnahme.darstellung != "system", let mb = aufnahme.metal {
            info.isHidden = true
            mb.setzeStatistik(bild, rechts: statistikRechts, punkt: anzeigeAblauf.zeigtPunkt, skala: sk)
            return
        }
        aufnahme.metal?.setzeStatistik(nil)
        guard let bild else { info.isHidden = true; return }
        let b = aufnahme.wurzel.bounds
        let w = CGFloat(bild.width) / sk, h = CGFloat(bild.height) / sk
        CATransaction.begin(); CATransaction.setDisableActions(true)
        info.contents = bild; info.contentsScale = sk
        info.frame = CGRect(origin: Tafeln.statistikUrsprung(CGSize(width: w, height: h), b, rechts: statistikRechts, punkt: anzeigeAblauf.zeigtPunkt), size: CGSize(width: w, height: h))
        // oben angeheftet: beim Ziehen der Fenstergröße / Vollbild bleibt sie unter dem roten Knopf (wie die Metal-Ebene)
        info.autoresizingMask = statistikRechts ? [.layerMinXMargin, .layerMinYMargin] : [.layerMaxXMargin, .layerMinYMargin]
        info.isHidden = false
        CATransaction.commit()
    }

    /// bei automatischem Neuverbinden keine Fenster, die das Spiel unterbrechen
    private var leiseFehler = false
    func fehler(_ text: String) {
        if leiseFehler { protokoll("Fehler: " + text); hinweis("Capture Card noch nicht bereit – neuer Versuch …"); return }
        let a = NSAlert(); a.messageText = "Bypass"; a.informativeText = text; a.runModal()
    }

    func mausBewegt(_ e: NSEvent? = nil) {
        NSCursor.setHiddenUntilMouseMoves(false)
        // ein Zustandsmodell (28.11.): Mausbewegung blendet den Controller-Fokus aus und löscht hängendes Schweben
        if let e {
            ControllerMenue.geteilt?.mausBewegt()
            Steuer.pruefeSchweben(e)
        }
        letzteMausbewegung = CACurrentMediaTime()
        // Setup, Intro und Boot-Intro (1.12.): die Leiste oben kommt dort nie heraus – sie lag sonst über den Kapitel-Kärtchen
        guard setup == nil, intro == nil, erststart == nil else { return }
        if let e, e.window === fenster { overlay.maus(buehne.convert(e.locationInWindow, from: nil)) }
    }
    /// Zeiger im Vollbild nach 2 s Ruhe verstecken – immer wieder neu gesetzt (AppKit hebt setHiddenUntilMouseMoves bei
    /// Cursor-Rects, Tooltips, Fokuswechseln selbst auf). Kein hide()/unhide() mit Zählern.
    func zeigerPruefen() {
        // Bewegung auch selbst erkennen (Leiste/Panels/Ziehen liefern nicht immer mouseMoved an den Monitor) –
        // sonst würde der Zeiger mitten in der Bewegung alle 0,5 s versteckt
        let ort = NSEvent.mouseLocation
        if ort != letzterZeigerOrt || NSEvent.pressedMouseButtons != 0 { letzterZeigerOrt = ort; letzteMausbewegung = CACurrentMediaTime(); return }
        guard fenster.styleMask.contains(.fullScreen), NSApp.isActive, fenster.isKeyWindow, !fenster.isMiniaturized,
              !overlay.istOffen, Menue.offen == nil, CACurrentMediaTime() - letzteMausbewegung >= 2,
              fenster.frame.contains(NSEvent.mouseLocation) else { return }
        NSCursor.setHiddenUntilMouseMoves(true)
    }
    func zeigerWaechterStarten() {
        mausTimer?.invalidate()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.zeigerPruefen() }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        mausTimer = t
    }

    /// Tasten der drei Ebenen (Wunsch 27.11.): Tab = Menü im Spiel, E = Einstellungen, Q = Startbildschirm.
    /// Jede Taste schließt, was sie geöffnet hat; Esc schließt die oberste Ebene (erst ein offenes Aufklappmenü)
    /// und verlässt NIE das Vollbild. Immer nur eine Ebene: die zuletzt gedrückte Taste gewinnt.
    /// Beim Tippen in ein Textfeld (Profilname) gehen die Buchstaben ans Feld statt an die Kürzel (E, F, I, M …).
    /// Genau EIN Umschalten je Druck: Tastenwiederholung (isARepeat – hier 30 ms nach 225 ms Halten) und ein zweites
    /// Zustellen desselben Ereignisses werden geschluckt (vorher schaltete gehaltenes Q/E/Tab im 30-ms-Takt auf/zu,
    /// die Ebene war nie zu sehen).
    func taste(_ e: NSEvent) -> NSEvent? {
        guard e.window === fenster else { return e }
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if let tv = fenster.firstResponder as? NSTextView, mods.isEmpty {
            if e.keyCode == 53 { fenster.makeFirstResponder(nil); return nil }
            tv.keyDown(with: e); return nil
        }
        guard mods.isEmpty else { return e }
        if let i = intro { if !e.isARepeat { i.ueberspringen() }; return nil }
        if let b = erststart, !b.grundDa { if !e.isARepeat { b.ueberspringen() }; return nil }
        // Setup offen: ↵/Esc/Pfeile dort, F (Vollbild) geht durch, sonst nichts (keine Ebenen-Tasten)
        if let s = setup {
            if let m = Menue.offen, m.taste(e) { return nil }
            if s.taste(e) { return nil }
            return e.keyCode == 3 && !e.modifierFlags.contains(.shift) ? e : nil
        }
        let shift = e.modifierFlags.contains(.shift)
        let ebenenTaste: String?
        switch e.keyCode {
        case 53: ebenenTaste = "Esc"
        case 48 where !shift: ebenenTaste = "Tab"
        case 14 where !shift: ebenenTaste = "E"
        case 12 where !shift: ebenenTaste = "Q"
        default: ebenenTaste = nil
        }
        if let name = ebenenTaste {
            // nie an AppKit weiterreichen (Esc verließe das Vollbild, Q/E lösten zusätzlich den Menüpunkt aus)
            if e.isARepeat { return nil }
            if tasteZuletzt.code == e.keyCode && tasteZuletzt.zeit == e.timestamp { return nil }
            tasteZuletzt = (e.keyCode, e.timestamp)
            switch name {
            case "Esc": tasteEsc()
            case "Tab": tasteTab()
            case "E": tasteE()
            default: tasteQ()
            }
            return nil
        }
        // offenes Aufklappmenü: ↑/↓ wandern, ↵/Leertaste wählt (Esc schließt es oben in tasteEsc)
        if let m = Menue.offen, m.taste(e) { return nil }
        if let s = startwahl {
            if overlay.feldOffen { return e }
            return s.taste(e) ? nil : e
        }
        if e.keyCode == 34 && !shift {                          // I: Aus → Punkt → Voll; im Punkt halten = Zahlen zeigen
            if e.isARepeat { return nil }
            if statistikStufe == 1 { iGedrueckt = CACurrentMediaTime(); anzeigeAblauf.gehalten = true }
            else { iGedrueckt = 0; overlay.statistikWeiter() }
            return nil
        }
        if e.keyCode == 31 {                                     // O halten = Original
            if !e.isARepeat, let mb = aufnahme.metal, aufnahme.darstellung != "system" { mb.original = true; mb.neuZeichnenOeffentlich() }
            return nil
        }
        if e.keyCode == 15 && e.isARepeat { return nil }        // R / ⇧R gehalten: Tastenwiederholung schlucken (sonst Start+Stopp bzw. mehrere Clips)
        return e
    }
    /// O/I gehalten und dabei Fokus verloren (⌘-Tab, Mission Control): kein keyUp mehr → Original-Ansicht bzw. Zahlen lösen
    func tastenHaltenLoesen() {
        if let mb = aufnahme.metal, mb.original { mb.original = false; mb.neuZeichnenOeffentlich() }
        if iGedrueckt > 0 { iGedrueckt = 0; anzeigeAblauf.gehalten = false }   // zählt nicht als kurzer Tipp
    }
    /// Bypass hat sich selbst verkleinert (andere App aktiviert) – beim Zurückkommen wieder holen
    var autoMinimiert = false
    /// aus mit: defaults write local.zockfenster andereAppMinimiert -bool NO
    private var andereAppMinimiert: Bool { ud.object(forKey: "andereAppMinimiert") as? Bool ?? true }
    func andereAppAktiv(_ neu: NSRunningApplication) {
        guard andereAppMinimiert, neu.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              neu.activationPolicy == .regular else { return }
        // kurz warten: Helfer, die nur kurz nach vorn kommen, lösen nichts aus
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !NSApp.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == neu.processIdentifier else { return }
            let f = self.fenster!
            guard f.isVisible, !f.isMiniaturized, !f.styleMask.contains(.fullScreen), self.vollbildWechselSeit == 0,
                  NSApp.modalWindow == nil, self.kartentester == nil, !self.aufnahme.video.laeuft else { return }
            protokoll("Andere App aktiv (\(neu.localizedName ?? "?")) – Fenster ins Dock")
            self.autoMinimiert = true
            f.miniaturize(nil)
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let f = fenster, f.isMiniaturized { autoMinimiert = false; f.deminiaturize(nil); return false }
        return true
    }
    func windowDidDeminiaturize(_ n: Notification) {
        guard (n.object as? NSWindow) === fenster else { return }
        autoMinimiert = false
        uebernimmBildschirmHz()
        aufnahme.metal?.neuZeichnenOeffentlich()
    }
    func applicationDidResignActive(_ n: Notification) { tastenHaltenLoesen(); NSCursor.setHiddenUntilMouseMoves(false) }
    func windowDidResignKey(_ n: Notification) { tastenHaltenLoesen() }

    /// Startbildschirm liegt über einer laufenden Quelle (nur dann lässt er sich schließen und das Bild dahinter ist weich)
    var startwahlUeberSpiel: Bool { startwahl?.zurueck != nil }

    /// oberste offene Ebene – daraus folgt eindeutig, was Tab/E/Q/Esc tun (Einstellungen können über dem Startbildschirm liegen)
    var offeneEbene: OffeneEbene {
        if overlay.feldOffen { return .einstellungen }
        if overlay.menueOffen { return .menue }
        if startwahl != nil { return .start }
        return .keine
    }
    /// eine Zeile je Wechsel E ↔ Q (28.11.: im Protokoll prüfen, welcher Weg lief und ob „Bewegung reduzieren“ an ist)
    func wechselProtokoll(_ wechsel: String, _ weg: String) {
        protokoll("Wechsel \(wechsel): \(weg)" + (Bewegung.ruhig ? " – Bewegung reduziert (nur Überblendung)" : ""))
    }
    private func tastenProtokoll(_ taste: String, _ ziel: String, _ was: String, vorher: OffeneEbene) {
        protokoll("Taste \(taste) → \(ziel) \(was) (vorher: \(vorher.rawValue), jetzt: \(offeneEbene.rawValue))")
    }

    /// Esc: eine Ebene je Druck – Aufklappmenü, Einstellungen, Tab-Menü/Leiste, dann der Startbildschirm (falls etwas läuft)
    func tasteEsc(von taste: String = "Esc") {
        if let s = setup { s.zurueck(); return }
        let vor = offeneEbene
        if overlay.escape() { tastenProtokoll(taste, "oberste Ebene", "zu", vorher: vor); return }
        if let s = startwahl, let z = s.zurueck { s.halt(); z(); tastenProtokoll(taste, "Startbildschirm", "zu", vorher: vor); return }
        tastenProtokoll(taste, "nichts", "(nichts offen, was zugehen darf)", vorher: vor)
    }
    /// Tab: Menü im Spiel auf/zu; aus den Einstellungen oder dem Startbildschirm (über laufendem Spiel) direkt ins Menü
    func tasteTab(von taste: String = "Tab") {
        guard setup == nil else { return }
        let vor = offeneEbene
        switch vor {
        case .menue:
            overlay.schliesse()
            tastenProtokoll(taste, "Menü", "zu", vorher: vor)
        case _ where vor == .start || (vor == .einstellungen && startwahl != nil):
            // ohne laufende Quelle gibt es kein Spiel-Menü
            guard startwahlUeberSpiel else { tastenProtokoll(taste, "Menü", "geht nicht (keine Quelle läuft)", vorher: vor); return }
            if vor == .start {
                // Q → Tab: das Panel des Startbildschirms wird zum Tab-Menü
                overlay.zeigeNurMenue(von: startRahmen(sichtbar: true))
                startwahlWeg(nach: overlay.menueRahmen())
            } else {
                overlay.zeigeNurMenue()   // Einstellungen über dem Startbildschirm: die Bühne wird zum Menü
                startwahlWeg()
            }
            tastenProtokoll(taste, "Menü", "gewechselt", vorher: vor)
        case .einstellungen:
            overlay.zeigeNurMenue()
            tastenProtokoll(taste, "Menü", "gewechselt", vorher: vor)
        case .keine, .start:
            if overlay.leisteOffen { overlay.schliesse(); tastenProtokoll(taste, "Leiste", "zu", vorher: vor); return }
            overlay.zeigeNurMenue()
            tastenProtokoll(taste, "Menü", "auf", vorher: vor)
        }
    }
    /// E: Einstellungen auf/zu; aus Tab-Menü oder Startbildschirm (über laufendem Spiel) direkt in die Einstellungen.
    /// Ohne laufende Quelle öffnen sie über dem Startbildschirm (der bleibt dahinter).
    func tasteE(von taste: String = "E") {
        guard setup == nil else { return }
        rpEinstellungenAuto = false   // ab jetzt entscheidet der Nutzer
        let vor = offeneEbene
        if vor == .einstellungen { overlay.schliesseFeld(); tastenProtokoll(taste, "Einstellungen", "zu", vorher: vor); return }
        if let m = Menue.offen { m.schliesse() }
        // offenes Tab-Menü: die Einstellungen wachsen aus ihm heraus; vom Startbildschirm aus wachsen sie aus seinem Panel
        let ausStart = vor == .start ? startRahmen(sichtbar: true) : nil
        overlay.oeffneFeld("Quelle", von: ausStart)   // 30.11. (Nutzer): E öffnet immer auf Source
        if startwahlUeberSpiel {
            startwahlWeg(nach: ausStart != nil ? overlay.feldRahmen() : nil, gleitend: true)   // erst nach dem Öffnen: die Unschärfe bleibt durchgehend an
            if ausStart != nil { wechselProtokoll("Q→E", "Hülle+Gleiten (Startbildschirm geht, Spiel läuft)") }
        } else if ausStart != nil {
            startPanelGeht()   // Einstellungen über dem Startbildschirm: sein Panel-Inhalt gleitet hinaus
            wechselProtokoll("Q→E", "Hülle+Gleiten (Startbildschirm bleibt dahinter)")
        }
        tastenProtokoll(taste, "Einstellungen", vor == .keine ? "auf" : "gewechselt", vorher: vor)
    }
    /// Q: Startbildschirm auf/zu (zu nur, wenn eine Quelle läuft); offene Einstellungen/Menü gehen dabei zu
    func tasteQ(von taste: String = "Q") {
        guard setup == nil else { return }
        let vor = offeneEbene
        switch vor {
        case .einstellungen where startwahl != nil:
            overlay.schliesseFeld()   // Einstellungen über dem Startbildschirm → zurück zu ihm
            wechselProtokoll("E→Q", "Hülle+Gleiten (Einstellungen zu, Startbildschirm war dahinter)")
            tastenProtokoll(taste, "Startbildschirm", "gewechselt (Einstellungen zu)", vorher: vor)
        case .start:
            if startwahlUeberSpiel { startwahlWeg(); tastenProtokoll(taste, "Startbildschirm", "zu", vorher: vor) }
            else { tastenProtokoll(taste, "Startbildschirm", "bleibt (keine Quelle läuft)", vorher: vor) }
        default:
            zeigeStartwahl()
            tastenProtokoll(taste, "Startbildschirm", vor == .keine ? "auf" : "gewechselt", vorher: vor)
        }
    }

    func windowDidBecomeKey(_ n: Notification) { if overlay.istOffen { overlay.aktualisiere() } }
    func windowDidResize(_ n: Notification) { if overlay.istOffen { overlay.layout() } }

    /// aktuelle Messwerte für Statistik und Overlay
    /// Höhe des Bildes, das gerade ankommt (Karte, Direktweg oder Remote Play), 0 = unbekannt
    func quellHoehe() -> Int {
        fern != nil || xbox != nil ? (netzHoehe > 0 ? netzHoehe : (fern.map { $0.aufloesung == 1 ? 1080 : 720 } ?? xbox.map { $0.sitzungHD ? 1080 : 720 } ?? 1080))
                                   : (karte10?.hoehe ?? aufnahme.modus.map { Int($0.hoehe) } ?? 0)
    }
    func liveWerte() -> OverlayLive {
        var l = OverlayLive()
        l.signalHz = aufnahme.modus?.fpsGanz ?? 0
        l.kartenFPS = letzteFps
        l.bildMs = aufnahme.bildschirmMs > 0 ? aufnahme.bildschirmMs : letzteMs
        l.metalWeg = aufnahme.darstellung != "system" && aufnahme.metal != nil
        l.wartet = (aufnahme.geraet == nil && !aufnahme.testbildAn) || aufnahme.sekundenOhneBild > 1.5
        l.weg = !l.metalWeg ? "macOS" : (aufnahme.metal?.syncAktiv == true ? "VRR" : "Direct")
        if let mb = aufnahme.metal, l.metalWeg {
            l.zwischenbilderAktiv = mb.zwischenbilderAn
            l.spielFPS = mb.spielFPS; l.ausgabeFPS = mb.ausgabeFPS
            l.zusatzMs = mb.zusatzMs; l.bewegungMs = mb.bewegungMs; l.reparatur = mb.reparaturAnteil
            l.echtMs = mb.echtMs; l.gpuLast = mb.gpuLast
            l.hochskalierung = mb.hochArt
            // Ziel der Ausgabe: ohne Zwischenbilder die Signalrate, mit ihnen bis zum Ziel (höchstens 4 je echtem Bild)
            if mb.zwischenbilderAn && mb.spielFPS > 0 {
                l.ausgabeZiel = Int(min(min(mb.zielHz, mb.bildschirmHz), Double(mb.spielFPS * mb.hoechstFaktor)).rounded())
            } else { l.ausgabeZiel = l.signalHz }
        }
        // Anzeige im Bild (Board W9): Verlauf, Auflösung, Weg und bei Remote Play die Netz-Werte
        l.verlauf = fpsVerlauf
        l.hdr = aufnahme.metal?.hdr ?? false
        let h = quellHoehe()
        l.aufloesung = h >= 2160 ? "4K" : (h > 0 ? "\(h)p" : "")
        let vrr = l.metalWeg && aufnahme.metal?.syncAktiv == true ? " · VRR" : ""
        if let f = fern { l.route = (f.ueberInternet ? "Internet" : "Home network") + vrr; l.fern = true }
        else if xbox != nil { l.route = "Remote Play" + vrr; l.fern = true }
        else if karte10 != nil { l.route = "Direct" + vrr }
        else { l.route = (l.metalWeg ? "macOS path" : "macOS") + vrr }
        l.netz = netzZellen()
        if l.fern && l.signalHz == 0 { l.signalHz = Int((aufnahme.metal?.quelleHz ?? 60).rounded()) }
        // Spiel-Bildrate (Bildvergleich) und Verläufe für Punktsignal / volle Tafel
        l.spielBilder = aufnahme.spielTakt.bilder
        l.spielTief = l.fern || (l.zwischenbilderAktiv && l.metalWeg) ? min(aufnahme.spielTakt.tief > 0 ? aufnahme.spielTakt.tief : l.spielRate, l.spielRate) : aufnahme.spielTakt.tief
        l.spielVerlauf = spielVerlauf; l.latenzVerlauf = latenzVerlauf
        l.quelleName = fern != nil ? "Remote Play · PS5" : (xbox != nil ? "Remote Play · Xbox" : "Capture Card")
        l.rp = fernWerte(l)
        return l
    }

    /// Verbindungswerte bei Remote Play (1.12.): Xbox aus WebRTC getStats, PS aus Chiaki + eigenem Dekoder; nil = Karte
    func fernWerte(_ l: OverlayLive) -> FernWerte? {
        guard fern != nil || xbox != nil else { return nil }
        var r = FernWerte()
        r.bildFPS = l.wartet ? 0 : l.kartenFPS
        r.aufloesung = l.aufloesung
        if let f = fern {
            r.mbit = f.bitrateGemessen
            r.verlust = f.verlustProzent
            let m = f.dekoderMessung
            r.dekodierMs = m.dekodierMs; r.jitterMs = m.jitterMs
            r.codec = f.codecName
            r.netzArt = NetzArt.aktuell
        } else if let x = xbox {
            let n = x.netz
            r.mbit = n.mbit; r.pingMs = n.rttMs; r.verlust = n.verlustProzent
            r.jitterMs = n.jitterMs; r.dekodierMs = n.dekodierMs; r.codec = n.codec
            if n.fps > 0 && r.bildFPS == 0 { r.bildFPS = n.fps }
            r.netzArt = n.netzArt ?? NetzArt.aktuell
        }
        return r
    }

    /// Bildschirmfoto vom nächsten echten Bild nach ~/Pictures/Bypass
    @objc func bildschirmfoto() {
        var erledigt = false
        aufnahme.bildschirmfoto { [weak self] bild in
            DispatchQueue.main.async {
                guard let self, !erledigt else { return }
                erledigt = true
                guard let bild else { self.fotoMeldung("Screenshot failed"); return }
                let ordner = Ablage.fotos
                let url = ordner.appendingPathComponent(Ablage.dateiname("", "png"))
                DispatchQueue.global(qos: .utility).async {
                    try? FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
                    var ok = false
                    if let ziel = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
                        CGImageDestinationAddImage(ziel, bild, nil); ok = CGImageDestinationFinalize(ziel)
                    }
                    protokoll(ok ? "Bildschirmfoto: \(url.path)" : "Bildschirmfoto konnte nicht gespeichert werden")
                    DispatchQueue.main.async {
                        guard ok else { self.fotoMeldung("Screenshot failed"); return }
                        // auch in die Zwischenablage (PNG + Bild), dann Hinweis mit „Im Finder zeigen“
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.writeObjects([NSImage(cgImage: bild, size: NSSize(width: bild.width, height: bild.height)), url as NSURL])
                        self.zeigeAblage(url, titel: "Screenshot saved", unter: "Copied to clipboard · \(Ablage.kurz(ordner))")
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard !erledigt else { return }
            erledigt = true; self?.fotoMeldung("No picture from the card – no screenshot")
        }
    }
    func fotoMeldung(_ t: String) { hinweis(t) }
    // Gemessen: Info-Ebene über dem Bild kostet im Vollbild ~1,6 ms (macOS muss dann zusammensetzen).
    // Deshalb im Vollbild ausgeblendet; mit I lässt sie sich kurz einblenden.
    // Vollbild-Wechsel (1.12.): Log 14:22:51 – nach F (raus) und erneutem F (rein) blieb das Fenster 61 s „verdeckt“, ohne dass
    // windowDidEnterFullScreen kam; im Protokoll war weder die Taste noch das Ende des Wechsels zu sehen. Jetzt: jeder Schritt
    // ins Protokoll, während des Wechsels zeichnet der Zeichenweg im Bildschirmtakt neu (auch bei Standbild der Quelle, keine
    // Verdeckt-Sparlogik), und ein Wächter greift ein, wenn der Wechsel nach 4 s nicht fertig ist.
    private var vollbildWechselNr = 0
    private var vollbildWechselSeit = 0.0
    private var vollbildPumpe: Timer?
    private func vollbildWechselBeginnt(_ rein: Bool) {
        vollbildWechselNr += 1
        let nr = vollbildWechselNr
        vollbildWechselSeit = CACurrentMediaTime()
        protokoll("Vollbild: Wechsel \(rein ? "ins Vollbild" : "ins Fenster") beginnt")
        aufnahme.metal?.vollbildWechsel = true
        vollbildPumpe?.invalidate()
        // Bildschirmtakt-Pumpe (wie die weichPumpe): auch ein Standbild bekommt so Drawables in der neuen Größe
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] tm in
            guard let self, self.vollbildWechselNr == nr, CACurrentMediaTime() - self.vollbildWechselSeit < 6 else { tm.invalidate(); return }
            self.aufnahme.metal?.neuZeichnenOeffentlich()
        }
        RunLoop.main.add(t, forMode: .common)
        vollbildPumpe = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.vollbildWechselNr == nr, self.vollbildWechselSeit > 0 else { return }
            let istVoll = self.fenster.styleMask.contains(.fullScreen)
            protokoll("Vollbild: Wechsel \(rein ? "ins Vollbild" : "ins Fenster") nach 4 s nicht fertig (Fenster \(istVoll ? "im Vollbild" : "im Fenster"), \(self.fenster.occlusionState.contains(.visible) ? "sichtbar" : "verdeckt")) – neu zeichnen" + (NSApp.isActive ? ", Fenster nach vorne" : ""))
            self.aufnahme.metal?.neuZeichnenOeffentlich()
            if NSApp.isActive { self.fenster.makeKeyAndOrderFront(nil) }
            // Zustand passend zum Fenster setzen und den Wechsel beenden (sonst bliebe die Sparlogik dauerhaft aus)
            self.vollbildWechselEndet(istVoll ? "Vollbild (nach Wächter)" : "Fenster (nach Wächter)")
            if istVoll != self.aufnahme.vollbild { self.aufnahme.vollbild = istVoll; self.aufnahme.wendeBitAn(); self.overlay.layout() }
        }
    }
    private func vollbildWechselEndet(_ text: String) {
        let ms = vollbildWechselSeit > 0 ? Int(((CACurrentMediaTime() - vollbildWechselSeit) * 1000).rounded()) : 0
        vollbildWechselSeit = 0
        vollbildWechselNr += 1
        vollbildPumpe?.invalidate(); vollbildPumpe = nil
        aufnahme.metal?.vollbildWechsel = false
        aufnahme.metal?.neuZeichnenOeffentlich()
        protokoll("Vollbild: \(text) – fertig nach \(ms) ms")
    }
    func windowWillEnterFullScreen(_ n: Notification) { fensterKnoepfe.verberge(animiert: false); vollbildWechselBeginnt(true) }
    func windowWillExitFullScreen(_ n: Notification) { vollbildWechselBeginnt(false) }
    func windowDidFailToEnterFullScreen(_ w: NSWindow) { (w as? BypassFenster)?.wiederRandlos(); vollbildWechselEndet("Wechsel ins Vollbild gescheitert (macOS) – bleibt im Fenster") }
    func windowDidFailToExitFullScreen(_ w: NSWindow) { vollbildWechselEndet("Wechsel ins Fenster gescheitert (macOS) – bleibt im Vollbild") }
    func windowDidEnterFullScreen(_ n: Notification) {
        mausBewegt(); aufnahme.vollbild = true; aufnahme.wendeBitAn(); overlay.layout()
        uebernimmBildschirmHz()
        aufnahme.vrrAktiv = vrrMoeglich()
        vollbildWechselEndet("Vollbild")
    }
    func windowDidExitFullScreen(_ n: Notification) {
        NSCursor.setHiddenUntilMouseMoves(false); aufnahme.vollbild = false; aufnahme.wendeBitAn(); aufnahme.vrrAktiv = false; overlay.layout()
        hinweis("Window · F for full screen", sekunden: 4)
        vollbildWechselEndet("Fenster")
    }

    func uebernimmBildschirmHz() {
        guard let sc = fenster.screen, sc.minimumRefreshInterval > 0 else { return }
        aufnahme.bildschirmMaxHz = 1 / sc.minimumRefreshInterval
        aufnahme.metal?.bildschirmGeaendert(hz: aufnahme.bildschirmMaxHz)   // Apple-Zeitplan + Display-Link rasten neu ein
    }
    func windowDidChangeScreen(_ n: Notification) { uebernimmBildschirmHz(); aufnahme.vrrAktiv = vrrMoeglich() }
    /// verdeckt / anderer Schreibtisch / minimiert: macOS zeigt dann keine Bilder (presentedTime 0) – ins Protokoll und an den
    /// Zeichenweg (Apple-Zeitplan rastet beim Wiederauftauchen neu ein; 29.11. stand dort 20 s lang „gezeigt 0“)
    func windowDidChangeOcclusionState(_ n: Notification) {
        guard let w = n.object as? NSWindow, w === fenster else { return }
        let sichtbar = w.occlusionState.contains(.visible)
        guard aufnahme.metal?.fensterSichtbar != sichtbar else { return }
        aufnahme.metal?.fensterSichtbar = sichtbar
        protokoll(sichtbar ? "Fenster wieder sichtbar" : "Fenster verdeckt (minimiert, anderer Schreibtisch oder ganz überdeckt) – macOS zeigt keine Bilder")
    }

    /// Kurzer Hinweis im Bild (nur im Metal-Weg sichtbar; sonst nur im Protokoll)
    func hinweis(_ text: String, sekunden: Double = 2.5, art: HinweisArt = .auto) {
        guard Thread.isMainThread else { DispatchQueue.main.async { self.hinweis(text, sekunden: sekunden, art: art) }; return }
        // Einstellungen offen: der Hinweis läge über ihrer Fußzeile → merken und nach dem Schließen zeigen (falls noch aktuell)
        if overlay.feldOffen {
            hinweisGeparkt = (text, CACurrentMediaTime() + sekunden, art)
            protokoll("Hinweis (Einstellungen offen, später): " + text)
            return
        }
        if aufnahme.darstellung != "system", let mb = aufnahme.metal { mb.setzeHinweis(text, sekunden: sekunden, art: art) }
        else { overlay.meldung(text, art: art, sekunden: sekunden) }
        protokoll("Hinweis: " + text)
    }

    // MARK: Menü

    func baueMenue() {
        let haupt = NSMenu()
        let appEintrag = NSMenuItem(); haupt.addItem(appEintrag)
        let appMenue = NSMenu()
        appMenue.addItem(withTitle: "About Bypass", action: #selector(ueberBypass), keyEquivalent: "")
        appMenue.addItem(.separator())
        appMenue.addItem(withTitle: "Settings…", action: #selector(zeigeEinstellungen), keyEquivalent: ",")
        appMenue.addItem(withTitle: "Run Setup Again…", action: #selector(setupZeigen), keyEquivalent: "")
        appMenue.addItem(.separator())
        appMenue.addItem(withTitle: "Quit Bypass", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appEintrag.submenu = appMenue

        let bearbeitenEintrag = NSMenuItem(); haupt.addItem(bearbeitenEintrag)
        let bearbeiten = NSMenu(title: "Edit")
        bearbeiten.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        bearbeiten.addItem(.separator())
        bearbeiten.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        bearbeiten.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        bearbeiten.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        bearbeiten.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        bearbeitenEintrag.submenu = bearbeiten

        let ansichtEintrag = NSMenuItem(); haupt.addItem(ansichtEintrag)
        let ansicht = NSMenu(title: "View")
        ansicht.addItem(withTitle: "Settings", action: #selector(zeigeEinstellungen), keyEquivalent: "e").keyEquivalentModifierMask = []
        ansicht.addItem(withTitle: "Full Screen", action: #selector(vollbild), keyEquivalent: "f").keyEquivalentModifierMask = []
        ansicht.addItem(withTitle: "On-Screen Stats: Off, Dot, Full", action: #selector(infoUmschalten), keyEquivalent: "i").keyEquivalentModifierMask = []
        ansicht.addItem(withTitle: "Before/After", action: #selector(vergleichUmschalten), keyEquivalent: "v").keyEquivalentModifierMask = []
        ansicht.addItem(withTitle: "In-Game Menu (Tab)", action: #selector(overlayUmschalten), keyEquivalent: "")
        ansicht.addItem(withTitle: "Screenshot", action: #selector(bildschirmfoto), keyEquivalent: "p").keyEquivalentModifierMask = []
        ansicht.addItem(withTitle: "Start/Stop Recording", action: #selector(aufnahmeUmschalten), keyEquivalent: "r").keyEquivalentModifierMask = []
        ansicht.addItem(withTitle: "Save Clip (Last 30 s)", action: #selector(clipSichern), keyEquivalent: "R").keyEquivalentModifierMask = [.shift]
        ansicht.addItem(withTitle: "Show Recordings in Finder", action: #selector(ablageZeigen), keyEquivalent: "")
        ansicht.addItem(withTitle: "Restart Capture Card", action: #selector(karteNeuStartenMenue), keyEquivalent: "r").keyEquivalentModifierMask = [.shift, .command]
        // Entwickler-Werkzeuge nur mit `defaults write local.zockfenster entwickler -bool true`
        if entwickler {
            ansicht.addItem(withTitle: "Record Ghosting Test (90 Frames)", action: #selector(mitschnitt), keyEquivalent: "M").keyEquivalentModifierMask = [.shift]
            ansicht.addItem(withTitle: "Test Pattern (No Capture Card)", action: #selector(testbildUmschalten), keyEquivalent: "t").keyEquivalentModifierMask = []
        }
        ansicht.addItem(withTitle: "Choose Source…", action: #selector(startwahlZeigen), keyEquivalent: "q").keyEquivalentModifierMask = []
        let lade = ansicht.addItem(withTitle: "Charge PS Controllers Only", action: #selector(ladeschutzUmschalten(_:)), keyEquivalent: "")
        lade.state = ladeschutzAn ? .on : .off
        ladeMenuePunkt = lade
        ansicht.addItem(.separator())
        ansicht.addItem(withTitle: "Volume Up", action: #selector(lauter), keyEquivalent: "+").keyEquivalentModifierMask = []
        ansicht.addItem(withTitle: "Volume Down", action: #selector(leiser), keyEquivalent: "-").keyEquivalentModifierMask = []
        ansicht.addItem(withTitle: "Mute/Unmute", action: #selector(stumm), keyEquivalent: "m").keyEquivalentModifierMask = []
        ansichtEintrag.submenu = ansicht

        // Fenster: das randlose Fenster hat keine Ampel mehr – ⌘W, ⌘M und ⌃⌘F gehen über BypassFenster
        let fensterEintrag = NSMenuItem(); haupt.addItem(fensterEintrag)
        let fensterMenue = NSMenu(title: "Window")
        fensterMenue.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        fensterMenue.addItem(withTitle: "Full Screen", action: #selector(vollbild), keyEquivalent: "f").keyEquivalentModifierMask = [.control, .command]
        fensterMenue.addItem(.separator())
        fensterMenue.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fensterEintrag.submenu = fensterMenue
        NSApp.mainMenu = haupt
    }

    /// Standard-Infofenster mit Version (aus build.sh) und Hinweis auf die Lizenzen im App-Paket
    @objc func ueberBypass() {
        let text = "Capture card, PlayStation and Xbox Remote Play with the lowest possible latency.\n\n"
            + "Includes parts of other projects (including chiaki-ng and WebRTC). Their licenses are in the app bundle under Contents/Resources/Lizenzen."
        let p = NSMutableParagraphStyle(); p.alignment = .center
        let credits = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p])
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "Bypass", .credits: credits])
        NSApp.activate(ignoringOtherApps: true)
    }
    /// E und ⌘, öffnen die Einstellungen (einstellungen.swift)
    @objc func zeigeEinstellungen() { guard !kamPerTaste() else { return }; tasteE(von: "Menüleiste E") }
    @objc func vergleichUmschalten() { overlay.vergleichUmschalten() }
    @objc func vollbild() { schalteVollbild() }
    /// Ladeschutz: solange Bypass offen ist, reserviert es per USB angesteckte PS-Controller exklusiv (IOHIDManager „seize“).
    /// Dann redet niemand mit ihm (auch nicht macOS' Controller-Dienst) → er lädt am Mac und bleibt mit der PS5 verbunden.
    /// Der Treiber bleibt am Gerät (nicht wie die Versuche mit USB-Fangen am 24.11., die Kernel-Paniken auslösten).
    /// Beim Beenden von Bypass gibt macOS die Reservierung automatisch frei.
    /// Standard AUS (er greift sonst still beim Start zu); Schalter kommt auf die Seite „Mac & Controller“ – dafür `ladeschutzAn`.
    private var ladeManager: IOHIDManager?
    private var ladeMenuePunkt: NSMenuItem?
    var ladeschutzAn: Bool {
        get { ud.bool(forKey: "ladeschutz") }
        set {
            guard newValue != ladeschutzAn else { return }
            ud.set(newValue, forKey: "ladeschutz")
            // bei Remote Play müssen die Controller für macOS sichtbar bleiben → erst nach dem Stream reservieren
            if newValue { if fern == nil && xbox == nil { ladeschutzStarten() } } else { ladeschutzStoppen() }
            ladeMenuePunkt?.state = newValue ? .on : .off
            hinweis(newValue ? "Charge only on" : "Charge only off – replug controllers", sekunden: 4)
        }
    }
    func ladeschutzStarten() {
        guard ladeschutzAn, ladeManager == nil else { return }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        // Sony: DualSense 0x0CE6, DualSense Edge 0x0DF2, DualShock 4 0x05C4 / 0x09CC
        // nur die Gamepad-Schnittstelle (Generic Desktop / Game Pad): Gamepads sind bei macOS nicht durch „Eingabeüberwachung“
        // geschützt (nur Tastaturen) – Bypass fragt diese Freigabe deshalb nie an (29.11.)
        let suche = [0x0CE6, 0x0DF2, 0x05C4, 0x09CC].map { [kIOHIDVendorIDKey: 0x054C, kIOHIDProductIDKey: $0,
                                                            kIOHIDPrimaryUsagePageKey: kHIDPage_GenericDesktop, kIOHIDPrimaryUsageKey: kHIDUsage_GD_GamePad] as [String: Any] }
        IOHIDManagerSetDeviceMatchingMultiple(m, suche as CFArray)
        IOHIDManagerRegisterDeviceMatchingCallback(m, { ctx, _, _, gerät in
            let transport = IOHIDDeviceGetProperty(gerät, kIOHIDTransportKey as CFString) as? String ?? ""
            guard transport == "USB" else { return }
            let r = IOHIDDeviceOpen(gerät, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
            let name = IOHIDDeviceGetProperty(gerät, kIOHIDProductKey as CFString) as? String ?? "Controller"
            protokoll("Ladeschutz: \(name) per USB – \(r == kIOReturnSuccess ? "reserviert, lädt nur" : String(format: "nicht reserviert (0x%08x)", r))")
            if let ctx, r == kIOReturnSuccess {
                let app = Unmanaged<App>.fromOpaque(ctx).takeUnretainedValue()
                DispatchQueue.main.async { app.hinweis("\(name): charging only", sekunden: 3) }
            } else if let ctx, r == kIOReturnNotPermitted {
                let app = Unmanaged<App>.fromOpaque(ctx).takeUnretainedValue()
                DispatchQueue.main.async { app.hinweis("\(name): charge only failed", sekunden: 5) }
            }
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        ladeManager = m
        protokoll("Ladeschutz an")
    }
    func ladeschutzStoppen() {
        guard let m = ladeManager else { return }
        IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        ladeManager = nil
        protokoll("Ladeschutz aus")
    }
    @objc func ladeschutzUmschalten(_ sender: NSMenuItem) { ladeschutzAn.toggle() }
    @objc func mitschnitt() {
        guard entwickler else { return }
        guard let mb = aufnahme.metal, mb.zwischenbilderAn || mb.hochArt != "normal" else { hinweis("Test recording only works with frame generation or upscaling"); return }
        mb.starteMitschnitt(90)
        hinweis("Recording test – move the camera", sekunden: 3)
        protokoll("Mitschnitt gestartet")
    }
    @objc func overlayUmschalten() { guard !kamPerTaste() else { return }; tasteTab(von: "Menüleiste Tab") }
    /// Menüpunkt wurde über sein Tastenkürzel ausgelöst – das hat der Tastenmonitor schon erledigt (sonst auf + sofort wieder zu)
    private func kamPerTaste() -> Bool { NSApp.currentEvent?.type == .keyDown }
    @objc func infoUmschalten() { overlay.statistikWeiter() }
    @objc func lauter() { aufnahme.lautstaerke += 0.1; sync(); zeigeLaut() }
    @objc func leiser() { aufnahme.lautstaerke -= 0.1; sync(); zeigeLaut() }
    func zeigeLaut() { hinweis(aufnahme.lautstaerke <= 0 ? "Muted" : "Volume \(Int((aufnahme.lautstaerke * 100).rounded()))%" + (aufnahme.lautstaerke > 1 ? " (boosted)" : ""), sekunden: 1.5, art: .laut(aufnahme.lautstaerke)) }
    /// Stumm (M): die Lautstärke davor ist gespeichert (TonStart.vorStumm, tonweg.swift) – nach einem Neustart stellt M sie wieder her
    @objc func stumm() {
        if aufnahme.lautstaerke > 0 { TonStart.vorStumm = aufnahme.lautstaerke; aufnahme.lautstaerke = 0 } else { aufnahme.lautstaerke = max(0.05, TonStart.vorStumm) }
        sync(); zeigeLaut()
    }
    func sync() {
        if overlay.feldOffen && overlay.einstellungsFenster.seite == "Ton" { overlay.einstellungsFenster.baue() }
    }

    func windowWillClose(_ n: Notification) { NSApp.terminate(nil) }
    /// Aufnahme oder Clip schreibt noch: erst fertig schreiben lassen (höchstens 5 s), dann beenden – sonst fehlt das Dateiende
    private var beendenWartet = false
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard aufnahme.video.dateienOffen, !beendenWartet else { return .terminateNow }
        beendenWartet = true
        protokoll("Beenden: warte auf offene Aufnahme-Dateien")
        aufnahme.video.beiBeendenAbschliessen(frist: 5) { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
    func applicationWillTerminate(_ n: Notification) {
        Hauptfaden.ort("Beenden")
        protokoll("Bypass wird beendet")
        zuspielerEnde()   // Studio übernimmt danach die Karte
        aufnahme.video.stoppeUndWarte(); mikrofonAus(); karte10?.stoppeUndWarte(); fern?.stoppeUndWarte(); xbox?.stoppeUndWarte(beimBeenden: true)
        aufnahme.tonBeenden()   // „Same rate“: von Bypass umgestellte Abtastrate der Ausgabe zurücksetzen
        ud.set(true, forKey: "laufSauber")
    }
}

// MARK: - Anbindung des Overlays (overlay.swift) an Aufnahme und Einstellungen

final class OverlayAnbindung: OverlayDaten {
    unowned let app: App
    init(app: App) { self.app = app }
    private var a: Aufnahme { app.aufnahme }

    var metalDa: Bool { a.metal != nil }
    var fernspiel: PSFernspiel? { app.fern }
    var xboxspiel: XboxFernspiel? { app.xbox }
    var quelle: String {
        if let f = app.fern { return "PlayStation Remote Play · " + f.status }
        if let x = app.xbox { return "Xbox Remote Play · " + x.status }
        if let k = app.karte10 {
            guard let m = k.aktuell else { return "\(k.ziel.name) · Direct · starting …" }
            let hdr = app.hdrFuer(k.ziel) && !app.sdrSpiel.aktiv && (k.hatAT || m.art == .p010)
            return "\(k.ziel.name) · Direct · \(m.w)×\(m.h) · \(m.fps) Hz · \(m.art.rawValue)" + (hdr ? " · HDR" : "")
        }
        guard let g = a.geraet else { return "No capture card connected" }
        guard let m = a.modus else { return g.localizedName }
        return "\(g.localizedName) · \(m.aufloesung) · \(m.fpsGanz) Hz · " + (m.pixel == kCVPixelFormatType_422YpCbCr8_yuvs ? "YUY2" : "NV12")
    }
    /// im Direktweg ist die Karte für macOS nicht sichtbar → eigener Eintrag
    /// Geräte für die Auswahl. Die Capture Card steht IMMER drin, solange sie am USB hängt – auch wenn macOS sie gerade
    /// nicht zeigt (Direktweg, Neu-Anmelden nach Remote Play, Rückfall). Sonst verschwindet sie kurz aus dem Menü.
    var geraete: [(id: String, name: String)] {
        func sauber(_ n: String) -> String { n.replacingOccurrences(of: "-Video", with: "") }
        var liste: [(id: String, name: String)] = []
        if let k = app.karte10 { liste.append((id: "direkt", name: k.ziel.name)) }
        for g in app.videoGeraeteRuhig() {
            let n = sauber(g.localizedName)
            if let k = app.karte10, n.localizedCaseInsensitiveContains(k.ziel.name) { continue }
            liste.append((id: g.uniqueID, name: n))
        }
        // Karten der Fähigkeiten-Tabelle (karte10.swift), die am USB hängen, aber für macOS gerade nicht sichtbar sind
        if app.karte10 == nil {
            for z in DirektZiel.bekannte where USBMerker.da(z) && !liste.contains(where: { $0.name.localizedCaseInsensitiveContains(z.name) }) {
                liste.insert((id: "direkt", name: z.name), at: 0)
            }
        }
        return liste   // nur Capture Cards (Remote Play wählt man über Q, 28.11.)
    }
    /// gerade gewählt (ein Wechsel ist evtl. noch unterwegs – dann schon das Ziel zeigen)
    private var geraetWunsch: (id: String, bis: Double)?
    var geraetID: String? {
        if let w = geraetWunsch, CACurrentMediaTime() < w.bis { return w.id }
        if app.fern != nil { return "ps-remote" }
        if app.xbox != nil { return "xbox-remote" }
        if app.karte10 != nil { return "direkt" }
        if let g = a.geraet { return OverlayAnbindung.istDirektKarte(g) && geraete.contains(where: { $0.id == "direkt" }) ? "direkt" : g.uniqueID }
        return nil
    }
    func setzeGeraet(_ id: String) {
        geraetWunsch = (id: id, bis: CACurrentMediaTime() + 4)
        if id == "ps-remote" { if app.xbox != nil { app.stoppeXbox(zurKarte: false) }; app.starteFern(); return }
        if id == "xbox-remote" { if app.fern != nil { app.stoppeFern(zurKarte: false) }; app.starteXbox(); return }
        if app.fern != nil { app.stoppeFern(zurKarte: true); return }
        if app.xbox != nil { app.stoppeXbox(zurKarte: true); return }
        if id == "direkt" {
            // Karte der Tabelle: läuft schon (direkt oder über macOS) → nichts tun, sonst starten
            if app.karte10 == nil && (a.geraet == nil || !OverlayAnbindung.istDirektKarte(a.geraet!)) {
                if app.direktweg || app.hdrAn { app.starteDirekt() }
                else if let g = Aufnahme.videoGeraete().first(where: { OverlayAnbindung.istDirektKarte($0) }) { app.wechsle(zu: g, modus: app.gespeicherterModus(fuer: g), tonMit: true) }
            }
            return
        }
        if app.karte10 != nil { app.stoppeDirekt() }
        guard let g = AVCaptureDevice(uniqueID: id) else { return }
        app.wechsle(zu: g, modus: app.gespeicherterModus(fuer: g), tonMit: true)
    }
    /// macOS-Gerät gehört zu einer Karte der Fähigkeiten-Tabelle (Name, wie macOS sie zeigt)
    static func istDirektKarte(_ g: AVCaptureDevice) -> Bool { DirektZiel.bekannte.contains { g.localizedName.localizedCaseInsensitiveContains($0.name) } }
    func neuVerbinden() {
        // nur verbinden, wenn das Objekt nach 1 s noch die aktive Quelle ist (sonst Geister-Sitzung nach Quellwechsel)
        if let f = app.fern { f.trenne(); DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak app = app, weak f] in if let f, app?.fern === f, !f.beendet { f.verbinde() } }; return }
        if let x = app.xbox { x.trenne(); DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak app = app, weak x] in if let x, app?.xbox === x, !x.beendet { x.verbinde() } }; return }
        // Capture Card: derselbe saubere Neustart wie „Capture Card neu starten“ (früher: an macOS zurück und neu
        // übernehmen = zweimal Neuanmeldung, gemessen 2–13 s und manchmal gescheitert)
        app.karteNeuStarten()
    }
    var karteStartetNeu: Bool { app.karteNeustartLaeuft }
    func karteNeuStarten(_ fertig: @escaping (Bool, String) -> Void) { app.karteNeuStarten(fertig) }
    var modusListe: [OverlayModus] {
        if let k = app.karte10 { return k.modi.map { OverlayModus(schluessel: $0.schluessel, aufloesung: "\($0.w)×\($0.h)", fps: $0.fps, format: $0.formatName) } }
        guard let g = a.geraet else { return [] }
        // je Gerät und Formatstand gemerkt: die Seite Quelle fragt im 0,5-s-Takt (früher jedes Mal über alle Formate der Karte)
        let schl = g.uniqueID + "|\(g.formats.count)|" + (ud.stringArray(forKey: "varianteTausch") ?? []).sorted().joined(separator: ",")
        if let c = modusListeGemerkt, c.schluessel == schl { return c.liste }
        let l = modi(von: g).map { OverlayModus(schluessel: $0.0.schluessel, aufloesung: $0.0.aufloesung, fps: $0.0.fpsGanz, format: $0.0.pixelName) }
        modusListeGemerkt = (schl, l)
        return l
    }
    private var modusListeGemerkt: (schluessel: String, liste: [OverlayModus])?
    /// gewählter Modus – im Direktweg sofort der Wunsch, auch wenn die Karte noch umschaltet (sonst springt die Auswahl kurz zurück)
    var modusSchluessel: String? {
        if let k = app.karte10 {
            if let w = k.wunsch, k.modi.contains(where: { $0.schluessel == w.schluessel }) { return w.schluessel }
            return k.aktuell?.schluessel
        }
        return a.modus?.schluessel
    }
    var kartentest: KartentestAnzeige { app.kartentestAnzeige() }
    func kartentestStarten() { app.kartentestStarten() }
    func kartentestAbbrechen() { app.kartentestAbbrechen() }
    var direktMoeglich: Bool { app.karte10 != nil || app.direktZiel() != nil }
    var direktVersuch: Bool { (app.karte10?.ziel ?? app.direktZiel()).map { !$0.erprobt } ?? false }
    var direktZustand: String? {
        guard app.direktWartet else { return nil }
        // gemerkter Fehler (Idee 2, 29.11.): sagen, warum Direct gerade nicht läuft – „Retry“ steht daneben
        if let z = app.direktZiel(), app.direktFehlGemerkt(z) { return "Direct mode failed last time – running via macOS (8-bit, no HDR). Retry, or Bypass tries again on the next launch." }
        let n = app.direktNaechsterVersuch
        if !app.direktWartezeitLaeuft { return "On, but using the macOS path for now – Bypass will retry next time the card connects" }
        return "On, but using the macOS path for now – " + (n > 0 ? "retrying in \(n >= 120 ? "\(n / 60) min" : "\(n) s") or when you replug the card" : "Bypass will retry shortly")
    }
    var erkannt: DirektErkannt? { app.karte10?.erkannt }
    var farbErkannt: FarbInfo? { a.darstellung != "system" ? a.metal?.farbErkannt : nil }
    func direktAutomatisch() {
        guard let k = app.karte10 else { return }
        ud.removeObject(forKey: app.direktModusSchluessel(k.ziel))
        k.wunsch = nil
        protokoll("Direktweg: Modus wieder automatisch (Einstellungen)")
    }
    var direktKannNeu: Bool { app.direktWartet }
    func direktNeuVersuchen() {
        guard app.karte10 == nil, let z = app.direktZiel() else { return }
        protokoll("Direktweg: neuer Versuch von Hand (Einstellungen)")
        app.direktFehlVergessen(z); app.direktSperreLoesen(); app.starteDirekt()
    }
    var tonEQ: TonEQEinstellung { get { a.tonEQ } set { a.tonEQ = newValue } }
    var tonSpektrumAn: Bool { get { a.tonSpektrumAn } set { a.tonSpektrumAn = newValue } }
    func tonSpektrum() -> [Float] { a.tonSpektrum() }
    func tonPegelminderung() -> Float { a.tonPegelminderung() }
    func rechtAnfragen(_ art: AVMediaType, fertig: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: art) { [weak app = app] ok in
            DispatchQueue.main.async {
                if art == .video { app?.kameraErlaubt = ok }
                fertig(ok)
            }
        }
    }
    func formatGewaehlt(_ s: String) {
        if let k = app.karte10, let m = k.modi.first(where: { $0.schluessel == s }) { app.direktFormatGewaehlt(m); return }
        setzeModus(s)
    }
    func setzeModus(_ s: String) {
        if let k = app.karte10, let m = k.modi.first(where: { $0.schluessel == s }) { app.direktModusWaehlen(m); return }
        guard let g = a.geraet, let m = modi(von: g).first(where: { $0.0.schluessel == s })?.0 else { return }
        app.wechsle(zu: g, modus: m, tonMit: false)
    }
    var darstellung: String { get { a.darstellung } set { a.setzeDarstellung(newValue); app.zeigeInfo(fps: app.letzteFps, ms: app.letzteMs) } }
    var bildkurve: String { get { a.metal?.bildkurve ?? "2.2" } set { a.metal?.bildkurve = newValue; ud.set(newValue, forKey: "bildkurve") } }
    var farbraum: String { get { a.metal?.farbraum ?? "srgb" } set { a.metal?.farbraum = newValue; ud.set(newValue, forKey: "farbraum") } }
    var farbbereich: String { get { a.farbbereich } set { a.farbbereich = newValue; ud.set(newValue, forKey: "farbbereich"); a.wendeBereichAn() } }
    var erkannterBereich: String { a.erkannterBereich }
    var debanding: Bool { get { a.metal?.debanding ?? true } set { a.metal?.debanding = newValue; ud.set(newValue, forKey: "debanding") } }
    var direkt: Bool { get { app.direktweg } set { app.setzeDirektweg(newValue) } }
    var hdr10: Bool { get { app.hdrAn } set { app.setzeHDR(newValue) } }
    var hdrWeiss: Float { get { a.metal?.hdrWeiss ?? 203 } set { a.metal?.hdrWeiss = newValue; ud.set(newValue, forKey: "hdrWeiss") } }
    var bildAnpassung: SIMD4<Float> {
        get { a.metal?.bildAnpassung ?? SIMD4(0, 1, 1, 1) }
        set {
            a.metal?.bildAnpassung = newValue
            ud.set(newValue.x, forKey: "bildHell"); ud.set(newValue.y, forKey: "bildKontrast"); ud.set(newValue.z, forKey: "bildSaett"); ud.set(newValue.w, forKey: "bildGamma")
            if a.darstellung != "system" { a.metal?.neuZeichnenOeffentlich() }
        }
    }
    var skalierung: String {
        get { ud.string(forKey: "skalierung") ?? "aspect" }
        set { ud.set(newValue, forKey: "skalierung"); app.wendeSkalierungAn(); if a.darstellung != "system" { a.metal?.neuZeichnenOeffentlich() } }
    }
    var kurvenKorrektur: Bool { get { a.farbkorrektur } set { a.farbkorrektur = newValue; ud.set(newValue, forKey: "farbkorrektur") } }
    var farbe: Farbkorrektur {
        get { a.metal?.farbe ?? Farbkorrektur.lade() }
        set { a.metal?.farbe = newValue; newValue.sichere(); if a.darstellung != "system" { a.metal?.neuZeichnenOeffentlich() } }
    }
    var vergleich: Bool {
        get { a.metal?.vergleich ?? false }
        set { a.metal?.vergleich = newValue; if a.darstellung != "system" { a.metal?.neuZeichnenOeffentlich() } }
    }
    var hochskalierung: String { get { a.metal?.hochArt ?? "normal" } set { a.metal?.hochArt = newValue; ud.set(newValue, forKey: "hochskalierung") } }
    var hochZiel: String { get { a.metal?.hochZiel ?? ud.string(forKey: "hochZiel") ?? "auto" } set { a.metal?.hochZiel = newValue; ud.set(newValue, forKey: "hochZiel") } }
    var quellHoehe: Int { app.quellHoehe() }
    var zwischenbilder: Bool { get { a.metal?.zwischenbilderAn ?? false } set { a.metal?.zwischenbilderAn = newValue; ud.set(newValue, forKey: "zwischenbilder"); if newValue { Schnellwahl.vergiss() } } }
    var zielHz: Double { get { a.metal?.zielHz ?? 60 } set { a.metal?.zielHz = newValue; ud.set(newValue, forKey: "zwischenZielHz") } }
    var qualitaet: Int { get { ud.object(forKey: "zwischenQualitaet") as? Int ?? 1 } set { ud.set(newValue, forKey: "zwischenQualitaet"); a.metal?.setzeQualitaet(newValue) } }
    var tonVerzoegerung: Float { get { Float(a.tonVerzoegerung) } set { a.tonVerzoegerung = Double(newValue) } }
    var schmierSchutz: Int { get { ud.object(forKey: "schmierSchutz") as? Int ?? 0 } set { ud.set(newValue, forKey: "schmierSchutz"); Zwischenbild.setzeSchmierSchutz(newValue) } }
    var fgDetail: Int { get { ud.object(forKey: "fgDetail") as? Int ?? 2 } set { ud.set(newValue, forKey: "fgDetail"); Zwischenbild.setzeDetail(newValue) } }
    var minikarteArt: Int { get { a.metal?.minikarteArt ?? 0 } set { a.metal?.minikarteArt = newValue; ud.set(newValue, forKey: "minikarteArt") } }
    var hudSchutz: Bool { get { a.metal?.hudSchutz ?? true } set { a.metal?.hudSchutz = newValue; ud.set(newValue, forKey: "hudSchutz") } }
    var apple: Bool {
        get { a.metal?.appleAn ?? false }
        set { a.metal?.appleAn = newValue; if newValue { ud.set(2, forKey: "zwischenVerfahren") } else if ud.integer(forKey: "zwischenVerfahren") == 2 { ud.set(0, forKey: "zwischenVerfahren") } }
    }
    var appleStatus: String { a.metal?.appleStatus ?? "not available" }
    var vierKGesperrt: Bool { a.metal?.vierKGesperrt ?? false }
    var chipName: String { a.metal?.chipName ?? "unbekannt" }
    var passthruWellig: Bool {
        get { ud.object(forKey: "passthruWellig") as? Bool ?? false }
        set { ud.set(newValue, forKey: "passthruWellig"); a.metal?.passthruWellig = newValue }
    }
    var appleHoch: Bool {
        get { ud.object(forKey: "appleHoch") as? Bool ?? false }
        set { ud.set(newValue, forKey: "appleHoch"); a.metal?.appleHoch = newValue }
    }
    var spielBildrate: Int { get { a.metal?.spielFest ?? ud.integer(forKey: "spielBildrate") } set { a.metal?.spielFest = newValue; ud.set(newValue, forKey: "spielBildrate") } }
    var live: OverlayLive { app.liveWerte() }

    var eingaenge: [(id: String, name: String)] { tonEingaenge().map { (id: $0.uniqueID, name: $0.localizedName) } }
    var tonEingang: String? { a.netzTonRate != nil ? (a.tonQuelleArt == "usb" ? "usb" : "netz") : a.tonGeraet?.uniqueID }
    func setzeTonEingang(_ id: String?) {
        if app.fern != nil { return }   // Ton kommt vom Stream
        // aus der gemerkten Liste (kein AVCaptureDevice(uniqueID:) auf dem Hauptfaden)
        let g = id.flatMap { i in tonEingaenge().first { $0.uniqueID == i } }
        a.setzeTon(g)
        ud.set(g?.localizedName ?? "-", forKey: "tonEingang")
    }
    var ausgaenge: [(id: String, name: String)] { tonAusgaenge().map { (id: $0.uid, name: $0.name) } }
    var tonAusgabe: String? { get { a.tonAusgabe } set { a.tonAusgabe = newValue } }
    var lautstaerke: Float { get { a.lautstaerke } set { a.lautstaerke = newValue } }
    var tonStufe: Int { get { a.tonStufe } set { a.setzeTonStufe(newValue, gleicheRate: a.tonGleicheRate) } }
    var tonGleicheRate: Bool { get { a.tonGleicheRate } set { a.setzeTonStufe(a.tonStufe, gleicheRate: newValue) } }
    var tonPegel: (links: Float, rechts: Float) { a.tonPegel }

    var statistikStufe: Int { get { app.statistikStufe } set { app.setzeStatistik(newValue) } }
    var syphon: Bool { get { a.metal?.syphonAn ?? false } set { a.metal?.syphonAn = newValue; ud.set(newValue, forKey: "syphon") } }
    var statistikRechts: Bool {
        get { app.statistikRechts }
        set { app.statistikRechts = newValue; ud.set(newValue, forKey: "statistikRechts"); app.zeigeInfo(fps: app.letzteFps, ms: app.letzteMs) }
    }
    var vollbildStart: Bool { get { ud.bool(forKey: "vollbildStart") } set { ud.set(newValue, forKey: "vollbildStart") } }
    var vordergrund: Bool { get { app.fenster.level == .floating } set { app.setzeVordergrund(newValue) } }
    var autoVerbinden: Bool { get { ud.object(forKey: "autoVerbinden") as? Bool ?? true } set { ud.set(newValue, forKey: "autoVerbinden") } }
    var introZeigen: Bool { get { ud.object(forKey: "introZeigen") as? Bool ?? true } set { ud.set(newValue, forKey: "introZeigen") } }
    var ladeschutz: Bool { get { app.ladeschutzAn } set { app.ladeschutzAn = newValue } }
    var istVollbild: Bool { app.fenster.styleMask.contains(.fullScreen) }

    func vollbildUmschalten() { app.schalteVollbild() }
    func bildschirmfoto() { app.bildschirmfoto() }
    func hinweis(_ text: String) { app.fotoMeldung(text) }
    /// nach jeder Änderung: Statistik im Bild sofort passend neu zeichnen
    func geaendert() { app.zeigeInfo(fps: app.letzteFps, ms: app.letzteMs) }
}

#if OBSPLUGIN
// OBS-Erweiterung: Bibliothek ohne Einstieg (obs-plugin/kern/obskern.swift, C-Schnittstelle bk_*)
#elseif STUDIO
// Bypass Studio: eigener Einstieg (studio/kern/studioapp.swift) – App, Fenster und Tests von Bypass sind hier toter Code
studioHaupt()
#else
if let i = CommandLine.arguments.firstIndex(of: "--intro-video"), i + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    introVideoLaufen(ordner: CommandLine.arguments[i + 1]); exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--erststart-video"), i + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    erststartVideoLaufen(ordner: CommandLine.arguments[i + 1]); exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--wechsel-bilder"), i + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    wechselBilderLaufen(ordner: CommandLine.arguments[i + 1]); exit(0)
}
if CommandLine.arguments.contains("--ton-eq-test") {
    // EQ-Prüfstand ohne Gerät/Oberfläche (optional: Ordner für Sweep-WAVs als nächstes Argument)
    exit(tonEQSelbsttest() ? 0 : 1)
}
if let i = CommandLine.arguments.firstIndex(of: "--ton-aufnahme-test"), i + 1 < CommandLine.arguments.count {
    // echte HEVC-Aufnahme + Clips + kill -9 ohne Karte/Oberfläche, nur im angegebenen Ordner
    exit(tonAufnahmeSelbsttest(ordner: URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)) ? 0 : 1)
}
if let i = CommandLine.arguments.firstIndex(of: "--orientierung-test"), i + 1 < CommandLine.arguments.count {
    // oben bleibt oben: eigene Aufnahme/Clip (SDR/HDR), Syphon an OBS (ohne/mit Frame Gen, SDR/HDR), Bildschirmfoto – nur im Ordner
    _ = NSApplication.shared
    exit(orientierungSelbsttest(ordner: URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)) ? 0 : 1)
}
if CommandLine.arguments.contains("--xbox-tontest") {
    // Prüfstand ohne Netz und ohne Oberfläche: Fabrik mit eigenem Tongerät + zwei lokale PeerConnections (keine ICE-Kandidaten)
    xboxTonTestLaufen(); exit(0)
}
if CommandLine.arguments.contains("--xbox-schleife-test") {
    exit(xboxSchleifeTestLaufen() ? 0 : 1)
}
if CommandLine.arguments.contains("--xbox-bildtest") {
    // Prüfstand ohne Netz und ohne Oberfläche: Decoder-Bilder (Hardware/I420/ohne IOSurface/beschnitten) durch renderFrame
    exit(xboxBildTestLaufen() ? 0 : 1)
}
if CommandLine.arguments.contains("--xbox-dekoder-test") {
    // 2.12.: eigener H.264-Decoder für Xbox (WebRTC) – Teststrom aus VTCompressionSession, normal/Software/Rückfall
    exit(xboxDekoderTestLaufen() ? 0 : 1)
}
if CommandLine.arguments.contains("--hdrformat-test") {
    // reine Logik ohne Karte: HDR folgt dem gewählten Format, P010 wird nie als Wahl gemerkt
    let a = FormatHDRKopplung.selbsttest(), b = SdrSpielWaechter.selbsttest()
    print(b ? "sdrspiel-test: alles ok" : "sdrspiel-test: FEHLER")
    exit(a && b ? 0 : 1)
}
if CommandLine.arguments.contains("--usbton-test") {
    // Prüfstand ohne Karte: Beschreibungen, Zeitplan, Paket-Zerleger mit Fehlerpaketen, Simulation bis zur Ausgabe
    usbTonTestLaufen()
}
if CommandLine.arguments.contains("--usbton-beschreibung") {
    // nur lesen, was macOS schon über die Karte weiß (kein Öffnen, nichts an die Karte)
    usbTonBeschreibungZeigen(); exit(0)
}
if CommandLine.arguments.contains("--wechsel-echt") {
    _ = NSApplication.shared
    wechselEchtLaufen(); exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--mikro"), i + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    mikroBogenLaufen(ordner: CommandLine.arguments[i + 1]); exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--vorschau"), i + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    vorschauLaufen(ordner: CommandLine.arguments[i + 1]); exit(0)
}
// 30.11. (Nutzer): Smoothness nur noch „Fast“ / „Smooth“ – Frame Gen an → Smooth (Ziel automatisch bis 120, Spielrate Auto,
// Verfahren automatisch: Low latency bei 1080p SDR, sonst Built-in); aus → Fast. Einmalig umstellen.
if ud.object(forKey: "smoothVoreinstellung") == nil {
    // Fast → Frame gen Off, Smooth → On: beides ist schon „zwischenbilder“; Einzel-Einstellungen bleiben, wie sie sind
    ud.set(1, forKey: "smoothVoreinstellung")
}
let app = NSApplication.shared
let delegat = App()
app.delegate = delegat
app.setActivationPolicy(.regular)
app.run()
#endif
