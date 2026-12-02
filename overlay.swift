// overlay.swift – Leiste oben (Raster-Look: flach, Haarlinie, ohne Ecken) + Einstellungen (einstellungen.swift) über dem Bild, alles im Stil von stil.swift.
// Prinzip: Leiste bei Mausbewegung oben, Einstellungen wirken sofort, Spielprofile, Statistik und Hinweise im Bild.
// Wichtig für die Latenz: Ist das Overlay zu, hängt KEINE dieser Ansichten mehr im Fenster (removeFromSuperview) –
// im Vollbild ist dann wieder nur die Metal-Ebene sichtbar und macOS gibt direkt aus.
import AppKit
import AVFoundation
import Network

// MARK: - Daten-Schnittstelle (die App liefert echte Werte, das Testprogramm Attrappen)

struct OverlayModus { let schluessel: String; let aufloesung: String; let fps: Int; let format: String }

struct OverlayLive {
    var metalWeg = true
    var zwischenbilderAktiv = false
    var wartet = false
    var kartenFPS = 0, spielFPS = 0, ausgabeFPS = 0, signalHz = 0, ausgabeZiel = 0
    var bildMs = 0.0, echtMs = 0.0, zusatzMs = 0.0, bewegungMs = 0.0, reparatur = 0.0
    /// Anteil der GPU-Zeit (0…1) für Bypass in der letzten Sekunde
    var gpuLast = 0.0
    var hochskalierung = "normal"
    /// „Direkt“, „VRR“, „macOS“
    var weg = "Direct"
    /// Karte → Bildschirm; mit Zwischenbildern für die echten Bilder
    var latenzMs: Double { zwischenbilderAktiv && metalWeg && echtMs > 0 ? echtMs : bildMs }
    // Anzeige im Bild (Board W9)
    /// Bildrate der letzten 30 Sekunden (je Sekunde ein Wert)
    var verlauf: [Int] = []
    /// „4K“, „1440p“, „1080p“ …
    var aufloesung = ""
    var hdr = false
    /// Weg des Bildes: „Direkt“, „macOS-Weg“, „Heimnetz“, „Internet“ … (+ „ · VRR“)
    var route = ""
    /// Remote Play statt Capture Card
    var fern = false
    /// Netz-Werte bei Remote Play (Wert, Beschriftung)
    var netz: [(wert: String, titel: String)] = []
    /// Verbindungswerte bei Remote Play (1.12.): statt der Kartenwerte in Anzeige, Messtafel und Quelle; nil = Karte
    var rp: FernWerte?
    // Spiel-Bildrate (28.11.): wie viele Bilder das Spiel wirklich zeichnet – getrennt von der Signalrate der Karte
    /// neue Bilder je Sekunde aus dem Bildvergleich (SpielTakt), 0 = noch keine Messung
    var spielBilder = 0
    /// Tief 1 % der Spiel-Bilder/s
    var spielTief = 0
    /// Spiel-Bilder/s und Verzögerung (ms) der letzten 60 s, je Sekunde ein Wert
    var spielVerlauf: [Int] = []
    var latenzVerlauf: [Double] = []
    /// „Capture Card“, „Remote Play · PS5“ …
    var quelleName = ""
    /// Bilder, die das Spiel wirklich schickt: bei Remote Play die Rate des Stroms, mit Zwischenbildern die echten
    /// Bilder, sonst der Bildvergleich (nie mehr als die Karte liefert)
    var spielRate: Int {
        if fern { return kartenFPS }
        if zwischenbilderAktiv && metalWeg && spielFPS > 0 { return spielFPS }
        if spielBilder > 0 { return min(spielBilder, kartenFPS > 0 ? kartenFPS : spielBilder) }
        return kartenFPS
    }
}

/// Verbindungswerte bei Remote Play (1.12.). Xbox: WebRTC getStats (inbound-rtp, candidate-pair, codec);
/// PS: Chiaki (Bitrate, Paketverlust der Staukontrolle) + eigener Dekoder (Dekodierzeit, Ankunfts-Jitter der Bilder).
/// nil = nicht messbar (PS: Ping – Chiaki misst die RTT ohne Senkusha nicht)
struct FernWerte {
    var pingMs: Double?
    var mbit = 0.0
    /// Paketverlust in Prozent
    var verlust: Double?
    var jitterMs: Double?
    var dekodierMs: Double?
    /// „HEVC“, „H.264“ …
    var codec = ""
    /// „Wi-Fi“, „Ethernet“ (Mac-Seite), leer = unbekannt
    var netzArt = ""
    /// Stream: Bilder/s und Auflösung („1080p“)
    var bildFPS = 0
    var aufloesung = ""
    /// Gesamt-Schätzung: halbe RTT (Netz hin) + Dekodieren + Anzeige am Mac; ohne Ping nur Dekodieren + Anzeige
    func gesamt(anzeigeMs: Double) -> Double? {
        guard anzeigeMs > 0 || pingMs != nil else { return nil }
        return (pingMs.map { $0 / 2 } ?? 0) + (dekodierMs ?? 0) + max(0, anzeigeMs)
    }
    /// Zustand der Verbindung: Verlust > 2 % oder Ping > 40 ms → gelb, Verlust > 5 % oder Ping > 80 ms → rot
    var ton: Ton {
        let v = verlust ?? 0, p = pingMs ?? 0, j = jitterMs ?? 0
        if v > 5 || p > 80 { return .err }
        if v > 2 || p > 40 || j > 20 { return .mittel }
        return .ok
    }
    /// kurzer Grund für Warnungen („Loss 3.1%“, „Ping 52 ms“)
    var grund: String? {
        if let v = verlust, v > 2 { return "Loss \(komma(v))%" }
        if let p = pingMs, p > 40 { return "Ping \(Int(p.rounded())) ms" }
        if let j = jitterMs, j > 20 { return "Jitter \(Int(j.rounded())) ms" }
        return nil
    }
    static func ms(_ v: Double?) -> String { v.map { $0 < 10 ? komma($0) : "\(Int($0.rounded()))" } ?? "—" }
    static func prozent(_ v: Double?) -> String { v.map { $0 < 10 ? komma($0) : "\(Int($0.rounded()))" } ?? "—" }
}

/// Netzart des Macs (Wi-Fi / Ethernet) über NWPathMonitor – läuft erst, wenn Remote Play danach fragt; nichts geht ins Netz
enum NetzArt {
    private static var monitor: NWPathMonitor?
    private static let sperre = NSLock()
    private static var wert = ""
    static var aktuell: String {
        sperre.lock(); defer { sperre.unlock() }
        if monitor == nil {
            let m = NWPathMonitor()
            m.pathUpdateHandler = { p in
                let t = p.usesInterfaceType(.wiredEthernet) ? "Ethernet" : (p.usesInterfaceType(.wifi) ? "Wi-Fi" : (p.status == .satisfied ? "Other" : ""))
                sperre.lock(); wert = t; sperre.unlock()
            }
            m.start(queue: DispatchQueue(label: "netzart", qos: .utility))
            monitor = m
        }
        return wert
    }
    /// WebRTC-networkType („wifi“, „ethernet“ …) lesbar machen
    static func ausWebRTC(_ t: String?) -> String? {
        switch t?.lowercased() {
        case "wifi": return "Wi-Fi"
        case "ethernet": return "Ethernet"
        case "cellular": return "Cellular"
        case "vpn": return "VPN"
        default: return nil
        }
    }
}

