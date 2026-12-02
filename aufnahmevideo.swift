// aufnahmevideo.swift – Video aufnehmen (R) und Clips der letzten 30 Sekunden (⇧R).
// Aufgenommen werden die Bilder, die ohnehin durch Aufnahme.bildEmpfangen laufen (Karte, PS, Xbox), plus der Spielton
// aus dem Ring des Tonwegs (eigener Lesezeiger, die Ausgabe merkt nichts). Kodiert wird mit dem HEVC-Hardware-Kodierer
// (VideoToolbox) auf einer eigenen Warteschlange – der Bildweg reicht das Bild nur weiter und wartet auf nichts.
// HDR (10 Bit) → HEVC Main10 mit PQ/BT.2020. Clips: Ring aus fertig kodierten Bildern (Schlüsselbild jede Sekunde),
// begrenzt auf 30 s und 320 MB, Ton als PCM daneben (≈ 12 MB). Dateien nach ~/Movies/Bypass (in Anzeige wählbar).
import AppKit
import AVFoundation
import VideoToolbox
import CoreMedia
import QuartzCore

/// Stück Spielton (Stereo verschachtelt, Float) mit Startzeit in Host-Sekunden
struct TonStueck { let t: Double; let rate: Double; let daten: [Float]; var dauer: Double { Double(daten.count / 2) / rate } }

/// Ton der Aufnahme an die Mac-Uhr binden (29.11.): Die Bilder tragen Mac-Zeit, die Karte läuft mit eigener Uhr (±20–35 ppm).
/// Früher wurde lückenlos mit Nennrate weitergezählt und erst bei 80 ms Abweichung hart neu angesetzt – hörbar asynchron,
/// danach ein Sprung, beim Neuansatz nach vorn überlappende Zeitstempel. Jetzt: Zeitachse lückenlos mit Nennrate, die
/// Abweichung regelt eine feine Hermite-Umrechnung aus (PI-Regler, höchstens ±0,1 %, wie der Gleichlauf der Ausgabe).
/// Neu angesetzt wird nur nach einer Pause, bei neuer Rate oder über 0,25 s Abweichung – und nie rückwärts (überlappend).
struct TonGleichlauf {
    private(set) var naechste = -1.0          // Zeitachse: Zeit des nächsten ausgegebenen Frames
    private(set) var rate = 48000.0
    private(set) var korrektur = 0.0          // Ausgabe-Frames je Eingabe-Frame − 1
    private var integ = 0.0
    private(set) var fehlerMittel = 0.0       // geglättete Abweichung Zeitachse ↔ Mac-Uhr (s)
    private var hist: [Float] = []            // noch nicht verbrauchte Eingangs-Frames (Stereo verschachtelt)
    private var pos = 1.0                     // Leseposition in hist (Frames)
    private(set) var neuansaetze = 0
    static let maxKorrektur = 0.001

    mutating func zuruecksetzen() { hist.removeAll(keepingCapacity: true); pos = 1; korrektur = 0; integ = 0; fehlerMittel = 0; naechste = -1 }

    /// ein Stück aus dem Ring (beginn = Mac-Zeit seines ersten Frames) → gestempeltes, ausgeglichenes Stück (oder nil)
    mutating func stueck(_ daten: [Float], rate r: Double, beginn b0: Double) -> TonStueck? {
        var d = daten, beginn = b0
        guard d.count >= 2, r > 0 else { return nil }
        let offen = Double(hist.count / 2) - pos              // Frames, die noch auf Ausgabe warten
        let fehler = naechste < 0 ? 0 : (beginn - offen / r) - naechste
        if naechste < 0 || r != rate || abs(fehler) > 0.25 {
            let alt = naechste
            hist.removeAll(keepingCapacity: true); pos = 1; korrektur = 0; integ = 0; fehlerMittel = 0
            if alt >= 0 { neuansaetze += 1 }
            if alt >= 0 && r == rate && beginn < alt {
                // Mac-Uhr sagt „früher“ als die Zeitachse: nie überlappend stempeln – den zu frühen Anfang weglassen
                let weg = Int(((alt - beginn) * r).rounded(.up)) * 2
                guard weg < d.count else { return nil }
                d.removeFirst(weg); beginn = alt
            }
            naechste = max(beginn, alt); rate = r
            hist.append(d[0]); hist.append(d[1])             // ein Frame „davor“ für die Hermite-Stützstellen
        } else {
            let dt = Double(d.count / 2) / r
            fehlerMittel += (fehler - fehlerMittel) * 0.03
            integ = max(-TonGleichlauf.maxKorrektur, min(TonGleichlauf.maxKorrektur, integ + 0.08 * fehlerMittel * dt))
            korrektur = max(-TonGleichlauf.maxKorrektur, min(TonGleichlauf.maxKorrektur, 0.5 * fehlerMittel + integ))
        }
        hist.append(contentsOf: d)
        let frames = hist.count / 2
        let schritt = 1 / (1 + korrektur)
        var aus = [Float](); aus.reserveCapacity(Int(Double(d.count) * 1.01) + 8)
        while Int(pos) + 2 < frames {
            let i0 = Int(pos), t = Float(pos - Double(i0))
            if t == 0 { aus.append(hist[i0 * 2]); aus.append(hist[i0 * 2 + 1]) }
            else {
                for c in 0..<2 { aus.append(hermite(hist[(i0 - 1) * 2 + c], hist[i0 * 2 + c], hist[(i0 + 1) * 2 + c], hist[(i0 + 2) * 2 + c], t)) }
            }
            pos += schritt
            if korrektur == 0 { pos = pos.rounded() }
        }
        let weg = max(0, Int(pos) - 1)
        if weg > 0 { hist.removeFirst(weg * 2); pos -= Double(weg) }
        guard !aus.isEmpty else { return nil }
        let s = TonStueck(t: naechste, rate: rate, daten: aus)
        naechste += Double(aus.count / 2) / rate
        return s
    }
}

/// kodiertes Bild im Ring
private struct KodiertesBild { let sb: CMSampleBuffer; let t: Double; let schluessel: Bool; let bytes: Int }

