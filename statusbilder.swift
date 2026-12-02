// statusbilder.swift – Zustands-Bildschirme über dem (noch) fehlenden Spielbild, nach den Canvas-Boards:
// W8 „Kein Bild von der Konsole“ (Kette Konsole → Capture Card → Mac + drei Prüfpunkte),
// W14 „Capture Card getrennt“ (kommt von selbst zurück), W11/W12 PlayStation/Xbox verbinden (Schritte + Angaben).
// Look „Raster“ (26.11.): Rastergrund, flaches Panel mit Pixelbild, Schritte als Haarlinien-Kästen; nur der Live-Punkt und das Pixelbild bewegen sich.
import AppKit
import GameController

// MARK: - Inhalt

/// Ablauf einer Remote-Play-Verbindung (fernspiel.swift, xbox.swift) – treibt die Schritte in W11/W12
enum FernPhase: Equatable {
    /// nichts läuft (optional, warum: z. B. „Getrennt“)
    case bereit(String?)
    /// PlayStation: Wecken · Xbox: Sitzung
    case vorbereiten
    case verbinden
    /// verbunden, das erste Bild fehlt noch
    case bild
    /// schritt: 0 Wecken/Sitzung, 1 Verbinden, 2 Bild
    case fehler(String, schritt: Int)
}

struct StatusGlied: Equatable {
    enum Zustand { case bereit, sucht, unbekannt }
    enum Symbol { case konsole, karte, mac }
    var titel: String, zeile: String
    var zustand: Zustand
    var symbol: Symbol
}
/// Verbindung zwischen zwei Gliedern: Bild fließt · wartet (gestrichelt, gelb) · unbekannt (gepunktet)
enum StatusLinie: Equatable { case fluss, wartet, leer }
struct StatusSchritt: Equatable {
    enum Zustand { case fertig, laeuft, gleich, fehler }
    var titel: String, zeile: String
    var zustand: Zustand
}
struct StatusPruefung: Equatable { var titel: String, text: String }
struct StatusKnopfWahl: Equatable { var id: String, titel: String }
enum StatusFarbe: Equatable { case neutral, playstation, xbox }

struct StatusBildInhalt: Equatable {
    var farbe: StatusFarbe = .neutral
    var oberzeile: String?
    var titel: String
    var unter: String
    var glieder: [StatusGlied] = []
    var linien: [StatusLinie] = []
    var schritte: [StatusSchritt] = []
    var pruefungen: [StatusPruefung] = []
    var angaben: [String] = []
    var statuszeile: String?
    var knoepfe: [StatusKnopfWahl] = []
    /// Ladebalken unter der Kette (Karte verbindet, PS/Xbox verbinden)
    var lade: Ladestand?
}

// MARK: - Bausteine der Bildschirme (ohne App, damit die Vorschau sie auch bauen kann)

enum StatusBilder {
    static let pruefKonsole = [
        StatusPruefung(titel: "Console on?", text: "Not in rest mode"),
        StatusPruefung(titel: "HDMI secure?", text: "Check both ends"),
        StatusPruefung(titel: "HDCP off?", text: "PS5: Settings → System → HDMI"),
    ]

    /// W8: Karte ist da (oder wird gerade übernommen), von der Konsole kommt nichts
    static func warten(karte: String, karteDa: Bool, ton: Bool) -> StatusBildInhalt {
        var i = StatusBildInhalt(titel: karteDa ? "No picture" : "Connecting",
                                 unter: karteDa ? "Card found, no signal yet" : "One moment …")
        i.glieder = [
            StatusGlied(titel: "Console", zeile: karteDa ? "no signal" : "unknown", zustand: karteDa ? .sucht : .unbekannt, symbol: .konsole),
            StatusGlied(titel: "Capture Card", zeile: karteDa ? (ton ? "detected · sound OK" : "detected · no sound") : "connecting …", zustand: karteDa ? .bereit : .sucht, symbol: .karte),
            StatusGlied(titel: "Mac", zeile: "ready", zustand: .bereit, symbol: .mac),
        ]
        i.linien = karteDa ? [.wartet, .fluss] : [.leer, .wartet]
        i.pruefungen = pruefKonsole
        i.knoepfe = [StatusKnopfWahl(id: "neu", titel: "Reconnect"), StatusKnopfWahl(id: "quelle", titel: "Choose source")]
        return i
    }

    /// Kamerafreigabe fehlt: ohne sie liefert macOS kein Bild der Karte
    static func kameraFehlt(karte: String) -> StatusBildInhalt {
        var i = StatusBildInhalt(titel: "Camera access missing",
                                 unter: "Needed for the card’s picture")
        i.glieder = [
            StatusGlied(titel: "Console", zeile: "unknown", zustand: .unbekannt, symbol: .konsole),
            StatusGlied(titel: "Capture Card", zeile: "blocked by macOS", zustand: .sucht, symbol: .karte),
            StatusGlied(titel: "Mac", zeile: "no access", zustand: .unbekannt, symbol: .mac),
        ]
        i.linien = [.leer, .wartet]
        i.pruefungen = [
            StatusPruefung(titel: "System Settings", text: "Privacy & Security → Camera"),
            StatusPruefung(titel: "Turn on “Bypass”", text: "Then reopen Bypass"),
            StatusPruefung(titel: "Remote Play", text: "Works without it"),
        ]
        i.knoepfe = [StatusKnopfWahl(id: "kamera", titel: "Open System Settings"), StatusKnopfWahl(id: "quelle", titel: "Choose source")]
        return i
    }

    /// W14: Karte abgesteckt (oder nie gefunden) – Bypass sucht weiter und kehrt von selbst zurück
    static func karteFehlt(karte: String, abgesteckt: Bool, sekunden: Int) -> StatusBildInhalt {
        var i = StatusBildInhalt(titel: abgesteckt ? "Capture card disconnected" : "Capture card not found",
                                 unter: abgesteckt ? "Reconnects on its own" : "Plug it in – it connects on its own")
        i.glieder = [
            StatusGlied(titel: "Console", zeile: "unknown", zustand: .unbekannt, symbol: .konsole),
            StatusGlied(titel: "Capture Card", zeile: "not found", zustand: .sucht, symbol: .karte),
            StatusGlied(titel: "Mac", zeile: "searching …", zustand: .bereit, symbol: .mac),
        ]
        i.linien = [.leer, .wartet]
        i.pruefungen = [
            StatusPruefung(titel: "Plugged into the Mac?", text: "USB-C, no hub"),
            StatusPruefung(titel: "Cable secure?", text: "Replug it"),
            StatusPruefung(titel: "Another app open?", text: "Quit OBS or camera apps"),
        ]
        i.statuszeile = "Searching · \(dauer(sekunden))"
        i.knoepfe = [StatusKnopfWahl(id: "suchen", titel: "Search again"), StatusKnopfWahl(id: "remote", titel: "Use Remote Play")]
        return i
    }