protocol OverlayDaten: AnyObject {
    var metalDa: Bool { get }
    // Quelle
    var quelle: String { get }
    var geraete: [(id: String, name: String)] { get }
    var geraetID: String? { get }
    func setzeGeraet(_ id: String)
    func neuVerbinden()
    /// „Capture Card neu starten“: läuft gerade / starten (Rückmeldung: geklappt, kurzer Text)
    var karteStartetNeu: Bool { get }
    func karteNeuStarten(_ fertig: @escaping (Bool, String) -> Void)
    // Bild
    var modusListe: [OverlayModus] { get }
    var modusSchluessel: String? { get }
    func setzeModus(_ schluessel: String)
    /// Format/Modus ausdrücklich in den Einstellungen gewählt – HDR folgt dem Format (P010 → an, sonst aus)
    func formatGewaehlt(_ schluessel: String)
    // Kartentest (kartentest.swift): was die Karte an diesem Mac wirklich kann
    var kartentest: KartentestAnzeige { get }
    func kartentestStarten()
    func kartentestAbbrechen()
    var direktMoeglich: Bool { get }             // Karte kann den Direktweg (Bulk-Bildstrom)
    var direktVersuch: Bool { get }              // Direktweg mit einer noch nicht erprobten Karte
    /// Direktweg ist an, läuft aber gerade nicht (Rückfall auf den macOS-Weg): Text für die Einstellungen, sonst nil
    var direktZustand: String? { get }
    var darstellung: String { get set }          // "system", "metal-frei", "metal-vrr", "metal-auto"
    var bildkurve: String { get set }            // "2.2", "2.4", "709"
    var farbbereich: String { get set }          // "auto", "begrenzt", "voll"
    var erkannterBereich: String { get }
    var debanding: Bool { get set }
    var farbraum: String { get set }             // "srgb", "p3", "adobe"
    var hdr10: Bool { get set }                  // HDR direkt von der Karte
    var hdrWeiss: Float { get set }              // HDR-Weiß in Nit (203 natürlich, 140 hell, 100 sehr hell)
    var direkt: Bool { get set }                 // Direktweg: Bypass steuert die Karte selbst
    var hochskalierung: String { get set }       // "normal", "metalfx", "metalfxScharf"
    var hochZiel: String { get set }             // MetalFX-Ziel: "auto", "1440p", "4k", "5k", "6k", "8k" (siehe HochZiel)
    var quellHoehe: Int { get }                  // Höhe des ankommenden Bildes, 0 = unbekannt
    var skalierung: String { get set }           // "aspect", "fill", "resize"
    var kurvenKorrektur: Bool { get set }        // Rec.709-Kurve im macOS-Weg
    var bildAnpassung: SIMD4<Float> { get set }  // Helligkeit, Kontrast, Sättigung, Gamma
    var farbe: Farbkorrektur { get set }
    var vergleich: Bool { get set }              // Vorher/Nachher geteilt
    // Zwischenbilder
    var zwischenbilder: Bool { get set }
    var zielHz: Double { get set }               // 60, 120, 1000 (= Bildschirm)
    var qualitaet: Int { get set }               // 0 schnell, 1 ausgewogen
    var schmierSchutz: Int { get set }           // 0 normal, 1 stark, 2 maximal
    var fgDetail: Int { get set }                // Built-in: 0 Soft (RUHE wie bisher), 1 Sharp (RU_Z)
    var tonVerzoegerung: Float { get set }       // ms, 0…100
    var hudSchutz: Bool { get set }
    var minikarteArt: Int { get set }            // 0 flüssig, 1 echtes Bild, 2 überblendet
    var apple: Bool { get set }                  // Verfahren Apple (VideoToolbox, mit Puffer)
    var appleHoch: Bool { get set }              // Apple-Qualität hoch statt normal
    var passthruWellig: Bool { get set }         // Bypass: Fehler wellig statt fleckig
    var appleStatus: String { get }
    var fernspiel: PSFernspiel? { get }          // PlayStation Remote Play als Quelle (sonst nil)
    var xboxspiel: XboxFernspiel? { get }        // Xbox Remote Play als Quelle (sonst nil)
    var vierKGesperrt: Bool { get }              // Kartenbild 4K, aber der Chip schafft 4K-Zwischenbilder nicht sicher
    var chipName: String { get }
    var spielBildrate: Int { get set }           // 0 = automatisch
    var live: OverlayLive { get }
    // Ton
    var eingaenge: [(id: String, name: String)] { get }
    var tonEingang: String? { get }
    func setzeTonEingang(_ id: String?)
    var ausgaenge: [(id: String, name: String)] { get }
    var tonAusgabe: String? { get set }
    var lautstaerke: Float { get set }           // 0…4
    var tonStufe: Int { get set }                // 0 schnell, 1 normal, 2 sicher
    var tonGleicheRate: Bool { get set }         // Ausgabe auf 48 kHz
    var tonPegel: (links: Float, rechts: Float) { get }   // Spitzenpegel seit dem letzten Abruf (0…1), leert die Messung
    // Anzeige
    var statistikStufe: Int { get set }          // 0 aus, 1 Punkt (Punktsignal), 2 voll
    var statistikRechts: Bool { get set }
    var syphon: Bool { get set }                 // Bild über Syphon an OBS senden
    var vollbildStart: Bool { get set }
    var vordergrund: Bool { get set }
    var autoVerbinden: Bool { get set }
    var introZeigen: Bool { get set }            // Intro beim Start
    var istVollbild: Bool { get }
    // Mac & Controller
    var ladeschutz: Bool { get set }             // PS-Controller per USB nur laden
    // Aufnahme, Clips, Mikrofon (aufnahmevideo.swift, mikrofon.swift)
    var aufnahmeLaeuft: Bool { get }
    var aufnahmeSekunden: Int { get }
    var clipsBereit: Bool { get set }            // letzte 30 s bereithalten
    func aufnahmeUmschalten()
    func clipSichern()
    func ablageZeigen()                          // Aufnahme-Ordner im Finder
    var mikrofonMoeglich: Bool { get }           // Remote Play verbunden
    var mikrofon: Bool { get set }               // Mikrofon an die Konsole (Standard aus)
    func ordnerWaehlen(_ schluessel: String)     // "fotoOrdner" / "videoOrdner"
    // Aktionen
    func vollbildUmschalten()
    func bildschirmfoto()
    func hinweis(_ text: String)
    /// nach jeder Änderung (z. B. Statistik neu zeichnen)
    func geaendert()
    // Erkennung (29.11., karte10.swift / metalbild.swift) – Standardwerte unten, die App liefert die echten
    /// Direktweg läuft: was Bypass an Karte, Eingang und Modus erkannt hat (sonst nil)
    var erkannt: DirektErkannt? { get }
    /// Farbe, wie Metal sie am Bild erkennt (Bereich, Matrix, Kurve, Bits); nil = kein Metal-Bild
    var farbErkannt: FarbInfo? { get }
    /// Direktweg: Modus wieder automatisch passend zum Eingang wählen (gemerkte Wahl vergessen)
    func direktAutomatisch()
    /// Direktweg gesperrt (zuletzt gescheitert / Wartezeit) → sofort neu versuchen
    var direktKannNeu: Bool { get }
    func direktNeuVersuchen()
    // Equalizer (tonweg.swift)
    var tonEQ: TonEQEinstellung { get set }
    var tonSpektrumAn: Bool { get set }
    /// dBFS je EQ-Band (−100 … 0), leer = kein Ton
    func tonSpektrum() -> [Float]
    /// dB Pegelminderung des Nachtmodus seit dem letzten Abruf
    func tonPegelminderung() -> Float
    // Berechtigungen (Mac & Controller): Kamera/Mikrofon anfragen
    func rechtAnfragen(_ art: AVMediaType, fertig: @escaping (Bool) -> Void)
}

/// Standardwerte (Vorschau-Attrappen, ältere Anbindungen)
extension OverlayDaten {
    var erkannt: DirektErkannt? { nil }
    var farbErkannt: FarbInfo? { nil }
    func direktAutomatisch() {}
    func formatGewaehlt(_ schluessel: String) { setzeModus(schluessel) }
    var direktKannNeu: Bool { false }
    func direktNeuVersuchen() {}
    var tonEQ: TonEQEinstellung { get { .flat } set {} }
    var tonSpektrumAn: Bool { get { false } set {} }
    func tonSpektrum() -> [Float] { [] }
    func tonPegelminderung() -> Float { 0 }
    func rechtAnfragen(_ art: AVMediaType, fertig: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: art) { ok in DispatchQueue.main.async { fertig(ok) } }
    }
}

private let speicher = ud

// MARK: - Farbkorrektur (Temperatur, Tönung, Dynamik, Schärfe, vier Farbräder)

struct FarbRad: Codable, Equatable {
    var winkel: Float = 0     // Farbton 0…360
    var staerke: Float = 0    // 0…1
    var hell: Float = 0       // −1…1
    var neutral: Bool { staerke < 0.001 && abs(hell) < 0.001 }
    /// Farbverschiebung (Summe 0) × Stärke × k, Helligkeit × kh
    func vektor(_ k: Float, _ kh: Float) -> SIMD4<Float> {
        guard !neutral else { return .zero }
        let (r, g, b) = Farbrad.hsv(Double(winkel / 360).truncatingRemainder(dividingBy: 1), 1, 1)
        let m = (r + g + b) / 3
        return SIMD4(Float(r - m) * staerke * k, Float(g - m) * staerke * k, Float(b - m) * staerke * k, hell * kh)
    }
    var text: String { "H \(Int(winkel.rounded()))° · S \(Int((staerke * 100).rounded())) · L \(hell >= 0 ? "+" : "")\(Int((hell * 100).rounded()))" }
    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        winkel = try c.decodeIfPresent(Float.self, forKey: .winkel) ?? 0
        staerke = try c.decodeIfPresent(Float.self, forKey: .staerke) ?? 0
        hell = try c.decodeIfPresent(Float.self, forKey: .hell) ?? 0
    }
}