enum Ablage {
    static func ordner(_ schluessel: String, _ standard: String) -> URL {
        if let p = ud.string(forKey: schluessel), !p.isEmpty { return URL(fileURLWithPath: p, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(standard, isDirectory: true)
    }
    static var fotos: URL { ordner("fotoOrdner", "Pictures/Bypass") }
    static var videos: URL { ordner("videoOrdner", "Movies/Bypass") }
    /// „Bilder/Bypass“ statt des ganzen Pfads
    static func kurz(_ u: URL) -> String {
        let heim = FileManager.default.homeDirectoryForCurrentUser.path
        var p = u.path
        if p.hasPrefix(heim) { p = String(p.dropFirst(heim.count)) }
        for (en, de) in [("/Pictures", "Pictures"), ("/Movies", "Movies"), ("/Desktop", "Desktop"), ("/Documents", "Documents"), ("/Downloads", "Downloads")] where p.hasPrefix(en) {
            p = de + p.dropFirst(en.count)
        }
        return p.hasPrefix("/") ? String(p.dropFirst()) : p
    }
    static func dateiname(_ art: String, _ endung: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Bypass \(art)\(f.string(from: Date())).\(endung)"
    }
    /// Dateiname, den es im Ordner noch nicht gibt (zwei Clips in derselben Sekunde: „… 2.mov“, „… 3.mov“)
    static func eindeutig(_ ordner: URL, _ art: String, _ endung: String) -> URL {
        let basis = dateiname(art, endung)
        var u = ordner.appendingPathComponent(basis)
        var n = 2
        let stamm = String(basis.dropLast(endung.count + 1))
        while FileManager.default.fileExists(atPath: u.path) && n < 1000 {
            u = ordner.appendingPathComponent("\(stamm) \(n).\(endung)"); n += 1
        }
        return u
    }
    /// freier Platz auf dem Datenträger des Ordners (Bytes, inkl. dessen, was macOS für Wichtiges frei räumen kann)
    static func freierPlatz(_ ordner: URL) -> Int64? {
        (try? ordner.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }
    static func groesseText(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
}

/// Ergebnis eines Filmschreibers
enum FilmErgebnis {
    case gespeichert
    /// kein einziges Bild – nichts gespeichert
    case leer
    /// Schreibfehler (Platte voll, Datenträger weg, Rechte) – `teil` = bis zum Fehler abspielbar gespeichert
    case fehler(String, teil: Bool)
}

/// schreibt kodierte Bilder (unverändert) und Ton (AAC) in eine .mov-Datei.
/// Live-Aufnahme: Film-Fragmente alle 5 s (erstes nach 1 s) – endet Bypass hart (Absturz, „Sofort beenden“, kill), ist die
/// Datei bis zum letzten Fragment abspielbar. Der normale Abschluss (finishWriting) schreibt danach die vollständige moov.
private final class Filmschreiber {
    let url: URL
    private let writer: AVAssetWriter
    private var videoIn: AVAssetWriterInput?
    private var tonIn: AVAssetWriterInput?
    private let mitTon: Bool, live: Bool
    private let tonRateWahl: () -> Double
    private var tonRate = 48000.0
    private(set) var gestartet = false
    private var start = CMTime.invalid
    private var startSek = 0.0
    private var bisSchluessel = false
    private(set) var bilder = 0
    private(set) var tonStuecke = 0
    private var tonEnde = -1.0
    private var fehlerGemeldet = false
    private var tonFertig = false, videoFertig = false
    /// Schreibfehler (einmal, auf der Warteschlange des Aufrufers)
    var beiFehler: ((Error?) -> Void)?
    var kaputt: Error? { writer.status == .failed ? (writer.error ?? NSError(domain: "Bypass", code: -1)) : nil }

    /// `tonRate` wird erst beim ersten Schlüsselbild gelesen – dann läuft der Tontakt schon (vorher gab es bei Clips aus
    /// keine Rate und keine Tonspur)
    init?(url: URL, mitTon: Bool, tonRate: @escaping () -> Double, live: Bool) {
        // nie eine vorhandene Datei überschreiben (und später womöglich löschen)
        guard !FileManager.default.fileExists(atPath: url.path), let w = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return nil }
        if live {
            w.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)
            w.initialMovieFragmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
        }
        writer = w; self.url = url; self.mitTon = mitTon; self.tonRateWahl = tonRate; self.live = live
    }

    private func pruefeFehler() {
        guard !fehlerGemeldet, writer.status == .failed else { return }
        fehlerGemeldet = true
        beiFehler?(writer.error)
    }

    private func warte(_ i: AVAssetWriterInput) -> Bool {
        guard !i.isReadyForMoreMediaData else { return true }
        let bis = CACurrentMediaTime() + (live ? 0.05 : 3)     // live höchstens 50 ms, sonst bis 3 s
        while !i.isReadyForMoreMediaData {
            if writer.status != .writing { pruefeFehler(); return false }
            if CACurrentMediaTime() > bis { return false }
            usleep(500)
        }
        return true
    }

    func video(_ b: KodiertesBild) {
        if !gestartet {
            guard writer.status == .unknown, b.schluessel, let fd = CMSampleBufferGetFormatDescription(b.sb) else { return }
            let vi = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: fd)
            vi.expectsMediaDataInRealTime = live
            guard writer.canAdd(vi) else { return }
            writer.add(vi); videoIn = vi
            if mitTon {
                let r = tonRateWahl()
                tonRate = r > 0 ? r : 48000
                let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: tonRate,
                                                                                 AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000])
                ai.expectsMediaDataInRealTime = live
                if writer.canAdd(ai) { writer.add(ai); tonIn = ai }
            }
            guard writer.startWriting() else {
                protokoll("Aufnahme: Schreiben startet nicht – \(writer.error?.localizedDescription ?? "?")")
                pruefeFehler(); return
            }
            start = CMSampleBufferGetPresentationTimeStamp(b.sb); startSek = b.t
            writer.startSession(atSourceTime: start)
            gestartet = true
        }
        guard let vi = videoIn, writer.status == .writing else { pruefeFehler(); return }
        // ein verlorenes Bild macht die folgenden bis zum nächsten Schlüsselbild unlesbar → bis dahin auslassen
        if bisSchluessel { guard b.schluessel else { return }; bisSchluessel = false }
        if warte(vi), vi.append(b.sb) { bilder += 1 } else { bisSchluessel = true; pruefeFehler() }
    }

    func ton(_ s: TonStueck) {
        guard gestartet, let ai = tonIn, writer.status == .writing else { pruefeFehler(); return }
        var st = s
        // andere Rate als die Spur (Karte hat mitten in der Aufnahme umgestellt) → auf die Spur-Rate umrechnen
        if abs(st.rate - tonRate) > 0.5 { st = Filmschreiber.umrechnen(st, auf: tonRate) }
        // nie vor dem ersten Bild und nie überlappend (rückwärts laufende Ton-Zeit stört den AAC-Eingang)
        let ab = max(startSek, tonEnde)
        if st.t + st.dauer <= ab + 0.5 / st.rate { return }
        if st.t < ab - 0.5 / st.rate {
            let weg = Int(((ab - st.t) * st.rate).rounded()) * 2
            st = TonStueck(t: ab, rate: st.rate, daten: Array(st.daten.dropFirst(min(weg, st.daten.count))))
            if st.daten.isEmpty { return }
        }
        guard let sb = Filmschreiber.tonPuffer(st) else { return }
        if warte(ai), ai.append(sb) { tonStuecke += 1; tonEnde = st.t + st.dauer } else { pruefeFehler() }
    }

    /// Clip (nicht live): Bilder und Ton verschränkt schreiben – immer die Spur, die der Schreiber gerade annimmt, in
    /// Zeitfolge (höchstens 0,25 s Vorsprung). Vorher wartete das Bild bis zu 3 s auf den Ton (der AAC-Kodierer hinkt
    /// etwas nach, der Ton kam aber erst nach dem Bild) – ein 30-s-Clip brauchte so zig Sekunden und verlor Bilder.
    func schreibeVerschraenkt(_ liste: [KodiertesBild], _ tonListe: [TonStueck]) {
        var vi = 0, ti = 0
        // das erste Schlüsselbild startet die Datei (Ton davor wird in ton(_:) ohnehin verworfen)
        while !gestartet && vi < liste.count && writer.status != .failed { video(liste[vi]); vi += 1 }
        guard gestartet else { return }
        if tonIn == nil { ti = tonListe.count }
        var zuletzt = CACurrentMediaTime()
        while (vi < liste.count || ti < tonListe.count) && writer.status == .writing {
            // eine Spur ist durch → abschließen, sonst hält der Schreiber die andere fest (er wartet auf mehr davon)
            if ti >= tonListe.count, let ai = tonIn, !tonFertig { ai.markAsFinished(); tonFertig = true }
            if vi >= liste.count, let v = videoIn, !videoFertig { v.markAsFinished(); videoFertig = true }
            let vT = vi < liste.count ? liste[vi].t : .infinity, aT = ti < tonListe.count ? tonListe[ti].t : .infinity
            let vBereit = vi < liste.count && (videoIn?.isReadyForMoreMediaData ?? false)
            let aBereit = ti < tonListe.count && (tonIn?.isReadyForMoreMediaData ?? false)
            if vBereit && (vT <= aT + 0.25 || !aBereit) { video(liste[vi]); vi += 1; zuletzt = CACurrentMediaTime(); continue }
            if aBereit && (aT <= vT + 0.25 || !vBereit) { ton(tonListe[ti]); ti += 1; zuletzt = CACurrentMediaTime(); continue }
            if CACurrentMediaTime() - zuletzt > 3 {
                protokoll("Clip: Schreiber nahm 3 s nichts an – Rest verworfen (\(liste.count - vi) Bilder, \(tonListe.count - ti) Tonstücke)")
                break
            }
            usleep(300)
        }
        pruefeFehler()
    }

    func fertig(_ ende: @escaping (FilmErgebnis) -> Void) {
        if writer.status == .failed { fehlerAbschluss(ende); return }
        guard gestartet else { writer.cancelWriting(); try? FileManager.default.removeItem(at: url); ende(.leer); return }
        // Tonspur angelegt, aber nie Ton gekommen: kurz Stille anhängen, damit die Spur nicht leer ist
        if let ai = tonIn, tonStuecke == 0, !tonFertig {
            let s = TonStueck(t: startSek, rate: tonRate, daten: [Float](repeating: 0, count: 2048))
            if let sb = Filmschreiber.tonPuffer(s), warte(ai) { _ = ai.append(sb) }
        }
        if !videoFertig { videoIn?.markAsFinished() }
        if !tonFertig { tonIn?.markAsFinished() }
        writer.finishWriting { [self] in
            if writer.status == .completed { ende(bilder > 0 ? .gespeichert : .leer) } else { fehlerAbschluss(ende) }
        }
    }

    /// Schreibfehler: Grund ins Protokoll; Datei behalten, wenn sie (dank der Fragmente) bis zum Fehler abspielbar ist
    private func fehlerAbschluss(_ ende: @escaping (FilmErgebnis) -> Void) {
        let grund = writer.error?.localizedDescription ?? "unknown error"
        protokoll("Aufnahme fehlgeschlagen: \(grund) nach \(bilder) Bildern (\(url.path))")
        if writer.status == .writing || writer.status == .unknown { writer.cancelWriting() }
        let u = url, n = bilder, live = live
        Task.detached {
            var teil = false
            if live && n > 0 && FileManager.default.fileExists(atPath: u.path) {
                let a = AVURLAsset(url: u)
                if let d = try? await a.load(.duration), d.isNumeric, d.seconds > 0.5,
                   let spuren = try? await a.loadTracks(withMediaType: .video), !spuren.isEmpty { teil = true }
            }
            if !teil { try? FileManager.default.removeItem(at: u) }
            else { protokoll("Aufnahme: Datei bis zum Fehler abspielbar – behalten (\(u.path))") }
            ende(.fehler(grund, teil: teil))
        }
    }

    /// einfache Umrechnung eines Stücks auf eine andere Rate (selten: Karte stellt mitten in der Aufnahme um)
    static func umrechnen(_ s: TonStueck, auf ziel: Double) -> TonStueck {
        let n = s.daten.count / 2
        guard n > 1, ziel > 0 else { return TonStueck(t: s.t, rate: ziel, daten: []) }
        let m = max(1, Int((Double(n) * ziel / s.rate).rounded()))
        var aus = [Float](repeating: 0, count: m * 2)
        let schritt = Double(n - 1) / Double(max(1, m - 1))
        for i in 0..<m {
            let p = Double(i) * schritt, i0 = min(n - 1, Int(p)), t = Float(p - Double(i0))
            let im = max(0, i0 - 1), i1 = min(n - 1, i0 + 1), i2 = min(n - 1, i0 + 2)
            for c in 0..<2 { aus[i * 2 + c] = hermite(s.daten[im * 2 + c], s.daten[i0 * 2 + c], s.daten[i1 * 2 + c], s.daten[i2 * 2 + c], t) }
        }
        return TonStueck(t: s.t, rate: ziel, daten: aus)
    }

    /// PCM (Float, Stereo verschachtelt) als CMSampleBuffer
    static func tonPuffer(_ s: TonStueck) -> CMSampleBuffer? {
        let frames = s.daten.count / 2
        guard frames > 0 else { return nil }
        var asbd = AudioStreamBasicDescription(mSampleRate: s.rate, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var fd: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fd) == noErr, let fd else { return nil }
        let groesse = frames * 8
        var bb: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: groesse, blockAllocator: kCFAllocatorDefault,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: groesse, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &bb) == noErr, let bb else { return nil }
        let ok = s.daten.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: bb, offsetIntoDestination: 0, dataLength: groesse) }
        guard ok == noErr else { return nil }
        var sb: CMSampleBuffer?
        let pts = CMTime(value: CMTimeValue((s.t * s.rate).rounded()), timescale: CMTimeScale(s.rate.rounded()))
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault, dataBuffer: bb, formatDescription: fd, sampleCount: frames,
                                                                   presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sb) == noErr else { return nil }
        return sb
    }
}

