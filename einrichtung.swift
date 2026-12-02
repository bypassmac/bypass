// einrichtung.swift – Einrichtung beim ersten Start („Setup“, Entwurf S01 „Full-bleed chapters“, 29.11.): fünf Kapitel,
// jedes über den ganzen Bildschirm – riesige Kapitel-Nummer, große Überschrift, ein großes gerastertes Pixelbild auf der
// einen Hälfte („b“, Capture Card, Radar fürs Heimnetz, Controller), die Bedienteile auf der anderen. Oben kleine Vorschauen
// der Kapitel (anklickbar), unten eine Pixel-Schiene mit den fünf Schritten. Kapitelwechsel = waagerechtes Wischen mit
// gerasterter Kante (alles Ebenen-Animationen, Ablauf in erststart.swift).
// Beim allerersten Start geht Kapitel 01 aus der Linie des Boot-Intros auf (erststart.swift); über die Menüleiste erneut
// aufrufbar („Run Setup Again…“). Jede Wahl wird sofort in den Schlüsseln gespeichert, die die App schon benutzt
// (videoOrdner, fotoOrdner, clipsBereit, ladeschutz); Kamera/Mikrofon über AVCaptureDevice.requestAccess, Heimnetz über
// eine einmalige PS-Suche. Ende: das Kapitel wischt hinaus, der Startbildschirm geht auf (gemeinsame Linien und Haufen bleiben).
import AppKit
import AVFoundation

// MARK: - Zustand (von der App, für die Vorschau-Bilder frei setzbar)

enum SetupRecht: Equatable { case offen, ja, nein }
enum SetupNetz: Equatable { case unbekannt, sucht, gefunden([String]), nichts }

struct SetupZustand: Equatable {
    var kamera = SetupRecht.offen, mikro = SetupRecht.offen
    var karte: String?
    var karteUnter = ""
    var netz = SetupNetz.unbekannt
    var psn = false, psnText: String?
    var xbox = false, xboxCode: String?
    var videoOrdner = "Movies/Bypass", fotoOrdner = "Pictures/Bypass"
    var clips = false
    var ladeschutz = false
}

enum SetupAktion: Equatable {
    case kamera, mikro
    case systemeinstellungen(String)
    case konsoleSuchen, psnAnmelden, xboxAnmelden, xboxSeite
    case ordner(String)
    case clips(Bool), ladeschutz(Bool)
}

/// eine Zeile eines Kapitels: Titel, Unterzeile und rechts Status, Knopf oder Schalter
private struct SetupZeile {
    var titel: String, unter: String
    var status: String? = nil, ok = false
    var knopf: String? = nil, knopfAn = true, aktion: SetupAktion? = nil
    var schalter: Bool? = nil, schalterAktion: ((Bool) -> SetupAktion)? = nil
    var art: String { knopf != nil ? "k" : (schalter != nil ? "s" : "t") }
}

// MARK: - Kapitel

enum SetupSchritte {
    static let namen = ["Welcome", "Capture card", "Remote Play", "Recordings", "Controls"]
    static let anzahl = namen.count
    static let tasten: [(String, String)] = [("Tab", "Menu"), ("E", "Settings"), ("Q", "Source"), ("I", "Stats"),
                                              ("F", "Full screen"), ("R", "Record"), ("⇧R", "Save clip"), ("⇧⌘R", "Restart card")]

    static func titel(_ n: Int) -> String {
        ["Hello.\nLet’s skip the TV.", "Let Bypass see\nyour console.", "Play over\nyour network.", "Keep the\ngood moments.", "Ready when\nyou are."][n]
    }
    static func unter(_ n: Int) -> String {
        [
            "Play your console on the Mac – by capture card or Remote Play.",
            "Allow camera and microphone once. Nothing leaves this Mac.",
            "Optional – PlayStation or Xbox over your network.",
            "Choose where recordings go.",
            "Controller: Options + Share opens the menu.",
        ][n]
    }
    static func kicker(_ n: Int) -> String { String(format: "Chapter %02d — ", n + 1) + namen[n] }
    static func sprite(_ n: Int) -> String {
        ["bypass-logo-sheet", "bypass-capture-sheet", "bypass-remote-sheet", "bypass-rec-sheet", "bypass-controller-sheet"][n]   // 03/04 seit 1.12. echte 3D-Sprites (sprites3d.py)
    }
    static func spriteDauer(_ n: Int) -> Double { [6, 9, 3.2, 6, 7][n] }

    fileprivate static func zeilen(_ n: Int, _ z: SetupZustand) -> [SetupZeile] {
        func recht(_ r: SetupRecht, titel: String, unter: String, aktion: SetupAktion, bereich: String) -> SetupZeile {
            switch r {
            case .offen: return SetupZeile(titel: titel, unter: unter, status: "Pending", knopf: "Allow", aktion: aktion)
            case .ja: return SetupZeile(titel: titel, unter: unter, status: "Granted", ok: true)
            case .nein: return SetupZeile(titel: titel, unter: "Turn on in Privacy & Security", knopf: "Open Settings",
                                          aktion: .systemeinstellungen(bereich))
            }
        }
        switch n {
        case 0:
            return []
        case 1:
            return [recht(z.kamera, titel: "Camera", unter: "Picture", aktion: .kamera, bereich: "Privacy_Camera"),
                    recht(z.mikro, titel: "Microphone", unter: "Sound", aktion: .mikro, bereich: "Privacy_Microphone"),
                    z.karte.map { SetupZeile(titel: $0, unter: z.karteUnter, status: "Found", ok: true) }
                        ?? SetupZeile(titel: "Capture card", unter: "Plug it in", status: "Searching")]
        case 2:
            let netz: SetupZeile
            switch z.netz {
            case .unbekannt: netz = SetupZeile(titel: "Local network", unter: "Find your console", knopf: "Find my PS5", aktion: .konsoleSuchen)
            case .sucht: netz = SetupZeile(titel: "Local network", unter: "Searching …", knopf: "Searching …", knopfAn: false, aktion: .konsoleSuchen)
            case .gefunden(let l): netz = SetupZeile(titel: "Local network", unter: "Found " + l.prefix(2).joined(separator: ", "), status: "Allowed", ok: true)
            case .nichts: netz = SetupZeile(titel: "Local network", unter: "Nothing found – console on?", knopf: "Search again", aktion: .konsoleSuchen)
            }
            let psn = z.psn ? SetupZeile(titel: "PlayStation Network", unter: "For pairing", status: "Signed in", ok: true)
                : SetupZeile(titel: "PlayStation Network", unter: z.psnText ?? "For pairing", knopf: "Sign in", aktion: .psnAnmelden)
            let xbox: SetupZeile
            if z.xbox { xbox = SetupZeile(titel: "Xbox", unter: "Microsoft account", status: "Signed in", ok: true) }
            else if let c = z.xboxCode { xbox = SetupZeile(titel: "Xbox · code \(c)", unter: "At microsoft.com/link", knopf: "Open page", aktion: .xboxSeite) }
            else { xbox = SetupZeile(titel: "Xbox", unter: "Microsoft account", knopf: "Sign in", aktion: .xboxAnmelden) }
            return [netz, psn, xbox]
        case 3:
            return [SetupZeile(titel: "Recordings & clips", unter: z.videoOrdner, knopf: "Choose …", aktion: .ordner("videoOrdner")),
                    SetupZeile(titel: "Screenshots", unter: z.fotoOrdner, knopf: "Choose …", aktion: .ordner("fotoOrdner")),
                    SetupZeile(titel: "Keep clips ready", unter: "Last 30 s · ⇧R", schalter: z.clips, schalterAktion: { .clips($0) })]
        default:
            return [SetupZeile(titel: "Controller charge only", unter: "Controller on USB",
                               schalter: z.ladeschutz, schalterAktion: { .ladeschutz($0) })]
        }
    }
    /// Beschriftung unter dem Pixelbild (links unten)
    static func bildUnter(_ n: Int, _ z: SetupZustand) -> String {
        switch n {
        case 1: return z.karte.map { "Card found · " + $0 } ?? "Scanning USB-C · HDMI in"
        case 2:
            switch z.netz {
            case .gefunden(let l): return "Found · " + (l.first ?? "console")
            case .sucht: return "Listening on your network …"
            default: return "Home network · PS5 · PS4 · Xbox"
            }
        case 3: return "Fig. 04 — Recordings"
        default: return "Fig. 05 — Controller"
        }
    }
}