struct Farbkorrektur: Codable, Equatable {
    var temperatur: Float = 0, toenung: Float = 0, dynamik: Float = 0, schaerfe: Float = 0
    var schatten = FarbRad(), mitten = FarbRad(), lichter = FarbRad(), gesamt = FarbRad()
    /// Bypass: alles aus, ohne die Werte zu verlieren
    var aus = false
    var farbNeutral: Bool { temperatur == 0 && toenung == 0 && dynamik == 0 && [schatten, mitten, lichter, gesamt].allSatisfy(\.neutral) }
    var neutral: Bool { farbNeutral && schaerfe == 0 }
    var zusammenfassung: String {
        if aus { return "Off" }
        if farbNeutral { return "Neutral" }
        var t: [String] = []
        if temperatur != 0 { t.append(temperatur > 0 ? "warmer" : "cooler") }
        if toenung != 0 || dynamik != 0 { t.append("Color") }
        if ![schatten, mitten, lichter, gesamt].allSatisfy(\.neutral) { t.append("Wheels") }
        return t.joined(separator: " · ")
    }
    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        temperatur = try c.decodeIfPresent(Float.self, forKey: .temperatur) ?? 0
        toenung = try c.decodeIfPresent(Float.self, forKey: .toenung) ?? 0
        dynamik = try c.decodeIfPresent(Float.self, forKey: .dynamik) ?? 0
        schaerfe = try c.decodeIfPresent(Float.self, forKey: .schaerfe) ?? 0
        schatten = try c.decodeIfPresent(FarbRad.self, forKey: .schatten) ?? FarbRad()
        mitten = try c.decodeIfPresent(FarbRad.self, forKey: .mitten) ?? FarbRad()
        lichter = try c.decodeIfPresent(FarbRad.self, forKey: .lichter) ?? FarbRad()
        gesamt = try c.decodeIfPresent(FarbRad.self, forKey: .gesamt) ?? FarbRad()
        aus = try c.decodeIfPresent(Bool.self, forKey: .aus) ?? false
    }
    static func lade() -> Farbkorrektur {
        guard let s = speicher.string(forKey: "farbkorrektur2"), let d = s.data(using: .utf8), let f = try? JSONDecoder().decode(Farbkorrektur.self, from: d) else { return Farbkorrektur() }
        return f
    }
    func sichere() { if let d = try? JSONEncoder().encode(self) { speicher.set(String(data: d, encoding: .utf8), forKey: "farbkorrektur2") } }
}

/// feste Bildstile für Helligkeit, Kontrast, Sättigung, Gamma
enum Bildstil {
    /// Reihenfolge wie im Tab-Menü (glasmenue.swift). Gespeichert werden nur die Werte, nie der Index –
    /// ältere Einstellungen („Lebendig“, „Hell“, „Kino“) treffen deshalb weiter ihren Stil.
    static let namen = ["Natural", "Vivid", "Brighter", "Dark room"]
    /// Kurzform für die Kacheln im Tab-Menü
    static let kurz = ["Natural", "Vivid", "Bright", "Dark"]
    static let werte: [SIMD4<Float>] = [SIMD4(0, 1, 1, 1), SIMD4(0.01, 1.08, 1.22, 1.0), SIMD4(0.05, 0.96, 1.05, 1.15), SIMD4(-0.02, 1.12, 0.9, 0.94)]
    static func index(_ b: SIMD4<Float>) -> Int? { werte.firstIndex { w in (0..<4).allSatisfy { abs(w[$0] - b[$0]) < 0.004 } } }
    static func name(_ b: SIMD4<Float>) -> String { index(b).map { namen[$0] } ?? "Custom" }
}

// MARK: - Spielprofile

/// Alle Felder außer dem Namen sind optional: fehlt ein Feld (älteres Profil), bleibt der aktuelle Wert.
struct Spielprofil: Codable {
    var name: String
    var modus: String?
    var darstellung: String?
    var zwischenbilder: Bool?
    var zielHz: Double?
    var qualitaet: Int?
    var hudSchutz: Bool?
    var fgDetail: Int?
    var spielBildrate: Int?
    var hochskalierung: String?
    var hochZiel: String?
    var bildkurve: String?
    var farbbereich: String?
    var debanding: Bool?
    var lautstaerke: Float?
    var tonStufe: Int?
    var statistik: Bool?
    var statistikStufe: Int?
    var skalierung: String?
    var helligkeit: Float?, kontrast: Float?, saettigung: Float?, gamma: Float?
    var farbe: Farbkorrektur?
    /// Equalizer (29.11.; ältere Profile ohne Feld laden weiter)
    var tonEQ: TonEQEinstellung?

    init(name: String, von d: OverlayDaten) {
        self.name = name; modus = d.modusSchluessel; darstellung = d.darstellung
        zwischenbilder = d.zwischenbilder; zielHz = d.zielHz; qualitaet = d.qualitaet; hudSchutz = d.hudSchutz; fgDetail = d.fgDetail; spielBildrate = d.spielBildrate
        hochskalierung = d.hochskalierung; hochZiel = d.hochZiel; bildkurve = d.bildkurve; farbbereich = d.farbbereich; debanding = d.debanding
        lautstaerke = d.lautstaerke; tonStufe = d.tonStufe; statistik = d.statistikStufe > 0; statistikStufe = d.statistikStufe
        skalierung = d.skalierung
        helligkeit = d.bildAnpassung.x; kontrast = d.bildAnpassung.y; saettigung = d.bildAnpassung.z; gamma = d.bildAnpassung.w
        farbe = d.farbe
        tonEQ = d.tonEQ
    }

    func anwenden(auf d: OverlayDaten, mitModus: Bool = true, mitLautstaerke: Bool = true) {
        if mitModus, let m = modus, m != d.modusSchluessel, d.modusListe.contains(where: { $0.schluessel == m }) { d.setzeModus(m) }
        if let v = darstellung, ["system", "metal-frei", "metal-vrr", "metal-auto"].contains(v), d.darstellung != v { d.darstellung = v }
        if let v = zwischenbilder { d.zwischenbilder = v }
        if let v = zielHz, v >= 30 { d.zielHz = v }
        if let v = qualitaet { d.qualitaet = max(0, min(1, v)) }
        if let v = hudSchutz { d.hudSchutz = v }
        if let v = fgDetail { d.fgDetail = max(0, min(2, v)) }
        if let v = spielBildrate, [0, 30, 40, 60].contains(v) { d.spielBildrate = v }
        if let v = hochskalierung, ["normal", "metalfx", "metalfxScharf"].contains(v) { d.hochskalierung = v }
        if let v = hochZiel, v == "auto" || HochZiel.eintrag(v) != nil { d.hochZiel = v }
        if let v = bildkurve, ["2.2", "2.4", "709"].contains(v) { d.bildkurve = v }
        if let v = farbbereich, ["auto", "begrenzt", "voll"].contains(v) { d.farbbereich = v }
        if let v = debanding { d.debanding = v }
        if let v = skalierung, ["aspect", "fill", "resize"].contains(v), d.skalierung != v { d.skalierung = v }
        if mitLautstaerke, let v = lautstaerke { d.lautstaerke = max(0, min(4, v)) }
        if let v = tonStufe, d.tonStufe != max(0, min(2, v)) { d.tonStufe = max(0, min(2, v)) }   // Ton nur neu starten, wenn nötig
        if let v = statistikStufe { d.statistikStufe = max(0, min(2, v)) }
        else if let v = statistik { d.statistikStufe = v ? (d.statistikStufe > 0 ? d.statistikStufe : 2) : 0 }
        if helligkeit != nil || kontrast != nil || saettigung != nil || gamma != nil {
            d.bildAnpassung = SIMD4(max(-0.5, min(0.5, helligkeit ?? 0)), max(0.5, min(1.5, kontrast ?? 1)), max(0, min(2, saettigung ?? 1)), max(0.5, min(2, gamma ?? 1)))
        }
        if let v = farbe, v != d.farbe { d.farbe = v }
        if let v = tonEQ, v != d.tonEQ { d.tonEQ = v }
        d.geaendert()
    }
}

enum Profilspeicher {
    /// jedes Profil einzeln lesen: ein kaputter Eintrag nimmt nicht alle anderen mit
    static func alle() -> [Spielprofil] {
        guard let s = speicher.string(forKey: "profile"), let d = s.data(using: .utf8),
              let roh = (try? JSONSerialization.jsonObject(with: d)) as? [Any] else { return [] }
        return roh.compactMap { e in
            guard let einzeln = try? JSONSerialization.data(withJSONObject: e) else { return nil }
            return try? JSONDecoder().decode(Spielprofil.self, from: einzeln)
        }
    }
    static func sichere(_ l: [Spielprofil]) {
        guard let d = try? JSONEncoder().encode(l) else { return }
        speicher.set(String(data: d, encoding: .utf8), forKey: "profile")
    }
    static var aktiv: String? {
        get { speicher.string(forKey: "aktivesProfil") }
        set { speicher.set(newValue, forKey: "aktivesProfil") }
    }
    static func speichere(name roh: String, von d: OverlayDaten) -> String {
        var l = alle()
        var name = roh.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = "Profile \(l.count + 1)" }
        let p = Spielprofil(name: name, von: d)
        if let i = l.firstIndex(where: { $0.name == name }) { l[i] = p } else { l.append(p) }
        sichere(l); aktiv = name
        return name
    }
    static func loesche(_ name: String) {
        sichere(alle().filter { $0.name != name })
        if aktiv == name { aktiv = nil }
    }
}