final class Videoaufnahme: @unchecked Sendable {
    static let clipSekunden = 30.0
    private static let ringGrenze = 320 * 1024 * 1024
    /// unter so viel freiem Platz startet keine Aufnahme; während der Aufnahme: darunter wird sauber beendet
    static let platzStart: Int64 = 2 * 1024 * 1024 * 1024
    static let platzHalt: Int64 = 500 * 1024 * 1024

    // An die App (Hauptfaden)
    /// Hinweis im Bild
    var meldung: ((String) -> Void)?
    /// Datei fertig: Datei + Text für den Hinweis mit „Im Finder zeigen“
    var gespeichert: ((URL, String) -> Void)?
    var geaendert: (() -> Void)?
    /// liest neuen Spielton (Tonweg.mitschnittLesen) – wird auf der Aufnahme-Warteschlange aufgerufen
    var tonLesen: ((inout (ring: ObjectIdentifier?, pos: Int)) -> (daten: [Float], rate: Double))?

    private(set) var laeuft = false
    private(set) var startZeit = 0.0
    var sekunden: Int { laeuft ? max(0, Int(CACurrentMediaTime() - startZeit)) : 0 }
    /// letzte 30 s bereithalten (Standard aus – erst in den Einstellungen oder bei der Einrichtung einschalten)
    var clipsAn: Bool = ud.object(forKey: "clipsBereit") as? Bool ?? false {
        didSet { ud.set(clipsAn, forKey: "clipsBereit"); bedarfPruefen() }
    }
    /// wird gerade ein Clip gespeichert? (Hauptfaden) – ein zweiter ⇧R wartet so lange
    private(set) var clipWirdGespeichert = false
    /// gegen doppeltes Umschalten (Tastenwiederholung, doppelt zugestelltes Kürzel): Zeit des letzten R bzw. ⇧R
    private var letztesUmschalten = -10.0, letzterClip = -10.0
    /// noch offene Dateien (Aufnahme im Abschluss, Clips im Schreiben) – beim Beenden wird darauf gewartet
    private let offeneSchreiber = DispatchGroup()
    private let offeneZahl = NSLock()
    private var offen = 0
    var dateienOffen: Bool { offeneZahl.lock(); defer { offeneZahl.unlock() }; return offen > 0 }
    private func offenRein() { offeneZahl.lock(); offen += 1; offeneZahl.unlock(); offeneSchreiber.enter() }
    private func offenRaus() { offeneZahl.lock(); offen -= 1; offeneZahl.unlock(); offeneSchreiber.leave() }

    // vom Bildweg gelesen
    private let sperre = NSLock()
    private var bedarf = false
    private var unterwegs = 0

    // nur auf `schlange`
    private let schlange = DispatchQueue(label: "bypass.aufnahme", qos: .userInitiated)
    private let clipSchlange = DispatchQueue(label: "bypass.clip", qos: .userInitiated)
    private var vt: VTCompressionSession?
    private var vtArt: (w: Int, h: Int, zehn: Bool)?
    private var schluesselErzwingen = false
    private var ring: [KodiertesBild] = []
    private var ringAnfang = 0
    private var ringBytes = 0
    private var tonRing: [TonStueck] = []
    private var tonZeiger: (ring: ObjectIdentifier?, pos: Int) = (nil, 0)
    private var gleichlauf = TonGleichlauf()
    private var tonRate = 48000.0
    /// zuletzt vom Tonweg gemeldete Rate (auch wenn noch kein Ton kam)
    private var tonRateGemeldet = 48000.0
    private var tonZuletzt = 0.0
    private var tonTakt: DispatchSourceTimer?
    private var schreiber: Filmschreiber?
    private var bildZuletzt = 0.0
    private var platzGeprueft = 0.0

    /// nur für den Prüfstand: eigener Ordner statt Ablage.videos (nil = wie eingestellt)
    var zielOrdner: URL?
    private var ordner: URL { zielOrdner ?? Ablage.videos }

    /// `clips`: nur für den Prüfstand (setzt den Wert, ohne die Einstellung zu speichern)
    init(clips: Bool? = nil) {
        if let clips { clipsAn = clips }
        bedarfPruefen()
    }

    private func bedarfPruefen() {
        let n = clipsAn || laeuft
        sperre.lock(); let vorher = bedarf; bedarf = n; sperre.unlock()
        guard n != vorher else { return }
        schlange.async { [self] in
            if n { starteTonTakt() } else {
                tonTakt?.cancel(); tonTakt = nil
                if let s = vt { VTCompressionSessionInvalidate(s); vt = nil; vtArt = nil }
                ring.removeAll(); ringAnfang = 0; ringBytes = 0; tonRing.removeAll()
                gleichlauf.zuruecksetzen()
            }
        }
    }

    // MARK: Bildweg (Video-Warteschlange): nur weiterreichen

    func bild(_ pb: CVPixelBuffer) {
        sperre.lock()
        let los = bedarf && unterwegs < 3
        if los { unterwegs += 1 }
        sperre.unlock()
        guard los else { return }
        let t = CACurrentMediaTime()
        schlange.async { [self] in
            kodiere(pb, t)
            sperre.lock(); unterwegs -= 1; sperre.unlock()
        }
    }

    // MARK: Kodieren (Aufnahme-Warteschlange)

    private func kodiere(_ pb: CVPixelBuffer, _ t: Double) {
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let pf = CVPixelBufferGetPixelFormatType(pb)
        let zehn = [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
                    kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr10].contains(pf)
        if vtArt == nil || vtArt!.w != w || vtArt!.h != h || vtArt!.zehn != zehn {
            if vtArt != nil {
                // Auflösung oder HDR gewechselt: alter Ring passt nicht mehr, laufende Datei auch nicht
                ring.removeAll(); ringAnfang = 0; ringBytes = 0
                if schreiber != nil { beendeSchreiber(grund: "Recording stopped: the picture changed (resolution/HDR)") }
            }
            neuerKodierer(w, h, zehn, pb)
        }
        guard let s = vt else { return }
        bildZuletzt = t
        var eig: CFDictionary?
        if schluesselErzwingen { eig = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary; schluesselErzwingen = false }
        let pts = CMTime(seconds: t, preferredTimescale: 90000)
        VTCompressionSessionEncodeFrame(s, imageBuffer: pb, presentationTimeStamp: pts, duration: .invalid, frameProperties: eig, infoFlagsOut: nil) { [weak self] st, _, sb in
            guard st == noErr, let sb, CMSampleBufferDataIsReady(sb) else { return }
            self?.schlange.async { self?.kodiert(sb, t) }
        }
    }