    /// W11 (PlayStation, blau) und W12 (Xbox, grün): Schritte aus der echten Phase der Verbindung
    static func fern(ps: Bool, geraet: String, phase: FernPhase, internet: Bool, sekunden: Int, weckenNoetig: Bool, angaben: [String]) -> StatusBildInhalt {
        let namen = ps ? ["Wake", "Connect", "Picture"] : ["Session", "Connect", "Picture"]
        var i = StatusBildInhalt(farbe: ps ? .playstation : .xbox, oberzeile: ps ? "PlayStation Remote Play" : "Xbox Remote Play",
                                 titel: "Connecting to your \(geraet)", unter: internet ? "Over the internet" : "On your home network")   // Sekunden stehen am Ladebalken
        var aktuell = -1, fehlerBei = -1
        switch phase {
        case .bereit(let grund):
            i.titel = grund == nil ? "\(geraet) not connected yet" : "\(geraet) disconnected"
            i.unter = "Turn the console on"
        case .vorbereiten: aktuell = 0
        case .verbinden: aktuell = 1
        case .bild: aktuell = 2; i.titel = "Waiting for picture"; i.unter = "Connected"
        case .fehler(let text, let s):
            fehlerBei = max(0, min(2, s))
            i.titel = "Can’t connect"
            i.unter = text
        }
        i.schritte = namen.enumerated().map { n, titel in
            if n == fehlerBei { return StatusSchritt(titel: titel, zeile: "failed", zustand: .fehler) }
            if (aktuell >= 0 && n < aktuell) || (fehlerBei >= 0 && n < fehlerBei) {
                let z = n == 0 && ps && !weckenNoetig ? (internet ? "via PSN" : "was awake") : "done"
                return StatusSchritt(titel: titel, zeile: z, zustand: .fertig)
            }
            if n == aktuell { return StatusSchritt(titel: titel, zeile: "running", zustand: .laeuft) }
            return StatusSchritt(titel: titel, zeile: n == aktuell + 1 && aktuell >= 0 ? "next" : "waiting", zustand: .gleich)
        }
        i.angaben = angaben
        switch phase {
        case .fehler: i.knoepfe = [StatusKnopfWahl(id: "nochmal", titel: "Try again"), StatusKnopfWahl(id: "abbrechen", titel: "Cancel")]
        case .bereit: i.knoepfe = [StatusKnopfWahl(id: "verbinden", titel: "Connect"), StatusKnopfWahl(id: "abbrechen", titel: "Cancel")]
        default: i.knoepfe = [StatusKnopfWahl(id: "abbrechen", titel: "Cancel")]
        }
        return i
    }

    static func dauer(_ s: Int) -> String {
        if s < 60 { return s == 1 ? "1 second" : "\(max(0, s)) seconds" }
        let m = s / 60
        return m == 1 ? "1 minute" : "\(m) minutes"
    }
    /// Controller am Mac (für die Angaben-Zeile beim Verbinden)
    static var controllerZeile: String {
        GCController.controllers().contains { $0.extendedGamepad != nil } ? "Controller connected" : "No controller on Mac"
    }
}

// MARK: - Ansicht (Look „Raster“, 26.11.)

/// ganzer Bildschirm über dem Bild – wie R01: schwarzer Rastergrund, mittiges flaches Panel mit gerastertem Pixelbild oben
/// (Capture Card oder Controller), Titel, grauer Text, Kette/Schritte als Haarlinien-Kästen (aktiver Schritt invertiert),
/// Knöpfe unten. Prüfpunkte stehen in der rechten oberen Zelle, Angaben in der linken unteren.
final class StatusBild: Flipped {
    static let fussText = "Double-click · full screen"
    var inhalt: StatusBildInhalt {
        didSet {
            guard inhalt != oldValue else { return }
            ladeZeile.stand = inhalt.lade
            // nur der Ladestand ist neu: Balken läuft für sich weiter, keine Überblendung
            var a = inhalt, b = oldValue; a.lade = nil; b.lade = nil
            guard a != b else { return }
            Bewegung.ueberblende(self, dauer: Bewegung.normal)
            if inhalt.knoepfe != oldValue.knoepfe { baueKnoepfe() }
            if inhalt.farbe != oldValue.farbe { setzeSprites() }
            setAccessibilityLabel(inhalt.titel)
            beschriftungen(); baueNeben(); passeAn()
            panel.needsDisplay = true
        }
    }
    /// Knopf gedrückt (id aus StatusKnopfWahl)
    var aktion: ((String) -> Void)?

    private let raster = RasterGrund()
    /// Ecken-Beschriftungen (und in den Vorschau-Bildern die Pixel-Haufen) – eigene Ansicht wie im Startbildschirm: beim
    /// Wechsel Start ↔ Zustand bleiben die Linien stehen, die Beschriftungen tauschen
    private let rasterZusatz = RasterGrund()
    /// Zellen rechts oben (Prüfpunkte) und links unten (Angaben): der Seiteninhalt gleitet aus ihnen hinaus und in sie hinein
    private let nebenRechts = RasterZelle(frame: .zero), nebenLinks = RasterZelle(frame: .zero)
    private static let zelleRechts = NSRect(x: 841, y: 65, width: 279, height: 310), zelleLinks = NSRect(x: 81, y: 376, width: 279, height: 310)
    private let panel = RasterPanel(frame: NSRect(x: 0, y: 0, width: 480, height: 622))
    private let bildZelle = RasterZelle(frame: .zero)
    private var bild = PunktSprite("bypass-capture-sheet", bilder: 24, dauer: 9)
    private let padZelle = RasterZelle(frame: .zero)
    private let pad: PunktSprite = { let p = PunktSprite("bypass-controller-sheet", bilder: 24, dauer: 7); p.alphaValue = 0.35; return p }()   // Deko: zurückhaltend
    private let live = LivePunkt(frame: NSRect(x: 0, y: 0, width: 6, height: 6))
    private var knoepfe: [RasterKnopf] = []
    private var neben: [(NSView, NSRect)] = []
    private let ladeZeile = LadeZeile(frame: NSRect(x: 0, y: 0, width: 432, height: 26))