/// Schnellwahl „Geringste Latenz“ (zweiter Druck stellt wieder her) und „Flüssig“
enum Schnellwahl {
    /// aktiv = Vorher-Stand gemerkt UND die Latenz-Werte gelten noch (wer danach selbst etwas umstellt, bekommt beim
    /// nächsten Druck wieder „Geringste Latenz“ statt eines alten Stands)
    static func latenzAktiv(_ d: OverlayDaten) -> Bool {
        speicher.string(forKey: "latenzVorher") != nil && !d.zwischenbilder && d.hochskalierung == "normal" && d.tonStufe == 0
            && (!d.metalDa || d.darstellung == "metal-auto") && d.direkt
    }
    static func vergiss() { speicher.removeObject(forKey: "latenzVorher") }
    static func geringsteLatenz(_ d: OverlayDaten) -> String {
        if latenzAktiv(d), let s = speicher.string(forKey: "latenzVorher"), let data = s.data(using: .utf8), let p = try? JSONDecoder().decode(Spielprofil.self, from: data) {
            vergiss()
            p.anwenden(auf: d, mitModus: false, mitLautstaerke: false)   // Lautstärke hat „Geringste Latenz“ nicht verändert
            return "Previous settings restored"
        }
        if let data = try? JSONEncoder().encode(Spielprofil(name: "vorher", von: d)) { speicher.set(String(data: data, encoding: .utf8), forKey: "latenzVorher") }
        // „Automatisch“ statt „Metal direkt“: bei 120-Hz-Quellen genauso direkt, bei 60 Hz mit VRR – ohne Bildrisse
        if d.metalDa && d.darstellung != "metal-auto" { d.darstellung = "metal-auto" }
        // Direktweg: Karte ohne macOS-Zwischenschritt (bei MJPEG entpackt Bypass selbst, ohne Warteschlange)
        if !d.direkt { d.direkt = true }
        d.zwischenbilder = false
        d.hochskalierung = "normal"
        if d.tonStufe != 0 { d.tonStufe = 0 }
        d.statistikStufe = 0
        d.geaendert()
        return "Lowest latency – press again to restore"
    }
    static func fluessig(_ d: OverlayDaten) -> String {
        vergiss()
        if d.metalDa && d.darstellung != "metal-auto" { d.darstellung = "metal-auto" }
        d.zwischenbilder = true
        d.zielHz = 60
        d.qualitaet = 1
        d.geaendert()
        return "Smooth: frame generation up to 60 fps"
    }
}

/// Konsole: nur gemerkt, damit passende Hinweise erscheinen
enum Konsole {
    static let alle = ["PS5", "PS4", "Xbox", "Switch", "PC"]
    static var gewaehlt: String {
        get { speicher.string(forKey: "konsole") ?? "PS5" }
        set { speicher.set(newValue, forKey: "konsole") }
    }
    static func hinweis(_ k: String) -> String {
        switch k {
        case "PS4": return "No picture? Set 1080p, HDCP off"
        case "Xbox": return "No picture? Turn off HDCP"
        case "Switch": return "No picture? Dock the Switch"
        case "PC": return "No picture? Check resolution and Hz"
        default: return "No picture? Turn off HDCP on the PS5"
        }
    }
}

// MARK: - Leiste oben (Kapsel)

/// Latenz-Abzeichen in der Leiste (Raster): quadratischer Punkt, ms und Bildrate als Mono-Zahlen mit kleiner Versal-Einheit
final class LatenzAbzeichen: NSView {
    var live = OverlayLive() { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    override var isFlipped: Bool { true }
    private var teile: (ms: String, fps: String, einheit: String, farbe: NSColor) {
        let l = live
        let ms = l.latenzMs
        let msText = l.wartet || ms <= 0 ? "–" : "\(Int(ms.rounded()))"
        let mitZw = l.zwischenbilderAktiv && l.metalWeg && l.spielFPS > 0
        let fps = l.wartet ? "no picture" : (mitZw ? "\(l.spielFPS)→\(l.ausgabeFPS)" : "\(l.kartenFPS)")
        let (ton, _) = zockStatus(l)
        let f: NSColor = l.wartet ? Stil.err : (ton == .mittel ? Stil.warn : (ms <= 0 ? Raster.mono : (ms < 30 ? Raster.gruen : (ms < 60 ? Stil.warn : Stil.rot))))
        return (msText, fps, l.wartet ? "" : "B/s", f)
    }
    private var zahl: NSFont { .monospacedSystemFont(ofSize: 12, weight: .regular) }
    override var intrinsicContentSize: NSSize {
        let t = teile
        var w: CGFloat = 12 + 6 + 10 + Zeichnen.groesse(t.ms, zahl).width + 4 + Raster.beschriftBreite("ms", groesse: 9) + 12
        w += Zeichnen.groesse(t.fps, zahl).width + (t.einheit.isEmpty ? 0 : 4 + Raster.beschriftBreite(t.einheit, groesse: 9)) + 12
        return NSSize(width: ceil(w), height: 30)
    }
    override func draw(_ r: NSRect) {
        let t = teile, m = bounds.midY
        Raster.flaeche(bounds, nil)
        t.farbe.setFill(); NSRect(x: 12, y: (m - 3).rounded(), width: 6, height: 6).fill()
        var x: CGFloat = 28
        x += Zeichnen.text(t.ms, zahl, Raster.text, x: x, mitteY: m) + 4
        x += Raster.beschrift("ms", x: x, mitteY: m + 0.5, groesse: 9) + 12
        x += Zeichnen.text(t.fps, zahl, t.einheit.isEmpty ? Raster.grau : Raster.text, x: x, mitteY: m) + 4
        if !t.einheit.isEmpty { Raster.beschrift(t.einheit, x: x, mitteY: m + 0.5, groesse: 9) }
    }
}

final class OverlayLeiste: Glas {
    let einstellungen = SymbolKnopf("slider.horizontal.3", "Settings (E)")
    let profile = SymbolKnopf("rectangle.stack", "Game profiles")
    let foto = SymbolKnopf("camera", "Screenshot (P)")
    let statistik = SymbolKnopf("gauge.with.dots.needle.33percent", "On-screen stats (I): off, dot, full")
    let vergleich = SymbolKnopf("rectangle.split.2x1", "Before/after (V)")
    let vollbild = SymbolKnopf("arrow.up.left.and.arrow.down.right", "Full screen (F)")
    let schliessen = SymbolKnopf("xmark", "Close overlay (Tab)", pt: 12.5)
    let abzeichen = LatenzAbzeichen()