/// Pixelbilder, die erst im Code entstehen
enum SetupBilder {
    static let radar = "bypass-radar-sheet"
    static let netz = "bypass-netz-sheet"
    static let aufnahme = "bypass-aufnahme-sheet"
    static func vorbereiten() {
    }
}

// MARK: - Seite eines Kapitels (ganzer Bildschirm; die Fläche darin ist logisch 1200 × 750)
//
// Aufteilung (2.12., „wie davor … aber halt ohne Bugs“): wieder die alte Anordnung – große Nummer oben LINKS, Kicker/
// Überschrift/Text oben RECHTS, Zeilen/Tasten/Knöpfe rechts unten, großes Pixelbild links unten. Die Überlappungen von damals
// sind ohne Umordnen gelöst:
//   Linien senkrecht 80 · 360 · 840 · 1120, waagerecht 64 · 375 (gestrichelt) · 686 (stehen fest im Wirt, mit den Haufen)
//   drei schwarze Flächen (KapitelSeite.staende) decken in der Seite die gemeinsamen Haufen ab und lassen die Linien
//   nur dort weg, wo Inhalt über sie liefe: oben links (Nummer, Linien 80/360/64/375 bleiben), oben 360–1120 (Linie 840
//   weg), unten 80–1120 (Linien 360 und 840 weg). Die gestrichelte 375 und der Rahmen 80/1120/64/686 bleiben überall.
//   Nummer: wird in die Zelle 80–360 eingepasst (12 pt Rand), nichts ragt mehr über 375, Inhalt endet 16 vor 1120.

/// zeichnet Nummer, Überschrift, Text und Zeilen; die Bedienteile liegen darin
private final class KapitelFlaeche: Flipped {
    weak var seite: KapitelSeite?
    override func draw(_ r: NSRect) { Raster.mitHaar(self) { seite?.zeichne() } }
    override func hitTest(_ p: NSPoint) -> NSView? { let v = super.hitTest(p); return v === self ? nil : v }
}

/// schwarzer Grund unter dem Pixelbild (alle Kapitel, 1.12.): deckt in der Rasterzelle des Bilds die gemeinsamen Pixel-Haufen ab –
/// ein Haufen im Bild sah sonst aus wie ein gerasterter Schatten (1.12., „hier verbuggt“).
/// Liegt in der Seite, wischt also mit ihr; nur das Innere der Zelle, die Haarlinien bleiben sichtbar.
private final class BildStand: Flipped {
    override var wantsUpdateLayer: Bool { !Bewegung.still }
    override func updateLayer() { layer?.backgroundColor = Raster.schwarz.cgColor }
    override func draw(_ r: NSRect) { Raster.schwarz.setFill(); bounds.fill() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
}

private final class KapitelSeite: Flipped {
    let schritt: Int
    var zustand: SetupZustand { didSet { if zustand != oldValue { aktualisiere(oldValue) } } }
    var aktion: ((SetupAktion) -> Void)?
    var weiter: (() -> Void)?, zurueck: (() -> Void)?, ueberspringen: (() -> Void)?
    private(set) var zeilen: [SetupZeile] = []
    private var bedien: [NSView?] = []
    fileprivate let flaeche = KapitelFlaeche()
    let bild: PunktSprite
    private let abtast = Flipped()
    /// schwarze Flächen (2.12.): oben links (Nummer), oben rechts (Text), ganzes unteres Band (Bild, Zeilen, Knöpfe)
    private let staende = [BildStand(), BildStand(), BildStand()]
    static let standZellen = [NSRect(x: 80, y: 64, width: 280, height: 311), NSRect(x: 360, y: 64, width: 760, height: 311),
                              NSRect(x: 80, y: 375, width: 1040, height: 311)]
    let weiterKnopf: RasterKnopf
    private let zurueckKnopf = RasterKnopf("Back", .neben)
    private let skipKnopf = RasterKnopf("Skip setup", .neben)
    /// logische Lage des Pixelbilds
    let bildRahmen: NSRect

    // rechte Spalte wie vor dem 1.12. (ab x 640), endet jetzt 16 vor der Linie 1120 (2.12.)
    static let zeilenY: CGFloat = 400, zeilenH: CGFloat = 52
    static let rechtsX: CGFloat = 640, rechtsB: CGFloat = 464
    /// Kapitel 05: erst die Tasten (4 Reihen à 28 ab 391, unter der gestrichelten 375), darunter die Zeile
    private var zeilenY0: CGFloat { schritt == 4 ? 515 : KapitelSeite.zeilenY }

    init(_ schritt: Int, _ z: SetupZustand) {
        self.schritt = schritt; self.zustand = z
        bild = PunktSprite(SetupSchritte.sprite(schritt), bilder: 24, dauer: SetupSchritte.spriteDauer(schritt))
        // groß wie vor dem 1.12. (2.12.): Kapitel 01 „b“ oben rechts ganz im oberen Band, sonst links unten unter der 375
        bildRahmen = schritt == 0 ? NSRect(x: 780, y: 80, width: 280, height: 280) : NSRect(x: 206, y: 386, width: 268, height: 268)
        let letzter = schritt == SetupSchritte.anzahl - 1
        weiterKnopf = RasterKnopf(schritt == 0 ? "Begin →" : (letzter ? "Start playing" : "Continue"), .haupt)
        super.init(frame: NSRect(x: 0, y: 0, width: 1200, height: 750))
        wantsLayer = true
        setAccessibilityRole(.group); setAccessibilityLabel(SetupSchritte.namen[schritt])
        flaeche.seite = self
        flaeche.bounds = NSRect(x: 0, y: 0, width: 1200, height: 750)
        for st in staende { st.wantsLayer = true; addSubview(st) }
        addSubview(bild)
        abtast.wantsLayer = true
        abtast.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.5).cgColor
        abtast.isHidden = true
        addSubview(abtast)
        addSubview(flaeche)
        weiterKnopf.kuerzel = schritt == 0 ? nil : "↵"
        weiterKnopf.setAccessibilityLabel(weiterKnopf.titel)
        weiterKnopf.klick = { [weak self] in self?.weiter?() }
        zurueckKnopf.klick = { [weak self] in self?.zurueck?() }
        skipKnopf.klick = { [weak self] in self?.ueberspringen?() }
        zurueckKnopf.isHidden = schritt == 0
        skipKnopf.isHidden = letzter
        for k in [zurueckKnopf, skipKnopf, weiterKnopf] { flaeche.addSubview(k) }
        baue()
        knoepfeOrdnen()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { let v = super.hitTest(p); return v === self ? nil : v }