    // logische Fläche wie R01 (1200 × 750)
    private let modal = NSRect(x: 360, y: 64, width: 480, height: 622)
    private let kopfH: CGFloat = 262
    private var fern: Bool { inhalt.farbe != .neutral }

    init(_ inhalt: StatusBildInhalt = StatusBildInhalt(titel: "", unter: "")) {
        self.inhalt = inhalt
        super.init(frame: NSRect(x: 0, y: 0, width: 1200, height: 750))
        wantsLayer = true
        appearance = Stil.dunkel
        setAccessibilityRole(.group)
        raster.senkrecht = [80, 360, 840, 1120].map { .init(pos: $0) }
        raster.waagerecht = [.init(pos: 64), .init(pos: 375, gestrichelt: true), .init(pos: 686)]
        raster.kreuze = [NSPoint(x: 80, y: 64), NSPoint(x: 1120, y: 64), NSPoint(x: 80, y: 686), NSPoint(x: 1120, y: 686)]
        // 28.11. spät (Start → „Verbinde …“ wie E ↔ Q): im Betrieb stehen Linien, Fadenkreuze, Haufen und Schwarz fest im Wirt
        // (GrundDimmer) – der Zustands-Bildschirm zeichnet sie nur noch für die Vorschau-Bilder
        raster.teile = .linien
        raster.fuellen = false
        raster.haufen = false
        raster.nurVorschau = true
        addSubview(raster)
        rasterZusatz.teile = .zusatz
        rasterZusatz.haufen = true
        rasterZusatz.haufenNurVorschau = true
        rasterZusatz.fuellen = false
        addSubview(rasterZusatz)
        padZelle.addSubview(pad); addSubview(padZelle)
        addSubview(nebenRechts); addSubview(nebenLinks)
        addSubview(panel)
        bildZelle.addSubview(bild); addSubview(bildZelle)
        panel.inhalt.addSubview(live)
        panel.inhalt.addSubview(ladeZeile)
        ladeZeile.stand = inhalt.lade
        panel.inhalt.bounds = NSRect(origin: .zero, size: modal.size)
        panel.zeichne = { [unowned self] r in self.zeichnePanel(r) }
        setzeSprites()
        baueKnoepfe(); beschriftungen(); baueNeben(); passeAn()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isOpaque: Bool { Bewegung.still }
    override func resizeSubviews(withOldSize s: NSSize) { super.resizeSubviews(withOldSize: s); passeAn() }
    /// Doppelklick wie aufs Bild: Vollbild an/aus
    override func mouseDown(with e: NSEvent) { if e.clickCount == 2 { if let a = NSApp.delegate as? App { a.schalteVollbild() } else { window?.toggleFullScreen(nil) } } }

    /// oben im Panel: Capture Card (Karte) oder Controller (Remote Play); links unten der Controller nur bei der Karte
    private func setzeSprites() {
        bild.removeFromSuperview()
        bild = fern ? PunktSprite("bypass-controller-sheet", bilder: 24, dauer: 7) : PunktSprite("bypass-capture-sheet", bilder: 24, dauer: 9)
        bildZelle.addSubview(bild)
        padZelle.isHidden = fern
    }

    private func baueKnoepfe() {
        knoepfe.forEach { $0.removeFromSuperview() }
        let n = inhalt.knoepfe.count
        knoepfe = inhalt.knoepfe.enumerated().map { i, w in
            let haupt = (i == 0 && n > 1) || (n == 1 && w.id != "abbrechen")
            let b = RasterKnopf(w.titel, haupt ? .haupt : .neben)
            if haupt { b.kuerzel = "↵" }
            b.klick = { [weak self] in self?.aktion?(w.id) }
            panel.inhalt.addSubview(b)
            return b
        }
    }

    // MARK: Maße im Panel (logisch, 480 × 622)

    private var titelY: CGFloat { kopfH + 28 + (inhalt.oberzeile != nil ? 22 : 0) }
    private var unterHoehe: CGFloat {
        ceil((inhalt.unter as NSString).boundingRect(with: NSSize(width: 432, height: 200), options: [.usesLineFragmentOrigin],
                                                     attributes: [.font: Raster.schrift(13), .paragraphStyle: zeilenStil(20)]).height)
    }
    private func zeilenStil(_ h: CGFloat) -> NSParagraphStyle {
        let ab = NSMutableParagraphStyle(); ab.minimumLineHeight = h; ab.maximumLineHeight = h; ab.lineBreakMode = .byWordWrapping; return ab
    }
    private var kettenY: CGFloat { titelY + 32 + 8 + min(100, unterHoehe) + 24 }
    private let kettenH: CGFloat = 76
    private var knopfY: CGFloat { modal.height - 24 - 42 }

    private func passeAn() {
        raster.frame = bounds
        rasterZusatz.frame = bounds
        let u = raster.umrechnen, f = raster.skala
        panel.frame = u(modal)
        panel.inhalt.bounds = NSRect(origin: .zero, size: modal.size)
        bildZelle.frame = u(NSRect(x: modal.minX + 1, y: modal.minY + 1, width: modal.width - 2, height: kopfH - 2))
        let s: CGFloat = 320
        bild.frame = NSRect(x: ((modal.width - 2 - s) / 2 * f).rounded(), y: (((kopfH - 2 - s) / 2 + 4) * f).rounded(), width: (s * f).rounded(), height: (s * f).rounded())
        padZelle.frame = u(NSRect(x: 81, y: 376, width: 279, height: 310))
        pad.frame = NSRect(x: (-21 * f).rounded(), y: (-45 * f).rounded(), width: (320 * f).rounded(), height: (320 * f).rounded())
        // Knöpfe: Hauptknopf füllt, was die Nebenknöpfe übrig lassen
        let breiten = knoepfe.map { $0.art == .haupt ? 0 : max(120, $0.breite) }
        let rest = 432 - breiten.reduce(0, +) - CGFloat(max(0, knoepfe.count - 1)) * 8
        let einzelnNeben = knoepfe.count == 1 && knoepfe[0].art == .neben
        var x: CGFloat = 24
        for (n, b) in knoepfe.enumerated() {
            let w = einzelnNeben ? 432 : (b.art == .haupt ? rest : breiten[n])
            b.frame = NSRect(x: x, y: knopfY, width: w, height: 42)
            x += w + 8
        }
        // grüner Live-Punkt rechts im Kopf, nur wenn gerade etwas läuft
        live.frame = NSRect(x: modal.width - 16 - 6, y: 17, width: 6, height: 6)
        live.isHidden = !istLive
        // Ladebalken unter der Kette (logisches Maß des Panels)
        ladeZeile.frame = NSRect(x: 24, y: kettenY + kettenH + 16, width: 432, height: 26)
        nebenRechts.frame = u(StatusBild.zelleRechts)
        nebenLinks.frame = u(StatusBild.zelleLinks)
        for (v, r) in neben {
            let z = r.minX >= StatusBild.zelleRechts.minX ? StatusBild.zelleRechts : StatusBild.zelleLinks
            let g = u(r), zg = u(z)
            v.frame = NSRect(x: g.minX - zg.minX, y: g.minY - zg.minY, width: g.width, height: g.height)
            v.bounds = NSRect(origin: .zero, size: r.size)
        }
    }

    /// Bild kommt / Karte da (Kette) bzw. ein Schritt läuft (Remote Play)
    private var istLive: Bool {
        inhalt.schritte.contains { $0.zustand == .laeuft } || inhalt.glieder.contains { $0.symbol == .karte && $0.zustand == .bereit }
    }

    /// Ecken-Beschriftung (wie R01)
    private func beschriftungen() {
        let quelle: String
        switch inhalt.farbe {
        case .neutral: quelle = "Capture Card"
        case .playstation: quelle = "PlayStation"
        case .xbox: quelle = "Xbox"
        }
        var b: [RasterGrund.Beschriftung] = [
            .init(text: "Console on Mac", x: 96, y: 20),
            .init(text: "Status", x: 1104, y: 26, ausrichtung: 1),
            .init(text: "@bypass", x: 96, y: 712),
            .init(text: "Status / \(quelle)", x: 1104, y: 712, ausrichtung: 1),
        ]
        // unten in der Mitte: eigene Beschriftung (gleitet mit dem Seiteninhalt; kein Tausch mit „E / Esc schließen“ im
        // gemeinsamen Fuß – ein Text-gegen-Text-Tausch dort ginge ein Bild lang ganz aus)
        b.append(.init(text: StatusBild.fussText, x: 600, y: 712, ausrichtung: 0.5))
        if !fern { b.append(.init(text: "Fig. 02 — Controller", x: 96, y: 660)) }
        rasterZusatz.beschriftungen = b
    }

    /// Prüfpunkte rechts oben (wie die Tipps im Start), Angaben links unten
    private func baueNeben() {
        for (v, _) in neben { v.removeFromSuperview() }
        neben = []
        func setze(_ v: NSView, _ r: NSRect) { neben.append((v, r)); (r.minX >= StatusBild.zelleRechts.minX ? nebenRechts : nebenLinks).addSubview(v) }
        var y: CGFloat = 82
        for (n, p) in inhalt.pruefungen.prefix(3).enumerated() {
            let th = ceil((p.text as NSString).boundingRect(with: NSSize(width: 248, height: 200), options: [.usesLineFragmentOrigin],
                                                            attributes: [.font: Raster.schrift(11.5), .paragraphStyle: zeilenStil(17)]).height)
            let h = 16 + 22 + th
            if y + h > 362 { break }
            setze(PunktAnsicht(NSRect(x: 0, y: 0, width: 248, height: h)) { r in
                Raster.beschrift(String(format: "Check %02d", n + 1), x: 0, mitteY: 6)
                Raster.zeile(p.titel, Raster.schrift(14, .light), Raster.text, x: 0, mitteY: 27, breite: r.width, kern: -0.1)
                Raster.absatz(p.text, Raster.schrift(11.5), Raster.grau, in: NSRect(x: 0, y: 38, width: r.width, height: th + 2), zeilenhoehe: 17)
            }, NSRect(x: 856, y: y, width: 248, height: h))
            y += h + 18
        }
        if !inhalt.angaben.isEmpty {
            let a = Array(inhalt.angaben.prefix(4))
            let h = CGFloat(a.count) * 30 + 22
            setze(PunktAnsicht(NSRect(x: 0, y: 0, width: 248, height: h)) { r in
                Raster.beschrift("Fig. 02 — Connection", x: 0, mitteY: 8)
                for (n, s) in a.enumerated() {
                    let y = 22 + CGFloat(n) * 30
                    Raster.zeile(s, Raster.schrift(13), Raster.text, x: 0, mitteY: y + 15, breite: r.width)
                    Raster.haarlinieH(y + 29, von: 0, bis: r.width, Raster.trenner)
                }
            }, NSRect(x: 96, y: 686 - 24 - h, width: 248, height: h))
        }
        passeAn()
    }

    // MARK: Zeichnen

    /// Schwarz kommt im Betrieb vom gemeinsamen Grund (Overlay.grundAbgleichen) – nur die Vorschau-Bilder füllen selbst
    override func draw(_ r: NSRect) { if Bewegung.still { Raster.schwarz.setFill(); bounds.fill() } }

    private func zeichnePanel(_ r: NSRect) {
        // Kopf mit dem Pixelbild (eigene Ebene darüber)
        Raster.beschrift("Fig. 01", x: 16, mitteY: 20)
        Raster.beschrift(fern ? "Controller / Remote" : "Capture Card / USB", x: r.maxX - 16 - (istLive ? 16 : 0), mitteY: 20, ausrichtung: 1)
        Raster.rand.setFill(); NSRect(x: 0, y: kopfH - 1, width: r.width, height: 1).fill()
        // Titelblock
        if let o = inhalt.oberzeile { Raster.beschrift(o, x: 24, mitteY: kopfH + 28 + 6) }
        let ty = titelY
        Raster.zeile(inhalt.titel, Raster.schrift(26, .light), Raster.text, x: 24, mitteY: ty + 16, breite: 432, kern: -0.52)
        Raster.absatz(inhalt.unter, Raster.schrift(13), Raster.grau, in: NSRect(x: 24, y: ty + 40, width: 432, height: min(100, unterHoehe) + 2), zeilenhoehe: 20)
        // Kette oder Schritte als Haarlinien-Kästen
        let k = kettenY
        let felder: [(titel: String, zeile: String, aktiv: Bool, blass: Bool, fehler: Bool, fertig: Bool)]
        if !inhalt.schritte.isEmpty {
            felder = inhalt.schritte.map { ($0.titel, $0.zeile, $0.zustand == .laeuft, $0.zustand == .gleich, $0.zustand == .fehler, $0.zustand == .fertig) }
        } else {
            felder = inhalt.glieder.map { ($0.titel, $0.zeile, $0.zustand == .sucht, $0.zustand == .unbekannt, false, $0.zustand == .bereit) }
        }
        if !felder.isEmpty {
            let n = CGFloat(felder.count), w = (432 / n).rounded(.down)
            Raster.flaeche(NSRect(x: 24, y: k, width: w * n + 1, height: kettenH), nil)
            for (i, f) in felder.enumerated() {
                let x = 24 + CGFloat(i) * w
                let feld = NSRect(x: x, y: k, width: w + 1, height: kettenH)
                if i > 0 { Raster.haarlinieV(x, von: k, bis: k + kettenH, Raster.rand) }
                if f.aktiv { Raster.text.setFill(); feld.insetBy(dx: 1, dy: 1).fill() }
                if f.fehler { Raster.flaeche(feld, nil, rand: Raster.text) }
                let ink: NSColor = f.aktiv ? .black : (f.blass ? Raster.grau : Raster.text)
                let mono: NSColor = f.aktiv ? NSColor.black.withAlphaComponent(0.55) : Raster.mono
                Raster.beschrift(String(format: "%02d", i + 1), x: x + 14, mitteY: k + 18, farbe: mono)
                let zeichen = f.fehler ? "×" : (f.fertig ? "✓" : (f.aktiv ? "…" : ""))
                if !zeichen.isEmpty { Raster.beschrift(zeichen, x: x + w - 13, mitteY: k + 18, ausrichtung: 1, farbe: f.fehler ? Raster.text : mono) }
                Raster.zeile(f.titel, Raster.schrift(14, f.aktiv ? .regular : .light), ink, x: x + 14, mitteY: k + 42, breite: w - 28)
                Raster.zeile(f.zeile, Raster.schrift(11.5), f.aktiv ? NSColor.black.withAlphaComponent(0.6) : (f.fehler ? Raster.text : Raster.grau),
                             x: x + 14, mitteY: k + 60, breite: w - 28)
            }
        }
        // Statuszeile (Mono, über den Knöpfen)
        if let z = inhalt.statuszeile {
            let y = felder.isEmpty ? k + 8 : k + kettenH + 20
            Raster.mono.setFill(); NSRect(x: 24, y: y - 3, width: 6, height: 6).fill()
            Raster.beschrift(z, x: 38, mitteY: y)
        }
    }
}

// MARK: - App: welcher Zustand gerade gilt

extension App {
    /// Zustand für den Bildschirm über dem Bild; nil = Spielbild läuft (oder Startmenü offen)
    func statusInhalt() -> StatusBildInhalt? {
        guard startwahl == nil, setup == nil else { return nil }
        let jetzt = CACurrentMediaTime()
        // Remote Play: eigene Schritte statt „Warte auf Bild“ (die Kartenregel gilt hier nicht)
        if let f = fern {
            if f.verbunden && f.bilder > 0 && aufnahme.sekundenOhneBild < 3 { return nil }
            let k = f.gewaehlteKonsole
            let geraet = f.konsolenTyp
            let angaben = [(f.aufloesung == 1 ? "1080p" : "720p") + " · 60 Hz" + (f.hdr && k?.ps5 != false ? " · HDR" : ""), "\(f.bitrateMbit) Mbit/s", StatusBilder.controllerZeile]
            var i = StatusBilder.fern(ps: true, geraet: geraet, phase: f.phase, internet: f.ueberInternet, sekunden: Int(jetzt - f.verbindungsStart),
                                      weckenNoetig: f.weckenNoetig, angaben: angaben)
            i.lade = ladestand()
            return i
        }
        if let x = xbox {
            if x.verbunden && x.bilder > 0 && aufnahme.sekundenOhneBild < 3 { return nil }
            let angaben = [(x.sitzungHD ? "1080p" : "720p") + " · 60 Hz", x.gewaehlteKonsole?.name ?? "Xbox", StatusBilder.controllerZeile]
            var i = StatusBilder.fern(ps: false, geraet: "Xbox", phase: x.phase, internet: true, sekunden: Int(jetzt - x.verbindungsStart),
                                      weckenNoetig: false, angaben: angaben)
            i.lade = ladestand()
            // 2.12.: hängt es beim Bild, die Diagnose direkt unter den Titel (Screenshot reicht zur Fehlersuche)
            if x.verbunden && jetzt - x.verbindungsStart >= 6 && !x.diagZeile.isEmpty {
                i.unter = x.diagZeile + " · display \(String(format: "%.0f", min(99, aufnahme.sekundenOhneBild))) s"
            }
            return i
        }
        if testbild != nil { return nil }
        let keinBild = (aufnahme.geraet == nil && !aufnahme.testbildAn) || aufnahme.sekundenOhneBild > 1.5
        let name = (karte10?.ziel.name ?? aufnahme.geraet?.localizedName ?? ud.string(forKey: "geraet") ?? "capture card")
            .replacingOccurrences(of: "-Video", with: "")
        if aufnahme.geraet != nil || karte10 != nil { karteWeg = nil; ohneKarteSeit = nil }
        guard keinBild else { return nil }
        // Kamerafreigabe fehlt (und der Direktweg läuft nicht): sagen, was fehlt – statt „Console on?“ und „Quit OBS“
        if !kameraErlaubt && aufnahme.geraet == nil && karte10 == nil { return StatusBilder.kameraFehlt(karte: name) }
        if aufnahme.geraet == nil && karte10 == nil {
            let seit = ohneKarteSeit ?? jetzt
            ohneKarteSeit = seit
            // ohne Abstecken: kurz Geduld (Übernahme, Neuanmeldung am USB), dann W14, wenn am USB keine Karte zu sehen ist
            if karteWeg == nil, jetzt - seit > 3, jetzt - statusUSBZeit > 1 {
                statusUSBZeit = jetzt
                statusUSBDa = USBMerker.direktKarteDa() || videoGeraeteRuhig().contains { Kartenwissen.istKarte($0) || $0.localizedName == ud.string(forKey: "geraet") }
            }
            if let weg = karteWeg { return StatusBilder.karteFehlt(karte: name, abgesteckt: weg.abgesteckt, sekunden: Int(jetzt - weg.um)) }
            if jetzt - seit > 3 && !statusUSBDa { return StatusBilder.karteFehlt(karte: name, abgesteckt: false, sekunden: Int(jetzt - seit)) }
            var i = StatusBilder.warten(karte: name, karteDa: false, ton: false)
            i.lade = ladestand()
            return i
        }
        // Direktweg übernimmt/handelt noch aus: „Verbinde mit der Capture Card“ statt „Kein Bild von der Konsole“
        var i = StatusBilder.warten(karte: name, karteDa: karte10.map { $0.uebernommen && $0.aktuell != nil } ?? true, ton: aufnahme.tonGeraet != nil)
        i.lade = ladestand()
        return i
    }