    private func neuerKodierer(_ w: Int, _ h: Int, _ zehn: Bool, _ pb: CVPixelBuffer) {
        if let s = vt { VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid); VTCompressionSessionInvalidate(s); vt = nil }
        vtArt = (w, h, zehn)
        var s: VTCompressionSession?
        let hw = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: kCFBooleanTrue] as CFDictionary
        var st = VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: kCMVideoCodecType_HEVC, encoderSpecification: hw,
                                            imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        if st != noErr || s == nil {
            st = VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: kCMVideoCodecType_HEVC, encoderSpecification: nil,
                                            imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        }
        guard st == noErr, let s else {
            protokoll("Aufnahme: HEVC-Kodierer startet nicht (\(st))")
            DispatchQueue.main.async { self.meldung?("Can’t record: no HEVC encoder") }
            return
        }
        func setze(_ k: CFString, _ v: CFTypeRef) { VTSessionSetProperty(s, key: k, value: v) }
        setze(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        setze(kVTCompressionPropertyKey_ProfileLevel, zehn ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel)
        setze(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        setze(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 1.0 as CFNumber)
        setze(kVTCompressionPropertyKey_ExpectedFrameRate, 60 as CFNumber)
        // ≈ 15 Mbit/s bei 1080p60, ≈ 60 Mbit/s bei 4K60
        let rate = max(8_000_000, min(80_000_000, Int(Double(w * h) * 60 * 0.12)))
        setze(kVTCompressionPropertyKey_AverageBitRate, rate as CFNumber)
        // Farben: was am Bild hängt, sonst HDR = BT.2020/PQ, SDR = Rec.709
        func anh(_ k: CFString) -> CFTypeRef? { CVBufferCopyAttachment(pb, k, nil) }
        setze(kVTCompressionPropertyKey_ColorPrimaries, anh(kCVImageBufferColorPrimariesKey) ?? (zehn ? kCVImageBufferColorPrimaries_ITU_R_2020 : kCVImageBufferColorPrimaries_ITU_R_709_2))
        setze(kVTCompressionPropertyKey_TransferFunction, anh(kCVImageBufferTransferFunctionKey) ?? (zehn ? kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ : kCVImageBufferTransferFunction_ITU_R_709_2))
        setze(kVTCompressionPropertyKey_YCbCrMatrix, anh(kCVImageBufferYCbCrMatrixKey) ?? (zehn ? kCVImageBufferYCbCrMatrix_ITU_R_2020 : kCVImageBufferYCbCrMatrix_ITU_R_709_2))
        VTCompressionSessionPrepareToEncodeFrames(s)
        vt = s
        protokoll("Aufnahme: HEVC \(zehn ? "Main10" : "Main") \(w)×\(h), \(rate / 1_000_000) Mbit/s")
    }

    private func kodiert(_ sb: CMSampleBuffer, _ t: Double) {
        var schluessel = true
        if let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false), CFArrayGetCount(a) > 0 {
            let d = unsafeBitCast(CFArrayGetValueAtIndex(a, 0), to: CFDictionary.self) as NSDictionary
            schluessel = !((d[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
        }
        let b = KodiertesBild(sb: sb, t: t, schluessel: schluessel, bytes: CMSampleBufferGetTotalSampleSize(sb))
        if clipsAn {
            ring.append(b); ringBytes += b.bytes
            // vorne kürzen: älter als 30 s (+ Reserve bis zum Schlüsselbild) oder zu groß
            while ring.count - ringAnfang > 1 && (t - ring[ringAnfang].t > Videoaufnahme.clipSekunden + 1.5 || ringBytes > Videoaufnahme.ringGrenze) {
                ringBytes -= ring[ringAnfang].bytes; ringAnfang += 1
            }
            while ringAnfang < ring.count - 1 && !ring[ringAnfang].schluessel { ringBytes -= ring[ringAnfang].bytes; ringAnfang += 1 }
            if ringAnfang > 600 { ring.removeFirst(ringAnfang); ringAnfang = 0 }
        }
        schreiber?.video(b)
        // freien Platz alle 10 s prüfen: knapp → sauber beenden, solange die Datei noch abgeschlossen werden kann
        if let s = schreiber, t - platzGeprueft > 10 {
            platzGeprueft = t
            if let frei = Ablage.freierPlatz(s.url.deletingLastPathComponent()), frei < Videoaufnahme.platzHalt {
                protokoll("Aufnahme: nur noch \(Ablage.groesseText(frei)) frei – beende sauber")
                beendeSchreiber(grund: "Recording stopped: disk almost full (\(Ablage.groesseText(frei)) left)")
            }
        }
    }

    // MARK: Ton (alle 20 ms aus dem Ring des Tonwegs)

    private func starteTonTakt() {
        guard tonTakt == nil else { return }
        let z = DispatchSource.makeTimerSource(queue: schlange)
        z.schedule(deadline: .now() + 0.02, repeating: 0.02, leeway: .milliseconds(5))
        z.setEventHandler { [weak self] in self?.tonHolen() }
        z.resume(); tonTakt = z
        tonHolen()    // Lesezeiger sofort setzen (der erste Aufruf liefert absichtlich nichts) und die Rate holen
    }

    private func tonHolen() {
        guard let lies = tonLesen else { return }
        let (daten, rate) = lies(&tonZeiger)
        let jetzt = CACurrentMediaTime()
        if rate > 0 { tonRateGemeldet = rate }
        guard !daten.isEmpty, rate > 0 else { if jetzt - tonZuletzt > 0.5 { gleichlauf.zuruecksetzen() }; return }
        tonZuletzt = jetzt
        let n = Double(daten.count / 2) / rate
        // Zeitachse lückenlos, Uhrabweichung der Karte fein ausgeregelt (siehe TonGleichlauf)
        guard let s = gleichlauf.stueck(daten, rate: rate, beginn: jetzt - n) else { return }
        tonRate = rate
        if clipsAn {
            tonRing.append(s)
            let grenze = jetzt - Videoaufnahme.clipSekunden - 2
            if let i = tonRing.firstIndex(where: { $0.t + $0.dauer >= grenze }), i > 0 { tonRing.removeFirst(i) }
        }
        schreiber?.ton(s)
    }

    // MARK: Aufnahme (R)

    /// true, wenn dieses Umschalten nur eine Wiederholung derselben Taste ist (gehaltenes R, doppelt zugestellt)
    private static func istWiederholung(_ letzt: inout Double) -> Bool {
        if let e = NSApp?.currentEvent, e.type == .keyDown, e.isARepeat { return true }
        let jetzt = CACurrentMediaTime()
        defer { letzt = jetzt }
        return jetzt - letzt < 0.35
    }

    func umschalten(bildDa: Bool) {
        guard !Videoaufnahme.istWiederholung(&letztesUmschalten) else { return }
        if laeuft { stoppe(); return }
        guard bildDa else { meldung?("No picture – nothing to record"); return }
        let ordner = self.ordner
        do { try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true) }
        catch { meldung?("Can’t record: folder \(Ablage.kurz(ordner)) isn’t writable"); return }
        if let frei = Ablage.freierPlatz(ordner), frei < Videoaufnahme.platzStart {
            protokoll("Aufnahme: nicht gestartet – nur \(Ablage.groesseText(frei)) frei in \(ordner.path)")
            meldung?("Can’t record: only \(Ablage.groesseText(frei)) free on this disk")
            return
        }
        let url = Ablage.eindeutig(ordner, "Recording ", "mov")
        laeuft = true; startZeit = CACurrentMediaTime()
        bedarfPruefen()
        schlange.async { [self] in
            // Tonspur immer anlegen: ob Ton da ist, entscheidet sich erst nach dem ersten Bild (Rate dann vom Tonweg)
            guard let s = Filmschreiber(url: url, mitTon: true, tonRate: { [unowned self] in self.tonRateGemeldet }, live: true) else {
                DispatchQueue.main.async { self.laeuft = false; self.bedarfPruefen(); self.geaendert?(); self.meldung?("Recording failed") }
                return
            }
            s.beiFehler = { [weak self, weak s] err in
                guard let self, let s else { return }
                protokoll("Aufnahme: Schreibfehler – \(err?.localizedDescription ?? "?")")
                self.schlange.async { self.beendeSchreiber(grund: "Recording stopped: write error (disk full?)", nur: s) }
            }
            schreiber = s; schluesselErzwingen = true; platzGeprueft = CACurrentMediaTime()
            protokoll("Aufnahme startet: \(url.path)")
        }
        meldung?("Recording – press R to stop")
        geaendert?()
    }

    func stoppe() {
        guard laeuft else { return }
        laeuft = false
        schlange.async { [self] in
            // noch im Kodierer steckende Bilder mitnehmen, dann abschließen
            if let s = vt, schreiber != nil { VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid) }
            schlange.async { [self] in beendeSchreiber(grund: nil) }
        }
        bedarfPruefen(); geaendert?()
    }

    /// beim Beenden von Bypass: laufende Aufnahme UND noch schreibende Clips sauber abschließen (höchstens `frist` s).
    /// Wartet auch, wenn die Aufnahme schon mit R gestoppt wurde und finishWriting noch läuft.
    func stoppeUndWarte(frist: Double = 5) {
        let ende = DispatchTime.now() + frist
        // `laeuft` gehört dem Hauptfaden (beiBeendenAbschliessen setzt es vorher dort)
        if Thread.isMainThread, laeuft { laeuft = false }
        let s0 = DispatchSemaphore(value: 0)
        schlange.async { [self] in
            if let s = vt, schreiber != nil { VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid) }
            // die eben noch kodierten Bilder (kodiert(…) steht jetzt in der Schlange) erst anhängen, dann abschließen
            schlange.async { [self] in beendeSchreiber(grund: nil); s0.signal() }
        }
        if s0.wait(timeout: ende) == .timedOut { protokoll("Aufnahme: Beenden wartete \(frist) s auf die Aufnahme-Warteschlange – gebe auf") }
        if offeneSchreiber.wait(timeout: ende) == .timedOut { protokoll("Aufnahme: Datei beim Beenden nicht rechtzeitig abgeschlossen (\(frist) s) – sie ist bis zum letzten Fragment abspielbar") }
    }

    /// für applicationShouldTerminate (.terminateLater): ruft `fertig` auf dem Hauptfaden, sobald alle Dateien
    /// abgeschlossen sind (spätestens nach `frist` s)
    func beiBeendenAbschliessen(frist: Double = 5, _ fertig: @escaping () -> Void) {
        if laeuft { laeuft = false }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            stoppeUndWarte(frist: frist)
            DispatchQueue.main.async(execute: fertig)
        }
    }

    /// auf `schlange`; `nur` = nur beenden, wenn genau dieser Schreiber noch läuft (Fehler-Rückruf)
    private func beendeSchreiber(grund: String?, nur: Filmschreiber? = nil) {
        guard let s = schreiber, nur == nil || nur === s else { return }
        schreiber = nil
        offenRein()
        s.fertig { erg in
            switch erg {
            case .gespeichert: protokoll("Aufnahme gespeichert: \(s.url.path) (\(s.bilder) Bilder, \(s.tonStuecke) Tonstücke)")
            case .leer: protokoll("Aufnahme ohne Bilder verworfen")
            case .fehler(let g, let teil): protokoll("Aufnahme mit Schreibfehler beendet (\(g)) – " + (teil ? "bis zum Fehler gespeichert" : "Datei gelöscht"))
            }
            self.offenRaus()
            DispatchQueue.main.async {
                if self.laeuft { self.laeuft = false; self.bedarfPruefen(); self.geaendert?() }
                switch erg {
                case .gespeichert: self.gespeichert?(s.url, grund ?? "Recording saved")
                case .leer: self.meldung?(grund ?? "Recording: no frames – nothing saved")
                case .fehler(_, let teil):
                    if teil { self.gespeichert?(s.url, "Recording stopped: write error (disk full?) – saved up to the error") }
                    else { self.meldung?("Recording failed: write error (disk full?) – nothing saved") }
                }
            }
        }
    }

    // MARK: Clip (⇧R)

    func clipSichern() {
        guard !Videoaufnahme.istWiederholung(&letzterClip) else { return }
        guard clipsAn else { meldung?("Clips are off – turn them on in Settings › Display"); return }
        guard !clipWirdGespeichert else { meldung?("Still saving the last clip …"); return }
        clipWirdGespeichert = true
        offenRein()
        let fertigMain = { DispatchQueue.main.async { self.clipWirdGespeichert = false } }
        schlange.async { [self] in
            let bilder = Array(ring[ringAnfang...])
            guard let letzt = bilder.last else { offenRaus(); fertigMain(); DispatchQueue.main.async { self.meldung?("No picture for a clip yet") }; return }
            let ab = letzt.t - Videoaufnahme.clipSekunden
            guard let i = bilder.firstIndex(where: { $0.schluessel && $0.t >= ab - 0.6 }) ?? bilder.firstIndex(where: { $0.schluessel }) else { offenRaus(); fertigMain(); return }
            let teil = Array(bilder[i...])
            let ton = tonRing.filter { $0.t + $0.dauer >= teil[0].t }
            let mitTon = !ton.isEmpty, rate = ton.first?.rate ?? tonRate
            let ordner = self.ordner
            let sek = Int((letzt.t - teil[0].t).rounded())
            clipSchlange.async {
                do { try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true) }
                catch { self.offenRaus(); fertigMain(); DispatchQueue.main.async { self.meldung?("Can’t save clip: folder \(Ablage.kurz(ordner)) isn’t writable") }; return }
                let url = Ablage.eindeutig(ordner, "Clip ", "mov")
                guard let s = Filmschreiber(url: url, mitTon: mitTon, tonRate: { rate }, live: false) else {
                    self.offenRaus(); fertigMain(); DispatchQueue.main.async { self.meldung?("Clip failed") }; return
                }
                // nach Zeit verschränkt schreiben (immer die Spur, die der Schreiber gerade annimmt)
                s.schreibeVerschraenkt(teil, ton)
                s.fertig { erg in
                    let ok: Bool
                    switch erg {
                    case .gespeichert: ok = true; protokoll("Clip gespeichert: \(url.path) (\(sek) s)")
                    case .leer: ok = false; protokoll("Clip ohne Bilder verworfen")
                    case .fehler(let g, _): ok = false; protokoll("Clip konnte nicht gespeichert werden: \(g)")
                    }
                    self.offenRaus(); fertigMain()
                    DispatchQueue.main.async {
                        if ok { self.gespeichert?(url, "Clip saved · last \(sek) s") }
                        else if case .fehler = erg { self.meldung?("Clip failed: write error (disk full?)") }
                        else { self.meldung?("Clip failed") }
                    }
                }
            }
        }
        meldung?("Saving clip …")
    }
}

