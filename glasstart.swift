// glasstart.swift – Startbildschirm im Raster-Look (Entwurf R01): mittiges Panel mit drehendem gerastertem „b“, „Womit spielst du?“,
// drei Quellen-Zeilen mit Live-Zustand (gewählt = invertiert), „Starten“; ringsum Haarlinien-Raster, Controller-Sprite, „Zuletzt gespielt“ und Tipps.
// Klick auf eine Quelle verbindet sofort, Enter startet die markierte (kein Countdown, kein Auto-Start, keine Pfeiltasten).
import AppKit
import AVFoundation
import IOKit

// MARK: - Daten für den Startbildschirm

struct QuellenStatus: Equatable {
    enum Punkt { case bereit, wartet, aus }
    var punkt: Punkt = .aus
    var zeile = ""
    var unter = ""
}

enum StartAktion: Equatable {
    case quelle(String)        // Kachel wählen
    case karteTesten           // Capture Card starten, der Kartentest läuft dann von selbst
    case vollbildStart
    case gefuehl(Int)          // 0 Schnell, 1 Ausgewogen, 2 Flüssig
    case reiter(String)        // Einstellungen mit diesem Reiter öffnen
}

struct StartTipp: Equatable {
    var symbol: String
    var titel: String
    var text: String
    var knopf: String
    var haupt: Bool
    var aktion: StartAktion
}

struct VerlaufEintrag: Codable, Equatable {
    var quelle: String          // "karte" | "ps" | "xbox"
    var name: String            // Spielprofil oder Name der Quelle
    var datum: Date
}

struct StartZustand: Equatable {
    var quellen: [QuellenStatus] = [QuellenStatus(), QuellenStatus(), QuellenStatus()]
    var tipps: [StartTipp] = []
    var verlauf: [VerlaufEintrag] = []
}

/// „Zuletzt gespielt“: kleine Liste in den Benutzereinstellungen (neueste zuerst)
enum Spielverlauf {
    private static let schluessel = "spielverlauf"
    static func alle() -> [VerlaufEintrag] {
        guard let d = ud.data(forKey: schluessel) else { return [] }
        return (try? JSONDecoder().decode([VerlaufEintrag].self, from: d)) ?? []
    }
    static func merke(quelle: String, name: String) {
        var l = alle().filter { !($0.quelle == quelle && anzeige($0) == name) }
        l.insert(VerlaufEintrag(quelle: quelle, name: name, datum: Date()), at: 0)
        if let d = try? JSONEncoder().encode(Array(l.prefix(10))) { ud.set(d, forKey: schluessel) }
    }
    static func quellenName(_ id: String) -> String { id == "ps" ? "PlayStation" : (id == "xbox" ? "Xbox" : "Capture Card") }
    /// kurzes Etikett rechts in der Liste (2.12.): „Card“, „PS“, „Xbox“
    static func quellenKurz(_ id: String) -> String { id == "ps" ? "PS" : (id == "xbox" ? "Xbox" : "Card") }
    /// angezeigter Name: früher gemerkte lange Kartennamen („Live Gamer Ultra 2.1“) kurz („Ultra 2.1“)
    static func anzeige(_ e: VerlaufEintrag) -> String {
        guard e.quelle == "karte", let m = Kartenwissen.modelle.first(where: { $0.name == e.name }) else { return e.name }
        return m.kurzname
    }
    /// „heute“, „gestern“, Wochentag (bis 6 Tage), sonst „3.11.“
    static func tagText(_ d: Date, jetzt: Date = Date()) -> String {
        let k = Calendar.current
        if k.isDate(d, inSameDayAs: jetzt) { return "today" }
        if let g = k.date(byAdding: .day, value: -1, to: jetzt), k.isDate(d, inSameDayAs: g) { return "yesterday" }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US")
        let tage = k.dateComponents([.day], from: k.startOfDay(for: d), to: k.startOfDay(for: jetzt)).day ?? 99
        f.dateFormat = tage < 7 ? "EEEE" : "MMM d"
        return f.string(from: d)
    }
}

// MARK: - Dein Mac

struct MacDaten {
    var modell: String, chip: String, ramGB: Int, pKerne: Int, eKerne: Int, gpuKerne: Int, maxHz: Int, hdr: Bool

    static let jetzt = MacDaten.lesen()

    var zeile: String { [modell, chip, ramGB > 0 ? "\(ramGB) GB" : ""].filter { !$0.isEmpty }.joined(separator: " · ") }
    var kerne: String {
        var t: [String] = []
        if pKerne > 0 { t.append("\(pKerne) performance" + (eKerne > 0 ? " + \(eKerne) efficiency cores" : " cores")) }
        if gpuKerne > 0 { t.append("\(gpuKerne) GPU cores") }
        return t.joined(separator: " · ")
    }
    /// Fähigkeiten für die kleinen Chips (Text, erfüllt)
    func faehigkeiten(kartenGbit: Double?) -> [(String, Bool)] {
        var l: [(String, Bool)] = []
        l.append((gpuKerne >= 30 ? "4K frame gen" : (gpuKerne >= 14 ? "1440p frame gen" : "1080p frame gen"), true))
        l.append(("\(maxHz) Hz display", maxHz >= 120))
        l.append((hdr ? "HDR display" : "No HDR display", hdr))
        if let g = kartenGbit, g > 0 { l.append((gbitText(g), g >= 9.5)) }
        else { l.append(("\(ramGB) GB memory", ramGB >= 16)) }
        return l
    }