    // MARK: Ladeanzeige (27.11.): woran Bypass gerade verbindet – aus den echten Schritten der Quellen

    /// nil = nichts lädt (Bild läuft, Fehler, nichts gewählt)
    func ladestand() -> Ladestand? {
        let jetzt = CACurrentMediaTime()
        // Remote Play: Wecken/Sitzung → Verbinden → Bild (fernspiel.swift, xbox.swift)
        if fern != nil || xbox != nil {
            let ps = fern != nil
            let phase = fern?.phase ?? xbox?.phase ?? .bereit(nil)
            let geraet = ps ? (fern?.gewaehlteKonsole.map { $0.ps5 ? "PS5" : "PS4" } ?? "PS5") : "Xbox"
            let start = fern?.verbindungsStart ?? xbox?.verbindungsStart ?? jetzt
            let bilder = fern?.bilder ?? xbox?.bilder ?? 0
            let stufen = ps ? ["Wake", "Connect", "Picture"] : ["Session", "Connect", "Picture"]
            switch phase {
            case .vorbereiten: return Ladestand(text: ps ? "Waking your \(geraet) …" : "Starting session …", stufen: stufen, stufe: 0, seit: start)
            case .verbinden: return Ladestand(text: "Connecting to your \(geraet) …", stufen: stufen, stufe: 1, seit: start)
            case .bild:
                if bilder > 0 && aufnahme.sekundenOhneBild < 1 { return nil }
                return Ladestand(text: "Waiting for the first frame …", stufen: stufen, stufe: 2, seit: start)
            default: return nil
            }
        }
        if testbild != nil { return nil }
        let karteStufen = ["Find", "Take over", "Negotiate", "First frame"]
        // Capture Card neu starten (⇧⌘R, „Neu verbinden“)
        if karteNeustartLaeuft {
            if karte10 != nil || direktNeustartDanach {
                // alte Karte hält noch an (0) → neue übernimmt (1) → handelt aus (2) → wartet aufs erste Bild (3)
                let st: Int
                if direktNeustartDanach { st = 0 }
                else if let k = karte10 {
                    if !k.startOffen && k.uebernommen { return nil }   // erstes Bild ist da
                    st = !k.uebernommen ? 1 : (k.aktuell == nil ? 2 : 3)
                } else { st = 0 }
                return Ladestand(art: .neustart, text: "Restarting capture card …", stufen: ["Stop", "Take over", "Negotiate", "First frame"], stufe: st, seit: neustartUm)
            }
            return Ladestand(art: .neustart, text: "Restarting capture card …", stufen: ["Stop", "Open", "First frame"], stufe: aufnahme.geraet == nil ? 0 : 2, seit: neustartUm)
        }
        let klickKarte = ladeKlick.flatMap { $0.id == "karte" && jetzt - $0.um < 10 ? $0.um : nil }
        if let k = karte10 {
            // Direktweg startet: Übernehmen → Aushandeln → erstes Bild (höchstens eine Minute, danach zeigt der Bildschirm die Prüfpunkte)
            if k.startOffen {
                guard jetzt - k.gestartetUm < 60 else { return nil }
                let st = !k.uebernommen ? 1 : (k.aktuell == nil ? 2 : 3)
                let text = st == 1 ? "Taking over capture card …" : (st == 2 ? "Negotiating video format …" : "Waiting for the first frame …")
                let seit = klickKarte.map { min($0, k.gestartetUm) } ?? k.gestartetUm
                return Ladestand(text: text, stufen: karteStufen, stufe: st, seit: seit)
            }
            guard kartentester == nil else { return nil }
            // Modus im Spiel gewechselt (auch HDR ohne Umschalt-Befehl = Wechsel auf 10 Bit)
            let w = k.wechselSeit
            if w > 0, jetzt - w < 20 {
                let m = k.wunsch.map { "\($0.w)×\($0.h) @ \($0.fps) Hz" }
                return Ladestand(art: .wechsel, text: m.map { "Switching to \($0) …" } ?? "Switching video mode …",
                                 stufen: ["Negotiate", "First frame"], stufe: k.wechselWirdAusgehandelt ? 0 : 1, seit: w)
            }
            if k.hdrUmschaltenOffen {
                if hdrLadeSeit == 0 { hdrLadeSeit = jetzt }
                if jetzt - hdrLadeSeit < 10 { return Ladestand(art: .wechsel, text: k.hdr ? "Turning HDR on …" : "Turning HDR off …", seit: hdrLadeSeit) }
                return nil
            }
            hdrLadeSeit = 0
            return nil
        }
        // macOS-Weg: Karte geöffnet → erstes Bild; Moduswechsel bis zum ersten neuen Bild
        if let m = macStartLade {
            if aufnahme.testBilder > m.ab || aufnahme.geraet == nil || jetzt - m.um > 60 { macStartLade = nil }
            else { return Ladestand(text: "Waiting for the first frame …", stufen: ["Find", "Open", "First frame"], stufe: 2, seit: klickKarte ?? m.um) }
        }
        if aufnahme.geraet != nil {
            let u = aufnahme.umstellungSeit
            if u > 0, kartentester == nil { return Ladestand(art: .wechsel, text: "Switching video mode …", stufen: ["Switch", "First frame"], stufe: 1, seit: u) }
            return nil
        }
        // gerade gewählt, noch nichts offen: Karte wird gesucht
        if let um = klickKarte, karteWeg == nil { return Ladestand(text: "Looking for the capture card …", stufen: karteStufen, stufe: 0, seit: um) }
        return nil
    }