    init() {
        // Raster: flache schwarze Leiste ohne Ecken, Haarlinien-Rand, senkrechte Haarlinien als Trenner
        super.init(radius: 0, toenung: Raster.schwarz.withAlphaComponent(0.94), rand: Raster.rand)
        func strich() -> NSView {
            let v = Flaeche(Raster.rand, radius: 0)
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalToConstant: 1).isActive = true
            v.heightAnchor.constraint(equalToConstant: 30).isActive = true
            return v
        }
        abzeichen.translatesAutoresizingMaskIntoConstraints = false
        abzeichen.toolTip = "Card → screen latency and frame rate"
        let s = NSStackView(views: [einstellungen, profile, strich(), foto, statistik, vergleich, vollbild, strich(), abzeichen, strich(), schliessen])
        s.orientation = .horizontal; s.spacing = 2; s.alignment = .centerY
        for v in s.arrangedSubviews where v is Flaeche { s.setCustomSpacing(8, after: v) }
        if let i = s.arrangedSubviews.firstIndex(where: { $0 is Flaeche }), i > 0 { s.setCustomSpacing(8, after: s.arrangedSubviews[i - 1]) }
        s.setCustomSpacing(8, after: vollbild); s.setCustomSpacing(8, after: abzeichen)
        s.edgeInsets = NSEdgeInsets(top: 7, left: 8, bottom: 7, right: 8)
        s.translatesAutoresizingMaskIntoConstraints = false
        addSubview(s)
        NSLayoutConstraint.activate([
            s.leadingAnchor.constraint(equalTo: leadingAnchor), s.trailingAnchor.constraint(equalTo: trailingAnchor),
            s.topAnchor.constraint(equalTo: topAnchor), s.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 44),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Steuerung

final class Overlay: NSObject {
    let daten: OverlayDaten
    private weak var wirt: NSView?
    private(set) lazy var leiste: OverlayLeiste = {
        let l = OverlayLeiste()
        l.einstellungen.klick = { [unowned self] in self.feldOffen ? self.schliesseFeld() : self.oeffneFeld() }
        l.foto.klick = { [unowned self] in self.daten.bildschirmfoto() }
        l.statistik.klick = { [unowned self] in self.statistikWeiter() }
        l.vergleich.klick = { [unowned self] in self.vergleichUmschalten() }
        l.profile.klick = { [unowned self] in self.zeigeProfilMenue() }
        l.vollbild.klick = { [unowned self] in self.daten.vollbildUmschalten() }
        l.schliessen.klick = { [unowned self] in self.schliesse() }
        return l
    }()
    /// Einstellungen gehen auf (true) / zu (false) – die App blendet dann ihre Hinweise im Bild aus bzw. holt sie nach
    var feldWechsel: ((Bool) -> Void)?
    /// Live-Ansicht von Bild/Farbe an/aus (Einstellungen als schmales Panel, Spiel ganz sichtbar) – die App nimmt dann die Unschärfe weg
    var kompaktWechsel: (() -> Void)?
    /// Einstellungen offen und gerade in der Live-Ansicht
    var feldKompakt: Bool { feldOffen && einstellungenGebaut && einstellungsFenster.kompakt }
    /// Einstellungen-Fenster (einstellungen.swift)
    private(set) lazy var einstellungsFenster: EinstellungsFenster = { einstellungenGebaut = true; return EinstellungsFenster(overlay: self) }()
    private var einstellungenGebaut = false
    private func grundDerEinstellungen() { if einstellungenGebaut { einstellungsFenster.passeGrundAn() }; grundAbgleichen() }
    // MARK: gemeinsamer schwarzer Grund (glas.swift, GrundDimmer)
    private let grundDimmer = GrundDimmer(frame: .zero)
    /// Deckkraft, die der Startbildschirm braucht (nil = keiner da) – setzt die App
    var startGrund: (() -> CGFloat?)?
    /// Beschriftung unten in der Mitte, solange der Startbildschirm oben liegt (nil = er lässt sich nicht schließen) – setzt die App
    var startFuss: (() -> String?)?
    /// Rahmen (Wirt-Koordinaten) des Panels des offenen Startbildschirms (nil = keiner) – setzt die App. Einstellungen und
    /// Tab-Menü, die über ihm zugehen, laufen in dieses Panel hinein (E/Tab → Q)
    var startRahmen: (() -> CGRect?)?
    /// Einstellungen gehen in den Startbildschirm zurück (Rahmen der Bühne, wie zu sehen): dessen Panel-Inhalt gleitet
    /// herein, falls er unter den Einstellungen stehen blieb – setzt die App
    var startPanelKommt: ((CGRect) -> Void)?
    /// Panel, das gerade offen ist (Einstellungen vor Tab-Menü), wie es gerade zu sehen ist – Ausgangsform für Q
    func offenerRahmen() -> CGRect? {
        guard let w = wirt else { return nil }
        if feldOffen { return Bewegung.rahmen(einstellungsFenster.karteAnsicht, in: w, sichtbar: true) }
        if let m = menue { return Bewegung.rahmen(m.karteAnsicht, in: w, sichtbar: true) }
        return nil
    }
    /// Ruhelage des Panels der Einstellungen bzw. des Tab-Menüs (Ziel für Q → E / Q → Tab)
    func feldRahmen() -> CGRect? { guard feldOffen, let w = wirt else { return nil }; return Bewegung.rahmen(einstellungsFenster.karteAnsicht, in: w) }
    func menueRahmen() -> CGRect? { guard let m = menue, let w = wirt else { return nil }; return Bewegung.rahmen(m.karteAnsicht, in: w) }
    /// Abdunklung auf den Stand der offenen Ebenen bringen: Einstellungen (0,55 / ohne Bild 1), Startbildschirm, sonst 0
    func grundAbgleichen(sofort: Bool = false, dauer: Double? = nil, beginn: Double = 0) {
        guard let w = wirt else { return }
        var z: CGFloat = 0
        if feldOffen && einstellungenGebaut { z = einstellungsFenster.grundWert }
        let start = startGrund?()
        if let s = start { z = max(z, s) }
        // Zustands-Bildschirm (28.11. spät): zeichnet kein eigenes Schwarz mehr – der gemeinsame Grund steht dann ganz
        if statusSichtbar { z = max(z, 1) }
        // EINE Beschriftung unten in der Mitte (gemeinsam mit den Linien): was E bzw. Q gerade schließt, sonst nichts
        // (der Zustands-Bildschirm trägt „Doppelklick · Vollbild“ selbst, in seinem Seiteninhalt)
        // Live-Ansicht (Bild/Farbe kompakt): keine Beschriftung – sonst blitzte „E / Esc to close“ beim Öffnen ein Bild lang auf
        let fuss = feldOffen ? (feldKompakt ? nil : "E / Esc to close") : startFuss?()
        grundDimmer.setze(z, fuss: fuss, in: w, sofort: sofort, dauer: dauer, beginn: beginn)
    }
    /// Zustands-Bildschirm (statusbilder.swift): Warten auf Bild, Karte getrennt, Remote Play verbinden
    private(set) lazy var statusAnsicht: StatusBild = {
        let s = StatusBild()
        s.aktion = { [unowned self] id in self.statusKnopf?(id) }
        return s
    }()
    /// Knopf im Zustands-Bildschirm (die App entscheidet, was passiert)
    var statusKnopf: ((String) -> Void)?
    private var meldungAnsicht: NSView?
    private(set) var leisteOffen = false
    private(set) var feldOffen = false
    var istOffen: Bool { leisteOffen || feldOffen || menueOffen }
    // MARK: Menü im Spiel (glasmenue.swift)
    private(set) var menue: SpielMenue? { didSet { AnzeigeAblauf.menueOffen = menue != nil } }   // Punktsignal im offenen Tab-Menü (29.11.)
    var menueOffen: Bool { menue != nil }
    private var menueTakt: Timer?
    private var genMenue = 0
    func menueWerte() -> SpielMenueWerte {
        let d = daten, l = d.live
        var w = SpielMenueWerte()
        w.quelle = d.fernspiel != nil ? "PlayStation" : (d.xboxspiel != nil ? "Xbox" : "Capture Card")
        let teile = d.quelle.components(separatedBy: " · ")
        w.zeile = teile.dropFirst().filter { $0 != "Direct" && !$0.hasPrefix("NV12") && !$0.hasPrefix("YUY2") && !$0.hasPrefix("P010") && !$0.hasPrefix("MJPEG") }.joined(separator: " · ")
            .replacingOccurrences(of: "3840×2160", with: "4K").replacingOccurrences(of: "2560×1440", with: "1440p").replacingOccurrences(of: "1920×1080", with: "1080p")
        w.verzoegerungMs = l.wartet ? 0 : l.latenzMs
        w.bilderS = l.wartet ? 0 : (l.zwischenbilderAktiv && l.ausgabeFPS > 0 ? l.ausgabeFPS : l.kartenFPS)
        w.anzeige = d.statistikStufe
        w.gefuehl = !d.zwischenbilder ? 0 : (d.zielHz <= 60 ? 1 : 2)
        w.gefuehlMoeglich = d.metalDa && d.darstellung != "system"
        w.bild = Bildstil.index(d.bildAnpassung) ?? -1
        w.bildMoeglich = w.gefuehlMoeglich
        w.ton = d.lautstaerke
        w.tonDa = d.tonEingang != nil
        w.vollbild = d.istVollbild
        w.aufnahme = d.aufnahmeLaeuft; w.aufnahmeSek = d.aufnahmeSekunden
        w.clips = d.clipsBereit
        w.mikrofonMoeglich = d.mikrofonMoeglich; w.mikrofon = d.mikrofon
        return w
    }
    /// `von`: Rahmen (Wirt-Koordinaten), aus dem das Panel heraus aufgeht (Tab aus den Einstellungen)
    func zeigeMenue(von: CGRect? = nil) {
        guard menue == nil, let w = wirt else { return }
        genMenue += 1
        let m = SpielMenue(werte: menueWerte())
        m.frame = w.bounds; m.autoresizingMask = [.width, .height]
        m.alphaValue = 0   // erst die Bewegung blendet es ein (kein Aufblitzen, falls der Ebenenbaum vorher abgeschlossen wird)
        let neu = { [unowned self] in self.daten.geaendert(); self.menue?.werte = self.menueWerte(); self.leisteAbgleichen() }
        m.setzeGefuehl = { [unowned self] n in
            Schnellwahl.vergiss()
            if n == 0 { self.daten.zwischenbilder = false } else { self.daten.zwischenbilder = true; self.daten.zielHz = n == 1 ? 60 : 120 }
            neu()
        }
        m.setzeBild = { [unowned self] n in self.daten.bildAnpassung = Bildstil.werte[n]; neu() }
        m.setzeTon = { [unowned self] v in self.daten.lautstaerke = v; neu() }
        m.foto = { [unowned self] in self.schliesse(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.daten.bildschirmfoto() } }
        m.vollbild = { [unowned self] in self.daten.vollbildUmschalten() }
        m.anzeige = { [unowned self] in self.daten.statistikStufe = (self.daten.statistikStufe + 1) % 3; neu() }   // Aus → Punkt → Voll
        m.aufnahme = { [unowned self] in self.daten.aufnahmeUmschalten(); neu() }
        m.clip = { [unowned self] in self.daten.clipSichern() }
        m.mikrofon = { [unowned self] in self.daten.mikrofon.toggle(); neu() }
        m.ablage = { [unowned self] in self.schliesse(); self.daten.ablageZeigen() }
        m.alleEinstellungen = { [unowned self] in self.oeffneFeld() }   // wächst aus dem Menü heraus (oeffneFeld)
        m.schliessen = { [unowned self] in self.schliesse() }
        w.addSubview(m, positioned: .above, relativeTo: nil)
        menue = m
        m.passeAn()
        m.layoutSubtreeIfNeeded()   // Panel liegt fertig, bevor die Bewegung ihren Startrahmen rechnet
        if let von { Bewegung.entfalte(m, skaliert: m.karteAnsicht, von: von, wirt: w) } else { Bewegung.oeffne(m, skaliert: m.karteAnsicht, dauer: Bewegung.imSpiel) }   // im Spiel: blitzschnell
        menueTakt = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in guard let self else { return }; self.menue?.werte = self.menueWerte() }
    }
    /// Werte des offenen Menüs neu holen (Aufnahme, Mikrofon …)
    func menueAbgleichen() { menue?.werte = menueWerte() }
    /// `nach`: Rahmen (Wirt-Koordinaten), in den das Panel beim Ausblenden hineinläuft (Wechsel in die Einstellungen)
    func schliesseMenue(animiert: Bool = true, nach: CGRect? = nil) {
        guard let m = menue else { return }
        menue = nil; menueTakt?.invalidate(); menueTakt = nil
        genMenue += 1; let gen = genMenue
        if animiert {
            let weg = { [weak self] in if self?.genMenue == gen || self?.menue !== m { m.removeFromSuperview() } }
            if let nach = nach ?? startRahmen?(), let w = wirt { Bewegung.verwandle(m, skaliert: m.karteAnsicht, nach: nach, wirt: w, fertig: weg) }
            else { Bewegung.schliesse(m, skaliert: m.karteAnsicht, dauer: Bewegung.imSpielZu, fertig: weg) }
        } else { m.removeFromSuperview() }
    }
    private var ausblenden: Timer?
    private var liveTimer: Timer?
    private var genLeiste = 0, genFeld = 0, genMeldung = 0
    /// bei der Leiste: Abstand zum oberen Rand (im Vollbild tiefer, damit die Menüleiste sie nicht verdeckt)
    private var oben: CGFloat { daten.istVollbild ? 40 : 14 }

    init(daten: OverlayDaten, wirt: NSView) {
        self.daten = daten; self.wirt = wirt
        super.init()
    }

    // MARK: Ereignisse

    /// Mausbewegung (Punkt in Koordinaten des Wirts): oben am Rand → Leiste zeigen
    func maus(_ p: NSPoint) {
        guard let w = wirt else { return }
        if menueOffen || feldOffen { return }
        if leisteOffen { starteAusblenden(); return }
        if p.y > w.bounds.height - (oben + 60) && p.y <= w.bounds.height + 1 { zeigeLeiste() }
    }
    func tab() { istOffen ? schliesse() : zeigeMenue() }
    /// nur das Menü im Spiel: Aufklappmenü, Einstellungen und Leiste gehen dabei mit ihrer Bewegung zu.
    /// `von`: Rahmen (Wirt-Koordinaten), aus dem das Panel aufgeht (Tab aus dem Startbildschirm)
    func zeigeNurMenue(von: CGRect? = nil) {
        Menue.offen?.schliesse()
        schliesseLeiste()
        // aus den Einstellungen: die Bühne zieht sich ins Menü-Panel zusammen, das Panel geht aus ihr heraus auf
        if feldOffen, menue == nil, let w = wirt, let buehne = Bewegung.rahmen(einstellungsFenster.karteAnsicht, in: w, sichtbar: true) {
            zeigeMenue(von: buehne)
            schliesseFeld(nach: menue.flatMap { Bewegung.rahmen($0.karteAnsicht, in: w) })
            return
        }
        schliesseFeld()
        zeigeMenue(von: von)
    }
    /// Esc: true, wenn das Overlay etwas geschlossen hat
    func escape() -> Bool {
        if let m = Menue.offen { m.schliesse(); return true }
        if feldOffen { schliesseFeld(); return true }
        if menueOffen { schliesseMenue(); return true }
        if leisteOffen { schliesse(); return true }
        return false
    }
    /// Taste E / Menü: Einstellungen auf und zu
    func einstellungen() { feldOffen ? schliesseFeld() : oeffneFeld() }
    /// I und Leisten-Knopf: Aus → Punkt → Voll → Aus
    func statistikWeiter() {
        daten.statistikStufe = (daten.statistikStufe + 1) % 3
        daten.geaendert()
        // Punkt: kein Hinweis-Toast – das Zahlen-Etikett neben dem Punkt klappt ohnehin kurz auf
        if daten.statistikStufe != 1 { daten.hinweis(["Stats off", "", "Stats full"][daten.statistikStufe]) }
        leisteAbgleichen()
        if feldOffen && einstellungsFenster.seite == "Anzeige" { einstellungsFenster.baue() }
    }
    func vergleichUmschalten() {
        guard daten.metalDa && daten.darstellung != "system" else { daten.hinweis("Before/after needs Metal rendering"); return }
        daten.vergleich.toggle()
        daten.hinweis(daten.vergleich ? "Before | After" : "Comparison off")
        leisteAbgleichen()
    }

    // MARK: Leiste

    func zeigeLeiste(animiert: Bool = true) {
        guard let w = wirt else { return }
        leisteAbgleichen()
        starteAusblenden()
        guard !leisteOffen else { return }
        leisteOffen = true; genLeiste += 1
        if leiste.superview !== w { w.addSubview(leiste, positioned: .above, relativeTo: nil) }
        let ziel = leisteZiel()
        leiste.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        if animiert && !Stil.ruhig {
            leiste.frame = ziel.offsetBy(dx: 0, dy: ziel.height + oben + 6)
            NSAnimationContext.runAnimationGroup { c in c.duration = 0.24; c.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1); leiste.animator().frame = ziel }
        } else { leiste.frame = ziel }
        starteLive()
    }
    private func schliesseLeiste(animiert: Bool = true) {
        guard leisteOffen else { return }
        leisteOffen = false; genLeiste += 1
        ausblenden?.invalidate(); ausblenden = nil
        if !feldOffen { liveTimer?.invalidate(); liveTimer = nil }
        let gen = genLeiste
        let weg = leiste.frame.offsetBy(dx: 0, dy: leiste.frame.height + oben + 6)
        guard animiert && !Stil.ruhig else { leiste.removeFromSuperview(); return }
        NSAnimationContext.runAnimationGroup({ c in c.duration = 0.16; c.timingFunction = CAMediaTimingFunction(name: .easeIn); leiste.animator().frame = weg },
                                             completionHandler: { [weak self] in guard let self, self.genLeiste == gen else { return }; self.leiste.removeFromSuperview() })
    }
    private func starteAusblenden() {
        ausblenden?.invalidate()
        ausblenden = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in self?.pruefeAusblenden() }
    }
    private func pruefeAusblenden() {
        guard leisteOffen else { return }
        if feldOffen || Menue.offen != nil { return }   // bleibt, solange die Einstellungen oder ein Menü offen sind
        if let w = wirt, let fenster = w.window {
            let p = w.convert(fenster.mouseLocationOutsideOfEventStream, from: nil)
            if leiste.frame.insetBy(dx: -8, dy: -8).contains(p) { starteAusblenden(); return }
        }
        schliesseLeiste()
    }
    private func leisteZiel() -> NSRect {
        guard let w = wirt else { return .zero }
        leiste.layoutSubtreeIfNeeded()
        let g = leiste.fittingSize
        let x = max(12, (w.bounds.width - g.width) / 2).rounded()
        return NSRect(x: x, y: (w.bounds.height - oben - g.height).rounded(), width: g.width, height: g.height)
    }
    /// Knöpfe der Leiste an den Zustand anpassen
    func leisteAbgleichen() {
        leiste.statistik.aktiv = daten.statistikStufe > 0
        leiste.einstellungen.aktiv = feldOffen
        leiste.vergleich.aktiv = daten.vergleich
        leiste.vollbild.setzeSymbol(daten.istVollbild ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
        leiste.vollbild.toolTip = daten.istVollbild ? "Exit full screen (F)" : "Full screen (F)"
        leiste.abzeichen.live = daten.live
        if leisteOffen, leiste.frame.width != leiste.fittingSize.width { leiste.frame = leisteZiel() }
    }
    private func starteLive() {
        guard liveTimer == nil else { return }
        liveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.liveAbgleichen() }
    }
    /// jede Sekunde, solange etwas offen ist
    func liveAbgleichen() {
        guard istOffen else { return }
        if leisteOffen { leiste.abzeichen.live = daten.live; if leiste.frame.width != leiste.fittingSize.width { leiste.frame = leisteZiel() } }
        if feldOffen { einstellungsFenster.aktualisiereLive() }
    }