    private static func zahl(_ n: String) -> Int {
        var v: Int64 = 0, s = MemoryLayout<Int64>.size
        return sysctlbyname(n, &v, &s, nil, 0) == 0 ? Int(v) : 0
    }
    private static func text(_ n: String) -> String {
        var s = 0
        guard sysctlbyname(n, nil, &s, nil, 0) == 0, s > 0 else { return "" }
        var b = [CChar](repeating: 0, count: s)
        guard sysctlbyname(n, &b, &s, nil, 0) == 0 else { return "" }
        return String(cString: b)
    }
    static func lesen() -> MacDaten {
        // Modell: „MacBook Pro (16-inch, Nov 2023)“ → „MacBook Pro 16″“
        var modell = ""
        let produkt = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        if produkt != 0 {
            if let d = IORegistryEntryCreateCFProperty(produkt, "product-name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data {
                let roh = String(decoding: d.prefix { $0 != 0 }, as: UTF8.self)
                modell = roh.components(separatedBy: " (").first ?? roh
                if let r = roh.range(of: #"\d+(\.\d+)?-inch"#, options: .regularExpression) {
                    modell += " " + roh[r].replacingOccurrences(of: "-inch", with: "″")
                }
            }
            IOObjectRelease(produkt)
        }
        if modell.isEmpty { modell = text("hw.model") }
        let chip = text("machdep.cpu.brand_string").replacingOccurrences(of: "Apple ", with: "")
        var gpu = 0
        let agx = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"))
        if agx != 0 {
            gpu = (IORegistryEntryCreateCFProperty(agx, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue ?? 0
            IOObjectRelease(agx)
        }
        let hz = NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
        let hdr = NSScreen.screens.contains { $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.01 }
        return MacDaten(modell: modell, chip: chip, ramGB: Int((Double(zahl("hw.memsize")) / 1_073_741_824).rounded()),
                        pKerne: zahl("hw.perflevel0.physicalcpu"), eKerne: zahl("hw.perflevel1.physicalcpu"), gpuKerne: gpu, maxHz: max(hz, 60), hdr: hdr)
    }
}

// MARK: - Raster-Startbildschirm (Entwurf R01)

/// eine Quelle als Zeile der Liste (gewählt = invertiert)
private final class QuellZeile: KlickSteuer {
    let nr: Int, titel: String
    var status = QuellenStatus() { didSet { needsDisplay = true; punktSetzen() } }
    var gewaehlt = false { didSet { if gewaehlt != oldValue { Bewegung.ueberblende(self) }; needsDisplay = true; punktSetzen() } }
    var zuletzt = false { didSet { needsDisplay = true } }
    var letzte = false
    var doppelt: (() -> Void)?
    /// nach dem Klick: Fortschritt der Verbindung (Text statt Zustand, Sekunden rechts, Balken als unterer Rand)
    var lade: Ladestand? { didSet {
        if (lade == nil) != (oldValue == nil) { balken.isHidden = lade == nil; punktSetzen() }
        balken.stand = lade
        needsDisplay = true
    } }
    private let live = LivePunkt(frame: NSRect(x: 0, y: 0, width: 6, height: 6))
    private let balken = LadeBalken(frame: .zero)
    /// erstes Bild da: Balken in einem Zug voll (Core Animation)
    func ladenVollenden(dauer: Double) { balken.vollenden(dauer: dauer) }
    init(_ nr: Int, _ titel: String) {
        self.nr = nr; self.titel = titel
        super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = true
        setAccessibilityRole(.radioButton); setAccessibilityLabel(titel)
        addSubview(live)
        balken.isHidden = true
        balken.takt = { [weak self] in
            guard let self, let l = self.lade, l.sekunden != self.sekundenGezeichnet else { return }
            self.needsDisplay = true
        }
        addSubview(balken)
    }
    private var sekundenGezeichnet = -1
    required init?(coder: NSCoder) { fatalError() }
    override func mouseUp(with e: NSEvent) {
        if e.clickCount == 2, gedrueckt { gedrueckt = false; doppelt?(); return }
        super.mouseUp(with: e)
    }
    /// grüner Live-Punkt nur bei der Capture Card, wenn sie bereit ist
    private var istLive: Bool { nr == 0 && status.punkt == .bereit && lade == nil }
    private func punktSetzen() {
        live.isHidden = !istLive
        live.farbe = gewaehlt ? Stil.farbe(0x2E9A1E) : Raster.gruen
        balken.invertiert = gewaehlt
        balken.grundFarbe = gewaehlt ? Raster.text : Raster.panel
    }
    override func layout() {
        super.layout()
        live.frame = NSRect(x: bounds.maxX - 22, y: (bounds.midY - 3).rounded(), width: 6, height: 6)
        balken.frame = NSRect(x: 0, y: bounds.maxY - 2, width: bounds.width, height: 2)
    }
    override func druckWirkung(_ unten: Bool) {}
    /// Auslösen (28.11.): die Zeile wird invertiert, der Ladebalken startet – dazu wischt einmal ein Pixelmuster nach links
    override func ausgeloest() {
        DispatchQueue.main.async { [weak self] in self?.wische() }   // erst nach dem Wählen (Farbe der invertierten Zeile)
    }
    private func wische() {
        guard let l = Mikro.ebene(self), Mikro.bewegt else { return }
        guard let z = Mikro.deckel(self, "wisch", { $0.masksToBounds = true }) else { return }
        z.frame = l.bounds
        let m: CALayer
        if let a = z.sublayers?.first { m = a } else { m = CALayer(); m.actions = Mikro.ohneAktion; m.anchorPoint = .zero; m.magnificationFilter = .nearest; z.addSublayer(m) }
        let mw = (bounds.width * 0.45).rounded()
        m.contents = Mikro.pixelMuster(NSSize(width: mw, height: bounds.height), skala: Mikro.skala(self), farbe: gewaehlt ? .black : .white)
        m.bounds = CGRect(x: 0, y: 0, width: mw, height: l.bounds.height)
        m.position = CGPoint(x: -mw, y: 0)
        Mikro.spiele(m, "position", [CGPoint(x: bounds.width, y: 0), CGPoint(x: -mw, y: 0)].map { NSValue(point: $0) }, dauer: 0.25,
                     kurve: CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1), name: "wisch")
        Mikro.spiele(m, "opacity", [0.55, 0.55, 0], zeiten: [0, 0.6, 1], dauer: 0.25, name: "wischO")
    }
    override func zeichne() {
        let w = bounds.width
        if gewaehlt { (gedrueckt || schwebt ? Raster.gewaehltSchwebt : Raster.text).setFill(); bounds.fill() }
        else if gedrueckt { Raster.druckFlaeche.setFill(); bounds.fill() }
        else if schwebt { Raster.schwebeFlaeche.setFill(); bounds.fill() }
        if !letzte && !gewaehlt { Raster.trenner.setFill(); NSRect(x: 0, y: bounds.maxY - 1, width: w, height: 1).fill() }
        let ink: NSColor = gewaehlt ? .black : Raster.text
        let grau: NSColor = gewaehlt ? NSColor.black.withAlphaComponent(0.58) : Raster.grau
        let mono: NSColor = gewaehlt ? NSColor.black.withAlphaComponent(0.55) : Raster.mono
        let m = bounds.midY
        Raster.beschrift(String(format: "%02d", nr + 1), x: 16, mitteY: m, farbe: mono)
        Raster.zeile(titel, Raster.schrift(14), ink, x: 42, mitteY: m, breite: 108, kern: -0.07)
        // verbindet gerade: „Übernehme Capture Card …“ hell, Stufe grau, rechts die Sekunden
        if let l = lade {
            sekundenGezeichnet = l.sekunden
            let rechts = w - 16 - Raster.beschrift(Ladestand.sekundenText(l.sekunden), x: w - 16, mitteY: m, ausrichtung: 1, groesse: 9, farbe: ink)
            let a = NSMutableAttributedString(string: l.text, attributes: [.font: Raster.schrift(11.5), .foregroundColor: ink])
            if !l.stufen.isEmpty { a.append(NSAttributedString(string: " · " + String(format: "%02d / %02d", min(l.stufe, l.stufen.count - 1) + 1, l.stufen.count), attributes: [.font: Raster.schrift(11.5), .foregroundColor: grau])) }
            let ab = NSMutableParagraphStyle(); ab.lineBreakMode = .byTruncatingTail
            a.addAttribute(.paragraphStyle, value: ab, range: NSRange(location: 0, length: a.length))
            let f = Raster.schrift(11.5), h = ceil(f.ascender - f.descender + f.leading)
            let b = rechts - 12 - 154
            if b > 10 { a.draw(with: NSRect(x: 154, y: (m - h / 2).rounded(), width: b, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]) }
            return
        }
        // rechts: Live-Punkt (Karte bereit), Warten-Quadrat oder „Remote“/„USB“; davor ggf. „Zuletzt“
        var rechts = w - 16
        if istLive { rechts = w - 22 }
        else if status.punkt == .wartet {
            let q = NSRect(x: w - 22, y: (m - 3).rounded(), width: 6, height: 6)
            ink.setStroke(); let p = NSBezierPath(rect: q.insetBy(dx: 0.5, dy: 0.5)); p.lineWidth = 1; p.stroke()
            rechts = w - 22
        } else {
            let t = nr == 0 ? "USB" : "Remote"
            rechts -= Raster.beschrift(t, x: w - 16, mitteY: m, ausrichtung: 1, groesse: 9, farbe: mono)
        }
        if zuletzt { rechts -= 12 + Raster.beschrift("Last", x: rechts - 12, mitteY: m, ausrichtung: 1, groesse: 9, farbe: mono) }
        // Zustand: „Live Gamer Ultra 2.1 bereit · 4K · 60 Hz · HDR“ (Zeile hell, Rest grau)
        let a = NSMutableAttributedString(string: status.zeile, attributes: [.font: Raster.schrift(11.5), .foregroundColor: ink])
        if !status.unter.isEmpty { a.append(NSAttributedString(string: " · " + status.unter, attributes: [.font: Raster.schrift(11.5), .foregroundColor: grau])) }
        let ab = NSMutableParagraphStyle(); ab.lineBreakMode = .byTruncatingTail
        a.addAttribute(.paragraphStyle, value: ab, range: NSRange(location: 0, length: a.length))
        let f = Raster.schrift(11.5), h = ceil(f.ascender - f.descender + f.leading)
        let b = rechts - 12 - 154
        if b > 10 { a.draw(with: NSRect(x: 154, y: (m - h / 2).rounded(), width: b, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]) }
    }
}

/// einzelner grüner Live-Punkt (pulsiert ruhig, außer bei „Bewegung reduzieren“)
final class LivePunkt: NSView {
    var farbe = Raster.gruen { didSet { needsDisplay = true } }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) { farbe.setFill(); bounds.fill() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let l = layer, window != nil, !Bewegung.still, !Bewegung.ruhig else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1; a.toValue = 0.3; a.duration = 1.2; a.autoreverses = true; a.repeatCount = .infinity
        a.timingFunction = Bewegung.kurve
        l.add(a, forKey: "live")
    }
}