    /// alle 0,1 s: Startbildschirm nach dem Klick wegnehmen, sobald Bild oder Zustands-Bildschirm übernehmen;
    /// Hinweis im Spiel oben zeigen, solange Neustart/Wechsel laufen und kein Zustands-Bildschirm darüber liegt
    func ladeAnzeigenPruefen() {
        let jetzt = CACurrentMediaTime()
        let stand = ladestand()
        if let s = startAbgang {
            let seit = jetzt - (ladeKlick?.um ?? 0)
            let bildDa = startBildDa(stand)
            // Zustands-Bildschirm übernimmt erst nach einem Moment (sonst sähe man die Zeile nie); ohne Ladestand und ohne Bild nach 1 s
            let statusDa = overlay.statusGewuenscht && seit > 1.6
            let nichtsLaedt = stand == nil && seit > 1.0
            if bildDa { startUebergabe(s) }
            else if statusDa { startZuStatus(s) }
            else if nichtsLaedt || seit > 20 {
                startAbgang = nil; uebergabeTaktHalt()
                s.halt()
                Bewegung.schliesse(s) { s.removeFromSuperview() }
                overlay.statusFreigeben(von: nil)
            }
        }
        overlay.grundAbgleichen()   // Startbildschirm-Grund (wird heller, sobald Bilder kommen; weg mit ihm) – nur bei Änderung
        let imSpiel = stand.map { $0.art != .start } ?? false
        if imSpiel, let stand, startwahl == nil, startAbgang == nil, !overlay.statusSichtbar, jetzt - stand.seit < 30 {
            if let h = ladeHinweis { h.stand = stand; return }
            let h = LadeHinweis(frame: .zero)
            h.stand = stand
            let w = h.breite
            h.frame = NSRect(x: ((buehne.bounds.width - w) / 2).rounded(), y: buehne.bounds.height - 20 - LadeHinweis.hoehe, width: w, height: LadeHinweis.hoehe)
            h.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
            buehne.addSubview(h, positioned: .above, relativeTo: nil)
            Bewegung.toastRein(h, dy: 10)
            ladeHinweis = h
        } else if let h = ladeHinweis {
            ladeHinweis = nil
            Bewegung.toastRaus(h, dy: 10) { h.removeFromSuperview() }
        }
    }