    // MARK: Einstellungen (einstellungen.swift)

    /// Einstellungen öffnen, optional gleich auf einer Seite („Quelle“, „Bild“ … – alte Reiternamen werden übersetzt)
    /// `von`: Rahmen (Wirt-Koordinaten), aus dem die Bühne heraus aufgeht (E aus dem Startbildschirm)
    func oeffneFeld(_ seite: String? = nil, animiert: Bool = true, von: CGRect? = nil) {
        guard let w = wirt else { return }
        Menue.offen?.schliesse()
        // aus dem Tab-Menü („Mehr“, E): die Einstellungen wachsen aus seinem Panel, das dabei in sie hinein ausblendet
        var ausMenue: CGRect? = animiert && !feldOffen && !menueOffen ? von : nil
        // vom Startbildschirm (Q → E): EIN Rahmen ändert seine Größe, die Inhalte gleiten (Bewegung.gleite)
        let ausStart = ausMenue != nil
        if menueOffen {
            if animiert && !feldOffen, let m = menue, let r = Bewegung.rahmen(m.karteAnsicht, in: w, sichtbar: true) { ausMenue = r }
            else { schliesseMenue(animiert: false) }
        }
        if leisteOffen { schliesseLeiste(animiert: false) }
        let f = einstellungsFenster
        if let seite { f.zeige(seite) } else { f.baue() }
        guard !feldOffen else { return }
        feldOffen = true; genFeld += 1
        // Hinweise/Toasts unten in der Mitte lägen über der Fußzeile der Einstellungen → weg, solange sie offen sind
        if let m = meldungAnsicht { meldungAnsicht = nil; genMeldung += 1; m.removeFromSuperview() }
        feldWechsel?(true)
        f.frame = w.bounds; f.autoresizingMask = [.width, .height]
        if animiert && f.superview !== w { f.alphaValue = 0 }
        if f.superview !== w { w.addSubview(f, positioned: .above, relativeTo: nil) }
        f.passeAn()
        f.layoutSubtreeIfNeeded()
        f.geoeffnet()
        leisteAbgleichen()
        grundAbgleichen(sofort: !animiert)
        // über dem Zustands-Bildschirm (28.11. spät): wie Q → E – EINE Hülle, sein Panel-Inhalt gleitet in die Einstellungen,
        // sein Seiteninhalt aus den Zellen; er selbst bleibt dahinter stehen
        let ausStatus: CGRect? = animiert && ausMenue == nil && statusSichtbar && startRahmen?() == nil ? statusRahmen(sichtbar: true) : nil
        if let von = ausMenue, ausStart {
            Bewegung.gleiteRein(f, inhalt: [f.karteAnsicht], rahmenAus: { [weak f] in f?.ohneRahmen = $0 }, von: von, wirt: w)
        } else if let von = ausStatus, let ziel = feldRahmen() {
            Bewegung.gleiteRein(f, inhalt: [f.karteAnsicht], rahmenAus: { [weak f] in f?.ohneRahmen = $0 }, von: von, wirt: w)
            let s = statusAnsicht
            Bewegung.gleiteRaus(s, inhalt: s.gleitInhalt, rahmenAus: { [weak s] in s?.gleitRahmen($0) }, nach: ziel, wirt: w, eigeneDeckkraft: true) {}
        } else if let von = ausMenue {
            if menueOffen { schliesseMenue(nach: Bewegung.rahmen(f.karteAnsicht, in: w)) }
            Bewegung.entfalte(f, skaliert: f.karteAnsicht, von: von, wirt: w)
        } else if animiert { Bewegung.oeffne(f, skaliert: f.karteAnsicht) } else {
            f.alphaValue = 1; f.karteAnsicht.alphaValue = 1
            f.inhalt(rein: true, beginn: 0, sofort: true)   // Seiteninhalt sofort in seinen Zellen (stand nach dem letzten Schließen draußen)
            statusVerdecken()
        }
        starteLive()
    }
    /// `nach`: Rahmen (Wirt-Koordinaten), in den die Bühne hineinläuft (Tab: zurück ins Menü)
    func schliesseFeld(animiert: Bool = true, nach: CGRect? = nil) {
        guard feldOffen else { return }
        feldOffen = false; genFeld += 1
        Menue.offen?.schliesse()
        let f = einstellungsFenster
        if f.window?.firstResponder is NSText { f.window?.makeFirstResponder(nil) }
        f.geschlossen()
        feldWechsel?(false)
        leisteAbgleichen()
        if !leisteOffen && !menueOffen { liveTimer?.invalidate(); liveTimer = nil }
        grundAbgleichen(sofort: !animiert)
        let gen = genFeld
        guard animiert else { f.removeFromSuperview(); return }
        let weg = { [weak self] in guard let self, self.genFeld == gen else { return }; f.removeFromSuperview(); f.alphaValue = 1 }
        // über dem Startbildschirm (Q, E, Esc): EIN Rahmen zieht sich auf sein Panel zusammen, die Inhalte gleiten
        let ueberStart = startRahmen?()
        if nach == nil, let ziel = ueberStart ?? (statusSichtbar ? statusRahmen() : nil), let w = wirt {
            let von = Bewegung.rahmen(f.karteAnsicht, in: w, sichtbar: true)
            Bewegung.gleiteRaus(f, inhalt: [f.karteAnsicht], rahmenAus: { [weak f] in f?.ohneRahmen = $0 }, nach: ziel, wirt: w, fertig: weg)
            if let von {
                if ueberStart != nil { startPanelKommt?(von) }
                else { let s = statusAnsicht; Bewegung.gleiteRein(s, inhalt: s.gleitInhalt, rahmenAus: { [weak s] in s?.gleitRahmen($0) }, von: von, wirt: w, eigeneDeckkraft: true) }
            }
        } else if let nach, let w = wirt { Bewegung.verwandle(f, skaliert: f.karteAnsicht, nach: nach, wirt: w, fertig: weg) }
        else { Bewegung.schliesse(f, skaliert: f.karteAnsicht, fertig: weg) }
    }