/// Eintrag unter „Zuletzt gespielt“ (eine Textzeile)
private final class VerlaufZeile: KlickSteuer {
    let eintrag: VerlaufEintrag, jetzt: Date
    init(_ e: VerlaufEintrag, jetzt: Date) {
        eintrag = e; self.jetzt = jetzt
        super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = true
        setAccessibilityRole(.button); setAccessibilityLabel(Spielverlauf.anzeige(e))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func zeichne() {
        if schwebt || gedrueckt { (gedrueckt ? Raster.druckFlaeche : Raster.schwebeFlaeche).setFill(); bounds.fill() }
        // 2.12.: Etikett kurz („Card · Today“); heißt der Eintrag schon wie die Quelle („PlayStation“), nur der Tag
        let name = Spielverlauf.anzeige(eintrag)
        let tag = Spielverlauf.tagText(eintrag.datum, jetzt: jetzt)
        let wieQuelle = name == Spielverlauf.quellenName(eintrag.quelle) || name.lowercased() == "capture card"
        let q = wieQuelle ? tag : Spielverlauf.quellenKurz(eintrag.quelle) + " · " + tag
        let qb = Raster.beschriftBreite(q, groesse: 9)
        // Name nie abgeschnitten: passt er nicht, wird die Schrift etwas kleiner (bis 10 pt)
        let platz = bounds.width - qb - 14
        var groesse: CGFloat = 13
        while groesse > 10 && Zeichnen.groesse(name, Raster.schrift(groesse, .light)).width > platz { groesse -= 0.5 }
        Raster.zeile(name, Raster.schrift(groesse, .light), Raster.text, x: 0, mitteY: bounds.midY, breite: platz)
        Raster.beschrift(q, x: bounds.maxX, mitteY: bounds.midY, ausrichtung: 1, groesse: 9)
        Raster.trenner.setFill(); NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }
}

final class StartKarte: Flipped {
    /// Quelle starten: id ("karte" | "ps" | "xbox") und optional ein Spielprofil aus „Zuletzt gespielt“
    var gewaehlt: ((String, String?) -> Void)?
    var einstellungen: (() -> Void)?
    var aktion: ((StartAktion) -> Void)?
    /// holt den aktuellen Zustand (Karte, Konsolen, Tipps) – alle 2 s
    var zustandHolen: (() -> StartZustand)?
    var zurueck: (() -> Void)? { didSet { beschriftungen() } }
    /// Zahl der bisher angekommenen Bilder; steigt sie, wird der schwarze Grund etwas durchsichtiger (Spielbild scheint durch)
    var bildZaehler: (() -> Int)?
    /// Uhrzeit (Vorschau setzt eine feste)
    var jetzt: () -> Date = { Date() } { didSet { baueNeben() } }
    /// nur geänderte Texte der Quellen → Zeilen an Ort und Stelle neu zeichnen (Schweben bleibt); sonst Nebenfelder neu
    var zustand: StartZustand { didSet {
        guard zustand != oldValue else { return }
        for (k, q) in zip(zeilen, zustand.quellen) where k.status != q { k.status = q }
        if zustand.tipps != oldValue.tipps || zustand.verlauf != oldValue.verlauf { baueNeben() }
        beschriftungen()
    } }

    private static let ids = ["karte", "ps", "xbox"]
    private static let namen = ["Capture Card", "PlayStation", "Xbox"]

    private let mac: MacDaten
    private let kartenGbit: Double?
    private let raster = RasterGrund()
    /// Pixel-Haufen und Beschriftungen (eigene Ansicht, damit sie beim Aufbau nach dem Intro getrennt einblenden)
    private let rasterZusatz = RasterGrund()
    /// wachsender Panel-Rand beim Aufbau
    private let aufbauRahmen = AufbauRahmen()
    private let kopfText = PunktAnsicht(NSRect(x: 0, y: 0, width: 480, height: 40)) { r in
        Raster.beschrift("Fig. 01", x: 16, mitteY: 20)
        Raster.beschrift("b / 360°", x: r.maxX - 16, mitteY: 20, ausrichtung: 1)
    }
    /// Teile im Panel, die beim Aufbau gestaffelt kommen: Ansicht, logischer Rahmen, Beginn (s)
    private var modalTeile: [(NSView, NSRect, Double)] = []
    private let panel = RasterPanel(frame: NSRect(x: 0, y: 0, width: 480, height: 622))
    private let logoZelle = RasterZelle(frame: .zero)
    private let logo = PunktSprite("bypass-logo-sheet", bilder: 24, dauer: 6)
    private let padZelle = RasterZelle(frame: .zero)
    private let pad: PunktSprite = { let p = PunktSprite("bypass-controller-sheet", bilder: 24, dauer: 7); p.alphaValue = 0.35; return p }()   // Deko: zurückhaltend
    private let start = RasterKnopf("Start", .haupt)
    private var zeilen: [QuellZeile] = []
    /// „Zuletzt gespielt“ (linke obere Zelle) und Tipps (rechte obere Zelle), in logischen Maßen
    private var neben: [(NSView, NSRect)] = []
    /// Zellen links oben und rechts oben (schneiden ab: der Seiteninhalt gleitet aus ihnen hinaus und in sie hinein)
    private let nebenLinks = RasterZelle(frame: .zero), nebenRechts = RasterZelle(frame: .zero)
    private static let zelleLinks = NSRect(x: 81, y: 65, width: 279, height: 310), zelleRechts = NSRect(x: 841, y: 65, width: 279, height: 310)
    private var index = 0
    private let letzte: String?
    private var profilWunsch: String?
    private var takt: Timer?
    private var zustandTakt: Timer?
    private var grund: CGFloat = 1
    private var ersteBilder: Int?
    /// nach dem Klick: Fortschritt in der gewählten Zeile (alle 0,25 s geholt)
    private var ladeTakt: Timer?