    /// Lage im Bildschirm (u: logisch → Ansicht, wie RasterGrund.umrechnen)
    func passeAn(_ u: (NSRect) -> NSRect, skala f: CGFloat) {
        flaeche.frame = u(NSRect(x: 0, y: 0, width: 1200, height: 750))
        flaeche.bounds = NSRect(x: 0, y: 0, width: 1200, height: 750)
        bild.frame = u(bildRahmen)
        // Flächen zwischen den Linien (wie RasterGrund.alleZellen: ab Linie + 1 bis zur nächsten Linie)
        for (st, z) in zip(staende, KapitelSeite.standZellen) {
            let a = u(NSRect(x: z.minX, y: z.minY, width: 0, height: 0)).origin, b = u(NSRect(x: z.maxX, y: z.maxY, width: 0, height: 0)).origin
            st.frame = NSRect(x: a.x + 1, y: a.y + 1, width: max(0, b.x - a.x - 1), height: max(0, b.y - a.y - 1))
        }
        // Abtastlinie genau so breit wie das Bild (vor dem 1.12. ragte sie 40 pt über beide Seiten hinaus)
        abtast.frame = u(NSRect(x: bildRahmen.minX, y: bildRahmen.minY, width: bildRahmen.width, height: 2))
        abtastStarten(f)
    }
    private var abtastSkala: CGFloat = 1
    /// Kapitel 02 ohne Karte: eine Linie tastet das Bild ab (Ebenen-Animation in Stufen, läuft nur in diesem Kapitel)
    private func abtastStarten(_ f: CGFloat) {
        abtastSkala = f
        let an = schritt == 1 && zustand.karte == nil
        abtast.isHidden = !an || Bewegung.still
        guard let l = abtast.layer else { return }
        l.removeAnimation(forKey: "abtast")
        guard an, !Bewegung.still, !Bewegung.ruhig else { return }
        let a = CAKeyframeAnimation(keyPath: "transform")
        let n = 40, weg = (bildRahmen.height - 2) * f * -Mikro.oben(l)
        a.values = (0...n).map { NSValue(caTransform3D: CATransform3DMakeTranslation(0, (weg * CGFloat($0) / CGFloat(n)).rounded(), 0)) }
        a.calculationMode = .discrete
        a.duration = 2.2; a.repeatCount = .infinity
        l.add(a, forKey: "abtast")
    }

    private func zeilenRahmen(_ i: Int) -> NSRect {
        NSRect(x: KapitelSeite.rechtsX, y: zeilenY0 + CGFloat(i) * KapitelSeite.zeilenH, width: KapitelSeite.rechtsB, height: 46)
    }

    private func baue() {
        bedien.forEach { $0?.removeFromSuperview() }
        zeilen = SetupSchritte.zeilen(schritt, zustand)
        bedien = zeilen.enumerated().map { i, z -> NSView? in
            let r = zeilenRahmen(i)
            if let t = z.knopf {
                let b = RasterKnopf(t, .neben)
                b.an = z.knopfAn
                let w = max(96, b.breite)
                b.frame = NSRect(x: r.maxX - 7 - w, y: (r.midY - 16).rounded(), width: w, height: 32)
                b.klick = { [weak self] in if let self, let a = self.zeilen[i].aktion { self.aktion?(a) } }
                flaeche.addSubview(b); return b
            }
            if let w = z.schalter {
                let s = ESchalter(w) { [weak self] v in if let self, let f = self.zeilen[i].schalterAktion { self.aktion?(f(v)) } }
                s.frame = NSRect(x: r.maxX - 12 - 76, y: (r.midY - 12).rounded(), width: 76, height: 24)
                s.setAccessibilityLabel(z.titel)
                flaeche.addSubview(s); return s
            }
            return nil
        }
        flaeche.needsDisplay = true
    }
    private func knoepfeOrdnen() {
        // unten rechts: Neben-Knöpfe, dann der Hauptknopf (rechte Kante 16 vor der Linie 1120, 2.12.)
        var x: CGFloat = KapitelSeite.rechtsX + KapitelSeite.rechtsB
        weiterKnopf.frame = NSRect(x: x - 176, y: 620, width: 176, height: 42); x -= 176 + 8
        for k in [skipKnopf, zurueckKnopf] where !k.isHidden {
            let w = max(104, k.breite)
            k.frame = NSRect(x: x - w, y: 620, width: w, height: 42); x -= w + 8
        }
    }

    /// neuer Zustand: gleicher Aufbau → nur Texte/Werte, sonst neu bauen (z. B. Knopf wird zu „Granted“)
    private func aktualisiere(_ alt: SetupZustand) {
        let neu = SetupSchritte.zeilen(schritt, zustand)
        if (alt.karte == nil) != (zustand.karte == nil) { abtastStarten(abtastSkala) }
        guard neu.map(\.art) == zeilen.map(\.art) else { Bewegung.ueberblende(flaeche); baue(); return }
        if neu.map({ $0.titel + $0.unter + ($0.status ?? "") + ($0.knopf ?? "") }) != zeilen.map({ $0.titel + $0.unter + ($0.status ?? "") + ($0.knopf ?? "") })
            || SetupSchritte.bildUnter(schritt, alt) != SetupSchritte.bildUnter(schritt, zustand) {
            Bewegung.ueberblende(flaeche)
        }
        zeilen = neu
        for (i, z) in neu.enumerated() {
            if let b = bedien[i] as? RasterKnopf, let t = z.knopf {
                b.titel = t; b.an = z.knopfAn
                let r = zeilenRahmen(i), w = max(96, b.breite)
                b.frame = NSRect(x: r.maxX - 7 - w, y: (r.midY - 16).rounded(), width: w, height: 32)
            }
            if let s = bedien[i] as? ESchalter, let w = z.schalter, s.wert != w { s.wert = w }
        }
        flaeche.needsDisplay = true
    }

    static func stil(_ h: CGFloat, _ ausrichtung: NSTextAlignment = .left) -> NSParagraphStyle {
        let ab = NSMutableParagraphStyle(); ab.minimumLineHeight = h; ab.maximumLineHeight = h; ab.lineBreakMode = .byWordWrapping; ab.alignment = ausrichtung; return ab
    }
    private func text(_ s: String, _ f: NSFont, _ c: NSColor, _ r: NSRect, zeile: CGFloat, kern: CGFloat = 0) {
        (s as NSString).draw(with: r, options: [.usesLineFragmentOrigin],
                             attributes: [.font: f, .foregroundColor: c, .paragraphStyle: KapitelSeite.stil(zeile), .kern: kern])
    }