    /// alles zu: danach hängt keine Overlay-Ansicht mehr im Fenster
    func schliesse(animiert: Bool = true) {
        Menue.offen?.schliesse()
        schliesseMenue(animiert: animiert)
        schliesseFeld(animiert: animiert)
        schliesseLeiste(animiert: animiert)
        liveTimer?.invalidate(); liveTimer = nil
    }

    /// nach Vollbild-Wechsel oder Größenänderung
    func layout() {
        leisteAbgleichen()
        if leisteOffen { leiste.frame = leisteZiel() }
        if feldOffen { einstellungsFenster.frame = wirt?.bounds ?? einstellungsFenster.frame; einstellungsFenster.passeAn() }
        menue?.passeAn()
        meldungAnsicht.map { m in if let w = wirt { m.frame.origin = NSPoint(x: ((w.bounds.width - m.frame.width) / 2).rounded(), y: 60) } }
    }

    /// Werte haben sich außerhalb geändert (Tasten, Karte)
    func aktualisiere() {
        if let m = menue { m.werte = menueWerte() }
        leisteAbgleichen()
        // Seite Quelle: nur die geänderten Zeilen nachführen (einstellungen.swift, Live-Abgleich), sonst neu aufbauen
        if feldOffen { einstellungsFenster.abgleichen() }
    }

    // MARK: Profile

    func ladeProfil(_ p: Spielprofil) {
        Schnellwahl.vergiss()   // ein geladenes Profil ersetzt den gemerkten Vorher-Stand
        p.anwenden(auf: daten)
        Profilspeicher.aktiv = p.name
        daten.hinweis("Profile “\(p.name)” loaded")
        leisteAbgleichen()
        if feldOffen { einstellungsFenster.baue() }
    }
    private func zeigeProfilMenue() {
        let alle = Profilspeicher.alle()
        var e: [MenueEintrag] = alle.map { MenueEintrag(titel: $0.name, symbol: "gamecontroller", haken: $0.name == Profilspeicher.aktiv) }
        if alle.isEmpty { e.append(MenueEintrag(titel: "No profiles yet", an: false)) }
        e.append(.linie)
        e.append(MenueEintrag(titel: "Save current settings…", symbol: "plus"))
        let speichernIndex = e.count - 1
        Menue.zeige(an: leiste.profile, e, kopf: "Game profiles", breite: 240, wahl: { [unowned self] i in
            if i == speichernIndex { self.oeffneFeld("Profile"); self.einstellungsFenster.fokussiereName() }
            else if i < alle.count { self.ladeProfil(alle[i]) }
        }, zu: { [weak self] in self?.starteAusblenden() })
    }