// MARK: - Anzeige: Aufnahme läuft (Raster: flaches Quadrat-Schild oben links, roter Punkt nur klein, Zeit in Mono)

final class AufnahmeAnzeige: Flipped {
    var sekunden = 0 { didSet { if sekunden != oldValue { needsDisplay = true } } }
    override init(frame: NSRect) { super.init(frame: frame); setAccessibilityLabel("Recording") }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func draw(_ r: NSRect) {
        Raster.flaeche(bounds, Raster.panel.withAlphaComponent(0.94))
        Stil.err.setFill(); NSRect(x: 10, y: (bounds.midY - 3).rounded(), width: 6, height: 6).fill()
        Raster.beschrift("Rec", x: 24, mitteY: bounds.midY, groesse: 9)
        let t = String(format: "%d:%02d", sekunden / 60, sekunden % 60)
        Zeichnen.text(t, NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), Raster.text, x: bounds.maxX - 10, mitteY: bounds.midY, ausrichtung: 1)
    }
}

// MARK: - Hinweis mit „Im Finder zeigen“ (Bildschirmfoto, Aufnahme, Clip) – Raster: Zeile mit Punkt + Knopf, darunter Ort in Mono

final class AblageHinweis: Flipped {
    private let titel: String, unter: String
    let knopf = RasterKnopf("Show in Finder", .neben)
    init(titel: String, unter: String, url: URL) {
        self.titel = titel; self.unter = unter
        let tw = max(Zeichnen.groesse(titel, Raster.schrift(13)).width, Raster.beschriftBreite(unter) - 102)
        let kw = ceil(Zeichnen.groesse("Show in Finder", Raster.schrift(13)).width + 32)
        super.init(frame: NSRect(x: 0, y: 0, width: max(360, ceil(14 + 6 + 10 + min(tw, 420) + 16 + kw + 12)), height: 81))
        knopf.translatesAutoresizingMaskIntoConstraints = true
        knopf.frame = NSRect(x: bounds.width - 12 - kw, y: 12, width: kw, height: 28)
        knopf.klick = { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        addSubview(knopf)
        setAccessibilityRole(.group); setAccessibilityLabel(titel)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) {
        Raster.flaeche(bounds, Raster.panel.withAlphaComponent(0.97))
        Raster.text.setFill(); NSRect(x: 14, y: 23, width: 6, height: 6).fill()
        Raster.zeile(titel, Raster.schrift(13), Raster.text, x: 30, mitteY: 26, breite: knopf.frame.minX - 12 - 30)
        Raster.rand.setFill(); NSRect(x: 0, y: 52, width: bounds.width, height: 1).fill()
        NSGraphicsContext.saveGraphicsState(); NSBezierPath(rect: NSRect(x: 14, y: 53, width: bounds.width - 28, height: 27)).addClip()
        Raster.beschrift(unter, x: 14, mitteY: 67)
        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - Anbindung an Menü und Einstellungen (Standardwerte für die Vorschau)

extension OverlayDaten {
    var aufnahmeLaeuft: Bool { false }
    var aufnahmeSekunden: Int { 0 }
    var clipsBereit: Bool { get { true } set {} }
    func aufnahmeUmschalten() {}
    func clipSichern() {}
    func ablageZeigen() {}
    var mikrofonMoeglich: Bool { false }
    var mikrofon: Bool { get { false } set {} }
    func ordnerWaehlen(_ schluessel: String) {}
}

// MARK: - App: Aufnahme, Clips, Bildschirmfoto-Hinweis, Mikrofon, Vollbild-Bildschirm

/// gewählter Bildschirm fürs Vollbild (ud „vollbildBildschirm“ = feste Kennung des Bildschirms (UUID); leer = wo das Fenster gerade ist).
/// Kennung statt Name: zwei gleiche Monitore heißen gleich, die UUID bleibt auch nach Neustart und Umstecken dieselbe.
enum Vollbildschirm {
    static var gespeichert: String { ud.string(forKey: "vollbildBildschirm") ?? "" }
    static func kennung(_ s: NSScreen) -> String {
        guard let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let u = CGDisplayCreateUUIDFromDisplayID(n.uint32Value)?.takeRetainedValue(),
              let t = CFUUIDCreateString(nil, u) as String? else { return s.localizedName }
        return t
    }
    /// alle Bildschirme mit Anzeigenamen (gleiche Namen bekommen eine Nummer)
    static var liste: [(kennung: String, name: String)] {
        let s = NSScreen.screens
        let namen = s.map(\.localizedName)
        var zaehler: [String: Int] = [:]
        return s.map { b in
            let n = b.localizedName
            guard namen.filter({ $0 == n }).count > 1 else { return (kennung(b), n) }
            zaehler[n, default: 0] += 1
            return (kennung(b), "\(n) \(zaehler[n]!)")
        }
    }
    static var gewaehlt: NSScreen? {
        let k = gespeichert
        guard !k.isEmpty else { return nil }
        // ältere Einstellung hat den Namen gespeichert
        return NSScreen.screens.first { kennung($0) == k } ?? NSScreen.screens.first { $0.localizedName == k }
    }
}

private enum AppAblage {
    static var anzeige: AufnahmeAnzeige?
    static var takt: Timer?
    static var hinweis: AblageHinweis?
    static var hinweisNr = 0
}

extension App {
    /// einmal beim Start (nach dem Fenster)
    func aufnahmeEinrichten() {
        let v = aufnahme.video, a = aufnahme
        v.tonLesen = { z in a.tonMitschnitt(&z) }
        v.meldung = { [weak self] t in self?.hinweis(t) }
        v.gespeichert = { [weak self] url, t in self?.zeigeAblage(url, titel: t, unter: Ablage.kurz(url.deletingLastPathComponent())) }
        v.geaendert = { [weak self] in self?.aufnahmeAnzeigeAbgleichen() }
    }

    @objc func aufnahmeUmschalten() {
        aufnahme.video.umschalten(bildDa: startwahl == nil && aufnahme.sekundenOhneBild < 1.5)
    }
    @objc func clipSichern() { aufnahme.video.clipSichern() }
    @objc func ablageZeigen() {
        let o = Ablage.videos
        try? FileManager.default.createDirectory(at: o, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([o])
    }

    /// rote Pille mit Laufzeit oben links, solange aufgenommen wird
    func aufnahmeAnzeigeAbgleichen() {
        let v = aufnahme.video
        if v.laeuft {
            if AppAblage.anzeige == nil {
                let a = AufnahmeAnzeige(frame: NSRect(x: 0, y: 0, width: 96, height: 26))
                buehne.addSubview(a, positioned: .above, relativeTo: nil)
                AppAblage.anzeige = a
                let oben: CGFloat = fenster.styleMask.contains(.fullScreen) ? 12 : 34   // im Fenster unter den Fensterknöpfen
                a.frame.origin = NSPoint(x: 16, y: buehne.bounds.height - oben - a.frame.height)
                Bewegung.toastRein(a, dy: 10)
                AppAblage.takt = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.aufnahmeAnzeigeAbgleichen() }
            }
            if let a = AppAblage.anzeige {
                a.sekunden = v.sekunden
                let oben: CGFloat = fenster.styleMask.contains(.fullScreen) ? 12 : 34   // im Fenster unter den Fensterknöpfen
                a.frame.origin = NSPoint(x: 16, y: buehne.bounds.height - oben - a.frame.height)
                if a.superview !== buehne || buehne.subviews.last !== a { buehne.addSubview(a, positioned: .above, relativeTo: nil) }
            }
        } else {
            AppAblage.takt?.invalidate(); AppAblage.takt = nil
            if let a = AppAblage.anzeige { AppAblage.anzeige = nil; Bewegung.toastRaus(a, dy: 10) { a.removeFromSuperview() } }
        }
        if overlay.menueOffen { overlay.menueAbgleichen() }
    }

    /// Hinweis unten mittig mit „Im Finder zeigen“ (5 s)
    func zeigeAblage(_ url: URL, titel: String, unter: String) {
        if let alt = AppAblage.hinweis { Bewegung.toastRaus(alt) { alt.removeFromSuperview() } }
        let h = AblageHinweis(titel: titel, unter: unter, url: url)
        h.frame.origin = NSPoint(x: ((buehne.bounds.width - h.frame.width) / 2).rounded(), y: 48)
        h.autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
        buehne.addSubview(h, positioned: .above, relativeTo: nil)
        AppAblage.hinweis = h; AppAblage.hinweisNr += 1
        Bewegung.toastRein(h)
        let nr = AppAblage.hinweisNr
        protokoll("Hinweis: \(titel) – \(url.path)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            guard AppAblage.hinweisNr == nr else { return }
            if let h = AppAblage.hinweis { AppAblage.hinweis = nil; Bewegung.toastRaus(h) { h.removeFromSuperview() } }
        }
    }

    // Mikrofon (Remote Play)
    var mikrofonAn: Bool { fern?.mikrofonAn ?? xbox?.mikrofonAn ?? false }
    func setzeMikrofon(_ an: Bool) {
        let fertig: (String?) -> Void = { [weak self] t in
            guard let self else { return }
            self.hinweis(t ?? (an ? "Microphone on – the console can hear you" : "Microphone off"))
            if self.overlay.menueOffen { self.overlay.menueAbgleichen() }
            self.overlay.daten.geaendert()
        }
        if let f = fern { f.setzeMikrofon(an, fertig: fertig) }
        else if let x = xbox { x.setzeMikrofon(an, fertig: fertig) }
        else if an { fertig("The microphone only works with Remote Play") }
    }
    func mikrofonAus() {
        if fern?.mikrofonAn == true { fern?.setzeMikrofon(false) { _ in } }
        if xbox?.mikrofonAn == true { xbox?.setzeMikrofon(false) { _ in } }
    }

    /// Vollbild an/aus – auf dem in „Anzeige“ gewählten Bildschirm
    func schalteVollbild() {
        guard let f = fenster else { return }
        protokoll("Vollbild: umschalten (F, Doppelklick oder Knopf) – jetzt \(f.styleMask.contains(.fullScreen) ? "Vollbild → Fenster" : "Fenster → Vollbild")"
                  + (f.occlusionState.contains(.visible) ? "" : ", Fenster gerade verdeckt") + (NSApp.isActive ? "" : ", Bypass nicht vorne"))
        if !f.styleMask.contains(.fullScreen), let ziel = Vollbildschirm.gewaehlt, f.screen != ziel {
            let v = ziel.visibleFrame
            var r = f.frame
            r.size = NSSize(width: min(r.width, v.width), height: min(r.height, v.height))
            r.origin = NSPoint(x: (v.midX - r.width / 2).rounded(), y: (v.midY - r.height / 2).rounded())
            f.setFrame(r, display: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { if !f.styleMask.contains(.fullScreen) { f.toggleFullScreen(nil) } }
            return
        }
        f.toggleFullScreen(nil)
    }

    /// Ordner für Bildschirmfotos/Aufnahmen wählen (Anzeige)
    func waehleOrdner(_ schluessel: String) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.allowsMultipleSelection = false
        p.prompt = "Choose"
        p.message = schluessel == "fotoOrdner" ? "Where should screenshots go?" : "Where should recordings and clips go?"
        p.directoryURL = schluessel == "fotoOrdner" ? Ablage.fotos : Ablage.videos
        let fertig: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            guard r == .OK, let u = p.url, let self else { return }
            ud.set(u.path, forKey: schluessel)
            self.hinweis((schluessel == "fotoOrdner" ? "Screenshots" : "Recordings") + " now go to \(Ablage.kurz(u))")
            if self.overlay.feldOffen { self.overlay.einstellungsFenster.baue() }
        }
        if let f = fenster, f.isVisible { p.beginSheetModal(for: f, completionHandler: fertig) } else { fertig(p.runModal()) }
    }
}

extension OverlayAnbindung {
    var aufnahmeLaeuft: Bool { app.aufnahme.video.laeuft }
    var aufnahmeSekunden: Int { app.aufnahme.video.sekunden }
    var clipsBereit: Bool { get { app.aufnahme.video.clipsAn } set { app.aufnahme.video.clipsAn = newValue } }
    func aufnahmeUmschalten() { app.aufnahmeUmschalten() }
    func clipSichern() { app.clipSichern() }
    func ablageZeigen() { app.ablageZeigen() }
    var mikrofonMoeglich: Bool { app.fern?.verbunden == true || app.xbox?.verbunden == true }
    var mikrofon: Bool { get { app.mikrofonAn } set { app.setzeMikrofon(newValue) } }
    func ordnerWaehlen(_ schluessel: String) { app.waehleOrdner(schluessel) }
}

// MARK: - Selbsttest `Bypass --ton-aufnahme-test <Ordner>` – echte HEVC-Aufnahme ohne Karte und ohne Oberfläche,
// alles nur im angegebenen Ordner (nie ~/Movies, keine Einstellung wird geschrieben)

/// Testbild-Quelle: 640×360 BGRA, je Bild etwas anders
private func aufnahmeTestBild(_ nr: Int) -> CVPixelBuffer? {
    var pb: CVPixelBuffer?
    let att = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
    guard CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA, att, &pb) == kCVReturnSuccess, let pb else { return nil }
    CVPixelBufferLockBaseAddress(pb, [])
    if let p = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) {
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        for y in 0..<360 { for x in 0..<640 { let o = y * bpr + x * 4; p[o] = UInt8((x + nr * 4) & 255); p[o + 1] = UInt8((y + nr) & 255); p[o + 2] = UInt8(nr * 3 & 255); p[o + 3] = 255 } }
    }
    CVPixelBufferUnlockBaseAddress(pb, [])
    return pb
}