    /// in der Fläche (logisch): Nummer, Überschrift, Text, Zeilen – alte Anordnung, ohne Überlappungen (2.12.)
    fileprivate func zeichne() {
        // riesige Kapitel-Nummer oben links: Glyphen ab x 92, höchstens bis 348 (12 vor den Linien 80/360), Oberkante y 84
        // (wie vor dem 1.12.); passt „02“ in 300 pt nicht in die Zelle, wird sie in 4-pt-Stufen kleiner
        func nummer(_ g: CGFloat) -> NSAttributedString {
            NSAttributedString(string: String(format: "%02d", schritt + 1), attributes: [.font: Raster.schrift(g, .ultraLight), .foregroundColor: Raster.text, .kern: -g * 0.06])
        }
        func umriss(_ a: NSAttributedString) -> CGRect {
            let zeile = CTLineCreateWithAttributedString(a)
            if let ctx = NSGraphicsContext.current?.cgContext { return CTLineGetImageBounds(zeile, ctx) }
            return CGRect(origin: .zero, size: a.size())
        }
        var groesse: CGFloat = 300
        var nr = nummer(groesse), ib = umriss(nr)
        while ib.width > 256 && groesse > 160 { groesse -= 4; nr = nummer(groesse); ib = umriss(nr) }
        let grundlinie = (84 + ib.maxY).rounded()
        nr.draw(at: NSPoint(x: (92 - ib.minX).rounded(), y: grundlinie - Raster.schrift(groesse, .ultraLight).ascender))
        let grau = NSColor.white.withAlphaComponent(0.55)
        if schritt == 0 {
            // Kapitel 01: Überschrift und Text links unten (ab x 96, 16 neben der Linie 80), „What you need“ unter dem „b“
            text(SetupSchritte.titel(0), Raster.schrift(72, .light), Raster.text, NSRect(x: 96, y: 392, width: 720, height: 160), zeile: 76, kern: -2.2)
            text(SetupSchritte.unter(0), Raster.schrift(15), grau, NSRect(x: 96, y: 572, width: 470, height: 70), zeile: 23)
            Raster.beschrift("What you need", x: 760, mitteY: 492)
            text("A capture card – or a PS5, PS4 or Xbox on your network.", Raster.schrift(13), Raster.grau,
                 NSRect(x: 760, y: 506, width: 330, height: 60), zeile: 19)
            return
        }
        // oben rechts: Kicker, Überschrift, Text (bis 1104)
        let x = KapitelSeite.rechtsX
        Raster.beschrift(SetupSchritte.kicker(schritt), x: x, mitteY: 94, farbe: NSColor.white.withAlphaComponent(0.45))
        text(SetupSchritte.titel(schritt), Raster.schrift(58, .light), Raster.text, NSRect(x: x - 2, y: 110, width: 1104 - x + 2, height: 130), zeile: 60, kern: -1.7)
        text(SetupSchritte.unter(schritt), Raster.schrift(14), grau, NSRect(x: x, y: 254, width: 440, height: 70), zeile: 22)
        // unter dem Bild (links unten, 16 neben der Linie 80)
        Raster.beschrift(SetupSchritte.bildUnter(schritt, zustand), x: 96, mitteY: 668, farbe: NSColor.white.withAlphaComponent(0.45))
        if schritt == 4 { zeichneTasten() }
        for (i, z) in zeilen.enumerated() {
            let f = zeilenRahmen(i)
            Raster.panel.setFill(); f.fill()
            Raster.beschrift(String(UnicodeScalar(UInt8(65 + i))), x: f.minX + 16, mitteY: f.minY + 16)
            let rechts: CGFloat = bedien[i].map { $0.frame.minX - 12 } ?? f.maxX - 110
            Raster.zeile(z.titel, Raster.schrift(15), Raster.text, x: f.minX + 60, mitteY: f.minY + 16, breite: rechts - f.minX - 60)
            Raster.zeile(z.unter, Raster.schrift(11.5), Raster.grau, x: f.minX + 60, mitteY: f.minY + 32, breite: rechts - f.minX - 60)
            if let s = z.status, bedien[i] == nil {
                let w = Raster.beschriftBreite(s)
                if z.ok { Raster.gruen.setFill(); NSRect(x: f.maxX - 16 - w - 12, y: (f.midY - 2).rounded(), width: 4, height: 4).fill() }
                Raster.beschrift(s, x: f.maxX - 16, mitteY: f.midY, ausrichtung: 1, farbe: z.ok ? Raster.text : Raster.mono)
            }
        }
    }
    /// Kapitel 05: Tasten in zwei Spalten (Haarlinien-Kästchen + Bedeutung)
    private func zeichneTasten() {
        for (i, (k, t)) in SetupSchritte.tasten.enumerated() {
            // rechts unten (2.12.): zwei Spalten à 240 wie früher, vier Reihen à 28 ab 391 (unter der gestrichelten 375)
            let x = KapitelSeite.rechtsX + CGFloat(i / 4) * 240, y = 391 + CGFloat(i % 4) * 28
            let w = max(24, Raster.beschriftBreite(k) + 14)
            Raster.rahmen(NSRect(x: x, y: y + 2, width: w, height: 20), Raster.feldRand)
            Raster.beschrift(k, x: x + w / 2, mitteY: y + 12, ausrichtung: 0.5, farbe: Raster.text)
            Raster.zeile(t, Raster.schrift(14), Raster.grau, x: x + 64, mitteY: y + 12, breite: 160)
        }
    }
}

// MARK: - Kopf: Name links oben, kleine Vorschauen der Kapitel rechts oben (anklickbar)

private final class KapitelMini: KlickSteuer {
    let nr: Int
    var aktiv = false { didSet { if aktiv != oldValue { needsDisplay = true } } }
    var erledigt = false { didSet { if erledigt != oldValue { needsDisplay = true } } }
    private let bild: CGImage?
    init(_ nr: Int) {
        self.nr = nr
        // die erzeugten Sprites (Netz, Aufnahme) zuerst anlegen – der Kopf wird vor SetupAnsicht.init gebaut (1.12.: 03/04 ohne Bild)
        SetupBilder.vorbereiten()
        bild = Raster.bild(SetupSchritte.sprite(nr))
        super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = true
        setAccessibilityRole(.button); setAccessibilityLabel("Chapter \(nr + 1): " + SetupSchritte.namen[nr])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func zeichne() {
        Raster.flaeche(bounds, gedrueckt ? Raster.druckFlaeche : (schwebt ? Raster.schwebeFlaeche : Raster.panel),
                       rand: aktiv ? Raster.text : (schwebt ? Raster.schwebeRand : NSColor.white.withAlphaComponent(0.15)))
        let hell = aktiv || erledigt
        Zeichnen.text(String(format: "%02d", nr + 1), Raster.schrift(16, .light), Raster.text.withAlphaComponent(hell ? 0.92 : 0.4), x: 8, mitteY: 13, kern: -0.5)
        // Bildchen (1.12., „Rec und Remote passen nicht ganz“): Seitenverhältnis des Einzelbilds behalten und in ein festes
        // Feld oben rechts einpassen – nie bis an den Rand oder über die Beschriftung
        if let bild {
            let w = CGFloat(bild.width) / 24, h = CGFloat(bild.height)
            let feld = NSRect(x: bounds.maxX - 30, y: 5, width: 22, height: 18)
            let s = min(feld.width / max(1, w), feld.height / max(1, h))
            let g = NSSize(width: (w * s).rounded(), height: (h * s).rounded())
            let r = NSRect(x: feld.midX - g.width / 2, y: feld.midY - g.height / 2, width: g.width, height: g.height).integral
            Raster.zeichnePixel(bild, in: r, ausschnitt: CGRect(x: 0, y: 0, width: w, height: h), deckkraft: hell ? 0.75 : 0.3)
        }
        Raster.beschrift(SetupSchritte.namen[nr], x: 8, mitteY: bounds.maxY - 7, groesse: 6.5, farbe: NSColor.white.withAlphaComponent(0.42))
    }
}

private final class SetupKopf: Flipped {
    var schritt = 0 { didSet { if schritt != oldValue { needsDisplay = true } } }
    var minis: [KapitelMini] = []
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        bounds = NSRect(x: 0, y: 0, width: 1200, height: 64)
        minis = (0..<SetupSchritte.anzahl).map { i in
            let m = KapitelMini(i)
            m.frame = SetupKopf.mini(i)
            addSubview(m)
            return m
        }
    }
    /// Lage der Kapitel-Kärtchen (1.12.): je 122 × 36, 01–03 in der Mittelzelle (bis 828), 04–05 rechts (ab 852) –
    /// die Linie 840 läuft durch die Lücke statt durch Kärtchen 03
    static func mini(_ i: Int) -> NSRect {
        let x: CGFloat = i < 3 ? 438 + CGFloat(i) * 134 : 852 + CGFloat(i - 3) * 134
        return NSRect(x: x, y: 14, width: 122, height: 36)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) {
        Raster.mitHaar(self) {
            Raster.beschrift("Bypass · First run", x: 96, mitteY: 27, farbe: NSColor.white.withAlphaComponent(0.55))
            let hilfe = schritt == 0 ? "↵ Begin" : (schritt == SetupSchritte.anzahl - 1 ? "↵ Start playing · Esc Back" : "↵ Continue · Esc Back")
            Raster.beschrift(hilfe, x: 96, mitteY: 43, groesse: 8.5, farbe: NSColor.white.withAlphaComponent(0.3))
        }
    }
}

// MARK: - Schiene unten: fünf Schritte als Pixel-Reihen

private final class SetupSchiene: Flipped {
    var schritt = 0 { didSet { if schritt != oldValue { needsDisplay = true } } }
    var besucht: Set<Int> = [0] { didSet { if besucht != oldValue { needsDisplay = true } } }
    /// deckt die Pixel des gerade erreichten Schritts zu (läuft beim Wechsel hinaus: die Pixel gehen nacheinander an)
    let zelle = RasterZelle(frame: .zero)
    let deckel = Flipped()
    static let segmentY: CGFloat = 706
    /// Schritte auf dem Raster (1.12.): 01 links (80–360), 02–04 in der Mitte (360–840), 05 rechts (840–1120), je 12 Abstand
    /// zu den Linien – vorher lief die Linie 360 mitten durch „02 Capture card“
    static func segment(_ i: Int) -> NSRect {
        let lagen: [(CGFloat, CGFloat)] = [(92, 256), (372, 144), (528, 144), (684, 144), (852, 256)]
        let (x, w) = lagen[min(i, lagen.count - 1)]
        return NSRect(x: x, y: segmentY, width: w, height: 4)
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        bounds = NSRect(x: 0, y: 690, width: 1200, height: 60)
        deckel.wantsLayer = true
        deckel.layer?.backgroundColor = NSColor.black.cgColor
        zelle.addSubview(deckel)
        zelle.isHidden = true
        addSubview(zelle)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func draw(_ r: NSRect) {
        Raster.mitHaar(self) {
            for i in 0..<SetupSchritte.anzahl {
                let s = SetupSchiene.segment(i)
                let an = i <= schritt
                (an ? Raster.text : NSColor.white.withAlphaComponent(0.14)).setFill()
                var x = s.minX
                while x + 4 <= s.maxX { NSRect(x: x, y: s.minY, width: 4, height: 4).fill(); x += 6 }
                Raster.beschrift(String(format: "%02d ", i + 1) + SetupSchritte.namen[i], x: s.minX, mitteY: s.minY + 20, groesse: 9,
                                 farbe: NSColor.white.withAlphaComponent(an ? 0.85 : 0.35))
            }
        }
    }
}

// MARK: - Setup-Bildschirm

final class SetupAnsicht: Flipped {
    var zustand: SetupZustand { didSet { if zustand != oldValue { seite.zustand = zustand } } }
    var aktion: ((SetupAktion) -> Void)?
    /// „Start playing“ / „Skip setup“: Einrichtung fertig
    var fertig: (() -> Void)?
    private(set) var schritt = 0
    private var besucht: Set<Int> = [0]
    /// Vorschau-Video: Wechsel nicht abspielen, sondern als Ablauf bereithalten (laufenderWechsel)
    var videoModus = false
    private(set) var laufenderWechsel: (Ablauf, () -> Void)?
    /// Setup → Start: so lange nach dem Beginn des Hinauswischens öffnet der Startbildschirm
    static let startNachWeg = 0.26
    static let wischDauer = 0.56