    // logische Fläche wie im Entwurf (1200 × 750); das Intro zeichnet dieselben Linien
    static let linienSenkrecht: [CGFloat] = [80, 360, 840, 1120]
    static let linienWaagerecht: [(CGFloat, Bool)] = [(64, false), (375, true), (686, false)]
    static let kreuzPunkte = [NSPoint(x: 80, y: 64), NSPoint(x: 1120, y: 64), NSPoint(x: 80, y: 686), NSPoint(x: 1120, y: 686)]
    private let modal = NSRect(x: 360, y: 64, width: 480, height: 622)
    private let kopfH: CGFloat = 262
    /// Oberkante der Quellen-Liste im Panel
    private let listeY: CGFloat = 392

    init(letzte: String?, bildLaeuft: Bool, zustand: StartZustand, mac: MacDaten = .jetzt, kartenGbit: Double? = nil) {
        self.letzte = letzte; self.zustand = zustand; self.mac = mac; self.kartenGbit = kartenGbit
        index = StartKarte.ids.firstIndex(of: letzte ?? "karte") ?? 0
        grund = bildLaeuft ? 0 : 1
        super.init(frame: NSRect(x: 0, y: 0, width: 1200, height: 750))
        wantsLayer = true   // feste Ebene: Panels hängen von Anfang an darunter (Bewegung.verwandle, Sprung-Fehler 27.11.)
        raster.senkrecht = StartKarte.linienSenkrecht.map { .init(pos: $0) }
        raster.waagerecht = StartKarte.linienWaagerecht.map { .init(pos: $0.0, gestrichelt: $0.1) }
        raster.kreuze = StartKarte.kreuzPunkte
        raster.grund = deckkraft
        raster.teile = .linien
        raster.fuellen = false   // Schwarz kommt vom gemeinsamen Grund (Overlay.grundAbgleichen)
        raster.nurVorschau = true   // im Betrieb stehen die Linien fest im Wirt (GrundDimmer.linien)
        addSubview(raster)
        rasterZusatz.teile = .zusatz
        rasterZusatz.haufenNurVorschau = true   // im Betrieb EINE feste Haufen-Ebene im Wirt (GrundDimmer.haufen, 30.11.)
        rasterZusatz.grund = deckkraft
        addSubview(rasterZusatz)
        padZelle.addSubview(pad); addSubview(padZelle)
        addSubview(nebenLinks); addSubview(nebenRechts)
        addSubview(panel)
        aufbauRahmen.isHidden = true
        addSubview(aufbauRahmen)
        logoZelle.addSubview(logo); addSubview(logoZelle)
        baueModal()
        baueNeben()
        beschriftungen()
        markiere(); passeAn()
        if grund > 0 {
            takt = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        }
        zustandTakt = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, let z = self.zustandHolen?() else { return }
            self.zustand = z
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    /// für die Wechsel-Bewegung (glas.swift, Bewegung.verwandle): das Panel und was mit ihm mitläuft (das „b“ liegt daneben)
    var karteAnsicht: NSView { panel }
    var karteBegleiter: [NSView] { [logoZelle] }
    /// Wechsel E ↔ Q (Bewegung.gleite): was seitlich gleitet, und Fläche + Außenrand des Panels aus/an
    var gleitInhalt: [NSView] { [panel, logoZelle] }
    func gleitRahmen(_ aus: Bool) { panel.nurInhalt = aus }
    func halt() { if aufbauZeit != nil { zeigeAufbau(nil) }; takt?.invalidate(); takt = nil; zustandTakt?.invalidate(); zustandTakt = nil; ladeTakt?.invalidate(); ladeTakt = nil }

    /// Quelle verbindet: gewählte Zeile zeigt den Fortschritt (unbestimmt, bis die ersten echten Stufen kommen); keine Klicks mehr
    func zeigeLaden(_ holen: @escaping () -> Ladestand?) {
        let z = zeilen[index]
        let anfang = Ladestand(text: StartKarte.ids[index] == "karte" ? "Connecting to the capture card …" : "Connecting …", seit: CACurrentMediaTime())
        z.lade = holen() ?? anfang
        verbindet = true
        beschriftungen()
        guard !Bewegung.still else { return }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak z] _ in if let z, let l = holen() { z.lade = l } }
        RunLoop.main.add(t, forMode: .common)
        ladeTakt = t
    }
    /// Übergabe ans Spiel (28.11. spät): erstes Bild ist da → Balken in `voll` s ganz voll, dann gehen Panel und Seiteninhalt
    /// in `dauer` s weg (EINE Deckkraft-Bewegung der ganzen Ansicht + leichtes Kleinerwerden des Panels, alles Core Animation,
    /// kein Takt, kein Neuzeichnen). `fertig`: danach (Ansicht entfernen)
    func uebergabe(voll: Double = 0.12, dauer: Double = 0.22, fertig: @escaping () -> Void) {
        halt()
        if zeilen.indices.contains(index) { zeilen[index].ladenVollenden(dauer: voll) }
        guard !Bewegung.still, window != nil, let l = layer else { fertig(); return }
        let jetzt = l.convertTime(CACurrentMediaTime(), from: nil)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock(fertig)
        l.removeAnimation(forKey: "bewegungDeck")
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = NSNumber(value: Float(l.presentation()?.opacity ?? 1)); a.toValue = 0
        a.beginTime = jetzt + voll; a.duration = dauer; a.fillMode = .backwards
        a.timingFunction = Bewegung.weg
        alphaValue = 0
        l.add(a, forKey: "uebergabe")
        if !Bewegung.ruhig, let pl = panel.layer {
            let s = CABasicAnimation(keyPath: "transform")
            let t0 = pl.transform
            s.fromValue = NSValue(caTransform3D: t0); s.toValue = NSValue(caTransform3D: Bewegung.skala(pl, 0.98))
            s.beginTime = pl.convertTime(CACurrentMediaTime(), from: nil) + voll; s.duration = dauer; s.fillMode = .both; s.isRemovedOnCompletion = false
            s.timingFunction = Bewegung.weg
            pl.add(s, forKey: "uebergabeSkala")
        }
        CATransaction.commit()
    }
    /// Vorschau: Zeile mit festem Stand
    /// Messlauf (--wechsel-echt): Zeile lädt wie im Betrieb (laufender Balken), fester Stand
    func zeigeLadenVorschauLaufend(_ l: Ladestand) { zeigeLaden { l } }
    func zeigeLadenVorschau(_ l: Ladestand) { zeilen[index].lade = l; verbindet = true; beschriftungen() }
    private(set) var verbindet = false
    /// beim Verbinden gehen Klicks durch (Doppelklick aufs Bild = Vollbild)
    override func hitTest(_ p: NSPoint) -> NSView? { verbindet ? nil : super.hitTest(p) }

    /// Kachel von außen wählen (Tipp, „Zuletzt gespielt“)
    func waehleKachel(_ id: String) {
        guard let n = StartKarte.ids.firstIndex(of: id) else { return }
        index = n; markiere()
    }

    /// Schwarz bleibt Schwarz; läuft schon ein Spielbild, scheint es leicht durch
    var deckkraft: CGFloat { 0.55 + 0.45 * grund }   // über laufendem Spiel so dunkel wie die Einstellungen (0,55)

    // MARK: Aufbau