/// Videoaufnahme mit Testbildern (60 Hz) und Testton (Sinus 440 Hz, 48 kHz) füttern – `sekunden` lang
private func aufnahmeTestFuettern(_ v: Videoaufnahme, sekunden: Double, ton: Bool = true) {
    let start = CACurrentMediaTime()
    var nr = 0
    while CACurrentMediaTime() - start < sekunden {
        if let pb = aufnahmeTestBild(nr) { v.bild(pb) }
        nr += 1
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.0 / 60))
    }
}

/// Tonquelle wie Tonweg.mitschnittLesen: erster Aufruf setzt nur den Zeiger, danach alles seit dem letzten Aufruf
private func aufnahmeTestTon() -> (inout (ring: ObjectIdentifier?, pos: Int)) -> (daten: [Float], rate: Double) {
    final class Kennung {}
    let k = Kennung(), t0 = CACurrentMediaTime()
    return { z in
        let w = Int((CACurrentMediaTime() - t0) * 48000)
        if z.ring != ObjectIdentifier(k) { z = (ObjectIdentifier(k), w); return ([], 48000) }
        guard w > z.pos else { return ([], 48000) }
        var d = [Float](repeating: 0, count: (w - z.pos) * 2)
        for i in 0..<(w - z.pos) { let s = Float(sin(2 * Double.pi * 440 * Double(z.pos + i) / 48000)) * 0.3; d[i * 2] = s; d[i * 2 + 1] = s }
        z.pos = w
        return (d, 48000)
    }
}