    private let raster = RasterGrund()
    private let rasterZusatz = RasterGrund()
    private var seite: KapitelSeite
    private let kopf = SetupKopf(frame: .zero)
    private let schiene = SetupSchiene(frame: .zero)
    private let kante = CALayer()
    private var wechselNr = 0

    init(zustand: SetupZustand, schritt: Int = 0) {
        SetupBilder.vorbereiten()
        self.zustand = zustand
        self.schritt = max(0, min(SetupSchritte.anzahl - 1, schritt))
        seite = KapitelSeite(self.schritt, zustand)
        super.init(frame: NSRect(x: 0, y: 0, width: 1200, height: 750))
        wantsLayer = true
        appearance = Stil.dunkel
        setAccessibilityRole(.group); setAccessibilityLabel("Setup")
        raster.senkrecht = RasterGrund.gitterSenkrecht.map { .init(pos: $0) }
        raster.waagerecht = [.init(pos: 64), .init(pos: 375, gestrichelt: true), .init(pos: 686)]
        raster.kreuze = StartKarte.kreuzPunkte
        // im Betrieb stehen Linien, Fadenkreuze, Haufen und Schwarz fest im Wirt (GrundDimmer) – hier nur für Vorschau-Bilder
        raster.teile = .linien; raster.fuellen = false; raster.haufen = false; raster.nurVorschau = true
        addSubview(raster)
        rasterZusatz.teile = .zusatz; rasterZusatz.haufen = true; rasterZusatz.haufenNurVorschau = true; rasterZusatz.fuellen = false
        addSubview(rasterZusatz)
        haenge(seite)
        addSubview(seite)
        addSubview(kopf)
        addSubview(schiene)
        kante.magnificationFilter = .nearest; kante.minificationFilter = .nearest
        kante.contentsGravity = .resize
        kante.isHidden = true
        kante.actions = ["transform": NSNull(), "frame": NSNull(), "opacity": NSNull(), "hidden": NSNull(), "contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(kante)
        for m in kopf.minis { m.klick = { [weak self] in self?.gehe(zu: m.nr) } }
        besucht = Set(0...self.schritt)
        setzeSchritt(self.schritt)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isOpaque: Bool { Bewegung.still }
    override func resizeSubviews(withOldSize s: NSSize) { super.resizeSubviews(withOldSize: s); passeAn() }
    override func mouseDown(with e: NSEvent) {}
    /// während des Boot-Intros (liegt darunter): Klicks gehen an das Intro (überspringen), nicht an die Knöpfe
    var gesperrt = false
    override func hitTest(_ p: NSPoint) -> NSView? { gesperrt ? nil : super.hitTest(p) }
    /// Schwarz kommt im Betrieb vom gemeinsamen Grund – nur die Vorschau-Bilder füllen selbst
    override func draw(_ r: NSRect) { if Bewegung.still { Raster.schwarz.setFill(); bounds.fill() } }
    func halt() { wechselEnde?() }

    private func haenge(_ s: KapitelSeite) {
        s.aktion = { [weak self] a in self?.aktion?(a) }
        s.weiter = { [weak self] in self?.weiter() }
        s.zurueck = { [weak self] in self?.zurueck() }
        s.ueberspringen = { [weak self] in self?.fertig?() }
        s.frame = bounds
        s.passeAn(raster.umrechnen, skala: raster.skala)
    }

    // MARK: Navigation

    func weiter() { if schritt < SetupSchritte.anzahl - 1 { gehe(zu: schritt + 1) } else { fertig?() } }
    func zurueck() { if schritt > 0 { gehe(zu: schritt - 1) } }
    /// Tastatur: ↵ weiter, Esc/← zurück, → weiter; alles andere bleibt hier (keine Ebenen-Tasten während des Setups)
    func taste(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 36, 76: if !e.isARepeat { weiter() }; return true
        case 53, 123: if !e.isARepeat { zurueck() }; return true
        case 124: if !e.isARepeat { weiter() }; return true
        case 125, 126: return true
        default: return false
        }
    }

    func gehe(zu n: Int, animiert: Bool = true) {
        let n = max(0, min(SetupSchritte.anzahl - 1, n))
        guard n != schritt else { return }
        wechselEnde?()
        let vor = n > schritt
        let alt = seite
        let neu = KapitelSeite(n, zustand)
        haenge(neu)
        addSubview(neu, positioned: .above, relativeTo: alt)
        seite = neu
        besucht.insert(n)
        setzeSchritt(n)
        guard animiert, !Bewegung.still, window != nil || videoModus else { alt.removeFromSuperview(); return }
        if Bewegung.ruhig && !videoModus {
            alt.removeFromSuperview()
            if let l = neu.layer {
                let a = CABasicAnimation(keyPath: "opacity"); a.fromValue = 0; a.toValue = 1; a.duration = Bewegung.kurz
                l.add(a, forKey: "kapitel")
            }
            return
        }
        wische(rein: neu, raus: alt, vor: vor, beginn: 0, fuellen: vor ? n : nil)
    }

    /// Start → Setup: Kapitel wischt herein, Kopf und Schiene kommen, wenn der Startbildschirm weg ist
    func kommt(beginn: Double = 0) {
        guard !Bewegung.still else { return }
        for v in [kopf, schiene] { v.alphaValue = 1 }
        guard window != nil || videoModus, !Bewegung.ruhig else {
            if let l = layer { let a = CABasicAnimation(keyPath: "opacity"); a.fromValue = 0; a.toValue = 1; a.duration = Bewegung.normal; l.add(a, forKey: "kapitel") }
            return
        }
        wische(rein: seite, raus: nil, vor: true, beginn: beginn, fuellen: nil, rahmen: (beginn + 0.18, true))
    }
    /// Setup → Start: Kapitel wischt hinaus, Kopf und Schiene gehen zuerst; `fertig` danach (Ansicht entfernen)
    func weg(fertig: @escaping () -> Void) {
        wechselEnde?()
        guard !Bewegung.still, window != nil || videoModus else { fertig(); return }
        if Bewegung.ruhig && !videoModus {
            Bewegung.blende(self, auf: 0, dauer: Bewegung.kurz)
            DispatchQueue.main.asyncAfter(deadline: .now() + Bewegung.kurz + 0.02) { fertig() }
            return
        }
        wische(rein: nil, raus: seite, vor: true, beginn: 0, fuellen: nil, rahmen: (0, false), danach: fertig)
    }

    private var wechselEnde: (() -> Void)?
    /// Wischen mit gerasterter Kante: vorwärts läuft die Kante nach rechts (links das neue Kapitel), rückwärts nach links
    private func wische(rein: KapitelSeite?, raus: KapitelSeite?, vor: Bool, beginn: Double, fuellen: Int?,
                        rahmen: (Double, Bool)? = nil, danach: (() -> Void)? = nil) {
        let W = bounds.width, H = bounds.height, f = raster.skala
        let a = Ablauf()
        let bw = (200 * f).rounded()
        let d = SetupAnsicht.wischDauer, schritte = 28
        let kurve = Kurve.bezier(0.4, 0, 0.25, 1)
        // Kante: Bild je Größe/Richtung einmal
        let zellen = 50, zeilen = max(1, Int((H / (4 * f)).rounded(.up)))
        kante.contents = Dither.kante(zellen, zeilen, voll: 30...39).flatMap { b in vor ? b : b.gespiegelt() }
        kante.frame = Mikro.rahmen(NSRect(x: 0, y: 0, width: bw, height: H), in: self)
        kante.isHidden = false
        // über allen Kapitel-Ebenen (neue Seiten hängt AppKit oben ein)
        kante.zPosition = 50
        if kante.superlayer !== layer || layer?.sublayers?.last !== kante { layer?.addSublayer(kante) }
        let kanteMitte = (vor ? 0.7 : 0.3) * bw
        func x(_ p: Double) -> CGFloat { vor ? (-bw + (W + bw) * CGFloat(p)).rounded() : (W - (W + bw) * CGFloat(p)).rounded() }
        // (Lage statt Verschiebung: render(in:) der Vorschau-Videos kennt die Verschiebung von Masken nicht)
        let km = kante.position
        func kp(_ p: Double) -> NSValue { NSValue(point: NSPoint(x: km.x + x(p), y: km.y)) }
        a.stufen(kante, "position", [(0, kp(0))])
        a.verlauf(kante, "position", beginn, beginn + d, schritte: schritte, kurve: kurve) { kp($0) }
        a.stufen(kante, "opacity", [(0, zahl(beginn > 0 ? 0 : 1)), (beginn, zahl(1)), (beginn + d, zahl(0))])
        var masken: [(KapitelSeite, CALayer)] = []
        func maske(_ s: KapitelSeite, links: Bool) {
            guard let l = s.layer else { return }
            let m = CALayer()
            m.backgroundColor = NSColor.black.cgColor
            m.frame = l.bounds
            m.actions = ["transform": NSNull(), "position": NSNull()]
            let mm = m.position
            l.mask = m
            masken.append((s, m))
            // sichtbar links der Kante (links = true) bzw. rechts davon
            func lage(_ p: Double) -> NSValue { let e = x(p) + kanteMitte; return NSValue(point: NSPoint(x: mm.x + (links ? e - W : e), y: mm.y)) }
            a.stufen(m, "position", [(0, lage(0))])
            a.verlauf(m, "position", beginn, beginn + d, schritte: schritte, kurve: kurve) { lage($0) }
        }
        if let rein { maske(rein, links: vor) }
        if let raus { maske(raus, links: !vor) }
        // Schiene: die Pixel des neuen Schritts gehen nacheinander an
        if let n = fuellen, let dl = schiene.deckel.layer {
            let s = SetupSchiene.segment(n)
            schiene.zelle.frame = s.insetBy(dx: -1, dy: 0)
            schiene.deckel.frame = NSRect(x: 0, y: 0, width: s.width + 2, height: s.height)
            schiene.zelle.isHidden = false
            let px = s.width * f * -Mikro.oben(dl) * 0 + s.width * f
            a.stufen(dl, "transform", [(0, schub(0))])
            a.verlauf(dl, "transform", beginn + d * 0.55, beginn + d * 0.55 + 0.5, schritte: 34) { schub((px * CGFloat($0)).rounded()) }
        }
        // Kopf und Schiene (Setup ↔ Start): kommen bzw. gehen
        if let (t, an) = rahmen {
            for v in [kopf, schiene] {
                guard let l = v.layer else { continue }
                v.alphaValue = an ? 1 : 0
                a.stufen(l, "opacity", [(0, zahl(an ? 0 : 1))])
                a.verlauf(l, "opacity", t, t + 0.2, kurve: Kurve.weich) { zahl(an ? $0 : 1 - $0) }
            }
        }
        wechselNr += 1
        let nr = wechselNr
        var erledigt = false
        let ende: () -> Void = { [weak self, weak raus] in
            guard !erledigt else { return }
            erledigt = true
            a.halt()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for (s, m) in masken where s.layer?.mask === m { s.layer?.mask = nil }
            raus?.removeFromSuperview()
            if let self {
                self.kante.isHidden = true
                self.schiene.zelle.isHidden = true
                if self.wechselNr == nr { self.wechselEnde = nil; self.laufenderWechsel = nil }
            }
            CATransaction.commit()
            danach?()
        }
        wechselEnde = ende
        if videoModus { a.zeige(0); laufenderWechsel = (a, ende); return }
        a.spiele(ab: CACurrentMediaTime())
        DispatchQueue.main.asyncAfter(deadline: .now() + a.dauer + 0.02) { ende() }
    }

    /// Kopf, Schiene und Beschriftungen auf Schritt `n`
    private func setzeSchritt(_ n: Int) {
        schritt = n
        kopf.schritt = n
        for m in kopf.minis { m.aktiv = m.nr == n; m.erledigt = besucht.contains(m.nr) && m.nr < n }
        schiene.schritt = n
        schiene.besucht = besucht
        rasterZusatz.beschriftungen = []
        passeAn()
    }

    private func passeAn() {
        raster.frame = bounds
        rasterZusatz.frame = bounds
        let u = raster.umrechnen
        for v in subviews { if let s = v as? KapitelSeite { s.frame = bounds; s.passeAn(u, skala: raster.skala) } }
        kopf.frame = u(NSRect(x: 0, y: 0, width: 1200, height: 64))
        kopf.bounds = NSRect(x: 0, y: 0, width: 1200, height: 64)
        schiene.frame = u(NSRect(x: 0, y: 690, width: 1200, height: 60))
        schiene.bounds = NSRect(x: 0, y: 690, width: 1200, height: 60)
    }

    /// Vorschau-Bilder: Fokusring um den Hauptknopf
    var hauptKnopf: NSView { seite.weiterKnopf }
    /// Vorschau-Video: Pixelbilder auf den Stand der Uhr
    func videoStand(_ t: Double) {
        for v in subviews { if let s = v as? KapitelSeite { s.bild.standbild = Int(t / s.bild.dauer * Double(s.bild.bilder)) } }
    }
}

extension CGImage {
    /// waagerecht gespiegelt
    func gespiegelt() -> CGImage? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        ctx.translateBy(x: CGFloat(width), y: 0); ctx.scaleBy(x: -1, y: 1)
        ctx.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}

// MARK: - als Raster-Bildschirm: Linien und Grund stehen im Wirt; „Panel“ ist der Kopf (für die Messläufe)

extension SetupAnsicht: GrundBildschirm {
    var karteAnsicht: NSView { kopf }
    var panelTeile: [NSView] { [kopf, schiene] }
    var panelOhneRahmen: Bool { false }
    func pruefZellen() -> [CALayer] { [] }
    @discardableResult func inhalt(rein: Bool, beginn: Double, seitlich: Double?, sofort: Bool) -> Double { 0 }
}

// MARK: - App: Setup zeigen, Wahl umsetzen, zum Startbildschirm

/// Hilfsobjekte für Netz und Anmeldung, solange das Setup offen ist (läuft schon Remote Play, wird dessen Objekt benutzt)
final class SetupHilfe {
    var ps: PSFernspiel?
    var xbox: XboxFernspiel?
    var netz = SetupNetz.unbekannt
    var psn = false, xboxKonto = false
    var suchNr = 0
    var takt: Timer?
    func kontenLesen() {
        psn = Schluesselbund.lies("psn-konto") != nil
        xboxKonto = Schluesselbund.lies("xbox-konto") != nil
    }
    func aufraeumen() {
        takt?.invalidate(); takt = nil
        ps?.sucheStop(); ps = nil
        xbox = nil
        suchNr += 1
    }
}

extension App {
    static var setupFertig: Bool { ud.bool(forKey: "setupFertig") }