    // MARK: Warten und Meldungen

    /// Zustands-Bildschirm über dem Bild (nil = weg). Liegt direkt über dem Spielbild – Leiste, Menü,
    /// Einstellungen, Startmenü und Intro bleiben darüber.
    /// Ein- und Ausblenden (0,25 s; bei „Bewegung reduzieren“ kürzer, in Vorschau-Bildern gar nicht)
    private var statusGen = 0
    private var statusGehtWeg = false
    private func statusBlende(_ ziel: CGFloat, fertig: (() -> Void)? = nil) {
        statusGen += 1
        let gen = statusGen, v = statusAnsicht
        guard !Bewegung.still, v.window != nil else { v.alphaValue = ziel; fertig?(); return }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = Bewegung.ruhig ? Bewegung.kurz : Bewegung.normal
            c.timingFunction = ziel > 0 ? Bewegung.kurve : Bewegung.weg
            v.animator().alphaValue = ziel
        }, completionHandler: { [weak self] in
            guard let self, self.statusGen == gen else { return }
            fertig?()
        })
    }
    func setzeStatus(_ inhalt: StatusBildInhalt?) {
        guard let w = wirt else { return }
        // Startbildschirm verbindet noch (Zeile mit Ladebalken): der Zustand wartet hinter ihm, bis er übergibt (statusFreigeben)
        if statusHalten { statusWartet = inhalt; return }
        guard let inhalt else {
            guard statusAnsicht.superview != nil, !statusGehtWeg else { return }
            statusGehtWeg = true
            // Zustand → Spiel: Grund, Linien und Beschriftung gehen MIT dem Zustands-Bildschirm (vorher erst danach)
            grundAbgleichen(dauer: Bewegung.normal)
            statusBlende(0) { [weak self] in
                guard let self else { return }
                self.statusGehtWeg = false
                self.statusAnsicht.removeFromSuperview(); self.statusAnsicht.alphaValue = 1
                self.grundDerEinstellungen()
            }
            return
        }
        statusAnsicht.inhalt = inhalt
        // war gerade am Ausblenden → wieder einblenden
        if statusGehtWeg, statusAnsicht.superview === w { statusGehtWeg = false; statusBlende(1); grundAbgleichen(); return }
        statusGehtWeg = false
        guard statusAnsicht.superview !== w else { return }
        statusEinhaengen(w)
        // (nach einem Wechsel zum Start können Panel-Teile und Seiteninhalt noch „draußen“ stehen)
        for t in statusAnsicht.panelTeile { t.layer?.removeAnimation(forKey: "bewegungDeck"); t.alphaValue = 1 }
        statusAnsicht.gleitRahmen(false)
        statusAnsicht.inhalt(rein: true, beginn: 0, sofort: true)
        statusVerdecken()   // kommt er unter offenen Einstellungen, wartet sein Inhalt, bis sie zugehen
        statusAnsicht.alphaValue = 0
        statusBlende(1)
        grundDerEinstellungen()
    }
    /// Einstellungen liegen ohne Bewegung über dem Zustands-Bildschirm: dessen Panel und Seiteninhalt stehen „draußen“
    /// (kommen beim Schließen der Einstellungen gleitend zurück, wie beim Startbildschirm)
    private func statusVerdecken() {
        guard statusAnsicht.superview != nil, feldOffen else { return }
        statusAnsicht.inhalt(rein: false, beginn: 0, sofort: true)
        for t in statusAnsicht.gleitInhalt { t.layer?.removeAnimation(forKey: "bewegungDeck"); t.alphaValue = 0 }
    }
    /// über dem gemeinsamen Grund und seinen Linien (wie Start und Einstellungen), unter allen anderen Bildschirmen
    private func statusEinhaengen(_ w: NSView) {
        statusAnsicht.frame = w.bounds
        statusAnsicht.autoresizingMask = [.width, .height]
        grundAbgleichen()   // Grund + Linien hängen jetzt sicher im Wirt
        if let l = grundDimmer.linien.superview === w ? grundDimmer.linien : nil { w.addSubview(statusAnsicht, positioned: .above, relativeTo: l) }
        else if let bild = w.subviews.first(where: { $0 is BildAnsicht }) { w.addSubview(statusAnsicht, positioned: .above, relativeTo: bild) }
        else { w.addSubview(statusAnsicht, positioned: .below, relativeTo: w.subviews.first) }
        statusAnsicht.layoutSubtreeIfNeeded()
    }
    // MARK: Start ↔ Zustand (28.11. spät, „wenn man in dieses Verbinden-Menü kommt, soll es animiert werden und nicht neu“)
    private var statusHalten = false
    private var statusWartet: StatusBildInhalt?
    /// Startbildschirm verbindet: Zustands-Bildschirm noch nicht zeigen, nur merken
    func statusZurueckhalten() {
        guard !statusHalten else { return }
        statusHalten = true
        statusWartet = nil
    }
    /// will die App gerade einen Zustands-Bildschirm zeigen (auch wenn er noch hinter dem Start wartet)?
    var statusGewuenscht: Bool { statusHalten ? statusWartet != nil : statusSichtbar }
    /// Start übergibt: der wartende Zustand übernimmt – aus `von` (Panel des Startbildschirms) mit EINER Hülle, die Inhalte
    /// gleiten (Bewegung.gleite, wie E ↔ Q); ohne `von` wie bisher eingeblendet. true = er gleitet herein
    @discardableResult func statusFreigeben(von: CGRect?, zeigen: Bool = true) -> Bool {
        guard statusHalten else { return false }
        statusHalten = false
        let inhalt = statusWartet; statusWartet = nil
        guard zeigen, let inhalt, let w = wirt else { return false }
        guard let von, !Bewegung.still, w.window != nil, statusAnsicht.superview !== w else { setzeStatus(inhalt); return false }
        statusAnsicht.inhalt = inhalt
        statusGehtWeg = false
        statusAnsicht.layer?.removeAnimation(forKey: "bewegungDeck")
        statusAnsicht.alphaValue = 1
        statusEinhaengen(w)
        grundDerEinstellungen()
        let s = statusAnsicht
        Bewegung.gleiteRein(s, inhalt: s.gleitInhalt, rahmenAus: { [weak s] in s?.gleitRahmen($0) }, von: von, wirt: w)
        return true
    }
    /// Ruhelage des Panels des Zustands-Bildschirms (Wirt-Koordinaten)
    func statusRahmen(sichtbar: Bool = false) -> CGRect? {
        guard let w = wirt, statusAnsicht.superview === w else { return nil }
        return Bewegung.rahmen(statusAnsicht.karteAnsicht, in: w, sichtbar: sichtbar)
    }
    /// Zustand → Start (Q, „Quelle wählen“): sein Panel läuft in `nach` (Panel des neuen Startbildschirms), die Inhalte gleiten
    func statusWeg(nach: CGRect) {
        guard let w = wirt, statusAnsicht.superview === w, !statusGehtWeg else { return }
        statusGehtWeg = true
        statusGen += 1
        let gen = statusGen, s = statusAnsicht
        Bewegung.gleiteRaus(s, inhalt: s.gleitInhalt, rahmenAus: { [weak s] in s?.gleitRahmen($0) }, nach: nach, wirt: w) { [weak self] in
            guard let self, self.statusGen == gen else { return }
            self.statusGehtWeg = false
            self.statusAnsicht.removeFromSuperview(); self.statusAnsicht.alphaValue = 1
            self.grundDerEinstellungen()
        }
    }
    var statusSichtbar: Bool { statusAnsicht.superview != nil && !statusGehtWeg }

    /// Kurze Meldung unten (für den macOS-Weg; im Metal-Weg zeichnet die App dasselbe Bild ins Metal-Bild)
    func meldung(_ text: String, art: HinweisArt = .auto, sekunden: Double = 2.5) {
        guard let w = wirt else { return }
        if let alt = meldungAnsicht { Bewegung.toastRaus(alt) { alt.removeFromSuperview() } }
        let sk = w.window?.backingScaleFactor ?? 2
        guard let b = Tafeln.hinweis(text, art: art, skala: sk) else { return }
        let s = NSSize(width: CGFloat(b.width) / sk, height: CGFloat(b.height) / sk)
        let v = NSImageView(image: NSImage(cgImage: b, size: s))
        v.frame = NSRect(x: ((w.bounds.width - s.width) / 2).rounded(), y: 60, width: s.width, height: s.height)
        v.autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
        w.addSubview(v, positioned: .above, relativeTo: nil)
        meldungAnsicht = v; genMeldung += 1
        Bewegung.toastRein(v)
        let gen = genMeldung
        DispatchQueue.main.asyncAfter(deadline: .now() + sekunden) { [weak self] in
            guard let self, self.genMeldung == gen, let m = self.meldungAnsicht else { return }
            self.meldungAnsicht = nil
            Bewegung.toastRaus(m) { m.removeFromSuperview() }
        }
    }
}