    // MARK: Übergabe Start → Spiel (28.11. spät, „gegen Ende beim Verbinden ist die Animation langsam, buggy“)
    //
    // Vorher: erst der 0,1-s-Takt merkte das erste Bild, dann glitt der Seiteninhalt hinaus und ERST danach blendete das Panel
    // (≈ 0,45 s), während der Grund schon weg war; der Balken blieb bei ~80 % der letzten Stufe stehen. Jetzt: ein schneller
    // Blick je Bild (nur Zähler vergleichen), dann in einem Zug: Balken voll (0,12 s), Panel + Seiteninhalt + Grund + Linien
    // gemeinsam weg (0,22 s) – alles Core Animation, nichts mehr vom Takt getrieben.

    /// erstes Bild der gewählten Quelle ist da (und nichts lädt mehr)
    func startBildDa(_ stand: Ladestand?) -> Bool {
        aufnahme.testBilder > (ladeKlick?.bilder ?? 0) + 2 && aufnahme.sekundenOhneBild < 0.3 && stand == nil
    }
    /// solange der Startbildschirm nach dem Klick steht: je Bild nur den Zähler ansehen (billig), erst dann den Ladestand
    func uebergabeTaktStarten() {
        uebergabeTaktHalt()
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let s = self.startAbgang else { self?.uebergabeTaktHalt(); return }
                guard self.aufnahme.testBilder > (self.ladeKlick?.bilder ?? 0) + 2 else { return }
                if self.startBildDa(self.ladestand()) { self.startUebergabe(s) }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        uebergabeTakt = t
    }
    func uebergabeTaktHalt() { uebergabeTakt?.invalidate(); uebergabeTakt = nil }
    func startUebergabe(_ s: StartKarte) {
        guard startAbgang === s else { return }
        startAbgang = nil; uebergabeTaktHalt()
        let voll = 0.12, weg = 0.22
        s.uebergabe(voll: voll, dauer: weg) { [weak self] in if self?.startwahl !== s { s.removeFromSuperview() } }
        // Grund + Linien gehen MIT dem Panel (gleicher Beginn, gleiche Dauer), nicht vorher
        overlay.grundAbgleichen(dauer: weg, beginn: voll)
        overlay.statusFreigeben(von: nil, zeigen: false)   // Bild läuft: ein wartender Zustand ist überholt
        protokoll(String(format: "Start → Spiel: erstes Bild nach %.0f ms, Übergabe %.0f + %.0f ms", (CACurrentMediaTime() - (ladeKlick?.um ?? 0)) * 1000, voll * 1000, weg * 1000))
    }
    /// Start → Zustands-Bildschirm (Verbinde …, Konsole wecken): wie E ↔ Q – EINE Hülle, Panel-Inhalte gleiten, Linien,
    /// Haufen und Beschriftung unten bleiben stehen (statt dass der Zustands-Bildschirm neu aufgeht)
    func startZuStatus(_ s: StartKarte) {
        guard startAbgang === s else { return }
        startAbgang = nil; uebergabeTaktHalt()
        s.halt()
        let von = overlay.istOffen ? nil : Bewegung.rahmen(s.karteAnsicht, in: buehne, sichtbar: true)
        guard overlay.statusFreigeben(von: von), let nach = overlay.statusRahmen() else {
            Bewegung.schliesse(s) { s.removeFromSuperview() }
            return
        }
        Bewegung.gleiteRaus(s, inhalt: s.gleitInhalt, rahmenAus: { [weak s] in s?.gleitRahmen($0) }, nach: nach, wirt: buehne) { [weak self] in
            if self?.startwahl !== s { s.removeFromSuperview() }
        }
        overlay.grundAbgleichen()
        wechselProtokoll("Start→Status", "Hülle+Gleiten")
    }