    /// nach dem Intro (bzw. beim Start ohne Intro): beim ersten Mal das Setup
    func setupBeimStart() {
        guard !App.setupFertig, setup == nil, erststart == nil else { return }
        zeigeSetup()
    }
    @objc func setupZeigen() { zeigeSetup() }

    func zeigeSetup() {
        guard setup == nil, intro == nil, erststart == nil else { return }
        // offene Ebene (Einstellungen, Tab-Menü) erst schließen, dann kommen
        if overlay.istOffen {
            overlay.schliesse()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.zeigeSetup() }
            return
        }
        let laeuft = karte10 != nil || aufnahme.geraet != nil || fern != nil || xbox != nil
        let s = neuesSetup()
        buehne.addSubview(s)
        s.layoutSubtreeIfNeeded()
        setup = s
        overlay.setzeStatus(nil)
        overlay.grundAbgleichen()
        if laeuft { aufnahme.setzeHintergrundUnscharf(true) }
        // Start → Setup: der Startbildschirm schließt (Panel blendet, Seiteninhalt gleitet hinaus), Kapitel 01 wischt herein
        let vonStart = startwahl != nil
        if let st = startwahl { st.halt(); startwahl = nil; Bewegung.schliesse(st) { [weak self] in if self?.startwahl !== st { st.removeFromSuperview() } } }
        s.kommt(beginn: vonStart ? 0.14 : 0)
        wechselProtokoll(vonStart ? "Start→Setup" : "→Setup", "Schließen + Wischen")
        overlay.grundAbgleichen()
        setupTaktStarten()
        protokoll("Setup: geöffnet")
    }
    /// neues Setup in Bühnengröße, mit Wahl und Ende verdrahtet (noch nicht eingehängt)
    func neuesSetup() -> SetupAnsicht {
        setupHilfe.kontenLesen()
        let s = SetupAnsicht(zustand: setupZustand())
        s.frame = buehne.bounds
        s.autoresizingMask = [.width, .height]
        s.resizeSubviews(withOldSize: s.bounds.size)
        s.aktion = { [weak self] a in self?.setupAktion(a) }
        s.fertig = { [weak self] in self?.setupBeenden() }
        return s
    }
    /// Zustand (Rechte, Karte, Netz, Konten) einmal je Sekunde nachführen, solange das Setup offen ist
    func setupTaktStarten() {
        setupHilfe.takt?.invalidate()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.setupAuffrischen() } }
        RunLoop.main.add(t, forMode: .common)
        setupHilfe.takt = t
    }