    private func baueModal() {
        let k = panel.inhalt
        k.bounds = NSRect(x: 0, y: 0, width: modal.width, height: modal.height)
        let kopfH = self.kopfH, listeY = self.listeY
        // Kopf mit dem drehenden „b“ (eigene Ebene darüber): Trennlinie im Panel (beim Aufbau: wachsende Ebene)
        panel.zeichne = { [weak self] r in
            guard self?.panel.rahmen ?? true else { return }
            Raster.rand.setFill(); NSRect(x: 0, y: kopfH - 1, width: r.width, height: 1).fill()
        }
        // Beschriftungen, Titel, Absatz und Rahmen der Liste als eigene Ansichten (beim Aufbau gestaffelt)
        kopfText.frame = NSRect(x: 0, y: 0, width: 480, height: 40)
        k.addSubview(kopfText)
        let titel = PunktAnsicht(NSRect(x: 0, y: 0, width: 480, height: 32)) { _ in
            Zeichnen.text("What are you playing on?", Raster.schrift(26, .light), Raster.text, x: 24, mitteY: 16, kern: -0.52)
        }
        let absatz = PunktAnsicht(NSRect(x: 0, y: 0, width: 480, height: 44)) { _ in
            Raster.absatz("Switch anytime with Q.", Raster.schrift(13), Raster.grau,
                          in: NSRect(x: 24, y: 0, width: 380, height: 44), zeilenhoehe: 20)
        }
        let listeRahmen = PunktAnsicht(NSRect(x: 0, y: 0, width: 432, height: 140)) { r in Raster.flaeche(r, nil) }
        for (v, r, b) in [(titel, NSRect(x: 0, y: kopfH + 28, width: 480, height: 32), 0.30),
                          (absatz, NSRect(x: 0, y: kopfH + 28 + 32 + 8, width: 480, height: 44), 0.36),
                          (listeRahmen, NSRect(x: 24, y: listeY, width: 432, height: 140), 0.42)] as [(NSView, NSRect, Double)] {
            v.frame = r; k.addSubview(v); modalTeile.append((v, r, b))
        }
        for n in 0..<3 {
            let z = QuellZeile(n, StartKarte.namen[n])
            z.frame = NSRect(x: 25, y: listeY + 1 + CGFloat(n) * 46, width: 430, height: 46)
            z.letzte = n == 2
            z.status = zustand.quellen.indices.contains(n) ? zustand.quellen[n] : QuellenStatus()
            z.zuletzt = letzte == StartKarte.ids[n]
            z.klick = { [unowned self] in self.klick(n) }
            z.doppelt = { [unowned self] in self.index = n; self.markiere(); self.waehle() }
            zeilen.append(z); k.addSubview(z)
            modalTeile.append((z, z.frame, 0.46 + 0.06 * Double(n)))
        }
        start.kuerzel = "↵"
        start.frame = NSRect(x: 24, y: listeY + 140 + 22, width: 432, height: 42)
        start.klick = { [unowned self] in self.waehle() }
        k.addSubview(start)
        modalTeile.append((start, start.frame, 0.66))
    }

    /// „Zuletzt gespielt“ links oben, Tipps rechts oben (nur echte Aktionen, keine Einstellungen vom Start aus)
    private func baueNeben() {
        for (v, _) in neben { v.removeFromSuperview() }
        neben = []
        func setze(_ v: NSView, _ r: NSRect) { neben.append((v, r)); nebenZelle(r).addSubview(v) }
        // Zuletzt gespielt
        let jetzt = self.jetzt()
        let verlauf = Array(zustand.verlauf.prefix(3))
        setze(PunktAnsicht(NSRect(x: 0, y: 0, width: 248, height: 30)) { r in
            Raster.beschrift("Recently played", x: 0, mitteY: 8)
            if verlauf.isEmpty { Raster.zeile("Nothing played yet.", Raster.schrift(12), Raster.grau, x: 0, mitteY: 26, breite: r.width) }
        }, NSRect(x: 96, y: 82, width: 248, height: 36))
        for (n, e) in verlauf.enumerated() {
            let v = VerlaufZeile(e, jetzt: jetzt)
            v.klick = { [unowned self] in
                self.waehleKachel(e.quelle)
                self.profilWunsch = Profilspeicher.alle().contains { $0.name == e.name } ? e.name : nil
            }
            setze(v, NSRect(x: 96, y: 100 + CGFloat(n) * 30, width: 248, height: 30))
        }
        // Tipps
        var y: CGFloat = 136
        for (n, t) in zustand.tipps.prefix(2).enumerated() {
            let ab = NSMutableParagraphStyle(); ab.minimumLineHeight = 17; ab.maximumLineHeight = 17
            let th = ceil((t.text as NSString).boundingRect(with: NSSize(width: 248, height: 200), options: [.usesLineFragmentOrigin],
                                                            attributes: [.font: Raster.schrift(11.5), .paragraphStyle: ab]).height)
            let h = 16 + 22 + th
            if n > 0 && y + h + 8 + 28 > 362 { break }   // nur, was in die Zelle über der gestrichelten Linie passt
            setze(PunktAnsicht(NSRect(x: 0, y: 0, width: 248, height: h)) { r in
                Raster.beschrift(String(format: "Tip %02d", n + 1), x: 0, mitteY: 6)
                Raster.zeile(t.titel, Raster.schrift(14, .light), Raster.text, x: 0, mitteY: 27, breite: r.width, kern: -0.1)
                Raster.absatz(t.text, Raster.schrift(11.5), Raster.grau, in: NSRect(x: 0, y: 38, width: r.width, height: th + 2), zeilenhoehe: 17)
            }, NSRect(x: 856, y: y, width: 248, height: h))
            y += h + 8
            if case .reiter = t.aktion { y += 10; continue }
            let kn = RasterKnopf(t.knopf, .neben)
            kn.klick = { [unowned self] in self.aktion?(t.aktion) }
            setze(kn, NSRect(x: 856, y: y, width: min(248, kn.breite), height: 28))
            y += 28 + 18
        }
        passeAn()
    }

    /// Ecken-Beschriftung und Live-Angaben in den Zellen
    private func beschriftungen() {
        let q = zustand.quellen
        let ps = q.count > 1 ? q[1] : QuellenStatus()
        let karte = q.first ?? QuellenStatus()
        let signal = karte.punkt == .bereit ? karte.unter : "No signal"
        rasterZusatz.beschriftungen = [
            .init(text: "Console on Mac", x: 96, y: 20),
            .init(text: "01 / 03", x: 1104, y: 20, ausrichtung: 1),
            // untere Reihe auf derselben Höhe wie die gemeinsame Beschriftung in der Mitte (GrundDimmer.fuss) und wie in E
            .init(text: "@bypass", x: 96, y: GrundDimmer.fussY),
            .init(text: "Start / choose source", x: 1104, y: GrundDimmer.fussY, ausrichtung: 1),
            .init(text: "Fig. 02 — Controller", x: 96, y: 660),
            .init(text: ps.punkt == .aus ? "not paired" : ps.zeile.replacingOccurrences(of: " paired", with: " · paired"), x: 344, y: 660, ausrichtung: 1),
            .init(text: "Fig. 03 — Signal", x: 856, y: 642),
            .init(text: signal, x: 856, y: 660),
        ]
        // unten in der Mitte: im Betrieb die gemeinsame Beschriftung (GrundDimmer.fuss), nur die Vorschau-Bilder zeichnen sie hier
        if Bewegung.still, zurueck != nil { rasterZusatz.beschriftungen.append(.init(text: "Q / Esc to close", x: 600, y: GrundDimmer.fussY, ausrichtung: 0.5)) }
    }

    private func markiere() { for (n, k) in zeilen.enumerated() { k.gewaehlt = n == index } }
    /// Ein Klick auf eine Quelle verbindet sofort (Wunsch 27.11.)
    private func klick(_ n: Int) {
        if n != index { profilWunsch = nil }
        index = n; markiere(); waehle()
    }
    private func waehle() { halt(); gewaehlt?(StartKarte.ids[index], profilWunsch) }