/// Spuren einer Datei: (Video-Dauer, Ton-Dauer) in s, nil = nicht lesbar
private func aufnahmeTestSpuren(_ u: URL) -> (video: Double, ton: Double)? {
    let fertig = DispatchSemaphore(value: 0)
    var erg: (Double, Double)?
    Task.detached {
        let a = AVURLAsset(url: u)
        if let v = try? await a.loadTracks(withMediaType: .video).first, let vr = try? await v.load(.timeRange) {
            var td = 0.0
            if let t = try? await a.loadTracks(withMediaType: .audio).first, let tr = try? await t.load(.timeRange) { td = tr.duration.seconds }
            erg = (vr.duration.seconds, td)
        }
        fertig.signal()
    }
    while fertig.wait(timeout: .now() + 0.01) == .timedOut { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    return erg.map { (video: $0.0, ton: $0.1) }
}

func tonAufnahmeSelbsttest(ordner: URL) -> Bool {
    setvbuf(stdout, nil, _IOLBF, 0)
    var ok = true
    func pruefe(_ b: Bool, _ t: String) { print((b ? "OK    " : "FEHLER ") + t); if !b { ok = false } }
    let fm = FileManager.default
    try? fm.createDirectory(at: ordner, withIntermediateDirectories: true)
    func dateien(_ art: String) -> [URL] {
        ((try? fm.contentsOfDirectory(at: ordner, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix("Bypass \(art)") }.sorted { $0.path < $1.path }
    }

    // Kind-Prozess für den Absturz-Test: nimmt auf, bis er hart beendet wird
    if CommandLine.arguments.contains("--aufnahme-kind") {
        let v = Videoaufnahme(clips: false); v.zielOrdner = ordner; v.tonLesen = aufnahmeTestTon()
        v.umschalten(bildDa: true)
        aufnahmeTestFuettern(v, sekunden: 60)
        return true
    }

    // 1) Clips aus (Standard): Aufnahme R hat trotzdem eine Tonspur; Stoppen + sofort Beenden wartet auf finishWriting
    do {
        let v = Videoaufnahme(clips: false); v.zielOrdner = ordner; v.tonLesen = aufnahmeTestTon()
        var gespeichert: URL?, meldungen: [String] = []
        v.gespeichert = { u, _ in gespeichert = u }; v.meldung = { meldungen.append($0) }
        v.umschalten(bildDa: true)
        v.umschalten(bildDa: true)        // gleich danach noch einmal (doppelt zugestellt) → darf nicht stoppen
        pruefe(v.laeuft, "Doppeltes R binnen 0,35 s schaltet nicht gleich wieder aus")
        aufnahmeTestFuettern(v, sekunden: 3)
        v.stoppe()
        v.stoppeUndWarte()                // wie beim Beenden direkt nach dem Stopp
        let d = dateien("Recording")
        let u = d.last
        let sp = u.flatMap(aufnahmeTestSpuren)
        pruefe(sp != nil && sp!.video > 2.5, "Aufnahme fertig abgeschlossen trotz Beenden direkt nach dem Stopp: Video \(String(format: "%.2f", sp?.video ?? 0)) s")
        pruefe(sp != nil && sp!.ton > 2.4 && abs(sp!.ton - sp!.video) < 0.25, "Clips aus: Tonspur vorhanden, \(String(format: "%.2f", sp?.ton ?? 0)) s Ton zu \(String(format: "%.2f", sp?.video ?? 0)) s Bild")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        pruefe(gespeichert != nil, "Meldung „Recording saved“ kam (\(meldungen.joined(separator: " | ")))")
    }

    // 2) Absturz/kill während der Aufnahme: Datei bleibt bis zum letzten Fragment abspielbar
    do {
        let vorher = Set(dateien("Recording"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        p.arguments = ["--ton-aufnahme-test", ordner.path, "--aufnahme-kind"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            Thread.sleep(forTimeInterval: 7.5)
            kill(p.processIdentifier, SIGKILL)
            p.waitUntilExit()
            let neu = Set(dateien("Recording")).subtracting(vorher).first
            let sp = neu.flatMap(aufnahmeTestSpuren)
            pruefe(sp != nil && sp!.video >= 4, "kill -9 nach ~7 s Aufnahme: Datei abspielbar, \(String(format: "%.1f", sp?.video ?? 0)) s Video, \(String(format: "%.1f", sp?.ton ?? 0)) s Ton gerettet (Fragmente alle 5 s, erstes nach 1 s)")
        } catch { pruefe(false, "Kind-Prozess startet nicht: \(error)") }
    }

    // 3) Clips: zwei ⇧R in derselben Sekunde → zwei Dateien mit eigenen Namen, keine wird gelöscht; Wiederholung geschluckt
    do {
        let v = Videoaufnahme(clips: true); v.zielOrdner = ordner; v.tonLesen = aufnahmeTestTon()
        var gespeichert: [URL] = [], meldungen: [String] = []
        v.gespeichert = { u, _ in gespeichert.append(u) }; v.meldung = { meldungen.append($0) }
        aufnahmeTestFuettern(v, sekunden: 2.5)
        v.clipSichern(); v.clipSichern()          // gehaltenes ⇧R: zweiter Aufruf sofort → geschluckt
        aufnahmeTestFuettern(v, sekunden: 0.4)
        v.clipSichern()                           // dritter Druck, solange der erste noch schreibt → „Still saving …“ (oder schon frei)
        var warte = 0
        while v.clipWirdGespeichert && warte < 500 { aufnahmeTestFuettern(v, sekunden: 0.02); warte += 1 }
        let zweiterNoetig = dateien("Clip").count < 2
        if zweiterNoetig { v.clipSichern() }      // nach dem Speichern gleich der nächste (meist dieselbe Sekunde im Namen)
        aufnahmeTestFuettern(v, sekunden: 0.2)
        v.stoppeUndWarte()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        let clips = dateien("Clip")
        let lesbar = clips.compactMap(aufnahmeTestSpuren)
        pruefe(clips.count == 2 && Set(clips.map(\.lastPathComponent)).count == 2 && lesbar.count == 2 && lesbar.allSatisfy { $0.video > 1.5 && $0.ton > 1.4 },
               "Clips: \(clips.count) Dateien (" + clips.map(\.lastPathComponent).joined(separator: ", ") + "), alle mit Bild und Ton lesbar; Meldungen: " + meldungen.joined(separator: " | "))
    }
    print(ok ? "ERGEBNIS: ALLE AUFNAHME-PRÜFUNGEN BESTANDEN" : "ERGEBNIS: FEHLER")
    return ok
}

// MARK: - Selbsttest `Bypass --orientierung-test <Ordner>` (1.12.): oben bleibt oben
// Anlass: OBS-Aufnahmen vom 1.12. standen kopfüber (Quelle „Syphon Client“ – Bypass teilte Metal-Zeilen, Syphon/OBS erwarten
// OpenGL-Zeilen). Ein unsymmetrisches Testbild (oben links ROT, oben rechts GRÜN, unten DUNKEL) läuft durch
//   (1) eigene Aufnahme (R) und Clip (⇧R): Datei schreiben, dekodieren, Ecken prüfen – SDR (NV12, HEVC Main) und HDR (P010 PQ, Main10).
//       Frame Gen berührt diesen Weg nicht (aufgenommen wird das Kartenbild vor der Anzeige) – geprüft wird es trotzdem zweimal.
//   (2) Syphon an OBS: der echte Code (syphonKopie + syphonVeroeffentlichen) mit OBS' Syphon.framework, ohne und mit Frame Gen
//       (Built-in-Zwischenbild aus zwei Testbildern), SDR- und HDR-Werte. Geprüft: Zeile 0 der geteilten Surface = UNTEN
//       (OpenGL-Konvention) und so, wie OBS' Syphon Client sie zeichnet (gespiegelt), steht das Bild aufrecht.
//   (3) Bildschirmfoto (liesTextur) aus dem RGB-Bild.
// Alles nur im angegebenen Ordner; keine Einstellung wird geschrieben, keine Oberfläche, keine Karte.

/// Testbild als Kartenpuffer: NV12 (SDR, 8 Bit begrenzt) oder P010 (HDR, PQ/BT.2020) – oben links rot, oben rechts grün, unten dunkel
private func orientierungsBild(_ w: Int, _ h: Int, hdr: Bool) -> CVPixelBuffer? {
    var pb: CVPixelBuffer?
    let fmt = hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    guard CVPixelBufferCreate(nil, w, h, fmt, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb) == kCVReturnSuccess, let pb else { return nil }
    // Y/Cb/Cr (8-Bit-Skala, begrenzt): rot (BT.709) 63/102/240, grün 173/42/26, dunkel 20/128/128, Mitte grau 110/128/128
    func ycc(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        if y < h / 3 { return x < w / 2 ? (63, 102, 240) : (173, 42, 26) }
        if y >= 2 * h / 3 { return (20, 128, 128) }
        return (110, 128, 128)
    }
    CVPixelBufferLockBaseAddress(pb, [])
    let yb = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!, ys = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
    let cb = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!, cs = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
    for y in 0..<h { for x in 0..<w {
        let v = ycc(x, y).0
        if hdr { yb.advanced(by: y * ys).assumingMemoryBound(to: UInt16.self)[x] = UInt16(v * 4) << 6 }
        else { yb.advanced(by: y * ys).assumingMemoryBound(to: UInt8.self)[x] = UInt8(v) }
    } }
    for y in 0..<(h / 2) { for x in 0..<(w / 2) {
        let (_, u, v) = ycc(2 * x, 2 * y)
        if hdr { let z = cb.advanced(by: y * cs).assumingMemoryBound(to: UInt16.self); z[2 * x] = UInt16(u * 4) << 6; z[2 * x + 1] = UInt16(v * 4) << 6 }
        else { let z = cb.advanced(by: y * cs).assumingMemoryBound(to: UInt8.self); z[2 * x] = UInt8(u); z[2 * x + 1] = UInt8(v) }
    } }
    CVPixelBufferUnlockBaseAddress(pb, [])
    let farben: [(CFString, CFString)] = hdr
        ? [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020), (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ), (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020)]
        : [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2), (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2), (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)]
    for (k, v) in farben { CVBufferSetAttachment(pb, k, v, .shouldPropagate) }
    return pb
}

/// Ecken eines Bilds (RGB 0–255 je Probe): oben links, oben rechts, unten Mitte
private struct Ecken { var ol: (Int, Int, Int); var or: (Int, Int, Int); var u: (Int, Int, Int)
    /// oben links rot, oben rechts grün, unten dunkel
    var aufrecht: Bool { ol.0 > ol.1 + 40 && or.1 > or.0 + 40 && u.0 + u.1 + u.2 < (ol.0 + or.1) / 2 }
    /// kopfüber (vertikal gespiegelt): unten links rot …
    var text: String { "oben links \(ol), oben rechts \(or), unten \(u)" }
}
private func ecken(_ bild: CGImage) -> Ecken? {
    let w = bild.width, h = bild.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(bild, in: CGRect(x: 0, y: 0, width: w, height: h))   // Zeile 0 im Speicher = oben im Bild
    func p(_ fx: Double, _ fy: Double) -> (Int, Int, Int) { let o = (Int(fy * Double(h)) * w + Int(fx * Double(w))) * 4; return (Int(px[o]), Int(px[o + 1]), Int(px[o + 2])) }
    return Ecken(ol: p(0.25, 0.15), or: p(0.75, 0.15), u: p(0.5, 0.85))
}
/// Datei dekodieren (Bild bei 0,5 s) und die Drehung aus den Metadaten
private func dateiEcken(_ u: URL) -> (Ecken, CGAffineTransform)? {
    let fertig = DispatchSemaphore(value: 0)
    var erg: (Ecken, CGAffineTransform)?
    Task.detached {
        let a = AVURLAsset(url: u)
        let g = AVAssetImageGenerator(asset: a)
        g.appliesPreferredTrackTransform = false
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .positiveInfinity
        let tr = (try? await a.loadTracks(withMediaType: .video).first).flatMap { $0 }
        let tf = (try? await tr?.load(.preferredTransform)) ?? .identity
        if let (bild, _) = try? await g.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)), let e = ecken(bild) { erg = (e, tf) }
        fertig.signal()
    }
    while fertig.wait(timeout: .now() + 0.01) == .timedOut { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    return erg
}

func orientierungSelbsttest(ordner: URL) -> Bool {
    setvbuf(stdout, nil, _IOLBF, 0)
    var ok = true
    func pruefe(_ b: Bool, _ t: String) { print((b ? "OK    " : "FEHLER ") + t); if !b { ok = false } }
    let fm = FileManager.default
    try? fm.createDirectory(at: ordner, withIntermediateDirectories: true)
    func dateien(_ art: String) -> Set<URL> {
        Set(((try? fm.contentsOfDirectory(at: ordner, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix("Bypass \(art)") })
    }

    // (1) eigene Aufnahme + Clip, SDR 1080p und HDR 4K
    for (w, h, hdr) in [(1920, 1080, false), (3840, 2160, true)] {
        guard let pb = orientierungsBild(w, h, hdr: hdr) else { pruefe(false, "Testbild \(w)×\(h) nicht angelegt"); continue }
        let name = "\(w)×\(h) \(hdr ? "HDR P010" : "SDR NV12")"
        for fg in [false, true] {
            let v = Videoaufnahme(clips: true); v.zielOrdner = ordner
            let vorR = dateien("Recording"), vorC = dateien("Clip")
            var gespeichert: [URL] = []
            v.gespeichert = { u, _ in gespeichert.append(u) }
            v.umschalten(bildDa: true)
            let start = CACurrentMediaTime()
            while CACurrentMediaTime() - start < 1.6 { v.bild(pb); RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.0 / 60)) }
            v.clipSichern()
            var warte = 0
            while v.clipWirdGespeichert && warte < 400 { v.bild(pb); RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.0 / 60)); warte += 1 }
            v.stoppe(); v.stoppeUndWarte()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
            let fgText = fg ? "Frame Gen an (Aufnahme nimmt das Kartenbild)" : "ohne Frame Gen"
            for (art, neu) in [("Aufnahme (R)", dateien("Recording").subtracting(vorR).first), ("Clip (⇧R)", dateien("Clip").subtracting(vorC).first)] {
                guard let u = neu, let (e, tf) = dateiEcken(u) else { pruefe(false, "\(art) \(name), \(fgText): keine lesbare Datei"); continue }
                pruefe(e.aufrecht && tf.isIdentity, "\(art) \(name), \(fgText): oben bleibt oben (\(e.text), Drehung \(tf.isIdentity ? "keine" : "\(tf)"))")
            }
        }
    }

    // (2) Syphon an OBS – echter Code, OBS' Syphon.framework
    guard let mb = MetalBild() else { pruefe(false, "Metal nicht verfügbar"); return false }
    let dev = mb.device
    func rgbTextur(_ w: Int, _ h: Int) -> (rgb: MTLTexture, luma: MTLTexture)? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]; d.storageMode = .shared
        let dl = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
        dl.usage = [.shaderRead, .shaderWrite]; dl.storageMode = .shared
        guard let t = dev.makeTexture(descriptor: d), let l = dev.makeTexture(descriptor: dl) else { return nil }
        var px = [Float16](repeating: 1, count: w * h * 4), lu = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w {
            let c: (Float, Float, Float) = y < h / 3 ? (x < w / 2 ? (0.9, 0.1, 0.1) : (0.1, 0.8, 0.1)) : (y >= 2 * h / 3 ? (0.03, 0.03, 0.05) : (0.4, 0.4, 0.4))
            let o = (y * w + x) * 4; px[o] = Float16(c.0); px[o + 1] = Float16(c.1); px[o + 2] = Float16(c.2)
            lu[y * w + x] = UInt8(min(255, (0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2) * 255))
        } }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: px, bytesPerRow: w * 8)
        l.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: lu, bytesPerRow: w)
        return (t, l)
    }
    /// Surface lesen: (wie im Speicher: Zeile 0 zuerst, wie OBS' Syphon Client zeichnet: gespiegelt)
    func surfaceEcken(_ s: IOSurfaceRef) -> (speicher: Ecken, obs: Ecken) {
        IOSurfaceLock(s, .readOnly, nil); defer { IOSurfaceUnlock(s, .readOnly, nil) }
        let b = IOSurfaceGetBaseAddress(s).assumingMemoryBound(to: UInt8.self), bpr = IOSurfaceGetBytesPerRow(s)
        let w = IOSurfaceGetWidth(s), h = IOSurfaceGetHeight(s)
        func p(_ fx: Double, _ zeile: Int) -> (Int, Int, Int) { let o = zeile * bpr + Int(fx * Double(w)) * 4; return (Int(b[o + 2]), Int(b[o + 1]), Int(b[o])) }   // BGRA
        func z(_ fy: Double) -> Int { min(h - 1, Int(fy * Double(h))) }
        return (Ecken(ol: p(0.25, z(0.15)), or: p(0.75, z(0.15)), u: p(0.5, z(0.85))),
                Ecken(ol: p(0.25, h - 1 - z(0.15)), or: p(0.75, h - 1 - z(0.15)), u: p(0.5, h - 1 - z(0.85))))
    }
    typealias Neu = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    if let server = mb.syphonTestServer("Bypass Orientierungstest") {
        for (w, h) in [(1920, 1080), (3840, 2160)] {
            guard let (rgb, luma) = rgbTextur(w, h) else { pruefe(false, "Testtextur \(w)×\(h)"); continue }
            for fg in [false, true] {
                var quelle: MTLTexture = rgb
                if fg {
                    guard let z: ZwischenVerfahren = Zwischenbild2.gewaehlt ? Zwischenbild2(device: dev) : Zwischenbild(device: dev),
                          let zt = rgbTextur(w, h)?.rgb, let cb = mb.testBefehl() else { pruefe(false, "Built-in-Zwischenbild nicht verfügbar"); continue }
                    z.neuesBild(luma: luma, rgb: rgb, in: cb); cb.commit(); cb.waitUntilCompleted()
                    if let cb2 = mb.testBefehl() { z.neuesBild(luma: luma, rgb: rgb, in: cb2); cb2.commit(); cb2.waitUntilCompleted() }
                    if let cb3 = mb.testBefehl() { z.zwischenbild(phase: 0.5, ziel: zt, in: cb3); cb3.commit(); cb3.waitUntilCompleted() }
                    quelle = zt
                }
                for hdr in [false, true] {
                    guard let cb = mb.testBefehl(), let st = mb.syphonKopie(quelle, cb: cb, par: mb.syphonTestWerte(hdr: hdr)) else { pruefe(false, "Syphon-Kopie"); continue }
                    cb.commit()
                    mb.syphonVeroeffentlichen(st, server: server)?.waitUntilCompleted()
                    let sel = NSSelectorFromString("newFrameImage")
                    guard let imp = class_getMethodImplementation(object_getClass(server), sel),
                          let bild = unsafeBitCast(imp, to: Neu.self)(server, sel)?.takeRetainedValue() as? MTLTexture, let s = bild.iosurface else {
                        pruefe(false, "Syphon: kein geteiltes Bild"); continue
                    }
                    let e = surfaceEcken(s)
                    let text = "Syphon \(w)×\(h) \(fg ? "mit Frame Gen (Zwischenbild)" : "ohne Frame Gen") \(hdr ? "HDR" : "SDR")"
                    pruefe(!e.speicher.aufrecht && e.obs.aufrecht, "\(text): Zeile 0 = unten (OpenGL), in OBS aufrecht (\(e.obs.text))")
                }
            }
        }
        _ = (server as AnyObject).perform(NSSelectorFromString("stop"))
    } else {
        print("HINWEIS Syphon-Prüfung übersprungen: OBS' Syphon.framework fehlt (/Applications/OBS.app)")
    }

    // (3) Bildschirmfoto aus dem RGB-Bild
    if let (rgb, _) = rgbTextur(1920, 1080) {
        let s = DispatchSemaphore(value: 0); var foto: CGImage?
        mb.liesTextur(rgb) { foto = $0; s.signal() }
        _ = s.wait(timeout: .now() + 5)
        let e = foto.flatMap(ecken)
        pruefe(e?.aufrecht == true, "Bildschirmfoto (verbesserter Weg): oben bleibt oben (\(e?.text ?? "kein Bild"))")
    }
    print(ok ? "ERGEBNIS: ALLE ORIENTIERUNGS-PRÜFUNGEN BESTANDEN" : "ERGEBNIS: FEHLER")
    return ok
}