    /// „Start playing“ / „Skip setup“: gespeichert, Startbildschirm kommt (das Kapitel wischt hinaus)
    func setupBeenden() {
        guard let s = setup else { return }
        if let e = erststart { e.ueberspringen() }
        ud.set(true, forKey: "setupFertig")
        setupHilfe.aufraeumen()
        startKontenVergessen()
        protokoll("Setup: fertig (Schritt \(s.schritt + 1))")
        zeigeStartwahl(ausSetup: s)
    }
    /// nach zeigeStartwahl(ausSetup:): das Kapitel wischt hinaus, danach ist das Setup weg
    func setupWeg() {
        guard let s = setup else { return }
        setup = nil
        s.weg { s.removeFromSuperview() }
    }

    func setupAuffrischen() {
        guard let s = setup else { return }
        s.zustand = setupZustand()
    }

    func setupZustand() -> SetupZustand {
        var z = SetupZustand()
        func recht(_ m: AVMediaType) -> SetupRecht {
            switch AVCaptureDevice.authorizationStatus(for: m) {
            case .authorized: return .ja
            case .notDetermined: return .offen
            default: return .nein
            }
        }
        z.kamera = recht(.video); z.mikro = recht(.audio)
        if let k = startKarteGefunden() {
            z.karte = k.name
            z.karteUnter = k.modell?.mac == false ? "Not supported on Mac" : (k.laeuft ? "Running" : "Found")
        }
        let h = setupHilfe
        if let f = fern ?? h.ps, !f.funde.isEmpty, h.netz == .sucht || h.netz == .nichts || fern != nil {
            h.netz = .gefunden(f.funde.map { "\($0.ps5 ? "PS5" : "PS4") “\($0.name)”" })
        }
        z.netz = h.netz
        if let f = fern ?? h.ps, f.konto != nil { h.psn = true }
        z.psn = h.psn
        if let f = h.ps, !h.psn, f.status != "Ready" { z.psnText = f.status }
        if let x = xbox ?? h.xbox {
            if x.konto != nil { h.xboxKonto = true }
            z.xboxCode = x.anmeldeCode?.code
        }
        z.xbox = h.xboxKonto
        z.videoOrdner = Ablage.kurz(Ablage.videos)
        z.fotoOrdner = Ablage.kurz(Ablage.fotos)
        z.clips = aufnahme.video.clipsAn
        z.ladeschutz = ladeschutzAn
        return z
    }