    private func tick() {
        // Grund etwas durchsichtiger, sobald Bilder kommen
        if grund > 0, let z = bildZaehler?() {
            if ersteBilder == nil { ersteBilder = z } else if z > ersteBilder! + 2 { grund = max(0, grund - 1.0 / 12); raster.grund = deckkraft; rasterZusatz.grund = deckkraft }
        }
        if grund <= 0 { takt?.invalidate(); takt = nil }
    }

    /// Pfeiltasten ändern die Auswahl bewusst nicht (nur Klick); Enter startet die gewählte Quelle
    func taste(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 36, 76: waehle(); return true
        case 53: if let z = zurueck { halt(); z() }; return true
        case 123, 124, 125, 126: return true   // Pfeile schlucken, damit nichts anderes reagiert
        default: return false
        }
    }

    /// alles in der logischen 1200 × 750-Fläche, gleichmäßig auf das Fenster skaliert und mittig; Linien randlos
    private func passeAn() {
        raster.frame = bounds
        rasterZusatz.frame = bounds
        let u = raster.umrechnen
        panel.frame = u(modal)
        aufbauRahmen.frame = panel.frame
        aufbauRahmen.kopfAnteil = kopfH / modal.height
        panel.inhalt.bounds = NSRect(x: 0, y: 0, width: modal.width, height: modal.height)
        logoZelle.frame = u(NSRect(x: modal.minX + 1, y: modal.minY + 1, width: modal.width - 2, height: kopfH - 2))
        let f = raster.skala
        // „b“ ganz in der Kopfzelle, mit Luft oben und unten (stieß vorher oben an die Kante)
        logo.frame = NSRect(x: (124 * f).rounded(), y: (16 * f).rounded(), width: (230 * f).rounded(), height: (230 * f).rounded())
        padZelle.frame = u(NSRect(x: 81, y: 376, width: 279, height: 310))
        pad.frame = NSRect(x: (-21 * f).rounded(), y: (-45 * f).rounded(), width: (320 * f).rounded(), height: (320 * f).rounded())
        nebenLinks.frame = u(StartKarte.zelleLinks)
        nebenRechts.frame = u(StartKarte.zelleRechts)
        for (v, r) in neben {
            v.frame = nebenRahmen(r)
            v.bounds = NSRect(origin: .zero, size: r.size)
        }
        if let t = aufbauZeit { zeigeAufbau(t) }
    }

    // MARK: Übergabe vom Intro (intro.swift)

    /// Rahmen des drehenden „b“ in den Koordinaten einer anderen Ansicht (Intro) bzw. im Fenster (nil)
    func logoRahmen(in v: NSView?) -> NSRect { logo.convert(logo.bounds, to: v) }
    /// Länge des Aufbaus nach dem Intro
    static let aufbauDauer = 1.0
    /// Sekunden seit der Übergabe; nil = fertig aufgebaut
    private(set) var aufbauZeit: Double?
    private var aufbauLink: CADisplayLink?
    private var aufbauBeginn: CFTimeInterval = 0

    /// vor dem Intro: nur Schwarz, Linien, Fadenkreuze und das „b“ – alles andere baut sich nach der Übergabe auf
    func aufbauVorbereiten() { zeigeAufbau(0) }
    /// Übergabe: das „b“ dreht mit Bild `bild` weiter (schon `versatz` s gelaufen), der Rest baut sich um es herum auf
    func aufbauStarten(bild: Int, versatz: Double) {
        logo.standbild = bild
        logo.starte(versatz: versatz)
        aufbauBeginn = CACurrentMediaTime() - versatz
        zeigeAufbau(versatz)
        guard aufbauZeit != nil, aufbauLink == nil else { return }
        let l = displayLink(target: self, selector: #selector(aufbauSchritt))
        l.add(to: .main, forMode: .common)
        aufbauLink = l
    }
    @objc private func aufbauSchritt() { zeigeAufbau(CACurrentMediaTime() - aufbauBeginn) }
    /// Vorschau-Video: Stand t s nach der Übergabe, „b“-Bild nach derselben Uhr wie im Betrieb (6 s je Umlauf)
    func zeigeAufbauVorschau(_ t: Double, bild: Int) {
        logo.standbild = (bild + Int(floor(t / (logo.dauer / Double(logo.bilder))))) % logo.bilder
        zeigeAufbau(t)
    }

    /// Stand des Aufbaus: Panel-Fläche und Rand, dann Titel, Absatz, Zeilen, Knopf (je 6 pt von unten), ringsum Haufen und Beschriftungen
    func zeigeAufbau(_ t: Double?) {
        let fertig = t.map { $0 >= StartKarte.aufbauDauer } ?? true
        aufbauZeit = fertig ? nil : t
        let zeit = t ?? 0
        func e(_ b: Double, _ d: Double = 0.34) -> CGFloat { fertig ? 1 : CGFloat(AufbauKurve.weich(AufbauKurve.abschnitt(zeit, b, b + d))) }
        func linie(_ b: Double, _ d: Double) -> CGFloat { fertig ? 1 : CGFloat(AufbauKurve.bezier(0.45, 0, 0.15, 1, AufbauKurve.abschnitt(zeit, b, b + d))) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // erst wächst der Rand, dann füllt sich die Fläche
        panel.alphaValue = fertig ? 1 : CGFloat(AufbauKurve.gleiten(AufbauKurve.abschnitt(zeit, 0.22, 0.62)))
        panel.rahmen = fertig
        aufbauRahmen.isHidden = fertig
        aufbauRahmen.setze(rand: linie(0, 0.56), kopf: linie(0.2, 0.4))
        kopfText.alphaValue = e(0.26)
        for (v, r, b) in modalTeile {
            let a = e(b)
            v.alphaValue = a
            v.frame = r.offsetBy(dx: 0, dy: (6 * (1 - a)))
        }
        rasterZusatz.alphaValue = e(0.12, 0.7)
        padZelle.alphaValue = e(0.32, 0.55)
        for (n, (v, r)) in neben.enumerated() {
            let a = e(0.44 + 0.05 * Double(n))
            v.alphaValue = a
            v.frame = nebenRahmen(r.offsetBy(dx: 0, dy: 6 * (1 - a)))
            v.bounds = NSRect(origin: .zero, size: r.size)
        }
        CATransaction.commit()
        if fertig { aufbauLink?.invalidate(); aufbauLink = nil }
    }
    override func resizeSubviews(withOldSize s: NSSize) { super.resizeSubviews(withOldSize: s); passeAn() }
    override func mouseDown(with e: NSEvent) {}
    /// Zelle eines Seiteninhalts (links oder rechts oben) und sein Rahmen darin
    private func nebenZelle(_ r: NSRect) -> RasterZelle { r.midX < 600 ? nebenLinks : nebenRechts }
    private func nebenRahmen(_ r: NSRect) -> NSRect { let z = nebenZelle(r); return raster.umrechnen(r).offsetBy(dx: -z.frame.minX, dy: -z.frame.minY) }
}

/// Panel-Rand beim Aufbau: wächst von der Mitte oben (über dem „b“) nach beiden Seiten, die Kanten hinunter und trifft sich
/// unten in der Mitte; dazu die Trennlinie unter dem Kopf von der Mitte nach außen. Danach zeichnet das Panel selbst.
final class AufbauRahmen: NSView {
    /// Lage der Trennlinie (Unterkante) als Anteil der Höhe von oben
    var kopfAnteil: CGFloat = 262.0 / 622 { didSet { pfade() } }
    private let links = CAShapeLayer(), rechts = CAShapeLayer(), kopf = CALayer()
    private var kopfStand: CGFloat = 1
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for l in [links, rechts] {
            l.strokeColor = NSColor.clear.cgColor; l.fillColor = nil; l.lineWidth = 1   // Außenkontur aus (28.11.); l.lineCap = .butt; l.lineJoin = .miter
            l.actions = ["strokeEnd": NSNull(), "path": NSNull()]
            layer?.addSublayer(l)
        }
        kopf.backgroundColor = Raster.rand.cgColor
        kopf.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
        layer?.addSublayer(kopf)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); pfade() }
    private func pfade() {
        let w = bounds.width, h = bounds.height, m = (w / 2).rounded()
        for (l, x) in [(links, CGFloat(0.5)), (rechts, w - 0.5)] {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: m, y: h - 0.5)); p.addLine(to: CGPoint(x: x, y: h - 0.5))
            p.addLine(to: CGPoint(x: x, y: 0.5)); p.addLine(to: CGPoint(x: m, y: 0.5))
            l.frame = bounds; l.path = p
        }
        setze(rand: links.strokeEnd, kopf: kopfStand)
    }
    func setze(rand a: CGFloat, kopf k: CGFloat) {
        links.strokeEnd = a; rechts.strokeEnd = a
        kopfStand = k
        let w = bounds.width, sy = bounds.height / 622
        kopf.frame = CGRect(x: w / 2 * (1 - k), y: bounds.height * (1 - kopfAnteil), width: w * k, height: sy)
        kopf.isHidden = k <= 0
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let s = window?.backingScaleFactor ?? 2
        for l in [links, rechts] { l.contentsScale = s }
    }
}