    /// Knöpfe der Zustands-Bildschirme
    func statusKnopf(_ id: String) {
        switch id {
        case "neu": overlay.daten.neuVerbinden()
        case "quelle", "remote": zeigeStartwahl()
        case "kamera":
            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") { NSWorkspace.shared.open(u) }
        case "suchen":
            protokoll("Zustand: Capture Card erneut suchen")
            karteVerloren = true; statusUSBZeit = 0; ohneKarteSeit = nil
            if karte10 == nil && aufnahme.geraet == nil { karteStarten() }
        case "abbrechen":
            if fern != nil { stoppeFern(zurKarte: false) }
            if xbox != nil { stoppeXbox(zurKarte: false) }
            zeigeStartwahl()
        case "nochmal":
            // nach 1 s nur neu verbinden, wenn dieselbe Quelle noch läuft (nicht nach „Abbrechen“ oder Quellenwechsel)
            if let f = fern { f.trenne(); DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak f] in if let f, self?.fern === f, !f.beendet { f.verbinde() } } }
            if let x = xbox { x.trenne(); DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak x] in if let x, self?.xbox === x, !x.beendet { x.verbinde() } } }
        case "verbinden":
            fern?.verbinde(); xbox?.verbinde()
        default: break
        }
        overlay.setzeStatus(statusInhalt())
    }

    /// jede Sekunde mit einer Messung: Verlauf der Bildrate (30 s) und Netz-Zähler für die Anzeige im Bild
    func merkeMessung(fps: Int, ms: Double = 0) {
        fpsVerlauf.append(fps)
        if fpsVerlauf.count > 30 { fpsVerlauf.removeFirst(fpsVerlauf.count - 30) }
        // Anzeige im Bild: Spiel-Bilder/s und Verzögerung je Sekunde (60 s); Sprung der Verzögerung = Ruckler
        if statistikStufe > 0 {
            var l = liveWerte(); l.kartenFPS = fps
            if !l.wartet && fps > 0 {
                spielVerlauf.append(l.spielRate)
                var lat = l.zwischenbilderAktiv && l.metalWeg && l.echtMs > 0 ? l.echtMs : (aufnahme.bildschirmMs > 0 ? aufnahme.bildschirmMs : ms)
                // Remote Play: Verlauf der Gesamt-Schätzung (Netz + Dekodieren + Anzeige)
                if let g = l.rp?.gesamt(anzeigeMs: lat) { lat = g }
                if let vor = latenzVerlauf.last, vor > 0, lat > vor * 1.5 && lat - vor > 8 { anzeigeAblauf.ruckler() }
                latenzVerlauf.append(lat)
                if spielVerlauf.count > 60 { spielVerlauf.removeFirst(spielVerlauf.count - 60) }
                if latenzVerlauf.count > 60 { latenzVerlauf.removeFirst(latenzVerlauf.count - 60) }
            }
        }
        if let f = fern { f.messeNetz(); netzZaehler.append((f.verlorenGesamt, f.repariertGesamt)) }
        else if let x = xbox { x.netzMessen(); netzZaehler.append((x.netz.verloren, x.netz.verworfen)) }
        else { netzZaehler.removeAll() }
        if netzZaehler.count > 31 { netzZaehler.removeFirst(netzZaehler.count - 31) }
    }

    /// Zellen der Netz-Zeile (Remote Play) für die Anzeige im Bild
    func netzZellen() -> [(wert: String, titel: String)] {
        let erst = netzZaehler.first ?? (0, 0), letzt = netzZaehler.last ?? (0, 0)
        let verloren = max(0, letzt.0 - erst.0), zweiter = max(0, letzt.1 - erst.1)
        if let f = fern {
            let mbit = f.bitrateGemessen
            return [(mbit > 0 ? komma(mbit) : "—", "Mbit/s"), ("\(verloren)", "Lost"), ("\(zweiter)", "Repaired")]
        }
        if let x = xbox {
            let n = x.netz
            return [(n.mbit > 0 ? komma(n.mbit) : "—", "Mbit/s"), ("\(verloren)", "Lost"), ("\(zweiter)", "Late"),
                    (n.rttMs.map { "\(Int($0.rounded())) ms" } ?? "—", "Ping")]
        }
        return []
    }
}