    func setupAktion(_ a: SetupAktion) {
        let h = setupHilfe
        switch a {
        case .kamera, .mikro:
            let art: AVMediaType = a == .kamera ? .video : .audio
            protokoll("Setup: frage \(a == .kamera ? "Kamera" : "Mikrofon")")
            // 29.11.: ein Klick fragt alles, was die Karte braucht – Kamera und Mikrofon direkt nacheinander (die normalen
            // Ja/Nein-Fragen von macOS, nie ein Passwort); schon beantwortete Fragen stellt macOS nicht noch einmal
            AVCaptureDevice.requestAccess(for: art) { [weak self] ok in
                DispatchQueue.main.async {
                    if art == .video { self?.kameraErlaubt = ok }
                    self?.setupAuffrischen()
                    let zweite: AVMediaType = art == .video ? .audio : .video
                    guard AVCaptureDevice.authorizationStatus(for: zweite) == .notDetermined else { return }
                    AVCaptureDevice.requestAccess(for: zweite) { ok2 in
                        DispatchQueue.main.async {
                            if zweite == .video { self?.kameraErlaubt = ok2 }
                            self?.setupAuffrischen()
                        }
                    }
                }
            }
        case .systemeinstellungen(let bereich):
            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + bereich) { NSWorkspace.shared.open(u) }
        case .konsoleSuchen:
            // einmal im Heimnetz suchen: macOS fragt dabei nach „Lokales Netzwerk“
            let f: PSFernspiel
            if let l = fern { f = l } else if let p = h.ps { f = p } else { f = PSFernspiel(); h.ps = f }
            f.geaendert = { [weak self] in self?.setupAuffrischen() }
            if fern == nil { f.sucheStop(); f.sucheStart() }
            h.netz = .sucht
            h.suchNr += 1
            let nr = h.suchNr
            protokoll("Setup: suche Konsole im Heimnetz")
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self, weak f] in
                guard let self, self.setupHilfe.suchNr == nr else { return }
                if let f, !f.funde.isEmpty { self.setupHilfe.netz = .gefunden(f.funde.map { "\($0.ps5 ? "PS5" : "PS4") “\($0.name)”" }) }
                else if self.setupHilfe.netz == .sucht { self.setupHilfe.netz = .nichts }
                if self.fern == nil { f?.sucheStop() }
                self.setupAuffrischen()
            }
        case .psnAnmelden:
            let f: PSFernspiel
            if let l = fern { f = l } else if let p = h.ps { f = p } else { f = PSFernspiel(); h.ps = f }
            if fern == nil { f.geaendert = { [weak self] in self?.setupAuffrischen() } }
            f.anmelden()
        case .xboxAnmelden:
            let x: XboxFernspiel
            if let l = xbox { x = l } else if let p = h.xbox { x = p } else { x = XboxFernspiel(); h.xbox = x }
            if xbox == nil { x.geaendert = { [weak self] in self?.setupAuffrischen() } }
            x.anmelden()
        case .xboxSeite:
            let seite = (xbox ?? h.xbox)?.anmeldeCode?.seite ?? "https://www.microsoft.com/link"
            if let u = URL(string: seite) { NSWorkspace.shared.open(u) }
        case .ordner(let k):
            waehleOrdner(k)
        case .clips(let v):
            aufnahme.video.clipsAn = v
        case .ladeschutz(let v):
            ladeschutzAn = v
        }
        setupAuffrischen()
    }
}