// MARK: - Zustand aus der App

private var psKonsolenZwischen: (zeit: Double, liste: [PSKonsole], xbox: Bool)?
/// nach einer Anmeldung im Setup: Konten beim nächsten Startbildschirm neu lesen
func startKontenVergessen() { psKonsolenZwischen = nil }

/// USB- und Kamera-Liste für den Startbildschirm: im Hintergrund gelesen (IOKit/AVCapture kosten auf dem Hauptfaden)
enum StartGeraete {
    static var usb: [USBKarte] = [], video: [AVCaptureDevice] = []
    private static var gefuellt = false, laeuft = false
    private static let schlange = DispatchQueue(label: "bypass.start.geraete", qos: .utility)
    static func auffrischen(kamera: Bool) {
        if !gefuellt { usb = usbGeraete(); video = kamera ? Aufnahme.videoGeraete() : []; gefuellt = true; return }
        guard !laeuft else { return }
        laeuft = true
        schlange.async {
            let u = usbGeraete(), v = kamera ? Aufnahme.videoGeraete() : []
            DispatchQueue.main.async { usb = u; video = v; laeuft = false }
        }
    }
}

/// Verzögerung auf dem Startbildschirm: erst ab 2 ms Unterschied neuer Text (kein Springen 9 ↔ 10 ms)
private var startLatenzGezeigt: Int?
private func startLatenz(_ ms: Double) -> Int {
    if let g = startLatenzGezeigt, abs(ms - Double(g)) < 2 { return g }
    let n = Int(ms.rounded()); startLatenzGezeigt = n; return n
}

extension App {
    /// gefundene Capture Card (laufend oder nur angesteckt) – liest nur die USB-Liste, öffnet nichts.
    /// name = kurzer ANZEIGEname (2.12.: „Ultra 2.1“ statt „Live Gamer Ultra 2.1“) – nur für die Oberfläche; erkannt wird über id/modell
    func startKarteGefunden() -> (id: String, name: String, modell: KartenModell?, gbit: Double, laeuft: Bool, ultra: Bool)? {
        StartGeraete.auffrischen(kamera: kartenZugriffGeklaert)
        if let k = aktiveKarte(usb: StartGeraete.usb) {
            return (k.id, k.modell?.kurzname ?? Kartenwissen.anzeigeName(k.name), k.modell, k.gbit, true, DirektZiel.bekannte.contains { $0.kennung == k.id })
        }
        for u in StartGeraete.usb where [Kartenwissen.avermedia, Kartenwissen.elgato].contains(u.vid) {
            let m = Kartenwissen.modell(vid: u.vid, pid: u.pid) ?? Kartenwissen.modell(name: u.name, vid: u.vid)
            guard m != nil || ["live gamer", "capture", "cam link", "4k", "hd60"].contains(where: { u.name.lowercased().contains($0) }) else { continue }
            let id = String(format: "%04x:%04x", u.vid, u.pid)
            return (id, m?.kurzname ?? Kartenwissen.anzeigeName(u.name), m, u.gbit, false, DirektZiel.bekannte.contains { $0.kennung == id })
        }
        if kartenZugriffGeklaert, let g = StartGeraete.video.first(where: { Kartenwissen.istKarte($0) }) {
            let k = usbKennung(g)
            let id = k.map { String(format: "%04x:%04x", $0.vid, $0.pid) } ?? g.localizedName
            let m = Kartenwissen.modell(g)
            return (id, m?.kurzname ?? Kartenwissen.anzeigeName(g.localizedName), m, 0, false, DirektZiel.bekannte.contains { $0.kennung == id })
        }
        return nil
    }

    private static func kurzAufloesung(_ w: Int, _ h: Int) -> String {
        switch (w, h) {
        case (3840, 2160): return "4K"
        case (2560, 1440): return "1440p"
        case (1920, 1080): return "1080p"
        case (1280, 720): return "720p"
        default: return "\(w)×\(h)"
        }
    }