// MARK: - Zustands-Bildschirm als Raster-Bildschirm (28.11. spät): wechselt mit dem Startbildschirm wie E ↔ Q

extension StatusBild: GrundBildschirm {
    var karteAnsicht: NSView { panel }
    /// Wechsel Start ↔ Zustand (Bewegung.gleite): was seitlich gleitet, und Fläche + Außenrand des Panels aus/an
    var gleitInhalt: [NSView] { [panel, bildZelle] }
    func gleitRahmen(_ aus: Bool) { panel.nurInhalt = aus }
    var panelTeile: [NSView] { [panel, bildZelle] }
    var panelOhneRahmen: Bool { panel.nurInhalt }
    func pruefZellen() -> [CALayer] { rasterZusatz.zellenLesen() + [padZelle, nebenLinks, nebenRechts].compactMap { $0.layer } }
    @discardableResult func inhalt(rein: Bool, beginn: Double, seitlich: Double?, sofort: Bool) -> Double {
        guard window != nil || Bewegung.spuren != nil else { return 0 }
        let teile = rasterZusatz.zellTeile(draussen: !rein) + [Bewegung.ZellTeil(padZelle, art: .links), Bewegung.ZellTeil(nebenLinks, art: .links), Bewegung.ZellTeil(nebenRechts, art: .rechts)].compactMap { $0 }
        return Bewegung.zellen(teile, rein: rein, schirm: self, weg: (32 * raster.skala).rounded(), beginn: beginn, seitlich: seitlich, sofort: sofort)
    }
}