    func startZustand() -> StartZustand {
        var z = StartZustand()
        let karte = startKarteGefunden()
        let weg = karte.map { $0.laeuft ? (karte10 != nil ? "direkt" : "macos") : ($0.ultra && (ud.object(forKey: "direktweg") as? Bool ?? true) ? "direkt" : "macos") }
        let befund = karte.flatMap { k in Kartenbefunde.lade(karte: k.id, weg: weg ?? "macos") }

        // Capture Card
        var ks = QuellenStatus()
        if let k = karte {
            if k.modell?.mac == false {
                ks = QuellenStatus(punkt: .wartet, zeile: "\(k.name) doesn’t work on Mac", unter: "Needs Elgato’s old driver")
            } else if !kameraErlaubt {
                ks = QuellenStatus(punkt: .wartet, zeile: "\(k.name) found", unter: "Camera access missing")
            } else {
                var modus: String?
                if k.laeuft {
                    let w = overlay.menueWerte()
                    modus = w.zeile.isEmpty ? nil : w.zeile + (w.verzoegerungMs > 0 ? " · \(startLatenz(w.verzoegerungMs)) ms" : "")
                } else if k.ultra, let s = ud.string(forKey: "direktModus") {
                    // „3840x2160@60/NV12“
                    let t = s.split(separator: "/"), r = t.first?.split(separator: "@") ?? []
                    let wh = r.first?.split(separator: "x") ?? []
                    if r.count == 2, wh.count == 2, let w = Int(wh[0]), let h = Int(wh[1]), let fps = Int(r[1]) {
                        var teile = [App.kurzAufloesung(w, h), "\(fps) Hz"]
                        if ud.bool(forKey: "hdr10") { teile.append("HDR") }
                        if let e = befund?.modi["\(w)×\(h)@\(fps)/\(t.count > 1 ? String(t[1]) : "")"], e.ms > 0 { teile.append("\(Int(e.ms.rounded())) ms") }
                        modus = teile.joined(separator: " · ")
                    }
                }
                ks = QuellenStatus(punkt: .bereit, zeile: "\(k.name) " + (k.laeuft ? "running" : "ready"),
                                   unter: modus ?? "Ready")
            }
        } else {
            ks = QuellenStatus(punkt: .aus, zeile: "Not connected", unter: "Plug in via USB-C")
        }

        // PlayStation und Xbox: gekoppelte Konsolen bzw. Konto aus dem Schlüsselbund (höchstens alle 30 s gelesen)
        let jetzt = CACurrentMediaTime()
        if psKonsolenZwischen == nil || jetzt - psKonsolenZwischen!.zeit > 30 {
            let ps = Schluesselbund.lies("ps-konsolen").flatMap { try? JSONDecoder().decode([PSKonsole].self, from: $0) } ?? []
            psKonsolenZwischen = (jetzt, ps, Schluesselbund.lies("xbox-konto") != nil)
        }
        let psListe = psKonsolenZwischen?.liste ?? [], xboxKonto = psKonsolenZwischen?.xbox ?? false
        var ps = QuellenStatus()
        if let f = fern {
            ps = QuellenStatus(punkt: f.verbunden ? .bereit : .wartet, zeile: f.verbunden ? "Connected" : "Connecting …", unter: f.status)
        } else if let k = psListe.first(where: { $0.hostID == ud.string(forKey: "fernKonsole") }) ?? psListe.first {
            ps = QuellenStatus(punkt: .bereit, zeile: "\(k.ps5 ? "PS5" : "PS4") paired", unter: "Wakes up on start · “\(k.name)”")
        } else {
            ps = QuellenStatus(punkt: .aus, zeile: "Not paired yet", unter: "Pairing takes a minute")
        }
        var xb = QuellenStatus()
        if let x = xbox {
            xb = x.verbunden ? QuellenStatus(punkt: .bereit, zeile: "Connected", unter: x.status)
                : (x.konto != nil ? QuellenStatus(punkt: .bereit, zeile: "Signed in", unter: x.status) : QuellenStatus(punkt: .aus, zeile: "Not signed in", unter: x.status))
        } else if xboxKonto {
            xb = QuellenStatus(punkt: .bereit, zeile: "Signed in", unter: "Connects to your Xbox on start")
        } else {
            xb = QuellenStatus(punkt: .aus, zeile: "Not signed in", unter: "Takes a minute")
        }
        z.quellen = [ks, ps, xb]
        z.verlauf = Array(Spielverlauf.alle().prefix(3))

        // Tipps nach dem echten Stand
        var t: [StartTipp] = []
        let mac = MacDaten.jetzt
        if let k = karte, k.modell?.mac != false {
            if befund == nil {
                t.append(StartTipp(symbol: "checklist", titel: "Test your card once", text: "In under a minute, Bypass checks what your \(k.name) can really do.",
                                   knopf: "Test now", haupt: true, aktion: .karteTesten))
            } else if let b = befund {
                let ok = b.modi.filter { $0.value.status == "ok" }.keys
                func kann(_ a: String, _ fps: Int) -> Bool { ok.contains { $0.hasPrefix(a + "@") && (Int($0.split(separator: "@")[1].split(separator: "/")[0]) ?? 0) >= fps } }
                if kann("3840×2160", 120) {
                    t.append(StartTipp(symbol: "sparkles.tv", titel: "Your card handles 4K at 120 Hz", text: "Set your console to 120 Hz – Bypass shows every frame.",
                                       knopf: "Set up source", haupt: false, aktion: .reiter("Quelle")))
                } else if kann("2560×1440", 120) {
                    t.append(StartTipp(symbol: "sparkles.tv", titel: "1440p at 120 Hz works", text: "Your card handles 1440p at 120 Hz – ideal for fast games.",
                                       knopf: "Set up source", haupt: false, aktion: .reiter("Quelle")))
                }
            }
        }
        if !ud.bool(forKey: "vollbildStart") {
            t.append(StartTipp(symbol: "arrow.up.left.and.arrow.down.right", titel: "Play in full screen",
                               text: "Latency is lowest in full screen – in a window, macOS adds its own processing.",
                               knopf: "Full screen on start", haupt: false, aktion: .vollbildStart))
        }
        let d = overlay.daten
        if !d.zwischenbilder {
            t.append(StartTipp(symbol: "waveform.path", titel: "Feel: “Balanced”", text: "For games running at 30 fps: feels like 60.",
                               knopf: "Apply", haupt: false, aktion: .gefuehl(1)))
        } else if mac.maxHz >= 120 && d.zielHz <= 60 && mac.gpuKerne >= 16 {
            t.append(StartTipp(symbol: "water.waves", titel: "Feel: “Smooth”", text: "Your display handles \(mac.maxHz) Hz – Bypass generates frames up to that.",
                               knopf: "Apply", haupt: false, aktion: .gefuehl(2)))
        }
        if karte == nil {
            t.append(StartTipp(symbol: "cable.connector", titel: "Plug in a capture card", text: "A cable gives the lowest latency. Bypass detects the card on its own.",
                               knopf: "Choose capture card", haupt: false, aktion: .quelle("karte")))
        }
        z.tipps = Array(t.prefix(3))
        return z
    }

    func startAktion(_ a: StartAktion) {
        switch a {
        case .quelle(let id): startwahl?.waehleKachel(id)
        case .karteTesten:
            startwahl?.waehleKachel("karte")
            hinweis("Bypass will test the card as soon as its picture arrives", sekunden: 4)
            startwahlFertig("karte", profil: nil)
            // sicherheitshalber selbst anstoßen (tut nichts, wenn schon getestet wird oder ein Befund da ist)
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.kartentestAutomatisch() }
            return
        case .vollbildStart:
            ud.set(true, forKey: "vollbildStart")
            if !fenster.styleMask.contains(.fullScreen) { schalteVollbild() }
            hinweis("Bypass now starts in full screen", sekunden: 3)
        case .gefuehl(let n):
            let d = overlay.daten
            Schnellwahl.vergiss()
            if n == 0 { d.zwischenbilder = false } else { d.zwischenbilder = true; d.zielHz = n == 1 ? 60 : 120 }
            d.geaendert()
            hinweis("Feel: " + ["Fast", "Balanced", "Smooth"][max(0, min(2, n))], sekunden: 2)
        case .reiter(let r): overlay.oeffneFeld(r)
        }
        startwahl?.zustand = startZustand()
    }
}

// MARK: - Seiteninhalt gleitet (28.11.)

extension StartKarte: GrundBildschirm {
    var panelTeile: [NSView] { [panel, logoZelle] }
    var panelOhneRahmen: Bool { panel.nurInhalt }
    func pruefZellen() -> [CALayer] { rasterZusatz.zellenLesen() + [padZelle, nebenLinks, nebenRechts].compactMap { $0.layer } }
    /// Ecken-Beschriftungen, Pixel-Haufen, Controller-Bild, „Zuletzt gespielt“ und Tipps – je in ihrer Zelle
    @discardableResult func inhalt(rein: Bool, beginn: Double, seitlich: Double?, sofort: Bool) -> Double {
        guard window != nil || Bewegung.spuren != nil, aufbauZeit == nil else { return 0 }
        let teile = rasterZusatz.zellTeile(draussen: !rein) + [Bewegung.ZellTeil(padZelle, art: .links), Bewegung.ZellTeil(nebenLinks, art: .links), Bewegung.ZellTeil(nebenRechts, art: .rechts)].compactMap { $0 }
        return Bewegung.zellen(teile, rein: rein, schirm: self, weg: (32 * raster.skala).rounded(), beginn: beginn, seitlich: seitlich, sofort: sofort)
    }
}
