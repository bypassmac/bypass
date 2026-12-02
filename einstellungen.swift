// einstellungen.swift – Einstellungen-Fenster im Look „Raster“ (Board R03; Inhalte wie W2–W7, W10, W13).
// Schwarzer Grund mit Haarlinien-Raster; Index links (01 Quelle … 08 Mac & Controller, „Zurück zum Spiel“),
// rechts flaches Felder-Panel (Kopf mit Nummer + Titel, Zurücksetzen) mit Abschnitten aus Haarlinien-Zeilen; Fig. 04 Karte rechts unten.
// Läuft Remote Play, zeigt „Quelle“ die Verbindungsseite (W13). Alles selbst gezeichnet, Rahmen-Layout wie glasmenue.swift.
// Jede Änderung wirkt sofort auf dieselben Werte wie vorher (OverlayDaten) und baut die Seite neu.
import AppKit
import AVFoundation

// MARK: - Stil (Look „Raster“, Board R03)

private enum E {
    static let feldRand = Raster.feldRand
    static let feldSchwebt = Raster.schwebeRand
    static let flaecheSchwebt = Raster.schwebeFlaeche
    static let spur = NSColor.white.withAlphaComponent(0.22)
    static let linie = NSColor.white.withAlphaComponent(0.10)
    static let neben = Raster.grau
    static let kopf = Raster.mono
    static let blass = NSColor.white.withAlphaComponent(0.32)
    static let gruen = Raster.gruen
    static let gelb = Stil.farbe(0xF5C84B)
    static let rot = Stil.farbe(0xFF6B5B)
    static let tinte = NSColor.black
    /// Live-Ansicht (Seite Picture kompakt): kleinere Schrift für die ganze gerade gebaute Seite
    static var klein = false
    static func name() -> NSFont { Raster.schrift(klein ? 12 : 14) }
    static func hinweis() -> NSFont { Raster.schrift(klein ? 10.5 : 12) }
    static func steuer() -> NSFont { Raster.schrift(klein ? 11 : 12) }
    static func zahl(_ g: CGFloat, _ w: NSFont.Weight = .regular) -> NSFont { NSFont.monospacedSystemFont(ofSize: g, weight: w) }
    static func plus(_ v: Float) -> String { (v >= 0 ? "+" : "−") + "\(Int(abs(v * 100).rounded()))" }
    /// Haarlinien-Rahmen (1 pt, innen)
    static func rahmen(_ r: NSRect, _ c: NSColor) { Raster.rahmen(r, c) }
    /// kleines Quadrat statt Punkt (Grün nur für den Live-Punkt)
    static func quadrat(_ m: NSPoint, _ c: NSColor, _ g: CGFloat = 6) {
        c.setFill(); NSRect(x: (m.x - g / 2).rounded(), y: (m.y - g / 2).rounded(), width: g, height: g).fill()
    }
    /// dünner Chevron nach unten (9 × 6)
    static func chevron(_ m: NSPoint, _ c: NSColor) {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: m.x - 3.5, y: m.y - 1.75)); p.line(to: NSPoint(x: m.x, y: m.y + 1.75)); p.line(to: NSPoint(x: m.x + 3.5, y: m.y - 1.75))
        p.lineWidth = Raster.haar; c.setStroke(); p.stroke()
    }
    static func chevronPfad() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -3.5, y: -1.75)); p.addLine(to: CGPoint(x: 0, y: 1.75)); p.addLine(to: CGPoint(x: 3.5, y: -1.75))
        return p
    }
}

private extension String { var nichtLeer: String? { isEmpty ? nil : self } }

// MARK: - Bedienteile (Rahmen-Layout)

class EKlick: KlickSteuer {
    override init(frame: NSRect) { super.init(frame: frame); translatesAutoresizingMaskIntoConstraints = true }
    required init?(coder: NSCoder) { fatalError() }
}

/// Schalter AUS | EIN: Versal-Angabe + eckiger Haarlinien-Kasten 40 × 20 mit invertiertem Block.
/// Bewegung: der Block gleitet hinüber (streckt sich kurz in die Richtung), die Angabe wechselt im Pixel-Zerfall.
final class ESchalter: EKlick {
    var wert: Bool { didSet { if wert != oldValue { umschalten() }; needsDisplay = true } }
    var wechsel: ((Bool) -> Void)?
    private var block: CALayer?, schrift: CALayer?, schriftZelle: CALayer?
    init(_ wert: Bool, an: Bool = true, _ f: ((Bool) -> Void)? = nil) {
        self.wert = wert
        super.init(frame: NSRect(x: 0, y: 0, width: 76, height: 24))
        self.an = an; wechsel = f
        klick = { [unowned self] in self.wert.toggle(); self.wechsel?(self.wert) }
        setAccessibilityRole(.checkBox)
    }
    required init?(coder: NSCoder) { fatalError() }
    /// Kasten folgt der Höhe (24 → 40 × 20, kompakt 18 → 28 × 14)
    private var box: NSRect { let h = bounds.height - 4; return NSRect(x: bounds.width - 2 * h, y: 2, width: 2 * h, height: h) }
    private func blockRahmen(_ w: Bool) -> NSRect {
        let b = box, bw = (b.width - 8) / 2
        return NSRect(x: b.minX + (w ? b.width - 3 - bw : 3), y: b.minY + 3, width: bw, height: b.height - 6)
    }
    private func blockFarbe(_ w: Bool) -> CGColor { (w ? Raster.text : Raster.text.withAlphaComponent(0.42)).cgColor }
    private var schriftRahmen: NSRect { NSRect(x: 0, y: (bounds.midY - 7).rounded(), width: box.minX - 10, height: 14) }
    private func schriftBild(_ w: Bool) -> CGImage? {
        let r = schriftRahmen
        return Mikro.bild(r.size, skala: Mikro.skala(self)) {
            Raster.beschrift(w ? "On" : "Off", x: r.width, mitteY: r.height / 2, ausrichtung: 1, farbe: w ? Raster.text : Raster.mono)
        }
    }
    override func druckWirkung(_ unten: Bool) {}
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); richte() }
    /// im Fenster: Block und Angabe als Ebenen (bewegen sich ohne Neuzeichnen); Vorschau: alles gezeichnet
    private func richte() {
        guard let l = Mikro.ebene(self) else { block?.removeFromSuperlayer(); schriftZelle?.removeFromSuperlayer(); block = nil; schrift = nil; schriftZelle = nil; return }
        if block == nil {
            let b = CALayer(); b.actions = Mikro.ohneAktion; l.addSublayer(b); block = b
            let z = CALayer(); z.actions = Mikro.ohneAktion; l.addSublayer(z); schriftZelle = z
            let t = CALayer(); t.actions = Mikro.ohneAktion; t.contentsGravity = .resize; z.addSublayer(t); schrift = t
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        block?.frame = Mikro.rahmen(blockRahmen(wert), in: self); block?.backgroundColor = blockFarbe(wert)
        schriftZelle?.frame = l.bounds
        schrift?.frame = Mikro.rahmen(schriftRahmen, in: self); schrift?.contents = schriftBild(wert)
        CATransaction.commit()
        needsDisplay = true
    }
    private func umschalten() {
        guard let b = block, let t = schrift, let z = schriftZelle else { return }
        let r0 = Mikro.rahmen(blockRahmen(!wert), in: self), r1 = Mikro.rahmen(blockRahmen(wert), in: self)
        // Block: gleitet hinüber und streckt sich dabei kurz in die Laufrichtung
        let mitte = CGRect(x: min(r0.minX, r1.minX) + 4, y: r0.minY, width: r0.width + abs(r1.minX - r0.minX) - 8, height: r0.height)
        Mikro.spiele(b, "position", [r0, mitte, r1].map { NSValue(point: NSPoint(x: $0.midX, y: $0.midY)) }, zeiten: [0, 0.45, 1], dauer: 0.24, name: "gleite")
        Mikro.spiele(b, "bounds", [r0, mitte, r1].map { NSValue(rect: NSRect(origin: .zero, size: $0.size)) }, zeiten: [0, 0.45, 1], dauer: 0.24, name: "strecke")
        Mikro.spiele(b, "backgroundColor", [blockFarbe(!wert), blockFarbe(wert)], dauer: 0.2, name: "farbe")
        // Angabe: Pixel-Zerfall AUS → EIN
        let alt = t.contents
        CATransaction.begin(); CATransaction.setDisableActions(true); t.contents = schriftBild(wert); CATransaction.commit()
        if let alt, Mikro.bewegt { Bewegung.pixelTausch(zelle: z, neu: t, altBild: alt, altRahmen: t.frame) }
    }
    override func zeichne() {
        let box = self.box
        if gedrueckt { Raster.druckFlaeche.setFill(); box.fill() } else if schwebt { Raster.schwebeFlaeche.setFill(); box.fill() }
        E.rahmen(box, schwebt ? E.feldSchwebt : (wert ? NSColor.white.withAlphaComponent(0.3) : E.feldRand))
        guard block == nil else { return }
        NSColor(cgColor: blockFarbe(wert))?.setFill(); blockRahmen(wert).fill()
        Raster.beschrift(wert ? "On" : "Off", x: box.minX - 10, mitteY: bounds.midY, ausrichtung: 1, farbe: wert ? Raster.text : Raster.mono)
    }
}

/// Segment: Haarlinien-Kasten mit gleich breiten Feldern, gewählt = invertiert (weiße Fläche, schwarze Schrift).
/// Bewegung: der weiße Block gleitet zum neuen Feld und streckt sich dabei kurz zu ihm hin; die Schrift wechselt genau an
/// seiner Kante die Farbe (schwarze Schrift liegt im Block und steht still, während er gleitet).
private final class ESegment: Steuer, FeldSchweben {
    let titel: [String]
    var gewaehlt: Int { didSet { if gewaehlt != oldValue { gleite(von: oldValue) }; needsDisplay = true } }
    var wahl: ((Int) -> Void)?
    private var block: CALayer?, tinte: CALayer?
    /// 28.11. spät („die 30-50-60-Hz-Felder sollen nicht alle gleich leuchten“): Schweben gilt je Feld – nur das Feld unter
    /// der Maus bekommt Fläche und eigene Haarlinie, nicht der ganze Kasten
    private(set) var schwebFeld: Int? { didSet { if schwebFeld != oldValue { if an { Bewegung.ueberblende(self, dauer: Bewegung.schweben) }; faerbe(); needsDisplay = true } } }
    /// gedrückt: nur das Feld, auf dem die Maus herunterging
    private var druckFeld: Int? { didSet { if druckFeld != oldValue { needsDisplay = true } } }
    init(_ titel: [String], _ i: Int, an: Bool = true, breite: CGFloat? = nil, hoehe: CGFloat = 28, _ f: ((Int) -> Void)? = nil) {
        self.titel = titel; gewaehlt = i
        let tw = titel.map { Zeichnen.groesse($0, E.steuer()).width }.max() ?? 30
        let natur = CGFloat(titel.count) * (tw + 24) + 2
        super.init(frame: NSRect(x: 0, y: 0, width: ceil(breite ?? natur), height: hoehe))
        translatesAutoresizingMaskIntoConstraints = true
        self.an = an; wahl = f
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityRole(.radioGroup)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func felder() -> [NSRect] {
        let n = CGFloat(max(1, titel.count)), inn = bounds.insetBy(dx: 1, dy: 1)
        return (0..<titel.count).map { i in
            let a = (inn.minX + inn.width * CGFloat(i) / n).rounded(), b = (inn.minX + inn.width * CGFloat(i + 1) / n).rounded()
            return NSRect(x: a, y: inn.minY, width: b - a, height: inn.height)
        }
    }
    private func feld(bei p: NSPoint) -> Int? {
        let fs = felder()
        if let i = fs.firstIndex(where: { $0.contains(p) }) { return i }
        guard bounds.contains(p), !fs.isEmpty else { return nil }
        return p.x < fs[0].minX ? 0 : (p.x >= fs[fs.count - 1].maxX ? fs.count - 1 : nil)
    }
    /// Feld unter der Maus (ohne Maus im Kasten, z. B. Controller-Fokus: das gewählte)
    private func schwebFeldJetzt() -> Int? {
        guard schwebt, an else { return nil }
        if let w = window {
            let p = convert(w.mouseLocationOutsideOfEventStream, from: nil)
            if bounds.contains(p) { return feld(bei: p) }
        }
        return gewaehlt >= 0 && gewaehlt < titel.count ? gewaehlt : nil
    }
    /// Vorschau/Kontaktbogen: Schweben über Feld `i` setzen (nil = keins)
    func schwebeFeld(_ i: Int?) {
        if let i { schwebt = true; schwebFeld = i } else { schwebt = false; schwebFeld = nil }
    }
    override func mouseMoved(with e: NSEvent) {
        guard schwebt, an else { return }
        schwebFeld = feld(bei: punkt(e))
    }
    override func mouseDown(with e: NSEvent) {
        guard an else { return }
        druckFeld = feld(bei: punkt(e))
    }
    override func mouseDragged(with e: NSEvent) {
        guard an, druckFeld != nil else { return }
        let i = feld(bei: punkt(e))
        druckFeld = i; if schwebt { schwebFeld = i }
    }
    override func mouseUp(with e: NSEvent) {
        guard let i = druckFeld else { return }
        druckFeld = nil
        guard an, feld(bei: punkt(e)) == i, i != gewaehlt else { return }
        gewaehlt = i; wahl?(i)
    }
    override func druckWirkung(_ unten: Bool) {}
    override func schwebenGeaendert() { schwebFeld = schwebFeldJetzt(); faerbe() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); druckFeld = nil; richte() }
    private func tintenBild() -> CGImage? {
        let fs = felder(), t = titel
        return Mikro.bild(bounds.size, skala: Mikro.skala(self)) {
            for (i, r) in fs.enumerated() { Zeichnen.text(t[i], E.steuer(), E.tinte, x: r.midX, mitteY: r.midY, ausrichtung: 0.5) }
        }
    }
    private func richte() {
        guard let l = Mikro.ebene(self), gewaehlt >= 0, gewaehlt < titel.count else {
            block?.removeFromSuperlayer(); block = nil; tinte = nil; needsDisplay = true; return
        }
        if block == nil {
            let b = CALayer(); b.actions = Mikro.ohneAktion; b.masksToBounds = true; b.anchorPoint = .zero
            let t = CALayer(); t.actions = Mikro.ohneAktion; t.anchorPoint = .zero; t.contentsGravity = .resize
            b.addSublayer(t); l.addSublayer(b); block = b; tinte = t
        }
        let r = Mikro.rahmen(felder()[gewaehlt], in: self)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        block?.bounds = CGRect(origin: .zero, size: r.size); block?.position = r.origin
        tinte?.bounds = l.bounds; tinte?.position = CGPoint(x: -r.minX, y: -r.minY); tinte?.contents = tintenBild()
        CATransaction.commit()
        faerbe(); needsDisplay = true
    }
    /// gewählter Block: nur heller, wenn die Maus über GENAU diesem Feld steht
    private var gewaehltSchwebt: Bool { schwebt && schwebFeld == gewaehlt }
    private func faerbe() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        block?.backgroundColor = (gewaehltSchwebt ? Raster.gewaehltSchwebt : Raster.text).cgColor
        CATransaction.commit()
    }
    private func gleite(von alt: Int) {
        faerbe()
        guard let b = block, let t = tinte else { richte(); return }
        guard alt >= 0, alt < titel.count, gewaehlt >= 0, gewaehlt < titel.count else { richte(); return }
        let fs = felder()
        let r0 = Mikro.rahmen(fs[alt], in: self), r1 = Mikro.rahmen(fs[gewaehlt], in: self)
        // Strecken: die führende Kante läuft voraus, die hintere folgt
        let rechts = r1.minX > r0.minX
        let vorn = rechts ? r0.maxX + (r1.maxX - r0.maxX) * 0.8 : r0.minX + (r1.minX - r0.minX) * 0.8
        let hinten = rechts ? r0.minX + (r1.minX - r0.minX) * 0.15 : r0.maxX + (r1.maxX - r0.maxX) * 0.15
        let m = rechts ? CGRect(x: hinten, y: r0.minY, width: vorn - hinten, height: r0.height) : CGRect(x: vorn, y: r0.minY, width: hinten - vorn, height: r0.height)
        let z = [0, 0.4, 1.0]
        Mikro.spiele(b, "position", [r0, m, r1].map { NSValue(point: $0.origin) }, zeiten: z, dauer: 0.25, name: "gleite")
        Mikro.spiele(b, "bounds", [r0, m, r1].map { NSValue(rect: NSRect(origin: .zero, size: $0.size)) }, zeiten: z, dauer: 0.25, name: "strecke")
        Mikro.spiele(t, "position", [r0, m, r1].map { NSValue(point: NSPoint(x: -$0.minX, y: -$0.minY)) }, zeiten: z, dauer: 0.25, name: "tinte")
    }
    /// Rahmen eines Felds samt seiner Haarlinien (Trennlinie links bzw. Außenrand)
    private func feldKasten(_ i: Int, _ fs: [NSRect]) -> NSRect {
        let x0 = i == 0 ? 0 : fs[i].minX
        let x1 = i == fs.count - 1 ? bounds.width : fs[i + 1].minX + 1
        return NSRect(x: x0, y: 0, width: x1 - x0, height: bounds.height)
    }
    override func zeichne() {
        let fs = felder()
        let sf = schwebt ? schwebFeld.flatMap { $0 >= 0 && $0 < fs.count ? $0 : nil } : nil
        let df = druckFeld.flatMap { $0 >= 0 && $0 < fs.count && $0 != gewaehlt ? $0 : nil }
        // nur das eine Feld unter der Maus (bzw. das gedrückte) bekommt Fläche – nicht der ganze Kasten
        if let df { Raster.druckFlaeche.setFill(); fs[df].fill() }
        else if let sf, sf != gewaehlt { E.flaecheSchwebt.setFill(); fs[sf].fill() }
        let hell: NSRect? = block == nil && gewaehlt >= 0 && gewaehlt < fs.count ? fs[gewaehlt] : nil
        if let hell { (gewaehltSchwebt ? Raster.gewaehltSchwebt : Raster.text).setFill(); hell.fill() }
        // Trennlinien zwischen den Feldern (unter dem Block verdeckt)
        for r in fs.dropFirst() {
            if let h = hell, h.intersects(NSRect(x: r.minX, y: 1, width: 1, height: bounds.height - 2)) { continue }
            Raster.linieV(x: r.minX, y: 1, hoehe: bounds.height - 2, E.feldRand)
        }
        E.rahmen(bounds, E.feldRand)
        // eigene, hellere Haarlinie um das schwebende Feld
        if let f = df ?? sf, f != gewaehlt { E.rahmen(feldKasten(f, fs), E.feldSchwebt) }
        for (i, r) in fs.enumerated() {
            Zeichnen.text(titel[i], E.steuer(), i == gewaehlt && hell != nil ? E.tinte : Raster.text, x: r.midX, mitteY: r.midY, ausrichtung: 0.5)
        }
    }
}

/// Auswahl: Haarlinien-Kasten mit Text und dünnem Chevron, öffnet das Aufklappmenü (bausteine.swift) bündig darunter.
/// Offen: Chevron dreht sich um 180°, Haarlinie heller.
private final class EAuswahl: EKlick {
    var eintraege: [MenueEintrag]
    var gewaehlt: Int?
    var platzhalter = "—"
    var wahl: ((Int) -> Void)?
    private var offen = false { didSet { if offen != oldValue { drehe(); needsDisplay = true } } }
    private var pfeil: CAShapeLayer?
    /// angezeigter Text (gewählter Eintrag oder Platzhalter)
    var anzeige: String { gewaehlt.flatMap { $0 < eintraege.count ? eintraege[$0].titel : nil } ?? platzhalter }
    init(_ titel: [String], _ i: Int, unter: [String?]? = nil, breite: CGFloat? = nil, an: Bool = true, _ f: ((Int) -> Void)? = nil) {
        eintraege = titel.enumerated().map { MenueEintrag(titel: $1, unter: unter?[$0]) }
        gewaehlt = i >= 0 && i < titel.count ? i : nil
        let tw = titel.map { Zeichnen.groesse($0, E.steuer()).width }.max() ?? 60
        super.init(frame: NSRect(x: 0, y: 0, width: ceil(breite ?? min(250, max(90, tw + 42))), height: 30))
        self.an = an && !titel.isEmpty; wahl = f
        klick = { [unowned self] in
            let liste = self.eintraege.enumerated().map { i, e -> MenueEintrag in var x = e; x.haken = i == self.gewaehlt; return x }
            let m = Menue.zeige(an: self, liste, buendig: true, wahl: { [weak self] i in
                guard let self else { return }
                self.gewaehlt = i; self.needsDisplay = true; self.wahl?(i)
            }, zu: { [weak self] in self?.offen = false })
            self.offen = m != nil
        }
        setAccessibilityRole(.popUpButton)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func druckWirkung(_ unten: Bool) {}
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let l = Mikro.ebene(self) else { pfeil?.removeFromSuperlayer(); pfeil = nil; return }
        if pfeil == nil {
            let p = CAShapeLayer(); p.actions = Mikro.ohneAktion
            p.fillColor = nil; p.strokeColor = Raster.text.cgColor
            var spiegel = CGAffineTransform(scaleX: 1, y: Mikro.oben(l) > 0 ? -1 : 1)   // Spitze zeigt auf dem Schirm nach unten
            p.path = E.chevronPfad().copy(using: &spiegel)
            l.addSublayer(p); pfeil = p
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let m = Mikro.rahmen(NSRect(x: bounds.width - 14.5, y: bounds.midY, width: 0, height: 0), in: self)
        pfeil?.position = m.origin; pfeil?.lineWidth = Raster.haarFuer(self)
        pfeil?.transform = offen ? CATransform3DMakeRotation(.pi, 0, 0, 1) : CATransform3DIdentity
        CATransaction.commit()
    }
    private func drehe() {
        guard let p = pfeil else { return }
        let a = offen ? CATransform3DIdentity : CATransform3DMakeRotation(.pi, 0, 0, 1), b = offen ? CATransform3DMakeRotation(.pi, 0, 0, 1) : CATransform3DIdentity
        Mikro.spiele(p, "transform", [a, b].map { NSValue(caTransform3D: $0) }, dauer: 0.22, name: "dreh")
    }
    override func zeichne() {
        let hell = schwebt || gedrueckt || offen
        if gedrueckt { Raster.druckFlaeche.setFill(); bounds.fill() } else if hell { E.flaecheSchwebt.setFill(); bounds.fill() }
        E.rahmen(bounds, hell ? E.feldSchwebt : E.feldRand)
        let t = gewaehlt.flatMap { $0 < eintraege.count ? eintraege[$0].titel : nil } ?? platzhalter
        Raster.zeile(t, E.steuer(), gewaehlt == nil ? E.neben : Raster.text, x: 10, mitteY: bounds.midY, breite: bounds.width - 10 - 31)
        if pfeil == nil {
            if offen {
                let p = NSBezierPath(); let m = NSPoint(x: bounds.width - 14.5, y: bounds.midY)
                p.move(to: NSPoint(x: m.x - 3.5, y: m.y + 1.75)); p.line(to: NSPoint(x: m.x, y: m.y - 1.75)); p.line(to: NSPoint(x: m.x + 3.5, y: m.y + 1.75))
                p.lineWidth = Raster.haar; Raster.text.setStroke(); p.stroke()
            } else { E.chevron(NSPoint(x: bounds.width - 14.5, y: bounds.midY), Raster.text) }
        }
    }
    /// nur Vorschau-Bilder: offen zeigen (Chevron gedreht, Haarlinie hell)
    func vorschauOffen() { offen = true }
}

/// Regler auf der Pixel-Spur (PixelRegler, bausteine.swift): Zellen statt Haarlinie, optional Farbverlauf je Zelle oder
/// Füllung ab der Mitte. Bewegung: Klick = Welle der Zellen zur Klickstelle, Ziehen = Zellen kippen einzeln mit Pop + Funken
/// hinter dem Griff; der Wert daneben rollt (beim Ziehen höchstens alle 70 ms).
private final class ERegler: PixelRegler {
    var wert: Float { didSet { anteil = ERegler.ant(wert, von, bis) } }
    let von: Float, bis: Float, neutral: Float, mitte: Bool, verlauf: [NSColor]?
    var aendert: ((Float, Bool) -> Void)?
    private var letzteRolle = 0.0
    private static func ant(_ v: Float, _ von: Float, _ bis: Float) -> CGFloat { CGFloat((min(bis, max(von, v)) - von) / max(0.0001, bis - von)) }
    init(_ wert: Float, _ von: Float, _ bis: Float, neutral: Float, mitte: Bool = false, verlauf: [NSColor]? = nil, breite: CGFloat, an: Bool = true, _ f: ((Float, Bool) -> Void)? = nil) {
        self.wert = wert; self.von = von; self.bis = bis; self.neutral = neutral; self.mitte = mitte; self.verlauf = verlauf
        super.init(frame: NSRect(x: 0, y: 0, width: breite, height: 18))
        translatesAutoresizingMaskIntoConstraints = true
        self.an = an; aendert = f
        if let verlauf, verlauf.count >= 2 { farbVerlauf = NSGradient(colors: verlauf) }
        neutralAnteil = mitte || verlauf != nil ? ERegler.ant(neutral, von, bis) : 0
        anteil = ERegler.ant(wert, von, bis)
        setAccessibilityRole(.slider)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func wert(bei px: CGFloat) -> Float { von + (bis - von) * Float(anteil(bei: px)) }
    /// Wert setzen und melden; die Zahl daneben rollt in Richtung der Änderung (beim Ziehen gedrosselt)
    private func setzeRollend(_ v: Float, fertig: Bool, gedrosselt: Bool = false) {
        let alt = wert
        wert = v
        let jetzt = CACurrentMediaTime()
        if !gedrosselt || jetzt - letzteRolle > 0.07 { Mikro.rollen = v > alt ? 1 : (v < alt ? -1 : 0); if Mikro.rollen != 0 { letzteRolle = jetzt } }
        aendert?(wert, fertig)
        Mikro.rollen = 0
    }
    override func mouseDown(with e: NSEvent) {
        guard an else { return }
        zieht = false
        if e.clickCount == 2 { setzeRollend(neutral, fertig: true); return }
        // Klick auf die Spur: Welle zur Klickstelle; danach folgt der Griff beim Ziehen Zelle für Zelle
        gedrueckt = true; setzeRollend(wert(bei: punkt(e).x), fertig: false); zieht = true
    }
    override func mouseDragged(with e: NSEvent) { guard zieht else { return }; setzeRollend(wert(bei: punkt(e).x), fertig: false, gedrosselt: true) }
    override func mouseUp(with e: NSEvent) { guard zieht else { return }; zieht = false; gedrueckt = false; aendert?(wert, true) }
    func schritt(_ r: Int) { zieht = false; setzeRollend(min(bis, max(von, wert + Float(r) * (bis - von) / 20)), fertig: true) }
    override func zeichneGrund() {
        guard mitte || verlauf != nil else { return }
        let my = bounds.midY.rounded()
        Raster.linieV(x: x(anteil: neutralAnteil).rounded(), y: my - 5, hoehe: 11, E.spur)
    }
}

/// Lautstärke auf der Pixel-Spur: 0…200 %, Marke bei 100 %, darüber Schachbrett-Dither (Verstärkung)
private final class EBalken: PixelRegler {
    var wert: CGFloat { didSet { anteil = max(0, min(1, wert)) } }   // 0…1
    var aendert: ((CGFloat, Bool) -> Void)?
    private var letzteRolle = 0.0
    init(_ wert: CGFloat, breite: CGFloat, an: Bool = true, _ f: ((CGFloat, Bool) -> Void)? = nil) {
        self.wert = wert
        super.init(frame: NSRect(x: 0, y: 0, width: breite, height: 22))
        translatesAutoresizingMaskIntoConstraints = true
        self.an = an; aendert = f
        boostAb = 0.5
        anteil = max(0, min(1, wert))
        setAccessibilityRole(.slider)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func zeichneGrund() {
        let my = bounds.midY.rounded()
        Raster.linieV(x: x(anteil: 0.5).rounded(), y: my - 7, hoehe: 15, E.spur)
    }
    private func setze(_ e: NSEvent, fertig: Bool) {
        guard an else { return }
        let alt = wert
        wert = anteil(bei: punkt(e).x)
        let jetzt = CACurrentMediaTime()
        if !zieht || jetzt - letzteRolle > 0.07 { Mikro.rollen = wert > alt ? 1 : (wert < alt ? -1 : 0); if Mikro.rollen != 0 { letzteRolle = jetzt } }
        aendert?(wert, fertig)
        Mikro.rollen = 0
    }
    override func mouseDown(with e: NSEvent) { zieht = false; gedrueckt = true; setze(e, fertig: false) }
    override func mouseDragged(with e: NSEvent) { zieht = true; setze(e, fertig: false) }
    override func mouseUp(with e: NSEvent) { gedrueckt = false; setze(e, fertig: true); zieht = false }
}

/// Knopf: Haupt = weiße Fläche mit schwarzer Schrift, Neben = schwarz mit Haarlinie, Gefahr = rote Haarlinie.
/// Gedrückt = invertiert. Ohne Titel = quadratischer Symbol-Knopf.
/// Bewegung: Druck = 1 pt nach innen + invertierter Blitz beim Auslösen; dauert die Aktion, läuft unten eine Haarlinie.
private final class EKnopf: EKlick {
    enum Art { case haupt, neben, gefahr }
    let titel: String, symbol: String?, art: Art
    /// Aktion braucht Zeit (Prüfen, Neu starten, Verbinden): nach dem Klick läuft die Haarlinie, bis die Seite neu baut
    var dauert = false
    var laeuft = false { didSet { if laeuft != oldValue { stelleLauf(); needsDisplay = true } } }
    init(_ titel: String, _ art: Art = .neben, symbol: String? = nil, hoehe: CGFloat = 30, breite: CGFloat? = nil, _ f: (() -> Void)? = nil) {
        self.titel = titel; self.symbol = symbol; self.art = art
        let tw = titel.isEmpty ? 0 : Zeichnen.groesse(titel, EKnopf.schrift(art)).width
        let w = breite ?? (titel.isEmpty ? hoehe : ceil(tw + 32))
        super.init(frame: NSRect(x: 0, y: 0, width: w, height: hoehe))
        klick = f
        setAccessibilityRole(.button); setAccessibilityLabel(titel.isEmpty ? symbol : titel)
    }
    required init?(coder: NSCoder) { fatalError() }
    static func schrift(_ a: Art) -> NSFont { Raster.schrift(a == .haupt ? 13 : 12, a == .haupt ? .medium : .regular) }
    override func druckWirkung(_ unten: Bool) { Mikro.knopfDruck(self, unten) }
    override func ausgeloest() {
        if dauert { laeuft = true }
        Mikro.knopfBlitz(self)
    }
    /// laufende Haarlinie unten (wiederholt, nur Ebene); Vorschau: ein stehendes Stück
    private func stelleLauf() {
        guard let l = Mikro.ebene(self) else { return }
        let h = Raster.haarFuer(self)
        guard laeuft, Mikro.bewegt else { l.sublayers?.first { $0.name == "lauf" }?.removeFromSuperlayer(); return }
        guard let lauf = Mikro.deckel(self, "lauf", { d in d.backgroundColor = Raster.text.cgColor }) else { return }
        l.masksToBounds = true
        let w = (bounds.width * 0.35).rounded()
        lauf.frame = Mikro.rahmen(NSRect(x: -w, y: bounds.height - 2 * h, width: w, height: 2 * h), in: self)
        let a = CABasicAnimation(keyPath: "position.x")
        a.fromValue = -w / 2; a.toValue = bounds.width + w / 2; a.duration = 1.1; a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(controlPoints: 0.65, 0, 0.35, 1)
        lauf.add(a, forKey: "lauf")
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if laeuft { stelleLauf() } }
    override func zeichne() {
        let inv = gedrueckt
        let fuell: NSColor, rand: NSColor?, ink: NSColor
        switch art {
        case .haupt:
            fuell = inv ? E.tinte : (schwebt ? Raster.gewaehltSchwebt : Raster.text); rand = inv ? Raster.text : nil; ink = inv ? Raster.text : E.tinte
        case .neben:
            fuell = inv ? Raster.text : (schwebt ? E.flaecheSchwebt : E.tinte); rand = inv ? nil : (schwebt ? E.feldSchwebt : NSColor.white.withAlphaComponent(0.22)); ink = inv ? E.tinte : Raster.text
        case .gefahr:
            fuell = inv ? E.rot : (schwebt ? E.rot.withAlphaComponent(0.10) : E.tinte); rand = inv ? nil : E.rot.withAlphaComponent(schwebt ? 0.85 : 0.6); ink = inv ? E.tinte : Stil.farbe(0xFFB4AA)
        }
        Raster.flaeche(bounds, fuell, rand: rand)
        // läuft (Vorschau-Bilder, ohne Ebene): stehendes Stück Haarlinie unten
        if laeuft && (layer?.sublayers?.contains { $0.name == "lauf" } != true) {
            ink.setFill(); Raster.buendig(NSRect(x: bounds.width * 0.3, y: bounds.height - 2 * Raster.haar, width: bounds.width * 0.35, height: 2 * Raster.haar)).fill()
        }
        if titel.isEmpty, let symbol { Zeichnen.symbol(symbol, 11, .regular, ink, mitte: NSPoint(x: bounds.midX, y: bounds.midY)); return }
        Raster.zeile(titel, EKnopf.schrift(art), ink, x: 8, mitteY: bounds.midY, breite: bounds.width - 16, ausrichtung: .center)
    }
}

/// „Zurück zum Spiel“ oben im Index (Chevron links, Esc rechts); Auslösen: der Chevron schnellt kurz nach links
private final class EZurueck: EKlick {
    /// „Back to game“ nur, wenn wirklich ein Spiel dahinter läuft (sonst „Back“ / „Back to sources“)
    var titel = "Back to game" { didSet { if titel != oldValue { setAccessibilityLabel(titel); needsDisplay = true } } }
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 279, height: 55))
        setAccessibilityRole(.button); setAccessibilityLabel("Back to game")
    }
    required init?(coder: NSCoder) { fatalError() }
    override func druckWirkung(_ unten: Bool) {}
    override func zeichne() {
        let ink = gedrueckt ? E.tinte : Raster.text
        if gedrueckt { Raster.text.setFill(); bounds.fill() } else if schwebt { E.flaecheSchwebt.setFill(); bounds.fill() }
        let p = NSBezierPath(), m = bounds.midY.rounded(), dx: CGFloat = schwebt && !gedrueckt ? -3 : 0
        p.move(to: NSPoint(x: 22.5 + dx, y: m - 5)); p.line(to: NSPoint(x: 17.5 + dx, y: m)); p.line(to: NSPoint(x: 22.5 + dx, y: m + 5))
        p.lineWidth = Raster.haar; ink.setStroke(); p.stroke()
        Zeichnen.text(titel, Raster.schrift(13), ink, x: 33, mitteY: bounds.midY)
        Raster.beschrift("Esc", x: bounds.width - 16, mitteY: bounds.midY, ausrichtung: 1, farbe: gedrueckt ? E.tinte.withAlphaComponent(0.5) : Raster.mono)
    }
}

/// Eintrag im Index: Nummer (Mono) + Name; gewählt = invertiert (weiße Fläche liegt als gemeinsame Markierung darunter und
/// gleitet senkrecht zum neuen Eintrag). Gewählt + schwebt: leicht graues Weiß, kein Rahmen.
private final class EEintrag: EKlick {
    let nummer: String, titel: String
    /// Seitenschlüssel („Quelle“, „Bild“ …) – 29.11.: vorher wurde der englische Anzeigename mit dem Schlüssel verglichen,
    /// darum war nur „Mac & Controller“ (gleich in beiden) je weiß markiert
    var schluessel = ""
    var gewaehlt = false { didSet { if gewaehlt != oldValue { Bewegung.ueberblende(self) }; needsDisplay = true } }
    init(_ nummer: String, _ titel: String) {
        self.nummer = nummer; self.titel = titel
        super.init(frame: NSRect(x: 0, y: 0, width: 279, height: 40))
        setAccessibilityRole(.button); setAccessibilityLabel(titel)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func druckWirkung(_ unten: Bool) {}
    override func zeichne() {
        if gewaehlt { if schwebt || gedrueckt { Raster.gewaehltSchwebt.setFill(); bounds.fill() } }
        else if gedrueckt { Raster.druckFlaeche.setFill(); bounds.fill() }
        else if schwebt { E.flaecheSchwebt.setFill(); bounds.fill() }
        Zeichnen.text(nummer, Raster.monoSchrift(10), gewaehlt ? E.tinte.withAlphaComponent(0.5) : NSColor.white.withAlphaComponent(schwebt ? 0.5 : 0.32), x: 16, mitteY: bounds.midY, kern: 0.6)
        Zeichnen.text(titel, Raster.schrift(13), gewaehlt ? E.tinte : (schwebt ? Raster.text : E.neben), x: 46, mitteY: bounds.midY)
    }
}

/// Bildstil-Kachel: eckige Verlaufsvorschau, darunter der Name; gewählt = weiße Haarlinie
private final class EStilKachel: EKlick {
    let farben: [NSColor], titel: String
    var gewaehlt = false { didSet { if gewaehlt != oldValue { Bewegung.ueberblende(self) }; needsDisplay = true } }
    init(_ farben: [NSColor], _ titel: String, breite: CGFloat) {
        self.farben = farben; self.titel = titel
        super.init(frame: NSRect(x: 0, y: 0, width: breite, height: 80))
        setAccessibilityRole(.button); setAccessibilityLabel(titel)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func zeichne() {
        // Höhe 80: Verlauf 58 + Name; kompakt (40): Verlauf 22 + Name
        let r = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 22)
        NSGradient(colors: farben)?.draw(in: r.insetBy(dx: 3, dy: 3), angle: -45)
        E.rahmen(r, gewaehlt ? Raster.text : (schwebt ? E.feldSchwebt : NSColor.white.withAlphaComponent(0.14)))
        Zeichnen.text(titel, Raster.schrift(E.klein ? 11 : 12), gewaehlt ? Raster.text : E.neben, x: bounds.midX, mitteY: bounds.height - 9, ausrichtung: 0.5)
    }
}

/// eckiger Gefühl-Knopf (46 px) mit Beschriftung; gewählt = invertiert
private final class ERund: EKlick {
    let symbol: String, titel: String
    var gewaehlt = false { didSet { if gewaehlt != oldValue { Bewegung.ueberblende(self) }; needsDisplay = true } }
    init(_ symbol: String, _ titel: String, breite: CGFloat) {
        self.symbol = symbol; self.titel = titel
        super.init(frame: NSRect(x: 0, y: 0, width: breite, height: 70))
        setAccessibilityRole(.button); setAccessibilityLabel(titel)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func zeichne() {
        let k = NSRect(x: (bounds.midX - 23).rounded(), y: 0, width: 46, height: 46)
        if gewaehlt { Raster.text.setFill(); k.fill() } else { (schwebt ? E.flaecheSchwebt : E.tinte).setFill(); k.fill(); E.rahmen(k, schwebt ? E.feldSchwebt : NSColor.white.withAlphaComponent(0.22)) }
        Zeichnen.symbol(symbol, gedrueckt ? 15 : 17, .regular, gewaehlt ? E.tinte : Raster.text, mitte: NSPoint(x: k.midX, y: k.midY))
        Zeichnen.text(titel, Raster.schrift(12), gewaehlt ? Raster.text : E.neben, x: bounds.midX, mitteY: 61, ausrichtung: 0.5)
    }
}

/// Abschnitt: liegt flach auf dem Panel, Haarlinie unten
/// Abschnitt: merkt sich Titel und gestapelte Teile (Zeilen und Haarlinien), damit der Abgleich (28.11. spät) Zeilen an
/// Ort und Stelle tauschen und den Rest nachrücken kann
private final class EModul: Flipped {
    var titel: String?
    /// untereinander gestapelt (Zeilen, Haarlinien, Abstände), ab `stapelY`
    var stapel: [NSView] = []
    var stapelY: CGFloat = 0, abstand: CGFloat = 0, untenRand: CGFloat = 0
    var linien = true
    var zeilen: [EZeile] { stapel.compactMap { $0 as? EZeile } }
    /// Teile neu untereinander legen (nach einem Zeilentausch mit anderer Höhe); gibt die neue Höhe zurück
    @discardableResult func stapeln(animiert: Bool) -> CGFloat {
        var y = stapelY
        for (i, t) in stapel.enumerated() {
            if i > 0 && !linien { y += abstand }
            let ziel = NSPoint(x: t.frame.minX, y: y)
            if t.frame.origin != ziel {
                if animiert { NSAnimationContext.runAnimationGroup { c in c.duration = Bewegung.normal; c.timingFunction = Bewegung.kurve; t.animator().setFrameOrigin(ziel) } }
                else { t.setFrameOrigin(ziel) }
            }
            y += t.frame.height
        }
        y += untenRand
        return ceil(y)
    }
    override func draw(_ r: NSRect) { Raster.mitHaar(self) { Raster.linieH(x: 0, y: bounds.height - Raster.haar, breite: bounds.width, Raster.rand) } }
}

/// Eingabefeld (40 hoch, Haarlinien-Kasten)
/// eine Zeile (Name, Hinweis, Bedienteil) mit ihrem Stand als Text – gleicher Stand = nichts zu tun
private final class EZeile: Flipped {
    var titel = ""
    var schluessel = ""
    var steuer: NSView?
    var texte: [GlasText] = []
}
/// ruhige Notiz zwischen den Abschnitten (Text = Stand)
private final class ENotiz: Flipped {
    var schluessel = ""
}

private final class EFeld: Flipped {
    let feld = NSTextField()
    init(_ text: String, platzhalter: String, breite: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: breite, height: 40))
        feld.stringValue = text
        feld.isBordered = false; feld.drawsBackground = false; feld.focusRingType = .none
        feld.font = Raster.schrift(13); feld.textColor = Raster.text
        feld.placeholderAttributedString = NSAttributedString(string: platzhalter, attributes: [.font: Raster.schrift(13), .foregroundColor: E.neben])
        feld.cell?.usesSingleLineMode = true; feld.cell?.lineBreakMode = .byTruncatingTail
        feld.frame = NSRect(x: 12, y: 11, width: breite - 24, height: 18)
        addSubview(feld)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) { Raster.mitHaar(self) { E.tinte.setFill(); bounds.fill(); E.rahmen(bounds, E.feldRand) } }
}

/// Pegel links/rechts: dünne Balken mit Spitzenmarke, Skala −60 … 0 dB in Mono
private final class EPegel: Flipped {
    private var zeige: [CGFloat] = [0, 0], halte: [CGFloat] = [0, 0], halteZeit: [Double] = [0, 0]
    private var letzterSchritt = 0.0
    private(set) var zuletztTon = -10.0
    /// Pegel 0…1 → Position: −60 → 0, −30 → ¼, −12 → ½, −6 → ¾, 0 dB → 1 (wie die Skala)
    static func pos(_ lin: Float) -> CGFloat {
        guard lin > 0.000_01 else { return 0 }
        let db = 20 * log10(Double(lin))
        let p: [(Double, Double)] = [(-60, 0), (-30, 0.25), (-12, 0.5), (-6, 0.75), (0, 1)]
        if db <= -60 { return 0 }
        if db >= 0 { return 1 }
        for k in 1..<p.count where db <= p[k].0 { return CGFloat(p[k - 1].1 + (db - p[k - 1].0) / (p[k].0 - p[k - 1].0) * (p[k].1 - p[k - 1].1)) }
        return 1
    }
    func setze(_ l: Float, _ r: Float, sofort: Bool = false) {
        let t = CACurrentMediaTime()
        let dt = letzterSchritt > 0 ? min(0.2, t - letzterSchritt) : 0.05
        letzterSchritt = t
        // Anstieg schnell (~30 ms), Abfall weich (~0,3 s bis fast ganz unten)
        let rauf = CGFloat(1 - exp(-dt / 0.03)), runter = CGFloat(1 - exp(-dt / 0.1))
        for (i, v) in [l, r].enumerated() {
            let p = EPegel.pos(v)
            zeige[i] = sofort ? p : zeige[i] + (p - zeige[i]) * (p > zeige[i] ? rauf : runter)
            if p >= halte[i] || sofort { halte[i] = max(p, sofort ? p + 0.08 : p); halteZeit[i] = t }
            else if t - halteZeit[i] > 1.2 { halte[i] = max(p, halte[i] - 0.02) }
        }
        if max(l, r) > 0.001 { zuletztTon = t }
        // nur neu zeichnen, wenn sich ein Balken oder eine Spitzenmarke um mindestens einen Pixel bewegt hat – und nur die
        // Balkenzeilen (die Skala darunter bleibt stehen)
        let w = max(1, bounds.width - 22), px = window?.backingScaleFactor ?? 2
        let stand = (zeige + halte).map { Int(($0 * w * px).rounded()) } + halte.map { $0 >= 0.99 ? 1 : 0 }
        guard stand != letzterStand || sofort else { return }
        letzterStand = stand
        setNeedsDisplay(NSRect(x: 0, y: 0, width: bounds.width, height: 34))
    }
    private var letzterStand: [Int] = []
    override func draw(_ rr: NSRect) {
        let w = bounds.width - 22
        for (i, k) in ["L", "R"].enumerated() {
            let y = CGFloat(i) * 20
            Raster.beschrift(k, x: 0, mitteY: y + 7)
            E.linie.setFill(); NSRect(x: 22, y: y + 6, width: w, height: 2).fill()
            let teil = (w * min(1, zeige[i])).rounded()
            if teil > 0.5 { Raster.text.setFill(); NSRect(x: 22, y: y + 6, width: teil, height: 2).fill() }
            if halte[i] > 0.01 {
                (halte[i] >= 0.99 ? E.rot : Raster.text).setFill()
                NSRect(x: (22 + w * min(1, halte[i]) - 1).rounded(), y: y + 3, width: 1, height: 8).fill()
            }
        }
        guard needsToDraw(NSRect(x: 0, y: 36, width: bounds.width, height: bounds.height - 36)) else { return }
        for (i, t) in ["−60", "−30", "−12", "−6", "0 dB"].enumerated() {
            let x = 22 + w * CGFloat(i) / 4
            E.linie.setFill(); NSRect(x: x.rounded() - (i == 4 ? 1 : 0), y: 40, width: 1, height: 4).fill()
            Raster.beschrift(t, x: x, mitteY: 52, ausrichtung: i == 0 ? 0 : (i == 4 ? 1 : 0.5), groesse: 9, farbe: NSColor.white.withAlphaComponent(0.32))
        }
    }
}

/// gezeichnete Tastenkappe (Haarlinie, Mono)
private func kappe(_ t: String) -> NSView {
    let w = max(28, Zeichnen.groesse(t, Raster.monoSchrift(11)).width + 16)
    return PunktAnsicht(NSRect(x: 0, y: 0, width: w, height: 26)) { r in
        E.rahmen(r, NSColor.white.withAlphaComponent(0.22))
        Zeichnen.text(t, Raster.monoSchrift(11), Raster.text, x: r.midX, mitteY: r.midY, ausrichtung: 0.5)
    }
}

// MARK: - Remote Play (Werte für die Verbindungsseite, W13)

/// Alles, was die Verbindungsseite zeigt – aus PSFernspiel oder XboxFernspiel (oder Attrappe für die Vorschau)
struct FernSeite {
    enum Aktion { case anmelden, abmelden, konsole(Int), koppeln, verbinden, trennen, weg(Int), aufloesung(Int), hdr(Bool), bitrate(Int), wecken, schlafen, entkoppeln, listeNeu, seiteOeffnen, codeAbbrechen,
                 haptik(Int), trigger(Bool), triggerVibration(Bool), zweiterController(Bool), ausschalten }
    var ps = true
    var konsoleName = "No console"
    var konsoleZeile = ""
    var status = ""
    var statusSchlecht = false
    var verbunden = false, verbindet = false
    var angemeldet = false
    var konsolen: [String] = []
    var konsoleIndex: Int?
    var gekoppelt = false
    var koppelnMoeglich = false
    var weg = 0
    var aufloesung = 1, hdr = true, bitrate = 30
    /// PS5-Haptik als Rumble (0 Off … 3 Strong), adaptive DualSense-Trigger; Xbox: Impulse-Trigger, zweiter Controller
    var haptik = 2, adaptiveTrigger = true, triggerVibration = true, zweiterController = true
    /// „PS5“, „PS4“ oder „PlayStation“ (Texte, HDR nur bei PS5)
    var konsolenTyp = "PS5"
    var gemessenMbit = 0.0
    var code: (code: String, seite: String)?
    var aktion: (Aktion) -> Void = { _ in }

    static func von(_ f: PSFernspiel) -> FernSeite {
        var s = FernSeite()
        s.ps = true
        let liste = f.auswahl
        s.konsolen = liste.map(\.name)
        s.konsoleIndex = liste.firstIndex { $0.id == f.gewaehlt }
        s.gekoppelt = f.gewaehlteKonsole != nil
        s.konsoleName = f.gewaehlteKonsole?.name ?? f.gewaehlterFund?.name ?? "No console"
        let fund = f.gewaehlterFund
        s.konsoleZeile = (s.gekoppelt ? "paired" : "not paired") + (fund.map { $0.zustand == 1 ? " · on, home network" : " · rest mode" } ?? (s.gekoppelt ? " · not on home network" : ""))
        s.angemeldet = f.konto != nil
        s.koppelnMoeglich = s.angemeldet && fund != nil
        s.status = f.status
        s.statusSchlecht = ["Disconnected:", "failed", "not ", "expired", "n’t", "first"].contains { f.status.contains($0) }
        s.verbunden = f.verbunden; s.verbindet = f.verbindet
        s.weg = f.weg.rawValue; s.aufloesung = f.aufloesung; s.hdr = f.hdr; s.bitrate = f.bitrateMbit
        s.gemessenMbit = f.bitrateGemessen
        s.haptik = f.haptikRumble; s.adaptiveTrigger = f.adaptiveTrigger
        s.konsolenTyp = f.konsolenTyp
        s.aktion = { [weak f] a in
            guard let f else { return }
            switch a {
            case .anmelden: f.anmelden()
            case .abmelden: f.abmelden()
            case .konsole(let i): if i < liste.count { f.gewaehlt = liste[i].id }
            case .koppeln: f.koppelnDialog()
            case .verbinden: f.verbinde()
            case .trennen: f.trenne()
            case .weg(let i): f.weg = PSFernspiel.Weg(rawValue: i) ?? .automatisch
            case .aufloesung(let i): f.aufloesung = i
            case .hdr(let v): f.hdr = v
            case .bitrate(let v): f.bitrateMbit = v
            case .wecken: f.wecken()
            case .schlafen: f.schlafenLegen()
            case .entkoppeln: f.entkoppeln()
            case .haptik(let i): f.haptikRumble = i
            case .trigger(let v): f.adaptiveTrigger = v
            case .listeNeu, .seiteOeffnen, .codeAbbrechen, .triggerVibration, .zweiterController, .ausschalten: break
            }
        }
        return s
    }

    static func von(_ x: XboxFernspiel) -> FernSeite {
        var s = FernSeite()
        s.ps = false
        let liste = x.konsolen
        func zustand(_ k: XboxKonsole) -> String { k.zustand == "On" ? "on" : (k.zustand == "ConnectedStandby" ? "sleep" : k.zustand) }
        s.konsolen = liste.map { "\($0.name) · \(zustand($0))" + ($0.streamingAn ? "" : " · remote off") }
        s.konsoleIndex = liste.firstIndex { $0.id == x.gewaehlt }
        s.gekoppelt = x.gewaehlteKonsole != nil
        s.konsoleName = x.gewaehlteKonsole?.name ?? "No Xbox"
        s.konsoleZeile = x.gewaehlteKonsole.map { zustand($0) + ($0.streamingAn ? " · remote features on" : " · remote features off") } ?? (x.konto == nil ? "not signed in" : "none selected")
        s.angemeldet = x.konto != nil
        s.status = x.status
        s.statusSchlecht = ["failed", "not ", "expired", "denied", "rejected", "declined", "canceled", "first", "n’t", "lost", "ended"].contains { x.status.contains($0) }
        s.verbunden = x.verbunden; s.verbindet = x.verbindet
        s.code = x.anmeldeCode
        s.aufloesung = x.aufloesung; s.bitrate = x.bitrateMbit
        s.triggerVibration = x.triggerVibration; s.zweiterController = x.zweiterController
        s.konsolenTyp = "Xbox"
        s.aktion = { [weak x] a in
            guard let x else { return }
            switch a {
            case .anmelden: x.anmelden()
            case .abmelden: x.abmelden()
            case .konsole(let i): if i < liste.count { x.gewaehlt = liste[i].id }
            case .verbinden: x.verbinde()
            case .trennen: x.trenne()
            case .wecken: x.wecken()
            case .listeNeu: x.konsolenLaden()
            case .seiteOeffnen: x.seiteOeffnen()
            case .codeAbbrechen: x.anmeldungAbbrechen()
            case .aufloesung(let i): x.aufloesung = i
            case .bitrate(let v): x.bitrateMbit = v
            case .triggerVibration(let v): x.triggerVibration = v
            case .zweiterController(let v): x.zweiterController = v
            case .ausschalten: x.ausschalten()
            default: break
            }
        }
        return s
    }
}

/// Verlauf über dem unteren Rand des Scrollbereichs: oben durchsichtig, unten Panel-Farbe zu 92 % (wie die alte Maske, die
/// den Inhalt unten auf 8 % auslaufen ließ). Fängt keine Klicks; eigene Verlaufs-Ebene, kein gezeichneter Inhalt.
private final class AuslaufAnsicht: Flipped {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
        setAccessibilityElement(false)
        stelle()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func makeBackingLayer() -> CALayer { CAGradientLayer() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); stelle() }
    override func viewDidUnhide() { super.viewDidUnhide(); stelle() }
    /// Farben und Richtung direkt an der Verlaufs-Ebene (kein Zeichnen, keine Textur)
    private func stelle() {
        guard let g = layer as? CAGradientLayer else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        g.colors = [Raster.panel.withAlphaComponent(0).cgColor, Raster.panel.withAlphaComponent(0.92).cgColor]
        // gespiegelte Ansicht: Ebenen-Ursprung oben → Verlauf von y 0 (oben) nach 1 (unten)
        let gespiegelt = g.contentsAreFlipped()
        g.startPoint = CGPoint(x: 0.5, y: gespiegelt ? 0 : 1)
        g.endPoint = CGPoint(x: 0.5, y: gespiegelt ? 1 : 0)
        CATransaction.commit()
    }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
}

/// Leichter Wächter (27.11.): misst, solange die Einstellungen offen sind, wie lange jeder Durchlauf des Hauptfadens
/// arbeitet (vom Aufwachen bis zum nächsten Schlafen, samt Core-Animation-Übergabe). Über 8 ms → Warnung ins Protokoll
/// (höchstens eine Zeile je Sekunde, mit Anzahl und längstem Wert). Kostet nur zwei Zeitstempel je Durchlauf.
final class HauptfadenWaechter {
    static let grenzeMs = 8.0
    private var wach: CFRunLoopObserver?, schlaf: CFRunLoopObserver?
    private var beginn = 0.0
    private var zuletztGemeldet = 0.0, anzahl = 0, laengste = 0.0
    var ort: () -> String = { "" }
    func starte() {
        guard wach == nil, !testLauf else { return }   // Prüf-/Vorschauläufe: keine Wächter-Zeilen (verfälschten das echte Protokoll)
        beginn = 0; anzahl = 0; laengste = 0; zuletztGemeldet = CACurrentMediaTime()
        // früh beim Aufwachen …
        wach = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min) { [weak self] _, _ in
            self?.beginn = CACurrentMediaTime()
        }
        // … und ganz zuletzt vor dem Schlafen (nach der Core-Animation-Übergabe, die bei Ordnung 2 000 000 läuft)
        schlaf = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue, true, CFIndex.max) { [weak self] _, _ in
            self?.pruefe()
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), wach, .commonModes)
        CFRunLoopAddObserver(CFRunLoopGetMain(), schlaf, .commonModes)
    }
    func halte() {
        if let w = wach { CFRunLoopObserverInvalidate(w) }
        if let s = schlaf { CFRunLoopObserverInvalidate(s) }
        wach = nil; schlaf = nil
        melde(CACurrentMediaTime())
    }
    private func pruefe() {
        guard beginn > 0 else { return }
        let jetzt = CACurrentMediaTime(), ms = (jetzt - beginn) * 1000
        beginn = 0
        if ms > HauptfadenWaechter.grenzeMs { anzahl += 1; laengste = max(laengste, ms) }
        if anzahl > 0 && jetzt - zuletztGemeldet >= 1 { melde(jetzt) }
    }
    private func melde(_ jetzt: Double) {
        guard anzahl > 0 else { return }
        protokoll("Warnung: Hauptfaden blockiert, solange die Einstellungen offen sind – \(anzahl)× über \(Int(HauptfadenWaechter.grenzeMs)) ms, längster \(Int(laengste.rounded())) ms" + (ort().isEmpty ? "" : " (\(ort()))"))
        anzahl = 0; laengste = 0; zuletztGemeldet = jetzt
    }
}

// MARK: - Fenster

final class EinstellungsFenster: Flipped {
    // 29.11. spät: Bild und Farbe sind EINE Seite „Picture“ (Schlüssel „Bild“)
    static let seiten = ["Quelle", "Bild", "Flüssiger", "Ton", "Anzeige", "Profile", "Mac & Controller"]
    /// alte Reiternamen (Seitenfeld) → neue Seiten
    /// angezeigte Namen der Seiten (die deutschen Namen oben bleiben Schlüssel: gespeichert, Vorschau-Dateien, oeffneFeld)
    static let anzeigeNamen = ["Quelle": "Source", "Bild": "Picture", "Flüssiger": "Smoothness", "Ton": "Sound",
                               "Anzeige": "Display", "Profile": "Profiles", "Mac & Controller": "Mac & Controller"]
    static func anzeige(_ seite: String) -> String { anzeigeNamen[seite] ?? seite }
    private static let alt = ["Schnell": "Quelle", "Zwischenbilder": "Flüssiger", "Mac": "Mac & Controller", "Farbe": "Bild"]
    /// nur für Vorschau-Bilder: Remote-Play-Seite mit diesen Werten zeigen
    static var vorschauFern: FernSeite?

    // logische Fläche wie im Board R03 (1200 × 750): Index 80…360, Felder 360…840, Karte in der Zelle rechts unten
    static let breite: CGFloat = 760, hoehe: CGFloat = 622
    private static let indexBreite: CGFloat = 280
    private static let buehneRahmen = NSRect(x: 80, y: 64, width: 760, height: 622)
    /// Live-Ansicht (29.11. spät): Bühne in voller Größe, nur um eine Index-Breite nach rechts – das Felder-Panel liegt dann
    /// mit der rechten Kante genau auf der Rasterlinie 1120, Ober- und Unterkante wie im normalen Fenster (64 / 686)
    fileprivate static var kompaktRahmen: NSRect { buehneRahmen.offsetBy(dx: indexBreite, dy: 0) }
    private static let kartenZelle = NSRect(x: 840, y: 64, width: 280, height: 311)   // 28.11.: oben rechts (unten liegen die Haufen)
    private static let kopfH: CGFloat = 88
    /// Kopf in der Live-Ansicht: eine Zeile (‹ All settings · Titel · Reset)
    private static let kopfKompaktH: CGFloat = 52
    /// Breite des Inhalts rechts (Felder-Panel ohne Rand)
    private let W: CGFloat = 478

    unowned let overlay: Overlay
    /// fest gehalten (nicht über overlay), damit gezeichnete Werte auch ohne Overlay noch lesbar sind (Vorschau-Bilder)
    private let daten: OverlayDaten
    private(set) var seite: String
    private let raster = RasterGrund()
    private let kreuzeOben = RasterGrund()
    /// Ecken-Beschriftungen (eigene Ansicht: beim Wechsel E ↔ Q bleiben die Linien stehen, die Beschriftungen wechseln)
    private let rasterZusatz = RasterGrund()
    private let karteZelle = RasterZelle(frame: .zero)
    private let karteSprite: PunktSprite = { let p = PunktSprite("bypass-capture-sheet", bilder: 24, dauer: 9); p.deckkraft = 0.35; return p }()   // Deko: zurückhaltend
    private var karteText: PunktAnsicht!
    /// Index und Felder (logisch 760 × 622, gleichmäßig skaliert)
    private let buehne = Flipped()
    private var eintraege: [EEintrag] = []
    /// gemeinsamer Grund der gewählten Seite im Index (gleitet beim Seitenwechsel)
    private let markierung = PunktAnsicht(NSRect(x: 1, y: 100, width: 279, height: 40)) { r in
        Raster.text.setFill(); r.fill()
    }
    private var statusZeile: PunktAnsicht!
    private var kopf: PunktAnsicht!
    private var kopfTitel = "", kopfUnter = ""
    private let zu = EZurueck()
    private var zurueck: EKnopf?
    private let scroll = NSScrollView()
    private let dokument = Flipped()
    private var aktionen: [Aktion] = []
    private var nameFeld: NSTextField?
    private var nameEntwurf = ""
    private var liveAnsichten: [NSView] = []
    private var pegel: EPegel?
    private var pegelStatus: PunktAnsicht?
    private var pegelTakt: Timer?
    private var pegelStatusZustand = -1
    private var neuGeplant = false
    /// Live-Abgleich der Seite Quelle (28.11. spät): Stand, aus dem die Seite zuletzt gebaut bzw. abgeglichen wurde
    private var gebauteSignatur: String?
    private var abgleichSpaeter = false
    private var abgleichTakt: Timer?
    /// Rückmeldung von „Capture Card neu starten“ (Text, Zeitpunkt) – steht ein paar Sekunden in der Zeile
    private var neustartMeldung: (text: String, ok: Bool, um: Double)?
    // Live-Ansicht (29.11.): Bild und Farbe über laufendem Spiel als schmales Panel rechts, Spiel ganz sichtbar
    /// Panel steht gerade kompakt rechts (kein Grund, keine Linien, keine Unschärfe)
    fileprivate(set) var kompakt = false
    /// „‹ All settings“ gedrückt: bis zum Schließen auf Bild/Farbe normal bleiben
    /// 30.11. (Nutzer): Picture öffnet immer normal – Live-Ansicht nur über den Knopf „Live view“
    fileprivate var kompaktAbgewaehlt = true
    /// die gerade gebaute Seite ist die kompakte Fassung (kleine Bedienteile, Kopf 52)
    fileprivate var kompaktBau = false
    /// Live-Ansicht: Abschnitt „Output“ zeigt auch die selteneren Einstellungen
    fileprivate var mehrOffen = false
    private var kopfHoehe: CGFloat { kompaktBau ? EinstellungsFenster.kopfKompaktH : EinstellungsFenster.kopfH }
    fileprivate let verweis = EVerweis("All settings")
    fileprivate var livePlatz: EKnopf?
    /// kurzes Pixel-Leuchten über dem Spiel, wenn sich etwas ändert
    fileprivate let blitz = BlitzRaster(frame: .zero)
    /// „Before | After“ über der Teilung (Vorher/Nachher)
    fileprivate lazy var teilSchild: PunktAnsicht = {
        let p = PunktAnsicht(.zero) { r in
            let m = r.midX.rounded()
            Raster.linieV(x: m, y: 0, hoehe: r.height, Raster.text)
            Raster.beschrift("BEFORE", x: m - 12, mitteY: r.midY, ausrichtung: 1, farbe: Raster.text)
            Raster.beschrift("AFTER", x: m + 12, mitteY: r.midY, farbe: Raster.text)
        }
        p.durchlaessig = true
        return p
    }()
    // Equalizer (Seite Ton)
    fileprivate var eqAnsicht: EEqualizer?
    fileprivate var eqStatus: PunktAnsicht?
    fileprivate var eqMinderung: Float = 0
    /// für den Controller (B/Kreis eine Ebene zurück)
    fileprivate var seitenEintrag: NSView? { eintraege.first { $0.gewaehlt } }
    fileprivate var zurueckKnopf: NSView? { zurueck }

    /// Schwarz bleibt Schwarz; das Spielbild scheint nur leicht durch
        private static let deckkraft: CGFloat = 0.55   // nur etwas dunkler, neutral schwarz (keine Farbe, keine Unschärfe)

    init(overlay: Overlay) {
        self.overlay = overlay
        daten = overlay.daten
        let gespeichert = ud.string(forKey: "einstellungenSeite").map { EinstellungsFenster.alt[$0] ?? $0 } ?? ""
        seite = EinstellungsFenster.seiten.contains(gespeichert) ? gespeichert : "Quelle"
        super.init(frame: NSRect(x: 0, y: 0, width: 1200, height: 750))
        wantsLayer = true   // feste Ebene: Panels hängen von Anfang an darunter (Bewegung.verwandle, Sprung-Fehler 27.11.)
        appearance = Stil.dunkel
        // Haarlinien-Raster wie im Board
        raster.senkrecht = [80, 360, 840, 1120].map { .init(pos: $0) }
        raster.waagerecht = [.init(pos: 64), .init(pos: 375, gestrichelt: true), .init(pos: 686)]
        // Fadenkreuze: nur EINE Ebene über dem Fenster (kreuzeOben); die Linien darunter lassen dort ihre Lücken
        raster.kreuze = []
        raster.kreuzLuecken = StartKarte.kreuzPunkte
        raster.haufen = false
        raster.grund = EinstellungsFenster.deckkraft
        raster.fuellen = false   // Schwarz kommt vom gemeinsamen Grund (Overlay.grundAbgleichen) – kein Aufpoppen beim Wechsel
        raster.teile = .linien
        raster.nurVorschau = true   // im Betrieb stehen die Linien fest im Wirt (GrundDimmer.linien)
        addSubview(raster)
        rasterZusatz.teile = .zusatz
        // Pixel-Haufen (30.11.): im Betrieb EINE feste Ebene im Wirt (GrundDimmer.haufen), gleich wie im Startbildschirm –
        // hier nur noch für die Vorschau-Bilder (ganzes Bild, die Panels decken ab)
        rasterZusatz.haufen = true
        rasterZusatz.haufenNurVorschau = true
        rasterZusatz.grund = EinstellungsFenster.deckkraft
        addSubview(rasterZusatz)
        // Fig. 04: Capture Card in der Zelle rechts unten
        karteZelle.addSubview(karteSprite)
        karteText = PunktAnsicht(.zero) { [unowned self] r in self.zeichneSignalZelle(r) }
        karteZelle.addSubview(karteText); addSubview(karteZelle)
        blitz.isHidden = true
        addSubview(blitz)
        teilSchild.isHidden = true
        addSubview(teilSchild)
        addSubview(buehne)
        // Fadenkreuze an den Ecken liegen ÜBER dem Fenster (Wunsch 28.11.) – nur Kreuze, keine Linien. 30.11.: nur noch für die
        // Vorschau-Bilder; im Betrieb zeichnet sie EINE gemeinsame Ebene über allen Bildschirmen (GrundDimmer.kreuze) – vorher lagen
        // hier zwei Kreuze übereinander (dieses + das gemeinsame unter dem Fenster, dessen Arme neben dem Panel herausschauten = heller)
        kreuzeOben.senkrecht = []; kreuzeOben.waagerecht = []
        kreuzeOben.kreuze = StartKarte.kreuzPunkte
        kreuzeOben.teile = .linien; kreuzeOben.fuellen = false; kreuzeOben.haufen = false; kreuzeOben.grund = 0
        kreuzeOben.nurVorschau = true
        addSubview(kreuzeOben)

        let k = buehne, lb = EinstellungsFenster.indexBreite, H = EinstellungsFenster.hoehe
        // Index links: flaches Panel, Haarlinie links/oben/unten (rechts liegt die Kante der Felder)
        indexFlaeche = PunktAnsicht(NSRect(x: 0, y: 0, width: lb, height: H)) { [unowned self] r in
            // Haarlinien genau 1 pt im Fenster (wie Tab-Menü und Hülle), auch wenn die Bühne ×1,5 … ×3 skaliert ist
            let h = Raster.haar
            if !self.ohneRahmen {
                Raster.panel.setFill(); r.fill()   // ohne Außenkontur (28.11.)
            }
            Raster.linieH(x: h, y: 56, breite: r.width - h)
            Raster.beschrift("Index", x: 16, mitteY: 84)
        }
        k.addSubview(indexFlaeche)
        zu.frame = NSRect(x: 1, y: 1, width: lb - 1, height: 55)
        zu.klick = { [unowned self] in self.overlay.schliesseFeld() }
        k.addSubview(zu)
        k.addSubview(markierung)
        var y: CGFloat = 100
        for (n, name) in EinstellungsFenster.seiten.enumerated() {
            let e = EEintrag(String(format: "%02d", n + 1), EinstellungsFenster.anzeige(name))
            e.frame = NSRect(x: 1, y: y, width: lb - 1, height: 40)
            e.schluessel = name
            e.klick = { [unowned self] in self.zeige(name) }
            k.addSubview(e); eintraege.append(e)
            y += 40
        }
        statusZeile = PunktAnsicht(NSRect(x: 16, y: H - 16 - 14, width: lb - 32, height: 14)) { [unowned self] r in
            let l = self.daten.live
            let (ton, _) = zockStatus(l)
            let farbe: NSColor = l.wartet ? E.blass : (ton == .ok ? E.gruen : (ton == .mittel ? E.gelb : E.rot))
            E.quadrat(NSPoint(x: 3, y: r.midY), farbe)
            let fps = l.zwischenbilderAktiv && l.ausgabeFPS > 0 ? l.ausgabeFPS : l.kartenFPS
            let ms = l.rp.map { $0.gesamt(anzeigeMs: l.latenzMs) ?? 0 } ?? l.latenzMs
            let t = l.wartet ? "No picture" : (ms > 0 ? (l.rp != nil ? "≈" : "") + "\(Int(ms.rounded())) ms · " : "") + "\(fps) fps"
            Raster.beschrift(t, x: 14, mitteY: r.midY)
        }
        k.addSubview(statusZeile)
        // Felder rechts: flaches Panel mit Haarlinie, Kopf 88 hoch
        let fx = lb, fw = EinstellungsFenster.breite - lb, kh = EinstellungsFenster.kopfH
        felderFlaeche = PunktAnsicht(NSRect(x: fx, y: 0, width: fw, height: H)) { [unowned self] r in
            let h = Raster.haar
            if self.ohneRahmen { Raster.linieV(x: 0, y: h, hoehe: r.height - 2 * h) }   // Trennlinie zum Index bleibt
            else { Raster.panel.setFill(); r.fill() }   // ohne Außenkontur (28.11.)
            Raster.linieH(x: h, y: self.kopfHoehe - h, breite: r.width - 2 * h)
        }
        k.addSubview(felderFlaeche)
        kopf = PunktAnsicht(NSRect(x: fx + 20, y: 0, width: fw - 40, height: kh - 1)) { [unowned self] r in
            if self.kompaktBau {
                // eine Zeile: Titel mittig (links „‹ All settings“, rechts Reset)
                Raster.zeile(self.kopfTitel, Raster.schrift(16, .light), Raster.text, x: r.midX - 60, mitteY: r.midY, breite: 120, ausrichtung: .center, kern: -0.3)
                return
            }
            let nr = String(format: "%02d", (EinstellungsFenster.seiten.firstIndex(of: self.seite) ?? 0) + 1)
            let w = self.kompakt ? 0 : Raster.beschrift(nr, x: 0, mitteY: 28)
            if !self.kopfUnter.isEmpty && !self.kompakt {
                Raster.zeile(("—  " + self.kopfUnter).uppercased(with: Locale(identifier: "de_DE")), Raster.monoSchrift(10), NSColor.white.withAlphaComponent(0.32),
                             x: w + 10, mitteY: 28, breite: r.width - w - 10, kern: 0.8)
            }
            let tb = r.width - (self.zurueck.map { $0.frame.width + 12 } ?? 0)
            Raster.zeile(self.kopfTitel, Raster.schrift(24, .light), Raster.text, x: 0, mitteY: 56, breite: tb, kern: -0.48)
        }
        k.addSubview(kopf)
        // Kompakt-Modus (29.11.): „‹ All settings“ links im Kopf
        verweis.frame = NSRect(x: fx + 12, y: 12, width: 150, height: 30)
        verweis.klick = { [unowned self] in self.kompaktAbgewaehlt = true; self.baue(obenBleiben: false) }
        verweis.isHidden = true
        k.addSubview(verweis)
        // Inhalt (scrollt, falls er nicht in die Höhe passt)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.documentView = dokument
        scroll.frame = NSRect(x: fx + 1, y: kh, width: fw - 2, height: H - kh - 1)
        k.addSubview(scroll)
        // unten weich auslaufen lassen, solange noch Inhalt darunter liegt (zeigt: hier geht es weiter)
        scroll.wantsLayer = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.aktualisiereRand() }
        }
        beschriftungen()
        passeAn()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Anschluss der Karte für die Zelle „Fig. 04“ (aus dem Kartentest), sonst die Quelle
    private func kartenAngabe() -> String {
        if daten.live.rp != nil { return daten.live.quelleName }
        let teile = (daten.kartentest.info ?? "").components(separatedBy: " · ")
        if let a = teile.first(where: { $0.contains("USB") || $0.contains("Gbit") || $0.contains("Gb/s") || $0.contains("Thunderbolt") }) { return a }
        return daten.modusListe.isEmpty ? "No card" : Self.kurzeQuelle(daten.quelle).components(separatedBy: " · ").filter { $0.contains("Hz") || ["4K", "1440p", "1080p", "720p"].contains($0) }.joined(separator: " · ")
    }

    /// Ecken-Beschriftung des Rasters (unten rechts: aktuelle Seite)
    private func beschriftungen() {
        let n = (EinstellungsFenster.seiten.firstIndex(of: seite) ?? 0) + 1
        rasterZusatz.beschriftungen = [
            .init(text: "Settings", x: 96, y: 20),
            .init(text: "03 / 03", x: 1104, y: 20, ausrichtung: 1),
            .init(text: "@bypass", x: 96, y: 706),
            .init(text: "Settings / " + String(format: "%02d ", n) + (kopfTitel.isEmpty ? EinstellungsFenster.anzeige(seite) : kopfTitel), x: 1104, y: 706, ausrichtung: 1),
        ]
        // unten in der Mitte steht im Betrieb die gemeinsame Beschriftung (GrundDimmer.fuss) – nur die Vorschau-Bilder zeichnen sie hier
        if Bewegung.still { rasterZusatz.beschriftungen.append(.init(text: "E / Esc to close", x: 600, y: GrundDimmer.fussY, ausrichtung: 0.5)) }
    }

    // MARK: Öffnen, Schließen, Größe

    /// alles in der logischen 1200 × 750-Fläche, gleichmäßig auf das Fenster skaliert und mittig; Linien randlos
    func passeAn() {
        raster.frame = bounds
        schwarzGrund.frame = bounds
        kreuzeOben.frame = bounds
        rasterZusatz.frame = bounds
        let u = raster.umrechnen, f = raster.skala
        buehne.frame = u(kompakt ? EinstellungsFenster.kompaktRahmen : EinstellungsFenster.buehneRahmen)
        buehne.bounds = NSRect(x: 0, y: 0, width: EinstellungsFenster.breite, height: EinstellungsFenster.hoehe)
        blitz.frame = bounds
        teilSchild.frame = NSRect(x: (bounds.midX - 120).rounded(), y: (u(NSRect(x: 0, y: 24, width: 1, height: 1)).minY).rounded(), width: 240, height: 26)
        karteZelle.frame = u(EinstellungsFenster.kartenZelle)
        karteSprite.frame = NSRect(x: (-20 * f).rounded(), y: (34 * f).rounded(), width: (320 * f).rounded(), height: (320 * f).rounded())
        karteText.frame = karteZelle.bounds
        karteText.bounds = NSRect(origin: .zero, size: EinstellungsFenster.kartenZelle.size)
    }
    override func resizeSubviews(withOldSize s: NSSize) { super.resizeSubviews(withOldSize: s); passeAn() }
    /// Kopf und Scrollbereich für normale bzw. kompakte Fassung (vor dem Aufbau der Seite)
    private func richteKopf() {
        let fx = EinstellungsFenster.indexBreite, fw = EinstellungsFenster.breite - fx, kh = kopfHoehe, H = EinstellungsFenster.hoehe
        let kr = NSRect(x: fx + 20, y: 0, width: fw - 40, height: kh - 1)
        if kopf.frame != kr { kopf.frame = kr; felderFlaeche.needsDisplay = true }
        let sr = NSRect(x: fx + 1, y: kh, width: fw - 2, height: H - kh - 1)
        if scroll.frame != sr { scroll.frame = sr }
        verweis.frame.origin.y = ((kh - verweis.frame.height) / 2).rounded()
    }
    /// Klick neben die Panels schließt
    override func mouseDown(with e: NSEvent) {
        if !kompakt, !buehne.frame.contains(convert(e.locationInWindow, from: nil)) { overlay.schliesseFeld() }
    }
    override func scrollWheel(with e: NSEvent) {}

    private let waechter = HauptfadenWaechter()
    /// Läuft ein Spielbild, scheint es abgedunkelt durch; beim Verbinden / ohne Bild ganz schwarz
    /// 30.11. (Nutzer): solange noch nie ein echtes Bild von der Karte kam (Startbildschirm, Verbindungsaufbau), steht hinter den
    /// Einstellungen deckendes Schwarz – der Startbildschirm scheint nicht durch. Ab dem ersten Bild wie gewohnt.
    static var bildKamSchon = false
    private let schwarzGrund: NSView = {
        let v = NSView(frame: .zero); v.wantsLayer = true; v.layer?.backgroundColor = NSColor.black.cgColor
        v.autoresizingMask = [.width, .height]; return v
    }()
    func pruefeSchwarzGrund() {
        if !daten.live.wartet { EinstellungsFenster.bildKamSchon = true }
        let soll = !EinstellungsFenster.bildKamSchon
        if soll && schwarzGrund.superview !== self { schwarzGrund.frame = bounds; addSubview(schwarzGrund, positioned: .below, relativeTo: subviews.first) }
        if schwarzGrund.isHidden == soll { schwarzGrund.isHidden = !soll }
    }
    func passeGrundAn() {
        pruefeSchwarzGrund()
        raster.grund = grundWert
        rasterZusatz.grund = grundWert
        overlay.grundAbgleichen()
    }
    /// Deckkraft des gemeinsamen schwarzen Grunds, solange die Einstellungen offen sind
    var grundWert: CGFloat { overlay.statusAnsicht.superview != nil ? 1 : (kompakt ? 0 : EinstellungsFenster.deckkraft) }
    func geoeffnet() {
        // „Back to game“ nur über einem laufenden Spiel (Fehler 29.11.: stand auch über dem Startbildschirm)
        zu.titel = overlay.startRahmen?() != nil ? "Back to sources" : (overlay.statusAnsicht.superview != nil || daten.live.wartet ? "Back" : "Back to game")
        passeGrundAn()
        starteTakt()
        waechter.ort = { [weak self] in self.map { "Seite \($0.seite)" } ?? "" }
        waechter.starte()
        starteAbgleich()
    }
    /// für die Öffnen-/Schließen-Bewegung (overlay.swift)
    var karteAnsicht: NSView { buehne }
    /// Wechsel E ↔ Q (Bewegung.gleite): Fläche und Außenrand der Bühne zeichnet solange die Hülle
    private var indexFlaeche: PunktAnsicht!
    private var felderFlaeche: PunktAnsicht!
    var ohneRahmen = false { didSet { if ohneRahmen != oldValue { indexFlaeche.needsDisplay = true; felderFlaeche.needsDisplay = true } } }
    func geschlossen() {
        waechter.halte(); pegelTakt?.invalidate(); pegelTakt = nil; abgleichTakt?.invalidate(); abgleichTakt = nil; if let f = nameFeld { nameEntwurf = f.stringValue }
        daten.tonSpektrumAn = false
        kompaktAbgewaehlt = true
    }

    private func starteTakt() {
        pegelTakt?.invalidate(); pegelTakt = nil
        daten.tonSpektrumAn = seite == "Ton" && superview != nil && eqAnsicht != nil
        guard seite == "Ton", pegel != nil, superview != nil else { return }
        pegelTakt = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self, let p = self.pegel else { return }
            if self.window == nil { self.pegelTakt?.invalidate(); self.pegelTakt = nil; return }
            let w = self.daten.tonPegel
            p.setze(w.links, w.rechts)
            if let eq = self.eqAnsicht { eq.spektrum(self.daten.tonSpektrum()) }
            if let gr = self.eqStatus, self.daten.tonEQ.an && self.daten.tonEQ.nacht {
                let m = self.daten.tonPegelminderung()
                self.eqMinderung = max(m, self.eqMinderung * 0.9)
                gr.needsDisplay = true
            }
            // „Ton kommt an“ / „Gerade still“: nur bei einem Wechsel neu zeichnen (früher 30× je Sekunde)
            let zustand = self.daten.tonEingang == nil ? 0 : (CACurrentMediaTime() - p.zuletztTon < 1.0 ? 1 : 2)
            if zustand != self.pegelStatusZustand { self.pegelStatusZustand = zustand; self.pegelStatus?.needsDisplay = true }
        }
    }

    // MARK: Seiten

    func zeige(_ name: String) {
        let n = EinstellungsFenster.alt[name] ?? name
        let neu = EinstellungsFenster.seiten.contains(n) ? n : "Quelle"
        let wechsel = neu != seite
        seite = neu
        ud.set(neu, forKey: "einstellungenSeite")
        baue(obenBleiben: wechsel)
    }

    /// aktuelle Seite aus den aktuellen Werten neu aufbauen
    func baue(obenBleiben: Bool = false) {
        Hauptfaden.ort("Einstellungen: Aufbau Seite " + seite)
        neuGeplant = false
        // nicht mitten in einer Bewegung (Regler, Farbrad) neu aufbauen – sonst verschwindet das gezogene Bedienteil
        if !obenBleiben, superview != nil, NSEvent.pressedMouseButtons & 1 != 0 { spaeterNeu(0.15); return }
        var tippte = false
        if let f = nameFeld {
            nameEntwurf = f.stringValue
            tippte = (window?.firstResponder as? NSTextView)?.delegate === f
        }
        let pos = scroll.contentView.bounds.origin
        aktionen.removeAll(); liveAnsichten.removeAll(); nameFeld = nil; pegel = nil; pegelStatus = nil; pegelStatusZustand = -1; eqAnsicht = nil; eqStatus = nil
        dokument.subviews.forEach { $0.removeFromSuperview() }
        for e in eintraege { e.gewaehlt = e.schluessel == seite }
        let weich = obenBleiben && window != nil && !Bewegung.still
        if let e = eintraege.first(where: { $0.gewaehlt }), markierung.frame != e.frame {
            if weich && !Bewegung.ruhig {
                NSAnimationContext.runAnimationGroup { c in c.duration = Bewegung.normal; c.timingFunction = Bewegung.kurve; markierung.animator().frame = e.frame }
            } else { markierung.frame = e.frame }
        }
        markierung.isHidden = !eintraege.contains(where: { $0.gewaehlt })
        if weich { Bewegung.ueberblende(scroll, dauer: Bewegung.normal); Bewegung.ueberblende(kopf, dauer: Bewegung.normal); Bewegung.gleite(dokument, dy: dokument.layer?.isGeometryFlipped == true ? 6 : -6) }
        zurueck?.removeFromSuperview(); zurueck = nil
        // Live-Ansicht: kompakte Fassung (kleinere Schrift und Bedienteile, Kopf in einer Zeile)
        kompaktBau = kompaktMoeglich
        E.klein = kompaktBau
        richteKopf()
        let bloecke: [NSView]
        switch seite {
        case "Bild":
            if kompaktBau { bloecke = seitePictureKompakt() }
            else { let b = seiteBild(); bloecke = b + seiteFarbe(mitNotiz: !b.contains { $0 is ENotiz }); setzeKopf("Picture", "") }
        case "Flüssiger": bloecke = seiteFluessiger()
        case "Ton": bloecke = seiteTon()
        case "Anzeige": bloecke = seiteAnzeige()
        case "Profile": bloecke = seiteProfile()
        case "Mac & Controller": bloecke = seiteMac()
        default: bloecke = seiteQuelle()
        }
        // Abschnitte liegen Kante an Kante, getrennt durch Haarlinien
        var y: CGFloat = 0
        for b in bloecke { b.frame.origin = NSPoint(x: 0, y: y); dokument.addSubview(b); y += b.frame.height }
        // genug Luft unten, damit der letzte Abschnitt ganz über dem Auslauf liegt
        dokument.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(scroll.contentSize.height, y + (kompaktBau ? 4 : 24)))
        // Zurücksetzen im Kopf (Bild, Farbe, Flüssiger, Ton)
        livePlatz?.removeFromSuperview(); livePlatz = nil
        if ["Bild", "Flüssiger", "Ton"].contains(seite) {
            let z = EKnopf("Reset", .neben, hoehe: kompaktBau ? 26 : 28) { [unowned self] in self.setzeSeiteZurueck() }
            z.frame.origin = NSPoint(x: kopf.frame.maxX - z.frame.width, y: kompaktBau ? ((kopfHoehe - 26) / 2).rounded() : 42)
            buehne.addSubview(z); zurueck = z
            if weich { Bewegung.ueberblende(z, dauer: Bewegung.normal) }
            // Picture: zurück in die Live-Ansicht (Kompakt), wenn sie abgewählt war
            if seite == "Bild" && kompaktAbgewaehlt && kompaktGrundsaetzlich {
                let lv = EKnopf("Live view", .neben, symbol: "rectangle.righthalf.inset.filled", hoehe: 28) { [unowned self] in
                    self.kompaktAbgewaehlt = false; self.baue()
                }
                lv.frame.origin = NSPoint(x: z.frame.minX - 8 - lv.frame.width, y: 42)
                buehne.addSubview(lv); livePlatz = lv
            }
        }
        if kompakt != kompaktMoeglich { stelleKompakt(animiert: weich || (window != nil && !Bewegung.still)) }
        verweis.isHidden = !kompakt
        teilSchild.isHidden = !(kompakt && daten.vergleich)
        kopf.needsDisplay = true; statusZeile.needsDisplay = true; karteText.needsDisplay = true
        karteSprite.isHidden = !daten.live.wartet   // mit Signal zeigt die Zelle Werte statt der ruhigen Pixel-Karte
        gebauteSignatur = seite == "Quelle" ? quelleSignatur() : seite == "Bild" ? bildSignatur() : nil; abgleichSpaeter = false
        beschriftungen()
        let ziel = obenBleiben ? .zero : NSPoint(x: 0, y: min(pos.y, max(0, dokument.frame.height - scroll.contentSize.height)))
        scroll.contentView.scroll(to: ziel); scroll.reflectScrolledClipView(scroll.contentView)
        aktualisiereRand()
        if obenBleiben && dokument.frame.height > scroll.contentSize.height + 1 && window != nil { scroll.flashScrollers() }
        if tippte, let f = nameFeld { window?.makeFirstResponder(f); f.currentEditor()?.selectedRange = NSRange(location: f.stringValue.count, length: 0) }
        if pegelTakt != nil || superview != nil { starteTakt() }
    }

    /// Auslauf unten, nur wenn unterhalb noch Inhalt liegt. Früher als Maske auf der Scroll-Ebene – eine Maske zwingt den
    /// WindowServer bei JEDEM neuen Spielbild zu einem Extra-Durchgang über den ganzen Inhalt. Jetzt eine Verlaufs-Ebene
    /// darüber in der Panel-Farbe (der Grund unter dem Scrollbereich ist das deckende Panel → gleiches Ergebnis).
    private let auslauf = AuslaufAnsicht(frame: .zero)
    private func aktualisiereRand() {
        // 30.11. (Nutzer): kein Auslauf/Verlauf unten mehr (Regel: keine Schatten)
        if auslauf.superview != nil { auslauf.removeFromSuperview() }
        return
        let rest = dokument.frame.height - scroll.contentView.bounds.maxY
        guard rest > 2 else { if !auslauf.isHidden { auslauf.isHidden = true }; return }
        let hoehe = min(36, rest)
        let r = NSRect(x: scroll.frame.minX, y: scroll.frame.maxY - hoehe, width: scroll.frame.width, height: hoehe)
        if auslauf.frame != r { auslauf.frame = r }
        if auslauf.isHidden { auslauf.isHidden = false }
    }

    /// nach einer Änderung: Statistik, Leiste, später neu aufbauen (nicht mitten in einer Bewegung)
    private func spaeterNeu(_ verzoegerung: Double = 0.12) {
        guard !neuGeplant else { return }
        neuGeplant = true
        // erst nach der Bewegung des Bedienteils (Schalter, Segment) neu aufbauen; geänderte Zeilen blenden weich über
        let warte = Bewegung.still ? verzoegerung : max(verzoegerung, Bewegung.normal + 0.02)
        DispatchQueue.main.asyncAfter(deadline: .now() + warte) { [weak self] in
            guard let self, self.neuGeplant else { return }
            // Quelle: nur die geänderten Zeilen nachführen (Block gleitet, Schalter schiebt, Text tauscht) statt alles neu
            if self.seite == "Quelle" { self.abgleichen(); return }
            Bewegung.ueberblende(self.scroll, dauer: Bewegung.schweben); self.baue()
        }
    }
    private func fertig(_ verzoegerung: Double = 0.12) {
        daten.geaendert(); overlay.leisteAbgleichen(); spaeterNeu(verzoegerung)
        if kompakt { pixelBlitz() }
    }

    /// jede Sekunde: Statuszeile, Jetzt-Werte, Leitung
    func aktualisiereLive() {
        if !EinstellungsFenster.bildKamSchon { pruefeSchwarzGrund() }
        statusZeile.needsDisplay = true
        for v in liveAnsichten { v.needsDisplay = true }
        karteText.needsDisplay = true
        let signal = !daten.live.wartet
        if karteSprite.isHidden == signal { karteSprite.isHidden = signal; karteSprite.needsDisplay = true }
        // Bild weg / wieder da: Kompakt-Ansicht folgt (nicht mitten im Ziehen)
        // (neu aufbauen: die kompakte Fassung hat eigene Bedienteile; baue() stellt die Ansicht weich um)
        if kompakt != kompaktMoeglich, NSEvent.pressedMouseButtons & 1 == 0, Menue.offen == nil { baue() }
    }

    func fokussiereName() {
        if seite != "Profile" { zeige("Profile") }
        if let f = nameFeld { window?.makeFirstResponder(f) }
    }

    private func setzeSeiteZurueck() {
        let d = daten
        switch seite {
        case "Bild":
            d.bildAnpassung = SIMD4(0, 1, 1, 1)
            var f = d.farbe; f.schaerfe = 0; d.farbe = f
            if d.skalierung != "aspect" { d.skalierung = "aspect" }
            d.hochskalierung = "normal"; d.hochZiel = "auto"; d.debanding = true; d.bildkurve = "2.2"; d.farbraum = "srgb"; d.farbbereich = "auto"
            d.farbe = Farbkorrektur()   // Farbe gehört seit 29.11. zur Seite (Schärfe dabei ebenfalls 0)
        case "Flüssiger":
            d.qualitaet = 1; d.schmierSchutz = 0; d.fgDetail = 2; d.hudSchutz = true; d.minikarteArt = 0; d.passthruWellig = false; d.spielBildrate = 0
            if d.zwischenbilder { d.zielHz = 120 }
        case "Ton":
            d.lautstaerke = 1; d.tonVerzoegerung = 0; d.tonEQ = .flat
            if d.tonStufe != 0 { d.tonStufe = 0 }
            if !d.tonGleicheRate { d.tonGleicheRate = true }
        default: return
        }
        d.hinweis("\(EinstellungsFenster.anzeige(seite)) reset")
        fertig(0)
    }

    // MARK: Bausteine

    private var metal: Bool { daten.metalDa && daten.darstellung != "system" }

    private func text(_ t: String, _ schrift: NSFont, _ farbe: NSColor, breite: CGFloat, ausrichtung: CGFloat = 0) -> GlasText {
        let g = GlasText(t, schrift, farbe, ausrichtung: ausrichtung)
        g.frame = NSRect(x: 0, y: 0, width: breite, height: g.hoehe(breite: breite))
        return g
    }

    /// Zeile: Name (+ Hinweis) links, Bedienteil rechts; mindestens 56 hoch (Board: 66 mit Hinweis)
    private func zeile(_ titel: String, _ hinweis: String? = nil, _ steuer: NSView?, _ breite: CGFloat, aus: Bool = false) -> NSView {
        let sw = steuer?.frame.width ?? 0, sh = steuer?.frame.height ?? 0
        // breites Bedienteil: unter den Namen setzen, damit sich nichts überdeckt
        if let steuer, sw > breite * 0.55 && (hinweis != nil || sw > breite - 96) {
            if sw > breite { steuer.frame.size.width = breite }
            return zeileUnten(titel, hinweis, steuer, breite, aus: aus)
        }
        let lb = max(80, breite - (sw > 0 ? sw + 16 : 0))
        let t = text(titel, E.name(), aus ? E.blass : Raster.text, breite: lb)
        let h = hinweis.map { text($0, E.hinweis(), aus ? NSColor.white.withAlphaComponent(0.26) : E.neben, breite: lb) }
        let textH = t.frame.height + (h.map { $0.frame.height + 3 } ?? 0)
        let hoehe = ceil(max(h == nil ? 52 : 66, textH + 26, sh + 22))
        let v = EZeile(frame: NSRect(x: 0, y: 0, width: breite, height: hoehe))
        v.titel = titel; v.steuer = steuer; v.texte = [t] + (h.map { [$0] } ?? [])
        v.schluessel = titel + "|" + (hinweis ?? "") + "|\(aus)|" + Self.steuerSchluessel(steuer)
        let y0 = ((hoehe - textH) / 2).rounded()
        t.frame.origin = NSPoint(x: 0, y: y0); v.addSubview(t)
        if let h { h.frame.origin = NSPoint(x: 0, y: y0 + t.frame.height + 3); v.addSubview(h) }
        if let steuer { steuer.frame.origin = NSPoint(x: breite - sw, y: ((hoehe - sh) / 2).rounded()); v.addSubview(steuer) }
        return v
    }
    /// Wert-Zeile (Tabelle „Detected“, „Permissions“): Name links in fester Spalte, Wert daneben (umbrechend), darunter optional
    /// ein grauer Satz; der Stand steckt im Schlüssel → der Live-Abgleich tauscht nur die Texte
    private func wertZeile(_ titel: String, _ wert: String, _ unter: String? = nil, _ breite: CGFloat, warnung: Bool = false, steuer: NSView? = nil) -> NSView {
        let lb: CGFloat = 112
        let sw = steuer.map { $0.frame.width + 14 } ?? 0
        let vb = breite - lb - sw
        let t = text(titel, E.hinweis(), E.neben, breite: lb - 8)
        let w = text(wert, E.name(), warnung ? Stil.farbe(0xFFC9C0) : Raster.text, breite: vb)
        let u = unter.map { text($0, E.hinweis(), E.neben, breite: vb) }
        let textH = w.frame.height + (u.map { $0.frame.height + 3 } ?? 0)
        let hoehe = ceil(max(40, textH + 22, (steuer?.frame.height ?? 0) + 18))
        let v = EZeile(frame: NSRect(x: 0, y: 0, width: breite, height: hoehe))
        v.titel = titel; v.steuer = steuer; v.texte = [t, w] + (u.map { [$0] } ?? [])
        v.schluessel = "W|" + titel + "|" + wert + "|" + (unter ?? "") + "|\(warnung)|" + Self.steuerSchluessel(steuer)
        let y0 = ((hoehe - textH) / 2).rounded()
        t.frame.origin = NSPoint(x: 0, y: y0 + ((w.frame.height - t.frame.height) / 2).rounded()); v.addSubview(t)
        w.frame.origin = NSPoint(x: lb, y: y0); v.addSubview(w)
        if let u { u.frame.origin = NSPoint(x: lb, y: y0 + w.frame.height + 3); v.addSubview(u) }
        if let steuer { steuer.frame.origin = NSPoint(x: breite - steuer.frame.width, y: ((hoehe - steuer.frame.height) / 2).rounded()); v.addSubview(steuer) }
        return v
    }
    /// Zeile mit dem Bedienteil unter dem Namen (volle Breite)
    private func zeileUnten(_ titel: String, _ hinweis: String? = nil, _ steuer: NSView, _ breite: CGFloat, aus: Bool = false) -> NSView {
        let t = text(titel, E.name(), aus ? E.blass : Raster.text, breite: breite)
        let h = hinweis.map { text($0, E.hinweis(), aus ? NSColor.white.withAlphaComponent(0.26) : E.neben, breite: breite) }
        var y: CGFloat = 14
        let v = EZeile(frame: .zero)
        v.titel = titel; v.steuer = steuer; v.texte = [t] + (h.map { [$0] } ?? [])
        v.schluessel = titel + "|" + (hinweis ?? "") + "|\(aus)|unten|" + Self.steuerSchluessel(steuer)
        t.frame.origin = NSPoint(x: 0, y: y); v.addSubview(t); y += t.frame.height
        if let h { y += 3; h.frame.origin = NSPoint(x: 0, y: y); v.addSubview(h); y += h.frame.height }
        y += 10
        steuer.frame.origin = NSPoint(x: 0, y: y); v.addSubview(steuer); y += steuer.frame.height + 16
        v.frame = NSRect(x: 0, y: 0, width: breite, height: y)
        return v
    }
    /// Regler-Zeile: Name und Wert (Mono) oben, dünne Spur darunter
    private func reglerZeile(_ titel: String, _ wert: String, _ breite: CGFloat, aus: Bool = false, _ baue: (GlasText) -> ERegler) -> NSView {
        let v = Flipped(frame: NSRect(x: 0, y: 0, width: breite, height: 46))
        let t = text(titel, E.name(), aus ? E.blass : Raster.text, breite: breite - 60)
        t.frame.origin = .zero; v.addSubview(t)
        let w = GlasText(wert, E.zahl(12), aus ? E.blass : Raster.text, ausrichtung: 1)
        w.frame = NSRect(x: breite - 70, y: 2, width: 70, height: 16); v.addSubview(w)
        let r = baue(w)
        r.frame = NSRect(x: 0, y: 26, width: breite, height: 18); v.addSubview(r)
        return v
    }
    /// Regler-Reihe: Name links (feste Breite), Spur, Wert rechts (Weißabgleich)
    private func reglerReihe(_ titel: String, _ hinweis: String?, _ breite: CGFloat, wert: String, aus: Bool = false, _ baue: (GlasText, CGFloat) -> ERegler) -> NSView {
        let lb: CGFloat = 150
        let t = text(titel, E.name(), aus ? E.blass : Raster.text, breite: lb)
        let h = hinweis.map { text($0, E.hinweis(), E.neben, breite: lb) }
        let textH = t.frame.height + (h.map { $0.frame.height + 3 } ?? 0)
        let hoehe = ceil(max(44, textH + 16))
        let v = Flipped(frame: NSRect(x: 0, y: 0, width: breite, height: hoehe))
        let y0 = ((hoehe - textH) / 2).rounded()
        t.frame.origin = NSPoint(x: 0, y: y0); v.addSubview(t)
        if let h { h.frame.origin = NSPoint(x: 0, y: y0 + t.frame.height + 3); v.addSubview(h) }
        let w = GlasText(wert, E.zahl(12), aus ? E.blass : Raster.text, ausrichtung: 1)
        w.frame = NSRect(x: breite - 40, y: ((hoehe - 16) / 2).rounded(), width: 40, height: 16); v.addSubview(w)
        let rb = breite - lb - 16 - 40 - 14
        let r = baue(w, rb)
        r.frame = NSRect(x: lb + 16, y: ((hoehe - 18) / 2).rounded(), width: rb, height: 18); v.addSubview(r)
        return v
    }

    /// Innenabstand der Abschnitte (Board: 20)
    private let rand: CGFloat = 20

    /// Abschnitt: Versal-Überschrift in Mono (rechts optional ein Bedienteil), darunter die Teile;
    /// Haarlinien zwischen den Zeilen laufen über die ganze Breite, unten schließt eine Haarlinie ab
    private func modul(_ titel: String?, _ breite: CGFloat, rechts: NSView? = nil, linien: Bool = true, abstand: CGFloat = 12, _ teile: [NSView]) -> EModul {
        let m = EModul(frame: .zero)
        m.titel = titel; m.linien = linien; m.abstand = abstand
        let innen = breite - 2 * rand
        let eng = kompaktBau, unten: CGFloat = eng ? 8 : 20
        var y: CGFloat = 0
        if let titel {
            let kh = max(eng ? 28 : 40, (rechts?.frame.height ?? 0) + (eng ? 6 : 16))
            let t = PunktAnsicht(NSRect(x: rand, y: 0, width: innen - (rechts.map { $0.frame.width + 8 } ?? 0), height: kh)) { r in
                Raster.zeile(titel.uppercased(with: Locale(identifier: "de_DE")), Raster.monoSchrift(10), Raster.mono, x: 0, mitteY: r.midY, breite: r.width, kern: 0.8)
            }
            m.addSubview(t)
            if let rechts { rechts.frame.origin = NSPoint(x: breite - rand - rechts.frame.width, y: ((kh - rechts.frame.height) / 2).rounded()); m.addSubview(rechts) }
            y = kh
            if linien { m.addSubview(PunktAnsicht(NSRect(x: 0, y: y, width: breite, height: 1)) { r in Raster.linieH(x: 0, y: 0, breite: r.width, E.linie) }); y += 1 }
            else { y += 4 }
        } else if !linien { y = eng ? 8 : 18 }
        m.stapelY = y
        for (i, t) in teile.enumerated() {
            if i > 0 {
                if linien {
                    let l = PunktAnsicht(NSRect(x: 0, y: y, width: breite, height: 1)) { r in Raster.linieH(x: 0, y: 0, breite: r.width, E.linie) }
                    m.addSubview(l); m.stapel.append(l)
                    y += 1
                } else { y += abstand }
            }
            t.frame.origin = NSPoint(x: rand, y: y); m.addSubview(t); m.stapel.append(t); y += t.frame.height
        }
        m.untenRand = (linien ? 0 : unten) + 1
        y += linien ? 0 : unten
        y += 1   // Haarlinie unten
        m.frame = NSRect(x: 0, y: 0, width: breite, height: ceil(y))
        return m
    }
    /// früher Spalten nebeneinander – im schmalen Felder-Panel (Board R03) untereinander
    private func spalten(_ v: [NSView], gleich: Bool = false) -> NSView {
        let c = Flipped(frame: NSRect(x: 0, y: 0, width: W, height: 0))
        var y: CGFloat = 0
        for s in v { s.frame.origin = NSPoint(x: 0, y: y); c.addSubview(s); y += s.frame.height }
        c.frame.size.height = y
        return c
    }
    private var halb: CGFloat { W }
    /// ruhige Notiz zwischen den Abschnitten (grau; Warnung mit rotem Quadrat)
    private func notiz(_ t: String, fehler: Bool = false, breite: CGFloat? = nil) -> NSView {
        let b = breite ?? W
        let x0: CGFloat = breite == nil ? rand : 0, y0: CGFloat = breite == nil ? 14 : 0
        let g = text(t, E.hinweis(), fehler ? Stil.farbe(0xFFC9C0) : E.neben, breite: b - 2 * x0 - 16)
        let v = ENotiz(frame: NSRect(x: 0, y: 0, width: b, height: g.frame.height + 2 * y0 + 1))
        v.schluessel = (fehler ? "!" : "") + t + "|\(b)"
        let sym = PunktAnsicht(NSRect(x: x0, y: y0, width: 10, height: 16)) { r in
            if fehler { E.quadrat(NSPoint(x: 3, y: 8), E.rot) } else { NSColor.white.withAlphaComponent(0.32).setFill(); NSRect(x: 0, y: 8, width: 7, height: 1).fill() }
        }
        g.frame.origin = NSPoint(x: x0 + 16, y: y0)
        v.addSubview(sym); v.addSubview(g)
        if breite == nil { v.addSubview(PunktAnsicht(NSRect(x: 0, y: v.frame.height - 1, width: b, height: 1)) { r in Raster.linieH(x: 0, y: 0, breite: r.width, Raster.rand) }) }
        return v
    }
    private func binde(_ c: NSControl, _ f: @escaping (NSControl) -> Void) {
        let a = Aktion { f($0 as! NSControl) }
        aktionen.append(a); c.target = a; c.action = #selector(Aktion.los(_:))
    }
    private func setzeKopf(_ titel: String, _ unter: String) { kopfTitel = titel; kopfUnter = unter }

    // MARK: Quelle (W2)

    private func seiteQuelle() -> [NSView] {
        if let fs = EinstellungsFenster.vorschauFern ?? daten.fernspiel.map({ FernSeite.von($0) }) ?? daten.xboxspiel.map({ FernSeite.von($0) }) { return seiteFern(fs) }
        let d = daten
        let kt = d.kartentest
        let alle = d.modusListe
        // Modi, die im Kartentest nicht liefen, gar nicht erst anbieten (den laufenden aber immer zeigen)
        // (29.11.: nie nach einem Test, bei dem kein einziger Modus lief – das war ein Messfehler, keine Aussage über die Karte)
        let blendet = kt.blendetAus
        let liste = alle.filter { m in m.schluessel == d.modusSchluessel || !blendet || !["aus", "usb"].contains(kt.ergebnis(m)?.status ?? "") }
        let ausgeblendet = alle.count - liste.count
        let aktuell = liste.first { $0.schluessel == d.modusSchluessel }
        // 30.11. (Nutzer): nur 720p, 1080p, 1440p, 2160p – exotische Größen (640×480, 1920×1200, 3440×1440 …) ausgeblendet
        // (die gerade laufende bleibt sichtbar, sonst stünde die Auswahl leer)
        let standard = ["1280×720", "1920×1080", "2560×1440", "3840×2160"]
        var aufl: [String] = standard.filter { a in liste.contains { $0.aufloesung == a } }
        if let a = aktuell?.aufloesung, !aufl.contains(a) { aufl.append(a) }
        // Bildraten nur der gewählten Auflösung (kein 240 bei 4K)
        var raten: [Int] = []
        for x in liste where x.aufloesung == aktuell?.aufloesung && !raten.contains(x.fps) { raten.append(x.fps) }
        raten.sort()
        let formate = liste.filter { $0.aufloesung == aktuell?.aufloesung && $0.fps == aktuell?.fps }
        // 1.12. (Nutzer): HDR folgt dem Format – bei HDR an P010 bevorzugen; gibt es dort keins, geht HDR aus (formatGewaehlt)
        let istP010: (OverlayModus) -> Bool = { $0.schluessel.hasSuffix("/P010") }
        func waehle(aufloesung a: String, fps: Int?, rateFest: Bool = false) {
            let kand = liste.filter { $0.aufloesung == a }
            guard !kand.isEmpty else { return }
            let f = fps.flatMap { r in kand.contains { $0.fps == r } ? r : nil } ?? kand.map(\.fps).max()!
            if d.direkt && d.hdr10, !(Karte10.hdrAchtBitVoll && d.erkannt?.at == true), let p = FormatHDRKopplung.p010Ziel(kand, rate: f, rateFest: rateFest, fps: { $0.fps }, istP010: istP010) {
                d.formatGewaehlt(p.schluessel); return
            }
            let mitRate = kand.filter { $0.fps == f }
            // nicht auf P010 bleiben, wenn es hier keins mit HDR gibt: lieber NV12
            let ziel = mitRate.first { $0.format == aktuell?.format && !istP010($0) } ?? mitRate.first { !istP010($0) && $0.schluessel.hasSuffix("/NV12") } ?? mitRate[0]
            d.formatGewaehlt(ziel.schluessel)
        }
        func kurzAufl(_ a: String) -> String {
            a == "3840×2160" ? "2160p" : kurzName(a)
        }
        func kurzName(_ a: String) -> String {
            switch a { case "3840×2160": return "4K"; case "2560×1440": return "1440p"; case "1920×1080": return "1080p"; case "1280×720": return "720p"; default: return a }
        }
        func rateTitel(_ r: Int) -> String {
            let kand = liste.filter { $0.aufloesung == aktuell?.aufloesung && $0.fps == r }
            let e = (kand.first { $0.format == aktuell?.format }).flatMap(kt.ergebnis) ?? kand.lazy.compactMap(kt.ergebnis).first
            _ = e
            return "\(r) Hz"
        }
        let geraete = d.geraete
        let istKarte = !alle.isEmpty
        setzeKopf("Source", Self.kopfQuelle(d.quelle))
        let B = W - 40

        let pg = EAuswahl(geraete.map(\.name), geraete.firstIndex { $0.id == d.geraetID } ?? -1, breite: 230, an: !geraete.isEmpty) { [unowned self] i in self.daten.setzeGeraet(geraete[i].id); self.fertig(0) }
        let testLaeuft = kt.laeuft != nil
        let kTest = EKnopf(testLaeuft ? "Cancel" : (kt.befund == nil ? "Test" : "Test again"), .neben, symbol: testLaeuft ? "xmark" : nil) { [unowned self] in
            if self.daten.kartentest.laeuft != nil { self.daten.kartentestAbbrechen() } else { self.daten.kartentestStarten() }
            self.spaeterNeu(0.3)
        }
        kTest.an = istKarte
        kTest.dauert = !testLaeuft; kTest.laeuft = testLaeuft
        // Capture Card neu starten: Knopf zeigt den Fortschritt, Doppelklick tut nichts (läuft schon)
        let neuLaeuft = d.karteStartetNeu
        let kNeu = EKnopf(neuLaeuft ? "Restarting …" : "Restart", .neben, symbol: neuLaeuft ? nil : "arrow.clockwise") { [unowned self] in
            guard !self.daten.karteStartetNeu else { return }
            self.neustartMeldung = nil
            self.daten.karteNeuStarten { [weak self] ok, text in
                guard let self else { return }
                self.neustartMeldung = (text, ok, CACurrentMediaTime())
                self.spaeterNeu(0)
                // Meldung nach einer Weile wieder durch den Standardtext ersetzen
                DispatchQueue.main.asyncAfter(deadline: .now() + 12.2) { [weak self] in
                    guard let self, let m = self.neustartMeldung, CACurrentMediaTime() - m.um >= 12 else { return }
                    self.neustartMeldung = nil; self.spaeterNeu(0)
                }
            }
            self.spaeterNeu(0)
        }
        kNeu.an = istKarte && !neuLaeuft && !testLaeuft
        kNeu.dauert = true; kNeu.laeuft = neuLaeuft
        let neuMeldung = neustartMeldung.flatMap { CACurrentMediaTime() - $0.um < 12 ? $0 : nil }
        // (wenig Text, 29.11.: Hinweise nur bei Fehlern/Ergebnis – Erklärungen als Tooltip)
        let neuText: String? = neuLaeuft ? nil : neuMeldung.map { ($0.ok ? "" : "Failed: ") + $0.text }
        kNeu.toolTip = "Helps when picture or sound freezes · ⇧⌘R"
        let testText: String? = kt.laeuft.map { "Running: " + $0 } ?? kt.kurz.map { $0 + (ausgeblendet > 0 ? " · \(ausgeblendet) hidden" : (kt.befund != nil && !blendet ? " · unreliable, test again" : "")) }
        kTest.toolTip = "Checks what your card can do on this Mac (about \(max(1, kt.anzahl * 2)) s)"
        // „Auto“ als erster Eintrag (29.11.: eigene Zeile „Mode“ entfernt)
        let mitAuto = d.erkannt != nil
        let autoAn = d.erkannt?.automatisch == true
        let paIndex = mitAuto && autoAn ? 0 : (aufl.firstIndex(of: aktuell?.aufloesung ?? "").map { $0 + (mitAuto ? 1 : 0) } ?? -1)
        let pa = EAuswahl((mitAuto ? ["Auto"] : []) + aufl.map(kurzAufl), paIndex, breite: 190, an: !liste.isEmpty) { [unowned self] i in
            if mitAuto && i == 0 { self.daten.direktAutomatisch(); self.spaeterNeu(0.3); return }
            waehle(aufloesung: aufl[i - (mitAuto ? 1 : 0)], fps: aktuell?.fps); self.fertig(0)
        }
        let rateTeil: NSView
        let rateWahl: (Int) -> Void = { [unowned self] i in
            if let a = aktuell?.aufloesung { waehle(aufloesung: a, fps: raten[i], rateFest: true) }; self.fertig(0)
        }
        if raten.count >= 1 && raten.count <= 4 {
            rateTeil = ESegment(raten.map(rateTitel), raten.firstIndex(of: aktuell?.fps ?? -1) ?? -1, an: !liste.isEmpty, rateWahl)
        } else {
            rateTeil = EAuswahl(raten.map(rateTitel), raten.firstIndex(of: aktuell?.fps ?? -1) ?? -1, breite: 170, an: !liste.isEmpty, rateWahl)
        }
        let pf = EAuswahl(formate.map(\.format), formate.firstIndex { $0.schluessel == aktuell?.schluessel } ?? -1, breite: 170, an: formate.count > 1) { [unowned self] i in
            d.formatGewaehlt(formate[i].schluessel); self.fertig(0)
        }
        let konsole = Konsole.gewaehlt
        let pk = EAuswahl(Konsole.alle, Konsole.alle.firstIndex(of: konsole) ?? 0, breite: 110) { [unowned self] i in Konsole.gewaehlt = Konsole.alle[i]; self.spaeterNeu() }

        var teile: [NSView] = []
        if !istKarte { teile.append(notiz("No capture card found", fehler: true)) }
        if let w = kt.warnung { teile.append(notiz(w, fehler: true)) }
        // Erkannt (29.11.): was Bypass an Karte, Eingang, Modus und Farbe sieht – „Auto“ ist der Normalfall, Wahl von Hand darunter
        let fe = d.farbErkannt
        if let e = d.erkannt {
            // 30.11. (Nutzer): kompakt – Karte als Wert, darunter alles in einer Zeile („4K · 30 Hz · P010 · Limited · HDR PQ“)
            var teileZ: [String] = []
            if e.modus.isEmpty { teileZ.append("Negotiating …") }
            else { teileZ.append(Self.kurzModus(e.modus).replacingOccurrences(of: " (4:2:0)", with: "").replacingOccurrences(of: " (10-bit)", with: "")) }
            let farbKurz = fe.map { Self.kurzFarbe($0.text) } ?? (e.farbe.isEmpty ? "" : Self.kurzFarbe(e.farbe))
            if !farbKurz.isEmpty { teileZ.append(farbKurz) }
            if fe?.hdr == true { teileZ.append("HDR " + (fe?.kurve ?? "PQ")) }
            else if e.hdrMoeglich && d.hdr10 { teileZ.append("HDR waiting") }
            else { teileZ.append("SDR") }
            var unter = teileZ.joined(separator: " · ")
            // Eingang nur, wenn die Karte ihn meldet und er vom laufenden Modus abweicht
            let ein = e.eingang
            if !ein.isEmpty && !ein.hasPrefix("Unknown") {
                let einKurz = Self.kurzeQuelle(ein)
                if ein.hasPrefix("No signal") || !e.modus.hasPrefix(ein) { unter = "Input " + einKurz + " · " + unter }
            }
            let kartenZeile = wertZeile("Card", Self.kurzKarte(e.karte) + (e.erprobt ? "" : " · untested"), unter, B)
            var tipp = e.karte + "\n" + (e.automatisch ? "Picked automatically · " : "Your choice · ") + e.warum
            if e.geliefertHz > 0 { tipp += String(format: " · card delivers %.0f fps", e.geliefertHz) }
            if !e.zehnBit.isEmpty { tipp += "\n10-bit modes: " + e.zehnBit }
            kartenZeile.toolTip = tipp
            teile.append(modul("Detected", W, [kartenZeile]))
        } else if istKarte {
            let weg = d.fernspiel != nil || d.xboxspiel != nil ? "Remote Play" : (d.direkt && d.direktZustand == nil ? "Direct" : "macOS · 8-bit")
            let name = d.geraete.first { $0.id == d.geraetID }?.name ?? "Capture card"
            let kartenZeile = wertZeile("Card", Self.kurzKarte(name), nil, B)
            kartenZeile.toolTip = name
            let farbZeile = wertZeile("Color", fe.map { Self.kurzFarbe($0.text) } ?? (d.erkannterBereich == "voll" ? "Full" : "Limited"), nil, B)
            farbZeile.toolTip = fe?.text
            teile.append(modul("Detected", W, [
                kartenZeile,
                wertZeile("Path", weg, nil, B),
                wertZeile("Running", Self.kurzeQuelle(d.quelle).components(separatedBy: " · ").filter { $0.contains("Hz") || $0.contains("×") || ["4K", "1440p", "1080p", "720p"].contains($0) }.joined(separator: " · ").nichtLeer ?? "—", nil, B),
                farbZeile,
            ]))
        }
        if let r = empfohlen(liste) { teile.append(r) }
        pg.toolTip = kt.info
        pf.toolTip = formate.count > 1 ? "YUY2 has sharper colors" : nil
        teile.append(modul("Card", W, [
            zeile("Device", nil, pg, B),
            zeile("Test card", testText, kTest, B, aus: !istKarte),
            zeile("Restart card", neuText, kNeu, B, aus: !istKarte && !neuLaeuft),
            zeile("Resolution", nil, pa, B, aus: liste.isEmpty),
            zeile("Frame rate", nil, rateTeil, B, aus: liste.isEmpty),
            zeile("Format", nil, pf, B, aus: formate.count <= 1),
        ]))
        // (29.11.: Liste „Test result (fps per resolution)“ mit ✓/✗ je Hz und 10-Bit-Teil auf Wunsch entfernt)

        let direktDa = d.direktMoeglich, versuch = d.direktVersuch, dz = d.direktZustand
        let sDir = ESchalter(d.direkt, an: metal && direktDa) { [unowned self] v in self.daten.direkt = v; self.fertig() }
        // 30.11.: HDR nur, wenn die Karte 10 Bit kann (eingeschaltet bleibt es abschaltbar)
        let zehnModi = alle.filter(Self.istZehnBit)
        let hdrKann = (d.erkannt?.hdrMoeglich ?? false) || !zehnModi.isEmpty
        let hdrFrei = metal && direktDa && (hdrKann || d.hdr10)
        let s10 = ESchalter(d.hdr10, an: hdrFrei) { [unowned self] v in self.daten.hdr10 = v; self.fertig() }
        let weissWerte: [Float] = [203, 140, 100]
        let pw = ESegment(["Natural", "Bright", "Brighter"], weissWerte.firstIndex(of: d.hdrWeiss) ?? 0, an: metal && d.hdr10) { [unowned self] i in self.daten.hdrWeiss = weissWerte[i]; self.fertig(0) }
        let direktText: String? = dz ?? (!direktDa ? "Not supported by this card" : versuch ? "Experimental" : nil)
        let hdrText: String? = d.hdr10 && dz != nil ? "Off until Direct runs" : !direktDa ? "Needs Direct" : !hdrKann ? "Card has no 10-bit" : nil
        sDir.toolTip = "Fastest path, bypassing macOS: all formats, 10-bit, 4K120"
        s10.toolTip = "When your console sends HDR (P010 = true 10-bit)" + (kt.hdr.map { " · card " + $0 } ?? "")
        var wegZeilen: [NSView] = [zeile("Direct", direktText, sDir, B, aus: !metal || !direktDa)]
        // Direct gesperrt (zuletzt gescheitert / Wartezeit): sagen warum, sofort neu versuchen (Idee 2, 29.11.)
        if dz != nil && d.direktKannNeu {
            let nochmal = EKnopf("Retry", .haupt, symbol: "arrow.clockwise") { [unowned self] in self.daten.direktNeuVersuchen(); self.spaeterNeu(0.4) }
            nochmal.dauert = true
            wegZeilen.append(zeile("Direct blocked", nil, nochmal, B))
        }
        teile.append(modul("Path and HDR", W, wegZeilen + [
            zeile("HDR", hdrText, s10, B, aus: !hdrFrei),
            zeile("HDR brightness", nil, pw, B, aus: !metal || !d.hdr10),
        ]))
        teile.append(modul("Console", W, [zeile("Console", nil, pk, B)]))
        // Tipp zur Konsole (HDCP, Hz) nur, solange kein Bild kommt
        if istKarte && d.live.wartet { teile.append(notiz(Konsole.hinweis(konsole), fehler: true)) }
        return teile
    }

    /// 10-Bit-Modus (P010 …)
    static func istZehnBit(_ m: OverlayModus) -> Bool { m.format.contains("P010") || m.format.contains("10-bit") || m.format.contains("P210") }
    private static func pixel(_ a: String) -> Int { let t = a.split(separator: "×"); return t.count == 2 ? (Int(t[0]) ?? 0) * (Int(t[1]) ?? 0) : 0 }

    /// „Recommended“ (30.11.): Vorschläge aus den Modi, die DIESE Karte wirklich liefert – Ein-Klick-Übernahme
    private func empfohlen(_ liste: [OverlayModus]) -> NSView? {
        let d = daten
        let std = ["1280×720", "1920×1080", "2560×1440", "3840×2160"]
        let sdr = liste.filter { std.contains($0.aufloesung) && !Self.istZehnBit($0) }
        let zehn = liste.filter { std.contains($0.aufloesung) && Self.istZehnBit($0) }
        let hdrGeht = metal && d.direktMoeglich && !zehn.isEmpty
        func name(_ a: String) -> String { a == "3840×2160" ? "4K" : (["1280×720": "720p", "1920×1080": "1080p", "2560×1440": "1440p"][a] ?? a) }
        func bevorzugt(_ k: [OverlayModus]) -> OverlayModus? {
            let akt = liste.first { $0.schluessel == d.modusSchluessel }
            return k.first { $0.format == akt?.format } ?? k.first { $0.format.hasPrefix("NV12") } ?? k.first
        }
        struct Vorschlag { let titel: String; let modus: OverlayModus; let hdr: Bool; let metalfx: Bool }
        var v: [Vorschlag] = []
        // Performance: höchste Rate bis 120 Hz, dabei die kleinste Auflösung ab 1080p (geringste Latenz), Frame Gen aus
        if let hz = sdr.map(\.fps).filter({ $0 <= 120 }).max() {
            let k = sdr.filter { $0.fps == hz }.sorted { Self.pixel($0.aufloesung) < Self.pixel($1.aufloesung) }
            if let m = bevorzugt(k.filter { Self.pixel($0.aufloesung) >= 1920 * 1080 }) ?? bevorzugt(k) { v.append(.init(titel: "Performance", modus: m, hdr: false, metalfx: false)) }
        }
        // Best picture: größte Auflösung (HDR, falls die Karte dort 10 Bit kann), höchste Rate dort; MetalFX dazu
        let bestQuelle = hdrGeht ? zehn : sdr
        if let px = bestQuelle.map({ Self.pixel($0.aufloesung) }).max() {
            let k = bestQuelle.filter { Self.pixel($0.aufloesung) == px }
            if let hz = k.map(\.fps).filter({ hdrGeht || $0 <= 60 }).max(), let m = bevorzugt(k.filter { $0.fps == hz }) {
                v.append(.init(titel: "Best picture", modus: m, hdr: hdrGeht, metalfx: metal))
                // HDR mit 60: wenn die größte 10-Bit-Auflösung unter 60 bleibt, die größte 10-Bit-Auflösung mit 60 Hz
                if hdrGeht && hz < 60 {
                    let k60 = zehn.filter { $0.fps >= 60 && $0.fps <= 120 }
                    if let px60 = k60.map({ Self.pixel($0.aufloesung) }).max() {
                        let kk = k60.filter { Self.pixel($0.aufloesung) == px60 }
                        if let hz60 = kk.map(\.fps).min(), let m60 = bevorzugt(kk.filter { $0.fps == hz60 }) {
                            v.append(.init(titel: "HDR at 60", modus: m60, hdr: true, metalfx: false))
                        }
                    }
                }
            }
        }
        guard !v.isEmpty else { return nil }
        let B = W - 40
        let zeilen: [NSView] = v.map { x in
            let teile = [name(x.modus.aufloesung) + " · \(x.modus.fps) Hz"] + (x.hdr ? ["HDR"] : []) + (x.metalfx ? ["MetalFX"] : [])
            let aktiv = d.modusSchluessel == x.modus.schluessel && d.hdr10 == x.hdr && (d.hochskalierung != "normal") == x.metalfx
                && (x.titel != "Performance" || !d.zwischenbilder)
            let k = EKnopf(aktiv ? "Active" : "Apply", .neben) { [unowned self] in
                let d = self.daten
                d.setzeModus(x.modus.schluessel)
                if x.hdr && !d.direkt { d.direkt = true }
                if d.hdr10 != x.hdr { d.hdr10 = x.hdr }
                d.hochskalierung = x.metalfx ? (d.hochskalierung == "normal" ? "metalfx" : d.hochskalierung) : "normal"
                if x.titel == "Performance" && d.zwischenbilder { d.zwischenbilder = false }
                d.hinweis(x.titel + ": " + teile.joined(separator: " · "))
                self.fertig(0)
            }
            k.an = !aktiv
            return wertZeile(x.titel, teile.joined(separator: " · "), nil, B, steuer: k)
        }
        return modul("Recommended", W, zeilen)
    }

    /// „4K30 · 1440p60 · 1080p120“ → ein Satz zum HDR-Tausch, wenn 4K in 10 Bit nur langsamer geht als kleinere Auflösungen
    static func hdrTausch(_ zehnBit: String) -> String? {
        // Einträge wie „4K30“, „1440p60“, „1080p120“: Name + Bildrate
        let t = zehnBit.components(separatedBy: " · ").map { $0.trimmingCharacters(in: .whitespaces) }
        func teile(_ s: String) -> (name: String, hz: Int) {
            if s.hasPrefix("4K") { return ("4K", Int(s.dropFirst(2)) ?? 0) }
            let p = s.split(separator: "p", maxSplits: 1)
            return (p.count == 2 ? p[0] + "p" : s, p.count == 2 ? Int(p[1]) ?? 0 : 0)
        }
        guard let k4 = t.map(teile).first(where: { $0.name == "4K" }), k4.hz > 0, k4.hz < 60,
              let besser = t.map(teile).first(where: { $0.name != "4K" && $0.hz >= 60 }) else { return nil }
        return "HDR 4K: \(k4.hz) fps only · \(besser.name) for \(min(besser.hz, 60))"
    }
    /// Kopfzeile der Seite Quelle (29.11., wenig Text): „4K60 · Direct · HDR“ statt der ganzen Quellen-Zeile
    static func kopfQuelle(_ q: String) -> String {
        let t = kurzeQuelle(q).components(separatedBy: " · ").map { $0.trimmingCharacters(in: .whitespaces) }
        let aufl = t.first { ["4K", "1440p", "1080p", "720p"].contains($0) || $0.contains("×") }
        let hz = t.first { $0.hasSuffix(" Hz") }.map { String($0.dropLast(3)) }
        let weg = t.first { ["Direct", "macOS", "Remote Play"].contains($0) }
        var teile: [String] = []
        if let aufl { teile.append(aufl + (hz.map { (aufl.hasSuffix("p") || aufl == "4K" ? "" : " · ") + $0 + (aufl.hasSuffix("p") || aufl == "4K" ? "" : " Hz") } ?? "")) }
        if let weg { teile.append(weg) }
        if t.contains("HDR") { teile.append("HDR") }
        return teile.isEmpty ? (t.first ?? "") : teile.joined(separator: " · ")
    }
    /// „Live Gamer Ultra 2.1 (07ca:2553) · UVC 1.10 · USB 10 Gbit/s“ → „Live Gamer Ultra 2.1“ (Rest im Tooltip)
    static func kurzKarte(_ k: String) -> String {
        var n = k.components(separatedBy: " · ").first ?? k
        if let r = n.range(of: " (") { n = String(n[..<r.lowerBound]) }
        if n.hasPrefix("AVerMedia ") && n.count > 22 { n = String(n.dropFirst(10)) }
        return n.trimmingCharacters(in: .whitespaces)
    }
    /// „3840×2160 @ 60 Hz · NV12“ → „4K · 60 Hz · NV12“
    static func kurzModus(_ m: String) -> String { kurzeQuelle(m).replacingOccurrences(of: " @ ", with: " · ") }
    /// „Limited · BT.709 · SDR · 8-bit (measured)“ → „Limited · 8-bit“ (HDR steht in der eigenen Zeile)
    static func kurzFarbe(_ f: String) -> String {
        var s = f
        if let r = s.range(of: " (") { s = String(s[..<r.lowerBound]) }
        let t = s.components(separatedBy: " · ").filter { !$0.hasPrefix("BT.") && $0 != "SDR" && !$0.hasPrefix("HDR") }
        return t.isEmpty ? s : t.map { (x: String) -> String in let y = x.replacingOccurrences(of: " range", with: ""); return y.prefix(1).uppercased() + y.dropFirst() }.joined(separator: " · ")
    }
    static func kurzeQuelle(_ q: String) -> String {
        q.replacingOccurrences(of: "3840×2160", with: "4K").replacingOccurrences(of: "2560×1440", with: "1440p").replacingOccurrences(of: "1920×1080", with: "1080p")
    }

    // MARK: Remote Play (W13)

    private func seiteFern(_ f: FernSeite) -> [NSView] {
        let lw = W, rw = W
        let L = lw - 40, R = rw - 40
        let tun: (FernSeite.Aktion) -> Void = { [unowned self] a in f.aktion(a); self.fertig(0.3) }
        let wo = f.verbunden ? (f.ps && f.weg == 2 ? "connected over the internet" : "connected") : (f.verbindet ? "connecting …" : "not connected")
        setzeKopf("Connection", "")
        _ = wo

        // Konsole
        let kopfZeile = PunktAnsicht(NSRect(x: 0, y: 0, width: L, height: 48)) { r in
            Zeichnen.text(f.konsoleName, E.name(), Raster.text, x: 0, mitteY: 15)
            Zeichnen.text(f.konsoleZeile, E.hinweis(), E.neben, x: 0, mitteY: 33)
            let t = f.verbunden ? "connected" : (f.verbindet ? "connecting" : "disconnected")
            let tw = Raster.beschriftBreite(t)
            let p = NSRect(x: r.maxX - tw - 30, y: r.midY - 12, width: tw + 30, height: 24)
            E.rahmen(p, E.feldRand)
            E.quadrat(NSPoint(x: p.minX + 12, y: p.midY), f.verbunden || f.verbindet ? Raster.text : E.blass)
            Raster.beschrift(t, x: p.minX + 22, mitteY: p.midY, farbe: Raster.text)
        }
        var k: [NSView] = [kopfZeile]
        if let c = f.code {
            let code = PunktAnsicht(NSRect(x: 0, y: 0, width: 130, height: 30)) { r in Zeichnen.text(c.code, E.zahl(20), Raster.text, x: r.maxX, mitteY: r.midY, ausrichtung: 1, kern: 2) }
            k.append(zeile("Code", "At " + c.seite.replacingOccurrences(of: "https://", with: ""), code, L))
            let r = Flipped(frame: NSRect(x: 0, y: 0, width: 220, height: 30))
            let a = EKnopf("Open page", .haupt) { tun(.seiteOeffnen) }
            let b = EKnopf("Cancel", .neben) { tun(.codeAbbrechen) }
            b.frame.origin.x = a.frame.width + 8; r.frame.size.width = a.frame.width + 8 + b.frame.width
            r.addSubview(a); r.addSubview(b)
            k.append(zeile("Sign in", nil, r, L))
        } else {
            let konto = EKnopf(f.angemeldet ? "Sign out" : (f.ps ? "Sign in to PSN" : "Sign in to Xbox"), f.angemeldet ? .neben : .haupt) { tun(f.angemeldet ? .abmelden : .anmelden) }
            k.append(zeile(f.ps ? "PSN account" : "Microsoft account", nil, konto, L))
        }
        let pk = EAuswahl(f.konsolen, f.konsoleIndex ?? -1, breite: 240, an: !f.konsolen.isEmpty) { i in tun(.konsole(i)) }
        pk.platzhalter = f.ps ? "Searching home network …" : "No Xbox"
        pk.toolTip = f.ps ? "PS5: Settings → System → Remote Play on · PS4: Settings → Remote Play Connection Settings" : "Xbox: Settings → Devices & connections → Remote features on, power mode “Sleep”"
        k.append(zeile("Console", f.konsolen.isEmpty ? (f.ps ? "Turn on Remote Play" : (f.angemeldet ? "No Xbox found" : "Sign in first")) : nil, pk, L))
        if f.ps && !f.gekoppelt {
            let kp = EKnopf("Pair…", .haupt) { tun(.koppeln) }
            kp.an = f.koppelnMoeglich
            kp.toolTip = "On the \(f.konsolenTyp): Remote Play → Link Device, then enter the PIN"
            k.append(zeile("Pair", f.koppelnMoeglich ? "Remote Play → Link Device" : (f.angemeldet ? "Turn on the \(f.konsolenTyp)" : "Sign in to PSN first"), kp, L, aus: !f.koppelnMoeglich))
        }
        let laeuft = f.verbunden || f.verbindet
        let vb = EKnopf(laeuft ? "Disconnect" : "Connect", laeuft ? .neben : .haupt) { tun(laeuft ? .trennen : .verbinden) }
        vb.an = f.gekoppelt
        vb.dauert = !laeuft; vb.laeuft = f.verbindet
        k.append(zeile("Session", nil, vb, L, aus: !f.gekoppelt))
        if f.ps {
            let wg = ESegment(["Auto", "Home", "Internet"], f.weg) { i in tun(.weg(i)) }
            wg.toolTip = "Auto: direct at home, otherwise via PSN"
            k.append(zeile("Route", nil, wg, L))
        }
        let links1 = modul("Console", lw, k)

        // Qualität
        var q: [NSView] = []
        if f.ps {
            q.append(zeile("Resolution", nil, ESegment(["720p", "1080p"], f.aufloesung) { i in tun(.aufloesung(i)) }, L))
            let bw = [15, 30, 50]
            q.append(zeile("Bitrate", "Mbit/s", ESegment(["15", "30", "50"], bw.firstIndex(of: f.bitrate) ?? 1) { i in tun(.bitrate(bw[i])) }, L))
            if f.konsolenTyp == "PS4" {
                let fest = PunktAnsicht(NSRect(x: 0, y: 0, width: 80, height: 20)) { r in Zeichnen.text("SDR", E.zahl(12), Raster.text, x: r.maxX, mitteY: r.midY, ausrichtung: 1) }
                q.append(zeile("HDR", nil, fest, L))
            } else {
                q.append(zeile("HDR", nil, ESchalter(f.hdr) { v in tun(.hdr(v)) }, L))
            }
            q.append(zeile("Vibration", nil, ESegment(PSFernspiel.haptikStufen, f.haptik) { i in tun(.haptik(i)) }, L))
            q.append(zeile("Adaptive triggers", "DualSense only", ESchalter(f.adaptiveTrigger) { v in tun(.trigger(v)) }, L))
        } else {
            let fest = { (t: String) in PunktAnsicht(NSRect(x: 0, y: 0, width: 140, height: 20)) { r in Zeichnen.text(t, E.zahl(12), Raster.text, x: r.maxX, mitteY: r.midY, ausrichtung: 1) } }
            q.append(zeile("Resolution", nil, ESegment(["720p", "1080p"], f.aufloesung) { i in tun(.aufloesung(i)) }, L))
            let xb = XboxFernspiel.bitrateStufen
            q.append(zeile("Bitrate limit", "Mbit/s", ESegment(xb.map { $0 == 0 ? "Auto" : "\($0)" }, xb.firstIndex(of: f.bitrate) ?? 0) { i in tun(.bitrate(xb[i])) }, L))
            q.append(zeile("HDR", nil, fest("SDR"), L))
            q.append(zeile("Trigger rumble", nil, ESchalter(f.triggerVibration) { v in tun(.triggerVibration(v)) }, L))
            q.append(zeile("Second controller", "Plays as player 2", ESchalter(f.zweiterController) { v in tun(.zweiterController(v)) }, L))
        }
        let mk = ESchalter(daten.mikrofon, an: f.verbunden) { [unowned self] v in self.daten.mikrofon = v; self.fertig(0.4) }
        q.append(zeile("Microphone", nil, mk, L, aus: !f.verbunden))
        let links2 = modul("Quality", lw, q)

        // Leitung jetzt (1.12.): zwei Kachelreihen – Strom (Mbit/s, fps, Auflösung) und Verbindung (Ping, Verlust, Jitter),
        // darunter Dekodieren · Codec · Netz · Gesamt-Schätzung; Warnwerte gelb
        let leitung = PunktAnsicht(NSRect(x: 0, y: 0, width: R, height: 162)) { [unowned self] r in
            let l = self.daten.live
            let rp = l.rp ?? FernWerte()
            let fps = l.wartet ? 0 : (rp.bildFPS > 0 ? rp.bildFPS : l.kartenFPS)
            let mbit = rp.mbit > 0 ? rp.mbit : f.gemessenMbit
            let reihen: [[(String, String, String, Bool)]] = [
                [(mbit > 0 ? komma(mbit) : "–", "", "Mbit/s", false), (fps > 0 ? "\(fps)" : "–", "", "fps", false),
                 (rp.aufloesung.isEmpty ? (f.aufloesung == 1 ? "1080" : "720") : rp.aufloesung.replacingOccurrences(of: "p", with: ""), "p", "Resolution", false)],
                [(rp.pingMs.map { FernWerte.ms($0) } ?? "–", rp.pingMs == nil ? "" : " ms", "Ping", (rp.pingMs ?? 0) > 40),
                 (rp.verlust.map { FernWerte.prozent($0) } ?? "–", rp.verlust == nil ? "" : " %", "Loss", (rp.verlust ?? 0) > 2),
                 (rp.jitterMs.map { FernWerte.ms($0) } ?? "–", rp.jitterMs == nil ? "" : " ms", "Jitter", (rp.jitterMs ?? 0) > 20)],
            ]
            let kw = (r.width - 16) / 3
            for (zeile, kacheln) in reihen.enumerated() {
                let y = CGFloat(zeile) * 60
                for (i, kc) in kacheln.enumerated() {
                    let x = CGFloat(i) * (kw + 8)
                    E.rahmen(NSRect(x: x, y: y, width: kw, height: 52), NSColor.white.withAlphaComponent(0.14))
                    let w = Zeichnen.text(kc.0, Raster.schrift(20, .light), kc.3 ? E.gelb : Raster.text, x: x + 10, mitteY: y + 20)
                    if !kc.1.isEmpty { Zeichnen.text(kc.1, Raster.schrift(11), E.neben, x: x + 10 + w, mitteY: y + 22) }
                    Raster.beschrift(kc.2, x: x + 10, mitteY: y + 40, groesse: 9)
                }
            }
            var unter: [String] = []
            if let d = rp.dekodierMs { unter.append("Decode \(FernWerte.ms(d)) ms") }
            if !rp.codec.isEmpty { unter.append(rp.codec + (l.hdr ? " HDR" : "")) }
            if !rp.netzArt.isEmpty { unter.append(rp.netzArt) }
            if !l.wartet, let g = rp.gesamt(anzeigeMs: l.latenzMs) { unter.append("≈\(Int(g.rounded())) ms total") }
            Zeichnen.text(unter.isEmpty ? "–" : unter.joined(separator: "  ·  "), E.zahl(12), Raster.text, x: 0, mitteY: 130)
            E.quadrat(NSPoint(x: 3, y: 154), f.statusSchlecht ? E.rot : (rp.ton == .err ? E.rot : (rp.ton == .mittel ? E.gelb : (f.verbunden ? Raster.text : E.blass))))
            let ab = NSMutableParagraphStyle(); ab.lineBreakMode = .byTruncatingTail
            (f.status as NSString).draw(in: NSRect(x: 12, y: 146, width: r.width - 12, height: 16), withAttributes: [.font: E.hinweis(), .foregroundColor: E.neben, .paragraphStyle: ab])
        }
        liveAnsichten.append(leitung)
        let rechts1 = modul("Connection now", rw, linien: false, [leitung])

        // Aktionen
        var a: [NSView] = []
        let neu = EKnopf("Reconnect", .neben, symbol: "arrow.clockwise", hoehe: 34, breite: R) { [unowned self] in self.daten.neuVerbinden(); self.fertig(0.3) }
        neu.dauert = true
        neu.an = f.gekoppelt
        a.append(neu)
        if f.ps {
            if f.verbunden { a.append(EKnopf("Put console to sleep", .neben, symbol: "moon", hoehe: 34, breite: R) { tun(.schlafen) }) }
            else {
                let w = EKnopf("Wake console", .neben, symbol: "power", hoehe: 34, breite: R) { tun(.wecken) }
                w.an = f.gekoppelt; a.append(w)
            }
            if f.gekoppelt { a.append(EKnopf("Remove pairing", .gefahr, hoehe: 30, breite: R) { tun(.entkoppeln) }) }
        } else {
            if f.verbunden || f.konsoleZeile.hasPrefix("on") {
                let aus = EKnopf("Turn off console", .neben, symbol: "power", hoehe: 34, breite: R) { tun(.ausschalten) }
                aus.an = f.gekoppelt; a.append(aus)
            } else {
                let w = EKnopf("Wake console", .neben, symbol: "power", hoehe: 34, breite: R) { tun(.wecken) }
                w.an = f.gekoppelt; a.append(w)
            }
            a.append(EKnopf("Reload list", .neben, symbol: "arrow.clockwise", hoehe: 34, breite: R) { tun(.listeNeu) })
        }
        a.append(EKnopf("Back to capture card", .neben, symbol: "cable.connector", hoehe: 34, breite: R) { [unowned self] in self.daten.setzeGeraet("karte"); self.fertig(0.5) })
        let rechts2 = modul("Actions", rw, linien: false, abstand: 8, a)

        let links = Flipped(frame: NSRect(x: 0, y: 0, width: lw, height: links1.frame.height + links2.frame.height))
        links2.frame.origin.y = links1.frame.height
        links.addSubview(links1); links.addSubview(links2)
        let rechts = Flipped(frame: NSRect(x: 0, y: 0, width: rw, height: rechts1.frame.height + rechts2.frame.height))
        rechts2.frame.origin.y = rechts1.frame.height
        rechts.addSubview(rechts1); rechts.addSubview(rechts2)
        return [spalten([links, rechts])]
    }

    // MARK: Bild (W3)

    private func seiteBild() -> [NSView] {
        let d = daten
        let m = metal
        setzeKopf("Picture", "")
        let ba = d.bildAnpassung
        // Bildstil
        let farben: [[UInt32]] = [[0x5B3A6B, 0xD46A4C, 0xF3B56A], [0x5A2A8A, 0xF2503A, 0xFFB43A], [0x8A6A9B, 0xEE9A80, 0xFAD5A0], [0x2A1C36, 0x7A3A30, 0xA4703C]]
        let kw = (W - 40 - 30) / 4
        let stile = Flipped(frame: NSRect(x: 0, y: 0, width: W - 40, height: 80))
        let gewaehlt = Bildstil.index(ba)
        for (n, name) in Bildstil.kurz.enumerated() {
            let kc = EStilKachel(farben[n].map { Stil.farbe($0) }, name, breite: kw)
            kc.frame.origin.x = CGFloat(n) * (kw + 10)
            kc.gewaehlt = n == gewaehlt; kc.an = m
            kc.klick = { [unowned self] in self.daten.bildAnpassung = Bildstil.werte[n]; self.fertig(0) }
            stile.addSubview(kc)
        }
        let stilModul = modul("Picture style" + (gewaehlt == nil ? " · custom" : ""), W, linien: false, [stile])

        // Feinheiten (links)
        let H = halb - 40
        func bildRegler(_ titel: String, _ i: Int, _ von: Float, _ bis: Float, _ txt: @escaping (Float) -> String) -> NSView {
            reglerZeile(titel, txt(ba[i]), H, aus: !m) { w in
                ERegler(ba[i], von, bis, neutral: i == 0 ? 0 : 1, mitte: true, breite: H, an: m) { [unowned self] v, fertig in
                    var b = self.daten.bildAnpassung; b[i] = v; self.daten.bildAnpassung = b
                    w.text = txt(v)
                    if fertig { self.fertig(0.05) }
                }
            }
        }
        let prozent: (Float) -> String = { E.plus($0 - 1) }
        let scharf = reglerZeile("Sharpness", "\(Int((d.farbe.schaerfe * 100).rounded()))", H, aus: !m) { w in
            ERegler(d.farbe.schaerfe, 0, 1, neutral: 0, breite: H, an: m) { [unowned self] v, fertig in
                var f = self.daten.farbe; f.schaerfe = v; self.daten.farbe = f
                w.text = "\(Int((v * 100).rounded()))"
                if fertig { self.fertig(0.05) }
            }
        }
        let fein = modul("Fine-tuning", halb, linien: false, abstand: 12, [
            bildRegler("Brightness", 0, -0.5, 0.5, E.plus),
            bildRegler("Contrast", 1, 0.5, 1.5, prozent),
            bildRegler("Saturation", 2, 0, 2, prozent),
            bildRegler("Gamma", 3, 0.5, 2) { String(format: "%.2f", $0) },
            scharf,
        ])

        // Größe und Weg (rechts)
        let sWerte = ["aspect", "fill", "resize"]
        let sg = ESegment(["Fit", "Fill", "Stretch"], sWerte.firstIndex(of: d.skalierung) ?? 0, breite: H) { [unowned self] i in self.daten.skalierung = sWerte[i]; self.fertig() }
        let hWerte = ["normal", "metalfx", "metalfxScharf"]
        let ph = EAuswahl(["Off", "MetalFX", "MetalFX + Sharpen"], hWerte.firstIndex(of: d.hochskalierung) ?? 0, breite: 130, an: m) { [unowned self] i in self.daten.hochskalierung = hWerte[i]; self.fertig(0) }
        // Zielauflösung (nur mit MetalFX): nur Größen strikt über der Quelle – Karte auf 4K → 5K, 6K, 8K
        var zielZeile: NSView?
        if m && d.hochskalierung != "normal" {
            let qh = d.quellHoehe
            let ziele = HochZiel.angeboten(quellHoehe: qh)
            let zWerte = ["auto"] + ziele.map(\.schluessel)
            let wirksam = HochZiel.wirksam(d.hochZiel, quellHoehe: qh)
            let pz = EAuswahl(["Auto"] + ziele.map(\.titel), wirksam.flatMap { w in zWerte.firstIndex(of: w.schluessel) } ?? 0,
                              unter: ["Window size"] + ziele.map { "\($0.breite)×\($0.hoehe)" },
                              breite: 130, an: true) { [unowned self] i in self.daten.hochZiel = zWerte[i]; self.fertig(0) }
            let quelleText = qh > 0 ? (HochZiel.alle.first { $0.hoehe == qh }?.titel ?? "\(qh)p") : nil
            let hinweis: String?
            if ziele.isEmpty { hinweis = "Auto only" }
            else if wirksam?.schluessel == "8k" || wirksam?.schluessel == "6k" { hinweis = "Uses lots of memory" }
            else if wirksam == nil, d.hochZiel != "auto", HochZiel.eintrag(d.hochZiel) != nil { hinweis = "Using Auto" }
            else { hinweis = nil }
            pz.toolTip = quelleText.map { "Only sizes above the source (\($0))" } ?? "The size MetalFX upscales to"
            pz.setAccessibilityLabel("Target resolution")
            zielZeile = zeile("Target", hinweis, pz, H)
        }
        let sd = ESchalter(d.debanding, an: m) { [unowned self] v in self.daten.debanding = v; self.fertig() }
        let dWerte = ["system", "metal-frei", "metal-vrr", "metal-auto"]
        let pd = EAuswahl(["macOS", "Metal Direct", "Metal VRR", "Automatic"], dWerte.firstIndex(of: d.darstellung) ?? 1,
                          unter: ["Most compatible", "Fastest", "ProMotion", "VRR or Direct"], breite: 130, an: d.metalDa) { [unowned self] i in
            self.daten.darstellung = dWerte[i]; self.fertig(0)
        }
        let groesse = modul("Size and path", halb, [
            zeileUnten("Picture size", nil, sg, H),
            zeile("Upscaling", nil, ph, H, aus: !m),
        ] + (zielZeile.map { [$0] } ?? []) + [
            zeile("Smooth gradients", nil, sd, H, aus: !m),
            zeile("Rendering", nil, pd, H, aus: !d.metalDa),
        ])

        // Farbwiedergabe
        let B = W - 40
        let fWerte = ["srgb", "p3", "adobe"]
        let pfr = EAuswahl(["sRGB / Rec.709", "Display P3", "Adobe RGB"], fWerte.firstIndex(of: d.farbraum) ?? 0,
                           unter: ["Accurate", "More vivid", "Most vivid"], breite: 170, an: m && !d.hdr10) { [unowned self] i in
            self.daten.farbraum = fWerte[i]; self.fertig(0)
        }
        let kWerte = ["2.2", "2.4", "709"]
        let pk = EAuswahl(["Gamma 2.2", "Gamma 2.4", "Rec.709 (legacy)"], kWerte.firstIndex(of: d.bildkurve) ?? 0, breite: 170, an: m && !d.hdr10) { [unowned self] i in self.daten.bildkurve = kWerte[i]; self.fertig(0) }
        let bWerte = ["auto", "begrenzt", "voll"]
        let pb = EAuswahl(["Automatic · \(d.erkannterBereich == "voll" ? "full" : "limited")", "Limited (16–235)", "Full (0–255)"], bWerte.firstIndex(of: d.farbbereich) ?? 0, breite: 210, an: m) { [unowned self] i in
            self.daten.farbbereich = bWerte[i]; self.fertig(0)
        }
        let wiedergabe = modul("Color rendering", W, [
            zeile("Color space", d.hdr10 ? "BT.2020 in HDR" : nil, pfr, B, aus: !m || d.hdr10),
            zeile("Tone curve", nil, pk, B, aus: !m || d.hdr10),
            zeile("Color range", nil, pb, B, aus: !m),
        ])
        var t: [NSView] = []
        if kompaktMoeglich {
            // Live-Ansicht: Vorher/Nachher gleich oben (die Teilung läuft durch die Mitte des Spielbilds)
            let vg = ESchalter(d.vergleich, an: m) { [unowned self] v in if self.daten.vergleich != v { self.overlay.vergleichUmschalten() }; self.fertig() }
            vg.toolTip = "Original on the left, yours on the right · V · hold O for the original"
            t.append(modul(nil, W, [zeile("Before / after", nil, vg, W - 40, aus: !m)]))
        }
        t += [stilModul, spalten([fein, groesse], gleich: true), wiedergabe]
        if !m { t.append(notiz("Needs Metal rendering", fehler: true)) }
        return t
    }

    // MARK: Picture kompakt (Live-Ansicht, 29.11. spät)

    /// Zeile kompakt: Name links, Bedienteil rechts, 30 hoch
    private func kZeile(_ titel: String, _ steuer: NSView, _ breite: CGFloat, aus: Bool = false) -> NSView {
        let hoehe = max(30, steuer.frame.height + 10)
        let v = EZeile(frame: NSRect(x: 0, y: 0, width: breite, height: hoehe))
        let t = text(titel, E.name(), aus ? E.blass : Raster.text, breite: max(40, breite - steuer.frame.width - 8))
        v.titel = titel; v.steuer = steuer; v.texte = [t]
        v.schluessel = "K|" + titel + "|\(aus)|" + Self.steuerSchluessel(steuer)
        t.frame.origin = NSPoint(x: 0, y: ((hoehe - t.frame.height) / 2).rounded()); v.addSubview(t)
        steuer.frame.origin = NSPoint(x: breite - steuer.frame.width, y: ((hoehe - steuer.frame.height) / 2).rounded()); v.addSubview(steuer)
        return v
    }
    /// Zelle kompakt: kleiner grauer Name, Bedienteil darunter
    private func kZelle(_ titel: String, _ steuer: NSView, _ breite: CGFloat, aus: Bool = false) -> NSView {
        let v = EZeile(frame: .zero)
        let t = text(titel, E.hinweis(), aus ? E.blass : E.neben, breite: breite)
        v.titel = titel; v.steuer = steuer; v.texte = [t]
        v.schluessel = "Z|" + titel + "|\(aus)|" + Self.steuerSchluessel(steuer)
        t.frame.origin = .zero; v.addSubview(t)
        if steuer.frame.width > breite { steuer.frame.size.width = breite }
        steuer.frame.origin = NSPoint(x: 0, y: 16); v.addSubview(steuer)
        v.frame = NSRect(x: 0, y: 0, width: breite, height: 16 + steuer.frame.height)
        return v
    }
    /// Regler kompakt: Name und Wert in einer Zeile, Spur darunter (28 hoch)
    private func kRegler(_ titel: String, _ wert: String, _ breite: CGFloat, aus: Bool = false, _ baue: (GlasText) -> ERegler) -> NSView {
        let v = Flipped(frame: NSRect(x: 0, y: 0, width: breite, height: 28))
        let t = text(titel, E.name(), aus ? E.blass : Raster.text, breite: breite - 44)
        t.frame.origin = .zero; v.addSubview(t)
        let w = GlasText(wert, E.zahl(10.5), aus ? E.blass : Raster.text, ausrichtung: 1)
        w.frame = NSRect(x: breite - 44, y: 1, width: 44, height: 14); v.addSubview(w)
        let r = baue(w)
        r.frame = NSRect(x: 0, y: 16, width: breite, height: 12); v.addSubview(r)
        return v
    }
    /// zwei (oder mehr) Teile nebeneinander, gleich breit
    private func reihe(_ teile: [NSView], _ breite: CGFloat, luecke: CGFloat = 20) -> NSView {
        let v = Flipped(frame: NSRect(x: 0, y: 0, width: breite, height: 0))
        let n = CGFloat(max(1, teile.count)), sb = ((breite - (n - 1) * luecke) / n).rounded(.down)
        var h: CGFloat = 0
        for (i, t) in teile.enumerated() { t.frame.origin = NSPoint(x: CGFloat(i) * (sb + luecke), y: 0); v.addSubview(t); h = max(h, t.frame.height) }
        v.frame.size.height = h
        return v
    }
    private func kSchalter(_ wert: Bool, an: Bool, _ f: @escaping (Bool) -> Void) -> ESchalter {
        let s = ESchalter(wert, an: an, f); s.frame.size = NSSize(width: 62, height: 18); return s
    }
    private func kAuswahl(_ a: EAuswahl) -> EAuswahl { a.frame.size.height = 22; return a }

    /// Bild und Farbe auf einen Blick: alles ohne Rollen sichtbar, Seltenes unter „More“
    private func seitePictureKompakt() -> [NSView] {
        let d = daten
        let m = metal
        let f = d.farbe
        let wirkt = m && !f.aus
        let ba = d.bildAnpassung
        setzeKopf("Picture", "")
        let B = W - 2 * rand
        let hb = ((B - 20) / 2).rounded(.down)
        // Vergleich + Farbkorrektur
        let vg = kSchalter(d.vergleich, an: m) { [unowned self] v in if self.daten.vergleich != v { self.overlay.vergleichUmschalten() }; self.fertig() }
        vg.toolTip = "Original left, yours right · V · hold O"
        let an = kSchalter(!f.aus, an: m) { [unowned self] v in var x = self.daten.farbe; x.aus = !v; self.daten.farbe = x; self.fertig() }
        an.setAccessibilityLabel("Color correction")
        let oben = modul(nil, W, [reihe([kZeile("Compare", vg, hb, aus: !m), kZeile("Color correction", an, hb, aus: !m)], B)])
        // Stil
        let farben: [[UInt32]] = [[0x5B3A6B, 0xD46A4C, 0xF3B56A], [0x5A2A8A, 0xF2503A, 0xFFB43A], [0x8A6A9B, 0xEE9A80, 0xFAD5A0], [0x2A1C36, 0x7A3A30, 0xA4703C]]
        let kw = ((B - 30) / 4).rounded(.down)
        let stile = Flipped(frame: NSRect(x: 0, y: 0, width: B, height: 40))
        let gewaehlt = Bildstil.index(ba)
        for (n, name) in Bildstil.kurz.enumerated() {
            let kc = EStilKachel(farben[n].map { Stil.farbe($0) }, name, breite: kw)
            kc.frame.size.height = 40
            kc.frame.origin.x = CGFloat(n) * (kw + 10)
            kc.gewaehlt = n == gewaehlt; kc.an = m
            kc.klick = { [unowned self] in self.daten.bildAnpassung = Bildstil.werte[n]; self.fertig(0) }
            stile.addSubview(kc)
        }
        let stilModul = modul("Style" + (gewaehlt == nil ? " · custom" : ""), W, linien: false, [stile])
        // Regler
        func bildRegler(_ titel: String, _ i: Int, _ von: Float, _ bis: Float, _ txt: @escaping (Float) -> String) -> NSView {
            kRegler(titel, txt(ba[i]), hb, aus: !m) { w in
                let r = ERegler(ba[i], von, bis, neutral: i == 0 ? 0 : 1, mitte: true, breite: hb, an: m) { [unowned self] v, fertig in
                    var b = self.daten.bildAnpassung; b[i] = v; self.daten.bildAnpassung = b
                    w.text = txt(v)
                    if fertig { self.fertig(0.05) }
                }
                r.setAccessibilityLabel(titel); return r
            }
        }
        func farbRegler(_ titel: String, _ k: WritableKeyPath<Farbkorrektur, Float>, _ verlauf: [NSColor]) -> NSView {
            kRegler(titel, E.plus(f[keyPath: k]), hb, aus: !wirkt) { w in
                let r = ERegler(f[keyPath: k], -1, 1, neutral: 0, verlauf: verlauf, breite: hb, an: wirkt) { [unowned self] v, fertig in
                    var x = self.daten.farbe; x[keyPath: k] = v; self.daten.farbe = x
                    w.text = E.plus(v)
                    if fertig { self.fertig(0.05) }
                }
                r.setAccessibilityLabel(titel); return r
            }
        }
        let prozent: (Float) -> String = { E.plus($0 - 1) }
        let scharf = kRegler("Sharpness", "\(Int((f.schaerfe * 100).rounded()))", hb, aus: !m) { w in
            ERegler(f.schaerfe, 0, 1, neutral: 0, breite: hb, an: m) { [unowned self] v, fertig in
                var x = self.daten.farbe; x.schaerfe = v; self.daten.farbe = x
                w.text = "\(Int((v * 100).rounded()))"
                if fertig { self.fertig(0.05) }
            }
        }
        let regler = modul("Adjust", W, linien: false, abstand: 8, [
            reihe([bildRegler("Brightness", 0, -0.5, 0.5, E.plus), bildRegler("Contrast", 1, 0.5, 1.5, prozent)], B),
            reihe([bildRegler("Saturation", 2, 0, 2, prozent), bildRegler("Gamma", 3, 0.5, 2) { String(format: "%.2f", $0) }], B),
            reihe([scharf, farbRegler("Vibrance", \.dynamik, [NSColor.white.withAlphaComponent(0.22), Stil.farbe(0xE8875A)])], B),
            reihe([farbRegler("Temperature", \.temperatur, [Stil.farbe(0x4A7BE0), Stil.farbe(0xB9B4C8), Stil.farbe(0xF0A04A)]),
                   farbRegler("Tint", \.toenung, [Stil.farbe(0x3FBF6A), Stil.farbe(0xB9B4C8), Stil.farbe(0xD04FC0)])], B),
        ])
        // Farbräder (klein, ohne Zahlen – Werte im Tooltip)
        let sp = ((B - 30) / 4).rounded(.down), rd: CGFloat = 60
        func radText(_ r: FarbRad) -> String { "Hue \(Int(r.winkel.rounded()))° · Amount \(Int((r.staerke * 100).rounded())) · Light \(E.plus(r.hell))" }
        func rad(_ titel: String, _ k: WritableKeyPath<Farbkorrektur, FarbRad>) -> NSView {
            let r = f[keyPath: k]
            let v = Flipped(frame: NSRect(x: 0, y: 0, width: sp, height: 94))
            let t = text(titel, E.hinweis(), wirkt ? Raster.text : E.blass, breite: sp, ausrichtung: 0.5); t.frame.origin = .zero; v.addSubview(t)
            let w = Farbrad(winkel: r.winkel, staerke: r.staerke, d: rd)
            w.translatesAutoresizingMaskIntoConstraints = true
            w.frame = NSRect(x: ((sp - rd) / 2).rounded(), y: 16, width: rd, height: rd)
            w.an = wirkt
            w.toolTip = radText(r)
            w.setAccessibilityLabel(titel)
            w.aendert = { [unowned self] h, s, fertig in
                var x = self.daten.farbe; x[keyPath: k].winkel = h; x[keyPath: k].staerke = s; self.daten.farbe = x
                w.toolTip = radText(x[keyPath: k])
                if fertig { self.fertig(0.05) }
            }
            v.addSubview(w)
            let hb2: CGFloat = min(84, sp)
            let hell = ERegler(r.hell, -1, 1, neutral: 0, verlauf: [Stil.farbe(0x1A1820), Stil.farbe(0xDAD6E2)], breite: hb2, an: wirkt) { [unowned self] val, fertig in
                var x = self.daten.farbe; x[keyPath: k].hell = val; self.daten.farbe = x
                w.toolTip = radText(x[keyPath: k])
                if fertig { self.fertig(0.05) }
            }
            hell.frame = NSRect(x: ((sp - hb2) / 2).rounded(), y: 82, width: hb2, height: 12)
            hell.setAccessibilityLabel("Brightness " + titel)
            v.addSubview(hell)
            return v
        }
        let raeder = Flipped(frame: NSRect(x: 0, y: 0, width: B, height: 94))
        for (n, (titel, k)) in [("Shadows", \Farbkorrektur.schatten), ("Midtones", \Farbkorrektur.mitten), ("Highlights", \Farbkorrektur.lichter), ("Global", \Farbkorrektur.gesamt)].enumerated() {
            let r = rad(titel, k); r.frame.origin.x = CGFloat(n) * (sp + 10); raeder.addSubview(r)
        }
        let radModul = modul("Wheels", W, linien: false, [raeder])
        // Ausgabe: Größe, Upscaling, Farbraum, Bereich; „More“ zeigt Ziel, Darstellung, Kurve, Verläufe
        let sWerte = ["aspect", "fill", "resize"]
        let sg = ESegment(["Fit", "Fill", "Stretch"], sWerte.firstIndex(of: d.skalierung) ?? 0, breite: hb, hoehe: 22) { [unowned self] i in self.daten.skalierung = sWerte[i]; self.fertig() }
        sg.setAccessibilityLabel("Picture size")
        let hWerte = ["normal", "metalfx", "metalfxScharf"]
        let ph = kAuswahl(EAuswahl(["Off", "MetalFX", "MetalFX + Sharpen"], hWerte.firstIndex(of: d.hochskalierung) ?? 0, breite: hb, an: m) { [unowned self] i in self.daten.hochskalierung = hWerte[i]; self.fertig(0) })
        ph.setAccessibilityLabel("Upscaling")
        let fWerte = ["srgb", "p3", "adobe"]
        let pfr = kAuswahl(EAuswahl(["sRGB / Rec.709", "Display P3", "Adobe RGB"], fWerte.firstIndex(of: d.farbraum) ?? 0,
                           unter: ["Accurate", "More vivid", "Most vivid"], breite: hb, an: m && !d.hdr10) { [unowned self] i in
            self.daten.farbraum = fWerte[i]; self.fertig(0)
        })
        if d.hdr10 { pfr.toolTip = "BT.2020 in HDR" }
        pfr.setAccessibilityLabel("Color space")
        let bWerte = ["auto", "begrenzt", "voll"]
        let pb = kAuswahl(EAuswahl(["Auto · \(d.erkannterBereich == "voll" ? "full" : "limited")", "Limited (16–235)", "Full (0–255)"], bWerte.firstIndex(of: d.farbbereich) ?? 0, breite: hb, an: m) { [unowned self] i in
            self.daten.farbbereich = bWerte[i]; self.fertig(0)
        })
        pb.setAccessibilityLabel("Color range")
        var zellen: [NSView] = [kZelle("Size", sg, hb), kZelle("Upscaling", ph, hb, aus: !m)]
        var mehr: [NSView] = []
        if m && d.hochskalierung != "normal" {
            let qh = d.quellHoehe
            let ziele = HochZiel.angeboten(quellHoehe: qh)
            let zWerte = ["auto"] + ziele.map(\.schluessel)
            let wirksam = HochZiel.wirksam(d.hochZiel, quellHoehe: qh)
            let pz = kAuswahl(EAuswahl(["Auto"] + ziele.map(\.titel), wirksam.flatMap { w in zWerte.firstIndex(of: w.schluessel) } ?? 0,
                              unter: ["Window size"] + ziele.map { "\($0.breite)×\($0.hoehe)" },
                              breite: hb, an: true) { [unowned self] i in self.daten.hochZiel = zWerte[i]; self.fertig(0) })
            pz.toolTip = wirksam?.schluessel == "8k" || wirksam?.schluessel == "6k" ? "Uses lots of memory" : "The size MetalFX upscales to"
            pz.setAccessibilityLabel("Target resolution")
            // Ziel gleich unter Upscaling (gehört dazu)
            zellen += [kZelle("Target", pz, hb)]
        }
        // mit „Target“ wäre es eine Reihe zu viel → „Color range“ dann unter „More“
        let mitZiel = zellen.count > 2
        zellen += [kZelle("Color space", pfr, hb, aus: !m || d.hdr10)] + (mitZiel ? [] : [kZelle("Color range", pb, hb, aus: !m)])
        if mehrOffen {
            let dWerte = ["system", "metal-frei", "metal-vrr", "metal-auto"]
            let pd = kAuswahl(EAuswahl(["macOS", "Metal Direct", "Metal VRR", "Automatic"], dWerte.firstIndex(of: d.darstellung) ?? 1,
                              unter: ["Most compatible", "Fastest", "ProMotion", "VRR or Direct"], breite: hb, an: d.metalDa) { [unowned self] i in
                self.daten.darstellung = dWerte[i]; self.fertig(0)
            })
            pd.setAccessibilityLabel("Rendering")
            let kWerte = ["2.2", "2.4", "709"]
            let pk = kAuswahl(EAuswahl(["Gamma 2.2", "Gamma 2.4", "Rec.709 (legacy)"], kWerte.firstIndex(of: d.bildkurve) ?? 0, breite: hb, an: m && !d.hdr10) { [unowned self] i in self.daten.bildkurve = kWerte[i]; self.fertig(0) })
            pk.setAccessibilityLabel("Tone curve")
            let sd = kSchalter(d.debanding, an: m) { [unowned self] v in self.daten.debanding = v; self.fertig() }
            sd.setAccessibilityLabel("Smooth gradients")
            mehr = (mitZiel ? [kZelle("Color range", pb, hb, aus: !m)] : []) + [kZelle("Rendering", pd, hb, aus: !d.metalDa), kZelle("Tone curve", pk, hb, aus: !m || d.hdr10), kZelle("Smooth gradients", sd, hb, aus: !m)]
        }
        let alle = zellen + mehr
        var reihen: [NSView] = []
        var i = 0
        while i < alle.count { reihen.append(reihe(Array(alle[i..<min(alle.count, i + 2)]) + (i + 1 < alle.count ? [] : [Flipped(frame: NSRect(x: 0, y: 0, width: hb, height: 1))]), B)); i += 2 }
        let mk = EKnopf(mehrOffen ? "Less" : "More", .neben, hoehe: 22) { [unowned self] in self.mehrOffen.toggle(); self.baue() }
        let ausgabe = modul("Output", W, rechts: mk, linien: false, abstand: 8, reihen)
        return [oben, stilModul, regler, radModul, ausgabe]
    }

    // MARK: Farbe (W4)

    private func seiteFarbe(mitNotiz: Bool = true) -> [NSView] {
        let d = daten
        let f = d.farbe
        let m = metal
        let wirkt = m && !f.aus
        setzeKopf("Color", "")
        let B = W - 40
        let an = ESchalter(!f.aus, an: m) { [unowned self] v in var x = self.daten.farbe; x.aus = !v; self.daten.farbe = x; self.fertig() }
        let vg = ESchalter(d.vergleich, an: m) { [unowned self] v in if self.daten.vergleich != v { self.overlay.vergleichUmschalten() }; self.fertig() }
        let oben = modul(nil, W, [
            zeile("Color correction", nil, an, B, aus: !m),
            zeile("Before/after", nil, vg, B, aus: !m),
        ])
        func reihe(_ titel: String, _ hinweis: String?, _ k: WritableKeyPath<Farbkorrektur, Float>, _ verlauf: [NSColor]) -> NSView {
            reglerReihe(titel, hinweis, B, wert: E.plus(f[keyPath: k]), aus: !wirkt) { w, rb in
                ERegler(f[keyPath: k], -1, 1, neutral: 0, verlauf: verlauf, breite: rb, an: wirkt) { [unowned self] v, fertig in
                    var x = self.daten.farbe; x[keyPath: k] = v; self.daten.farbe = x
                    w.text = E.plus(v)
                    if fertig { self.fertig(0.05) }
                }
            }
        }
        let weiss = modul("White balance", W, linien: false, abstand: 2, [
            reihe("Temperature", nil, \.temperatur, [Stil.farbe(0x4A7BE0), Stil.farbe(0xB9B4C8), Stil.farbe(0xF0A04A)]),
            reihe("Tint", nil, \.toenung, [Stil.farbe(0x3FBF6A), Stil.farbe(0xB9B4C8), Stil.farbe(0xD04FC0)]),
            reihe("Vibrance", nil, \.dynamik, [NSColor.white.withAlphaComponent(0.22), Stil.farbe(0xE8875A)]),
        ])
        // Farbräder: Schatten, Mitten, Lichter (+ Gesamt)
        let sp = (B - 3 * 10) / 4
        func radText(_ r: FarbRad) -> String { "Hue \(Int(r.winkel.rounded()))° · Amount \(Int((r.staerke * 100).rounded()))\nLight \(E.plus(r.hell))" }
        func rad(_ titel: String, _ k: WritableKeyPath<Farbkorrektur, FarbRad>) -> NSView {
            let r = f[keyPath: k]
            let v = Flipped(frame: NSRect(x: 0, y: 0, width: sp, height: 214))
            let t = text(titel, E.name(), wirkt ? Raster.text : E.blass, breite: sp, ausrichtung: 0.5); t.frame.origin = .zero; v.addSubview(t)
            let wert = text(radText(r), E.zahl(10.5), E.neben, breite: sp, ausrichtung: 0.5); wert.frame.size.height = 32
            let w = Farbrad(winkel: r.winkel, staerke: r.staerke, d: 92)
            w.translatesAutoresizingMaskIntoConstraints = true
            w.frame = NSRect(x: ((sp - 92) / 2).rounded(), y: 26, width: 92, height: 92)
            w.an = wirkt
            w.toolTip = "Drag = hue and amount · double-click = neutral"
            w.aendert = { [unowned self] h, s, fertig in
                var x = self.daten.farbe; x[keyPath: k].winkel = h; x[keyPath: k].staerke = s; self.daten.farbe = x
                wert.text = radText(x[keyPath: k])
                if fertig { self.fertig(0.05) }
            }
            v.addSubview(w)
            let hb: CGFloat = min(120, sp)
            let hell = ERegler(r.hell, -1, 1, neutral: 0, verlauf: [Stil.farbe(0x1A1820), Stil.farbe(0xDAD6E2)], breite: hb, an: wirkt) { [unowned self] val, fertig in
                var x = self.daten.farbe; x[keyPath: k].hell = val; self.daten.farbe = x
                wert.text = radText(x[keyPath: k])
                if fertig { self.fertig(0.05) }
            }
            hell.frame.origin = NSPoint(x: ((sp - hb) / 2).rounded(), y: 132)
            hell.setAccessibilityLabel("Brightness " + titel)
            v.addSubview(hell)
            wert.frame.origin = NSPoint(x: 0, y: 162); v.addSubview(wert)
            v.frame.size.height = 196
            return v
        }
        let raeder = Flipped(frame: NSRect(x: 0, y: 0, width: B, height: 196))
        for (n, (titel, k)) in [("Shadows", \Farbkorrektur.schatten), ("Midtones", \Farbkorrektur.mitten), ("Highlights", \Farbkorrektur.lichter), ("Global", \Farbkorrektur.gesamt)].enumerated() {
            let r = rad(titel, k); r.frame.origin.x = CGFloat(n) * (sp + 10); raeder.addSubview(r)
        }
        var t: [NSView] = []
        vg.toolTip = "Original on the left, corrected on the right · V · hold O for the original"
        if !m && mitNotiz { t.append(notiz("Needs Metal rendering", fehler: true)) }
        t += [oben, weiss, modul("Color wheels", W, linien: false, [raeder])]
        return t
    }

    // MARK: Flüssiger (W5)

    private func seiteFluessiger() -> [NSView] {
        let d = daten
        let m = metal
        setzeKopf("Smoothness", "")
        // 30.11. (Nutzer): ein An-Knopf „Frame gen“ – Off = geringste Latenz, On = Frame Gen (Ziel Auto: 30→60, 40→60,
        // 60→120 via FgAuto); bei On wieder alle Einstellungen wie vorher
        let smooth = d.zwischenbilder
        let B = W - 40
        let fgSchalter = ESchalter(smooth, an: m) { [unowned self] v in
            Schnellwahl.vergiss(); self.daten.zwischenbilder = v; self.fertig(0)
        }
        fgSchalter.setAccessibilityLabel("Frame gen")
        // Messwerte in einer Zeile: „30 → 60 fps · 37 ms · Built-in“
        let jetzt = PunktAnsicht(NSRect(x: 0, y: 0, width: B, height: 22)) { [unowned self] r in
            let l = self.daten.live
            let zw = l.metalWeg && l.zwischenbilderAktiv && l.spielFPS > 0
            E.quadrat(NSPoint(x: 3, y: r.midY), l.wartet ? E.blass : Raster.text)
            let fps = l.wartet ? "–" : (zw ? "\(l.spielFPS) → \(l.ausgabeFPS) fps" : "\(l.kartenFPS) fps")
            let ms = l.latenzMs > 0 && !l.wartet ? "\(Int(l.latenzMs.rounded())) ms" : "– ms"
            var teile = [fps, ms]
            // Remote Play (1.12.): Verbindung statt Karte → Bildschirm – Gesamt-Schätzung, Ping (sonst Datenrate), Verlust
            if let rp = l.rp {
                let g = rp.gesamt(anzeigeMs: l.latenzMs).map { "≈\(Int($0.rounded())) ms" } ?? "– ms"
                teile = [fps, g]
                if let p = rp.pingMs { teile.append("Ping \(FernWerte.ms(p)) ms") } else if rp.mbit > 0 { teile.append("\(komma(rp.mbit)) Mbit/s") }
                teile.append("Loss \(FernWerte.prozent(rp.verlust))%")
            }
            if zw { teile.append((AppleBild.wegKurz.last ?? AppleBild.wegLive) ?? (self.daten.apple ? "Low latency" : "Built-in")) }
            var t = teile.joined(separator: "  ·  ")
            let platz = r.width - 14
            while t.count > 4 && NSAttributedString(string: t, attributes: [.font: E.zahl(12)]).size().width > platz { t = String(t.dropLast(2)) + "…" }
            Zeichnen.text(t, E.zahl(12), Raster.text, x: 14, mitteY: r.midY)
        }
        liveAnsichten.append(jetzt)
        let haupt = modul("Frame generation", W, [zeile("Frame gen", nil, fgSchalter, B, aus: !m), jetzt])
        var t: [NSView] = []
        if !m { t.append(notiz("Needs Metal rendering", fehler: true)) }
        if smooth && d.vierKGesperrt { t.append(notiz("4K: 30 fps on this Mac · 1080p for 60", fehler: true)) }
        if smooth, d.appleStatus.hasPrefix("Fehler") || d.appleStatus.hasPrefix("not") {
            t.append(notiz("Apple: \(d.appleStatus)", fehler: true))
        }
        t.append(haupt)
        guard smooth else { return t }
        // Ziel (Auto = Obergrenze 120, FgAuto wählt 60 oder 120) und Spiel-Bildrate
        let H = halb - 40
        // Ziel immer automatisch (30→60, 40→60, 60→120) – keine eigene Einstellung mehr (30.11.)
        if d.zielHz < 120 { self.daten.zielHz = 120 }
        let raten = [0, 30, 40, 60]
        let sr = ESegment(["Auto", "30", "40", "60"], raten.firstIndex(of: d.spielBildrate) ?? 0, breite: H) { [unowned self] i in self.daten.spielBildrate = raten[i]; self.fertig() }
        sr.toolTip = "A fixed value helps pacing repair"
        let spiel = modul("Game runs at", halb, linien: false, abstand: 8, [sr])
        // Verfahren: Low latency (Apple, nur 1080p SDR 8 Bit) / Built-in (Bypass, alles)
        let llOk = AppleBild.niedrigMoeglich
        let verfahren = d.apple ? 0 : 1
        let llQuelle = AppleBild.quelleLL ?? true
        let unter = [!llOk ? "Needs macOS 26" : (llQuelle ? "Apple · 1080p SDR" : "1080p SDR only"), "Bypass · 4K HDR"]
        let wahl = EAuswahl(["Low latency", "Built-in"], verfahren, unter: unter, breite: 230, an: m) { [unowned self] i in
            if i == 0 { AppleBild.art = 0; self.daten.apple = true } else { self.daten.apple = false }
            self.fertig(0)
        }
        wahl.eintraege[0].an = llOk && llQuelle
        var vZeilen: [NSView] = [zeile("Method", verfahren == 0 && (!llOk || !llQuelle) ? unter[0] : nil, wahl, B, aus: !m)]
        if verfahren == 0 && llQuelle {
            let res = ESegment(["1080p", "720p"], AppleBild.klein720 ? 1 : 0, an: m && llOk) { [unowned self] i in AppleBild.klein720 = i == 1; self.fertig() }
            res.toolTip = "720p is about twice as fast, but softer"
            vZeilen.append(zeile("Processing size", nil, res, B, aus: !m || !llOk))
            if AppleBild.klein720 {
                let srOk = AppleBild.superResMoeglich
                let srs = ESchalter(AppleBild.superRes && srOk, an: m && llOk && srOk) { [unowned self] v in AppleBild.superRes = v; self.fertig() }
                vZeilen.append(zeile("Super resolution", srOk ? nil : "Needs macOS 26", srs, B, aus: !m || !llOk || !srOk))
            }
        }
        func mitTipp<V: NSView>(_ v: V, _ tipp: String) -> V { v.toolTip = tipp; return v }
        let fein = modul("Fine-tuning", W, [
            zeile("Quality", nil, mitTipp(ESegment(["Fast", "Balanced"], d.qualitaet, an: m) { [unowned self] i in self.daten.qualitaet = i; self.fertig() }, "Balanced smears less, Fast saves GPU power"), B, aus: !m),
            zeile("Artifact style", nil, mitTipp(ESegment(["Precise", "Wavy"], d.passthruWellig ? 1 : 0, an: m) { [unowned self] i in self.daten.passthruWellig = i == 1; self.fertig() }, "Precise for camera turns, Wavy for fences and grids"), B, aus: !m),
            zeile("Smear guard", nil, mitTipp(ESegment(["Normal", "Strong", "Max"], d.schmierSchutz, an: m) { [unowned self] i in self.daten.schmierSchutz = i; self.fertig() }, "Prefers the real frame for smoke and sparks"), B, aus: !m),
            zeile("Detail", nil, mitTipp(ESegment(["Auto", "Soft", "Sharp"], [2, 0, 1].firstIndex(of: d.fgDetail) ?? 1, an: m && verfahren == 1) { [unowned self] i in self.daten.fgDetail = [2, 0, 1][i]; self.fertig() }, "Auto: Sharp for 30–40 fps games"), B, aus: !m || verfahren != 1),
            zeile("HUD guard", nil, mitTipp(ESchalter(d.hudSchutz, an: m) { [unowned self] v in self.daten.hudSchutz = v; self.fertig() }, "Keeps text, crosshairs and gauges sharp"), B, aus: !m),
            zeile("Minimap", nil, mitTipp(ESegment(["Smooth", "Blend", "Real"], [0, 2, 1].firstIndex(of: d.minikarteArt) ?? 0, an: m) { [unowned self] i in self.daten.minikarteArt = [0, 2, 1][i]; self.fertig() }, "Smooth can smear slightly, Real stays sharp"), B, aus: !m),
        ])
        t += [spalten([spiel, NSView(frame: NSRect(x: 0, y: 0, width: halb, height: 1))], gleich: true), modul("Method", W, vZeilen), fein]
        return t
    }

    // MARK: Ton (W6)

    private func seiteTon() -> [NSView] {
        let d = daten
        let ein = d.eingaenge, aus = d.ausgaenge
        let da = d.tonEingang != nil
        setzeKopf("Sound", "")
        let B = W - 40
        // „usb“: Direktweg liest den Ton der Karte selbst über USB (usbton.swift) – fest, wie der Stream-Ton
        let usb = d.tonEingang == "usb"
        let netz = d.tonEingang == "netz" || usb
        let pe = EAuswahl(usb ? ["Capture card (direct USB)"] : netz ? ["Remote Play (stream)"] : ["Off"] + ein.map(\.name), netz ? 0 : (d.tonEingang.flatMap { id in ein.firstIndex { $0.id == id }.map { $0 + 1 } } ?? 0), breite: 250, an: !netz) { [unowned self] i in
            self.daten.setzeTonEingang(i == 0 ? nil : ein[i - 1].id); self.fertig(0)
        }
        let pa = EAuswahl(["System output"] + aus.map(\.name), d.tonAusgabe.flatMap { id in aus.firstIndex { $0.id == id }.map { $0 + 1 } } ?? 0, breite: 250, an: da) { [unowned self] i in
            self.daten.tonAusgabe = i == 0 ? nil : aus[i - 1].id; self.fertig(0)
        }
        let geraete = modul("Devices", W, [zeile("Input", nil, pe, B), zeile("Output", nil, pa, B, aus: !da)])
        // Lautstärke: Balken bis 200 % (+ und − gehen weiter bis 400 %)
        let H = halb - 40
        let wertAnsicht = PunktAnsicht(NSRect(x: 0, y: 0, width: 80, height: 24)) { [unowned self] r in
            let p = "\(Int((self.daten.lautstaerke * 100).rounded()))"
            let w = Zeichnen.groesse(" %", Raster.schrift(12)).width
            Zeichnen.text(p, Raster.schrift(20, .light), Raster.text, x: r.maxX - w, mitteY: r.midY, ausrichtung: 1)
            Zeichnen.text(" %", Raster.schrift(12), E.neben, x: r.maxX - w, mitteY: r.midY + 2)
        }
        let balken = EBalken(CGFloat(min(2, d.lautstaerke) / 2), breite: H, an: da) { [unowned self] v, fertig in
            self.daten.lautstaerke = Float((v * 2 * 20).rounded() / 20)
            wertAnsicht.needsDisplay = true
            if fertig { self.daten.geaendert() }
        }
        balken.setAccessibilityLabel("Volume")
        balken.toolTip = "Above 100% is boosted"
        let laut = modul("Volume", halb, rechts: wertAnsicht, linien: false, abstand: 10, [balken])
        // Pegel
        let p = EPegel(frame: NSRect(x: 0, y: 0, width: H, height: 56))
        let w0 = d.tonPegel
        p.setze(w0.links, w0.rechts, sofort: true)
        pegel = p
        let status = PunktAnsicht(NSRect(x: 0, y: 0, width: 150, height: 16)) { [weak p, unowned self] r in
            let jetzt = CACurrentMediaTime()
            let kommt = (p.map { jetzt - $0.zuletztTon < 1.0 } ?? false)
            let t = self.daten.tonEingang == nil ? "No input" : (kommt ? "Receiving sound" : "Silent")
            let tw = Zeichnen.groesse(t, E.hinweis()).width
            E.quadrat(NSPoint(x: r.maxX - tw - 10, y: r.midY), kommt ? Raster.text : E.blass)
            Zeichnen.text(t, E.hinweis(), E.neben, x: r.maxX, mitteY: r.midY, ausrichtung: 1)
        }
        pegelStatus = status
        let pegelModul = modul("Level", halb, rechts: status, linien: false, [p])
        // Wiedergabe
        let st = ESegment(["Fast", "Normal", "Safe"], d.tonStufe) { [unowned self] i in self.daten.tonStufe = i; self.fertig() }
        let rate = ESchalter(d.tonGleicheRate, an: da) { [unowned self] v in self.daten.tonGleicheRate = v; self.fertig() }
        let verz = Flipped(frame: NSRect(x: 0, y: 0, width: 230, height: 28))
        let vw = GlasText("\(Int(d.tonVerzoegerung.rounded())) ms", E.zahl(12), Raster.text, ausrichtung: 1)
        vw.frame = NSRect(x: 180, y: 5, width: 50, height: 18)
        let vr = ERegler(d.tonVerzoegerung, 0, 100, neutral: 0, breite: 170, an: da) { [unowned self] v, fertig in
            let s = (v / 5).rounded() * 5
            vw.text = "\(Int(s)) ms"
            if fertig { self.daten.tonVerzoegerung = s; self.fertig(0.05) }
        }
        vr.frame.origin = NSPoint(x: 0, y: 5)
        verz.addSubview(vr); verz.addSubview(vw)
        let wiedergabe = modul("Playback", W, [
            zeile("Buffer", nil, { st.toolTip = "If it crackles, choose Safe"; return st }(), B),
            zeile("Output at 48 kHz", nil, rate, B, aus: !da),
            zeile("Audio delay", nil, { verz.toolTip = "About 20 ms with Smoothness"; return verz }(), B, aus: !da),
        ])
        return [geraete, spalten([laut, pegelModul], gleich: true), eqModul(B), wiedergabe]
    }

    /// Equalizer (29.11., tonweg.swift): Voreinstellungen, 10 Pixel-Bänder vor dem Live-Spektrum, Doppelklick = 0 dB
    private func eqModul(_ B: CGFloat) -> NSView {
        let d = daten
        let eq = d.tonEQ
        let namen = TonEQEinstellung.namen
        let kurz = namen.map { ["Footsteps / FPS": "FPS", "Bass boost": "Bass", "Voice / Dialog": "Voice", "Night mode": "Night", "Headphones": "Phones"][$0] ?? $0 }
        let gewaehlt = eq.an ? (namen.firstIndex(of: eq.voreinstellung) ?? namen.count - 1) : 0
        let an = ESchalter(eq.an) { [unowned self] v in
            var e = self.daten.tonEQ
            if v && e.wirkungslos && e.voreinstellung == "Flat" { e = TonEQEinstellung.voreinstellung("Footsteps / FPS") ?? e }
            e.an = v; self.daten.tonEQ = e; self.fertig(0)
        }
        an.setAccessibilityLabel("Equalizer")
        let vor = ESegment(kurz, gewaehlt, breite: B) { [unowned self] i in
            guard namen[i] != TonEQEinstellung.custom, let v = TonEQEinstellung.voreinstellung(namen[i]) else { return }
            self.daten.tonEQ = v; self.fertig(0)
        }
        let feld = EEqualizer(eq.baender, an: eq.an, breite: B)
        feld.spektrum(d.tonSpektrum())
        var letzt = 0.0
        feld.aendert = { [unowned self, weak feld] i, db, fertig in
            var e = self.daten.tonEQ
            e.setzeBand(i, db)
            // beim Ziehen höchstens alle 120 ms an den Ton (speichert + Protokollzeile), am Ende immer
            let t = CACurrentMediaTime()
            if fertig || t - letzt > 0.12 { letzt = t; self.daten.tonEQ = e }
            feld?.aktiv = true
            if fertig { self.fertig(0.2) }
        }
        feld.toolTip = "Double-click a band = 0 dB"
        eqAnsicht = feld
        let status = PunktAnsicht(NSRect(x: 0, y: 0, width: B, height: 18)) { [unowned self] r in
            let e = self.daten.tonEQ
            var t = e.an ? "Preamp " + String(format: "%.1f", e.vorverstaerkungDB).replacingOccurrences(of: "-", with: "−") + " dB" : "Off"
            if e.an && e.nacht { t += " · night −" + String(format: "%.1f", self.eqMinderung) + " dB" }
            Raster.beschrift(t, x: 0, mitteY: r.midY)
        }
        eqStatus = status
        return modul("Equalizer", W, rechts: an, linien: false, abstand: 14, [vor, feld, status])
    }

    // MARK: Anzeige (W7)

    private func seiteAnzeige() -> [NSView] {
        let d = daten
        setzeKopf("Display", "")
        let H = halb - 40
        let stufe = ESegment(["Off", "Dot", "Full"], d.statistikStufe) { [unowned self] i in self.daten.statistikStufe = i; self.fertig() }
        let ecke = ESegment(["Left", "Right"], d.statistikRechts ? 1 : 0, an: d.statistikStufe > 0) { [unowned self] i in self.daten.statistikRechts = i == 1; self.fertig() }
        let bildModul = modul("On-screen stats", halb, [
            zeile("Stats", nil, { stufe.toolTip = "Dot = live dot, I shows numbers · Full = all values"; return stufe }(), H),
            zeile("Corner", nil, ecke, H, aus: d.statistikStufe == 0),
            zeile("Send to OBS", "Via Syphon", { let s = ESchalter(d.syphon) { [unowned self] v in self.daten.syphon = v; self.fertig() }; s.toolTip = "Without stats, with color and picture settings · in OBS “Syphon Client”"; return s }(), H),
        ])
        // Vollbild auf: nur wählbar, wenn mehr als ein Bildschirm da ist
        let schirmListe = Vollbildschirm.liste
        let schirme = schirmListe.map(\.name)
        let schirmWahl = EAuswahl(["Automatic"] + schirme, Vollbildschirm.gewaehlt.flatMap { g in schirmListe.firstIndex { $0.kennung == Vollbildschirm.kennung(g) }.map { $0 + 1 } } ?? 0,
                                  breite: 140, an: schirme.count > 1) { [unowned self] i in
            ud.set(i == 0 || i > schirmListe.count ? "" : schirmListe[i - 1].kennung, forKey: "vollbildBildschirm")
            if self.daten.istVollbild { self.daten.hinweis("Applies next time you go full screen") }
            self.fertig()
        }
        let fenster = modul("Window", halb, [
            zeile("Start in full screen", nil, ESchalter(d.vollbildStart) { [unowned self] v in self.daten.vollbildStart = v; self.fertig() }, H),
            zeile("Full screen on", nil, schirmWahl, H, aus: schirme.count < 2),
            zeile("Always on top", nil, ESchalter(d.vordergrund) { [unowned self] v in self.daten.vordergrund = v; self.fertig() }, H),
            zeile("Auto connect", nil, ESchalter(d.autoVerbinden) { [unowned self] v in self.daten.autoVerbinden = v; self.fertig() }, H),
            zeile("Reduce motion", nil, ESchalter(Stil.ruhig) { v in ud.set(v, forKey: "bewegungReduzieren") }, H),
            zeile("Show intro", nil, ESchalter(d.introZeigen) { [unowned self] v in self.daten.introZeigen = v }, H),
        ])
        // Aufnahme und Fotos
        func ordnerKnopf(_ schluessel: String, _ url: URL) -> EKnopf {
            EKnopf(Ablage.kurz(url), .neben, symbol: "folder", hoehe: 30) { [unowned self] in self.daten.ordnerWaehlen(schluessel) }
        }
        let fo = ordnerKnopf("fotoOrdner", Ablage.fotos), vo = ordnerKnopf("videoOrdner", Ablage.videos)
        for k in [fo, vo] where k.frame.width > 220 { k.frame.size.width = 220 }
        let laeuft = d.aufnahmeLaeuft
        let aufn = EKnopf(laeuft ? "Stop recording" : "Start recording", laeuft ? .gefahr : .neben, symbol: laeuft ? "stop.fill" : "record.circle", hoehe: 30) { [unowned self] in
            self.daten.aufnahmeUmschalten(); self.fertig(0.2)
        }
        fo.toolTip = "PNG, also copied to the clipboard"
        vo.toolTip = "HEVC, 10-bit in HDR, with game audio"
        let clipSchalter = ESchalter(d.clipsBereit) { [unowned self] v in self.daten.clipsBereit = v; self.fertig() }
        clipSchalter.toolTip = "⇧R saves them as a clip · uses up to 320 MB of memory"
        let aufnahmeModul = modul("Recording", W, [
            zeile("Screenshots", nil, fo, W - 40),
            zeile("Recordings", nil, vo, W - 40),
            zeile("Keep last 30 s", nil, clipSchalter, W - 40),
            zeile("Record now", laeuft ? "Recording for \(d.aufnahmeSekunden / 60):\(String(format: "%02d", d.aufnahmeSekunden % 60))" : nil, aufn, W - 40),
        ])
        let tasten: [(String, String)] = [("Tab", "Menu"), ("E", "Settings"), ("F", "Full screen"), ("P", "Screenshot"), ("R", "Record"), ("⇧ R", "Clip 30 s"), ("⇧ ⌘ R", "Restart card"),
                                          ("Q", "Source"), ("I", "Stats"), ("V", "Before/after"), ("O", "Hold = original"), ("+  −", "Volume"), ("M", "Mute"),
                                          ("Esc", "Close"), ("⌘ ,", "Settings"),
                                          ("☰ + ⧉", "Controller: menu"), ("B / ○", "Controller: back")]
        let sw = (W - 40 - 16) / 2
        let reihen = (tasten.count + 1) / 2
        let liste = Flipped(frame: NSRect(x: 0, y: 0, width: W - 40, height: CGFloat(reihen) * 34 - 4))
        for (i, t) in tasten.enumerated() {
            let x = CGFloat(i % 2) * (sw + 16), y = CGFloat(i / 2) * 34
            let k = kappe(t.0); k.frame.origin = NSPoint(x: x, y: y + 2); liste.addSubview(k)
            let tx = max(60, k.frame.width + 12)
            let g = text(t.1, Raster.schrift(13), Raster.text, breite: sw - tx); g.frame.origin = NSPoint(x: x + tx, y: y + 7); liste.addSubview(g)
        }
        return [spalten([bildModul, fenster], gleich: true), aufnahmeModul, modul("Shortcuts", W, linien: false, [liste])]
    }

    // MARK: Profile

    private func seiteProfile() -> [NSView] {
        setzeKopf("Profiles", "")
        let B = W - 40
        let alle = Profilspeicher.alle()
        let aktiv = Profilspeicher.aktiv
        func zusammenfassung(_ p: Spielprofil) -> String {
            let g = p.zwischenbilder == false ? "Frame gen off" : "Frame gen on"
            let b = SIMD4<Float>(p.helligkeit ?? 0, p.kontrast ?? 1, p.saettigung ?? 1, p.gamma ?? 1)
            let s = Bildstil.index(b).map { Bildstil.kurz[$0] } ?? "custom picture"
            let f = p.farbe.map { $0.aus || $0.farbNeutral ? nil : "Color" } ?? nil
            return ([g, s, f].compactMap { $0 } + (p.modus.map { [Self.kurzeQuelle($0.components(separatedBy: "/").first?.replacingOccurrences(of: "x", with: "×").replacingOccurrences(of: "@", with: " · ") ?? "") + " Hz"] } ?? [])).joined(separator: " · ")
        }
        var zeilen: [NSView] = []
        for p in alle {
            let r = Flipped(frame: NSRect(x: 0, y: 0, width: 120, height: 30))
            let laden = EKnopf(p.name == aktiv ? "Reload" : "Load", .neben) { [unowned self] in self.overlay.ladeProfil(p); self.spaeterNeu() }
            let weg = EKnopf("", .neben, symbol: "trash", hoehe: 30) { [unowned self] in
                Profilspeicher.loesche(p.name); self.daten.hinweis("Profile “\(p.name)” deleted"); self.spaeterNeu()
            }
            weg.setAccessibilityLabel("Delete profile “\(p.name)”"); weg.toolTip = "Delete"
            weg.frame.origin.x = laden.frame.width + 8
            r.frame.size.width = laden.frame.width + 8 + weg.frame.width
            r.addSubview(laden); r.addSubview(weg)
            let z = zeile(p.name, zusammenfassung(p), r, B)
            if p.name == aktiv, let t = z.subviews.first as? GlasText {
                let w = Zeichnen.groesse(p.name, E.name()).width
                let punkt = PunktAnsicht(NSRect(x: w + 8, y: t.frame.minY + 5, width: 7, height: 7)) { r in Raster.text.setFill(); NSRect(x: 0, y: 0.5, width: 6, height: 6).fill() }
                punkt.setAccessibilityLabel("aktiv")
                z.addSubview(punkt)
            }
            zeilen.append(z)
        }
        if alle.isEmpty { zeilen.append(zeile("No profiles yet", nil, nil, B)) }
        let liste = modul("Game profiles", W, zeilen)
        // Neues Profil
        let feld = EFeld(nameEntwurf, platzhalter: "Name, e.g. Astro Bot", breite: B - 110 - 10)
        let speichern = { [unowned self] in
            let n = Profilspeicher.speichere(name: feld.feld.stringValue, von: self.daten)
            feld.feld.stringValue = ""; self.nameEntwurf = ""
            self.daten.hinweis("Profile “\(n)” saved"); self.spaeterNeu()
        }
        binde(feld.feld) { _ in speichern() }
        nameFeld = feld.feld
        let knopf = EKnopf("Save", .haupt, hoehe: 40, breite: 110) { speichern() }
        let reihe = Flipped(frame: NSRect(x: 0, y: 0, width: B, height: 40))
        knopf.frame.origin.x = B - 110
        reihe.addSubview(feld); reihe.addSubview(knopf)
        knopf.toolTip = "Saves Picture, Color, Smoothness, Sound and the card mode"
        let neu = modul("New profile", W, linien: false, abstand: 8, [reihe])
        return [liste, neu]
    }

    // MARK: Mac & Controller (W10)

    private func seiteMac() -> [NSView] {
        let d = daten
        let mac = MacDaten.jetzt
        let kt = d.kartentest
        let istKarte = d.fernspiel == nil && d.xboxspiel == nil && !d.modusListe.isEmpty
        let infoTeile = (kt.info ?? "").components(separatedBy: " · ").filter { !$0.isEmpty }
        let kartenName = d.geraete.first { $0.id == d.geraetID }?.name ?? infoTeile.first ?? "No card"
        setzeKopf("Mac & Controller", "")
        let H = halb - 40
        func wert(_ oben: String, _ unten: String?) -> NSView {
            let w = max(Zeichnen.groesse(oben, E.zahl(12)).width, unten.map { Zeichnen.groesse($0, E.hinweis()).width } ?? 0)
            return PunktAnsicht(NSRect(x: 0, y: 0, width: min(H - 90, ceil(w) + 2), height: unten == nil ? 18 : 34)) { r in
                Zeichnen.text(oben, E.zahl(12), Raster.text, x: r.maxX, mitteY: 9, ausrichtung: 1)
                if let unten { Zeichnen.text(unten, E.hinweis(), E.neben, x: r.maxX, mitteY: 26, ausrichtung: 1) }
            }
        }
        let gpuStark = mac.gpuKerne >= 30, gpuMittel = mac.gpuKerne >= 14
        let urteil = gpuStark ? "Good for 4K" : (gpuMittel ? "Good for 1440p" : "Best at 1080p")
        let urteilZeile = PunktAnsicht(NSRect(x: 0, y: 0, width: H, height: 30)) { r in
            E.quadrat(NSPoint(x: 3, y: r.midY), Raster.text)
            Zeichnen.text(urteil, Raster.schrift(13), Raster.text, x: 15, mitteY: r.midY)
        }
        let macModul = modul("Your Mac", halb, [
            zeile("Chip", nil, wert(d.chipName != "unbekannt" ? d.chipName.replacingOccurrences(of: "Apple ", with: "") : mac.chip, nil), H),
            zeile("Memory", nil, wert(mac.ramGB > 0 ? "\(mac.ramGB) GB" : "–", nil), H),
            zeile("Display", nil, wert("\(mac.maxHz) Hz", mac.hdr ? "HDR" : "SDR"), H),
            urteilZeile,
        ])
        // Empfohlen
        let ziel = mac.maxHz >= 120 && mac.gpuKerne >= 16 ? 120 : 60
        var punkte: [String] = []
        punkte.append("Rendering Automatic" + (d.direktMoeglich ? " · Direct" : ""))
        punkte.append("Smooth · \(ziel) fps")
        punkte.append(mac.maxHz >= 120 ? "Full screen \(mac.maxHz) Hz" : "Full screen")
        if gpuMittel { punkte.append("MetalFX + Sharpen") }
        let lh: CGFloat = 26
        let liste = PunktAnsicht(NSRect(x: 0, y: 0, width: H, height: CGFloat(punkte.count) * lh)) { r in
            for (i, p) in punkte.enumerated() {
                let y = CGFloat(i) * lh + lh / 2
                Raster.beschrift(String(format: "%02d", i + 1), x: 0, mitteY: y)
                Zeichnen.text(p, Raster.schrift(13), Raster.text, x: 28, mitteY: y)
            }
        }
        let latAn = Schnellwahl.latenzAktiv(d)
        let knoepfe = Flipped(frame: NSRect(x: 0, y: 0, width: H, height: 76))
        let emp = EKnopf("Apply recommended", .haupt, hoehe: 34, breite: H) { [unowned self] in self.empfohlen(ziel: ziel, mitHoch: gpuMittel) }
        emp.an = d.metalDa
        let lat = EKnopf(latAn ? "Restore previous" : "Lowest latency", .neben, symbol: "bolt.fill", hoehe: 34, breite: H) { [unowned self] in
            self.daten.hinweis(Schnellwahl.geringsteLatenz(self.daten)); self.fertig(0)
        }
        lat.frame.origin.y = 42
        knoepfe.addSubview(emp); knoepfe.addSubview(lat)
        let empModul = modul("Recommended", halb, linien: false, abstand: 12, [liste, knoepfe])
        // Karte
        let anschluss = infoTeile.first { $0.contains("USB") || $0.contains("Gbit") || $0.contains("Thunderbolt") }
        let rest = infoTeile.dropFirst().filter { $0 != anschluss }.joined(separator: " · ")
        let testLaeuft = kt.laeuft != nil
        let kTest = EKnopf(testLaeuft ? "Cancel" : (kt.befund == nil ? "Test" : "Test again"), .neben) { [unowned self] in
            if self.daten.kartentest.laeuft != nil { self.daten.kartentestAbbrechen() } else { self.daten.kartentestStarten() }
            self.spaeterNeu(0.3)
        }
        kTest.an = istKarte
        kTest.dauert = !testLaeuft; kTest.laeuft = testLaeuft
        let modell = zeile("Model", nil, wert(Self.kurzKarte(kartenName), nil), H)
        modell.toolTip = ([kartenName] + infoTeile.filter { $0 != kartenName }).joined(separator: " · ")
        var karteZeilen: [NSView] = [modell]
        if let anschluss { karteZeilen.append(zeile("Connection", nil, wert(anschluss, nil), H)) }
        _ = rest
        karteZeilen.append(zeile("Card test", kt.laeuft.map { "Running: " + $0 } ?? kt.kurz ?? (istKarte ? "Not tested" : "No card"), kTest, H, aus: !istKarte))
        let karteModul = modul("Your card", halb, karteZeilen)
        // Controller
        let remote = d.fernspiel != nil || d.xboxspiel != nil
        let lade = ESchalter(d.ladeschutz) { [unowned self] v in self.daten.ladeschutz = v; self.fertig(0.2) }
        lade.setAccessibilityLabel("Charge only")
        // (29.11.: Zeile „Input Monitoring“ entfernt – Bypass braucht diese Freigabe nicht mehr, siehe „Permissions“)
        let controller = modul("Controller", halb, [
            zeile("Charge only", remote && d.ladeschutz ? "Paused during Remote Play" : nil, { lade.toolTip = "Controller via USB only charges and stays connected to the console"; return lade }(), H),
        ])
        let links = Flipped(frame: NSRect(x: 0, y: 0, width: halb, height: macModul.frame.height + empModul.frame.height))
        empModul.frame.origin.y = macModul.frame.height
        links.addSubview(macModul); links.addSubview(empModul)
        let rechts = Flipped(frame: NSRect(x: 0, y: 0, width: halb, height: karteModul.frame.height + controller.frame.height))
        controller.frame.origin.y = karteModul.frame.height
        rechts.addSubview(karteModul); rechts.addSubview(controller)
        return [spalten([links, rechts]), rechteModul(H)]
    }

    /// Berechtigungen (29.11.): was Bypass von macOS braucht – Stand und ein Knopf, der fragt bzw. die richtige Stelle der
    /// Systemeinstellungen öffnet. Nie eine Passwort-Abfrage: nur die normalen Ja/Nein-Fragen von macOS
    private func rechteModul(_ H: CGFloat) -> NSView {
        func oeffne(_ bereich: String) {
            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + bereich) { NSWorkspace.shared.open(u) }
        }
        func recht(_ titel: String, _ art: AVMediaType, _ wozu: String, _ bereich: String) -> NSView {
            let z: NSView
            switch AVCaptureDevice.authorizationStatus(for: art) {
            case .authorized:
                z = wertZeile(titel, "Allowed", nil, H)
            case .notDetermined:
                let k = EKnopf("Allow", .haupt, hoehe: 28) { [unowned self] in self.daten.rechtAnfragen(art) { [weak self] _ in self?.baue() } }
                z = wertZeile(titel, "Not asked", nil, H, steuer: k)
            default:
                let k = EKnopf("Open Settings", .neben, hoehe: 28) { oeffne(bereich) }
                z = wertZeile(titel, "Denied", "Turn on in Privacy & Security", H, warnung: true, steuer: k)
            }
            z.toolTip = wozu
            return z
        }
        let netz = EKnopf("Open Settings", .neben, hoehe: 28) { oeffne("Privacy_LocalNetwork") }
        return modul("Permissions", W, [
            recht("Camera", .video, "The picture of the capture card through macOS (Direct mode works without)", "Privacy_Camera"),
            recht("Microphone", .audio, "Game sound from the card, your voice for Remote Play", "Privacy_Microphone"),
            { let z = wertZeile("Local network", "For Remote Play", nil, H, steuer: netz); z.toolTip = "Finding your console at home"; return z }(),
        ])
    }

    /// „Empfohlen einstellen“: Automatisch (+ Direktweg), Ausgewogen bis 60/120, Vollbild-Start, MetalFX bis 1080p
    private func empfohlen(ziel: Int, mitHoch: Bool) {
        let d = daten
        Schnellwahl.vergiss()
        if d.metalDa && d.darstellung != "metal-auto" { d.darstellung = "metal-auto" }
        if d.direktMoeglich && !d.direkt { d.direkt = true }
        d.zwischenbilder = true; d.zielHz = Double(ziel); d.qualitaet = 1
        let breite = d.modusListe.first { $0.schluessel == d.modusSchluessel }.flatMap { Int($0.aufloesung.components(separatedBy: "×").first ?? "") } ?? 1920
        d.hochskalierung = mitHoch && breite <= 1920 ? "metalfxScharf" : "normal"
        d.vollbildStart = true
        d.hinweis("Recommended settings applied")
        fertig(0)
    }
}

// MARK: - Controller (controllermenue.swift): links/rechts ändern Segmente, Regler und Auswahllisten

extension EinstellungsFenster: ControllerZurueck {
    /// B/Kreis: offene Liste zu → Eingabe beenden → Fokus vom Inhalt in die Seitenleiste → erst dann Fenster zu
    func controllerZurueck(fokus: NSView?) -> ControllerZurueckSchritt {
        if let m = Menue.offen { m.schliesse(); return .erledigt }
        if let f = window?.firstResponder as? NSTextView, f.isDescendant(of: self) { window?.makeFirstResponder(nil); return .erledigt }
        if let fokus, fokus.isDescendant(of: dokument) || fokus === zurueckKnopf,
           let e = seitenEintrag { return .fokus(e) }
        return .schliessen
    }
}

extension ESegment: ControllerBedienbar {
    func controllerA() { guard an, !titel.isEmpty else { return }; gewaehlt = (gewaehlt + 1) % titel.count; wahl?(gewaehlt) }
    func controllerSeite(_ r: Int) -> Bool {
        guard an else { return false }
        let n = gewaehlt + r
        guard n >= 0, n < titel.count else { return false }   // am Rand: Fokus wandert weiter
        gewaehlt = n; wahl?(n); return true
    }
}
extension EAuswahl: ControllerBedienbar {
    func controllerA() { _ = controllerSeite(1) }
    func controllerSeite(_ r: Int) -> Bool {
        guard an, !eintraege.isEmpty else { return false }
        let n = ((gewaehlt ?? -1) + r + eintraege.count) % eintraege.count
        gewaehlt = n; needsDisplay = true; wahl?(n); return true
    }
}
extension ERegler: ControllerBedienbar {
    func controllerA() {}
    func controllerSeite(_ r: Int) -> Bool {
        guard an else { return false }
        schritt(r); return true
    }
}
extension EBalken: ControllerBedienbar {
    func controllerA() {}
    func controllerSeite(_ r: Int) -> Bool {
        guard an else { return false }
        let alt = wert
        zieht = false
        wert = min(1, max(0, wert + CGFloat(r) * 0.05))
        Mikro.rollen = wert > alt ? 1 : (wert < alt ? -1 : 0); aendert?(wert, true); Mikro.rollen = 0; return true
    }
}

// MARK: - Seiteninhalt gleitet (28.11.)

extension EinstellungsFenster: GrundBildschirm {
    var panelTeile: [NSView] { [buehne] }
    var panelOhneRahmen: Bool { ohneRahmen }
    func pruefZellen() -> [CALayer] { rasterZusatz.zellenLesen() + [karteZelle].compactMap { $0.layer } }
    /// Ecken-Beschriftungen und Capture-Card-Bild (rechts unten) – je in ihrer Zelle (die Haufen liegen fest im Wirt)
    @discardableResult func inhalt(rein: Bool, beginn: Double, seitlich: Double?, sofort: Bool) -> Double {
        guard window != nil || Bewegung.spuren != nil else { return 0 }
        let teile = rasterZusatz.zellTeile(draussen: !rein) + [Bewegung.ZellTeil(karteZelle, art: .rechts)].compactMap { $0 }
        return Bewegung.zellen(teile, rein: rein, schirm: self, weg: (32 * raster.skala).rounded(), beginn: beginn, seitlich: seitlich, sofort: sofort)
    }
}


// MARK: - Live-Abgleich der Seite Quelle (28.11. spät)
// „Wenn sich an den Einstellungen etwas tut, ohne es zu sehen (Rückfall, Karte weg/da, Kartentest, Modus von selbst
// gewechselt), sollen sie sich sofort ändern und zu sehen sein.“ Die offene Seite Quelle zeigt immer den echten Stand:
// Meldungen der App (overlay.aktualisiere) und ein leichter Takt (0,5 s, nur Vergleich eines Textes) gleichen ab.
// Nachgeführt werden NUR die betroffenen Zeilen, an Ort und Stelle: Segment-Block gleitet, Schalter schiebt, Texte
// tauschen ihre Pixel – kein Neuaufbau, Scrollstand, Schweben und Fokus bleiben.

extension EinstellungsFenster {
    /// alles, wovon die Seite Quelle abhängt, als ein Text (billig: nur Werte lesen, keine Ansichten bauen)
    fileprivate func quelleSignatur() -> String {
        let d = daten, kt = d.kartentest
        let modi = d.modusListe
        var t: [String] = [d.quelle, d.geraete.map { $0.id + "=" + $0.name }.joined(separator: ","), d.geraetID ?? "-", "\(d.karteStartetNeu)",
                           modi.map(\.schluessel).joined(separator: ","), d.modusSchluessel ?? "-",
                           kt.laeuft ?? "-", kt.kurz ?? "-", kt.warnung ?? "-", kt.details ?? "-", kt.info ?? "-", kt.hdr ?? "-", "\(kt.anzahl)",
                           "\(d.direktMoeglich)/\(d.direktVersuch)/\(d.direkt)/\(d.hdr10)/\(d.hdrWeiss)/\(d.metalDa)/\(d.hochskalierung)/\(d.zwischenbilder)", d.direktZustand ?? "-", d.darstellung,
                           Konsole.gewaehlt, neustartMeldung.map { $0.text + "\($0.ok)" } ?? "-", "\(d.fernspiel != nil)/\(d.xboxspiel != nil)",
                           d.erkannt?.zeile ?? "-", "\(d.erkannt?.automatisch ?? true)", d.farbErkannt?.text ?? "-", "\(d.direktKannNeu)", d.erkannterBereich, "\(d.live.wartet)"]
        t += modi.map { m in kt.ergebnis(m).map { "\($0.status)\($0.fps)" } ?? "" }
        return t.joined(separator: "\u{1F}")
    }
    /// wovon die Zeile „Zielauflösung“ auf der Seite Bild abhängt (angebotene Ziele + was gerade gilt)
    fileprivate func bildSignatur() -> String {
        let d = daten
        guard d.hochskalierung != "normal" else { return "aus" }
        return HochZiel.angeboten(quellHoehe: d.quellHoehe).map(\.schluessel).joined(separator: ",") + "=" + (HochZiel.wirksam(d.hochZiel, quellHoehe: d.quellHoehe)?.schluessel ?? "auto")
    }
    fileprivate func starteAbgleich() {
        abgleichTakt?.invalidate(); abgleichTakt = nil
        guard !Bewegung.still else { return }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.window != nil, !self.neuGeplant else { return }
                Hauptfaden.ort("Einstellungen: Takt 0,5 s (Signatur Seite " + self.seite + ")")
                // Bild: Quelle wechselt die Auflösung (z. B. Karte 1080p → 4K) → angebotene MetalFX-Ziele weich nachführen
                if self.seite == "Bild" {
                    guard self.bildSignatur() != self.gebauteSignatur, Menue.offen == nil, NSEvent.pressedMouseButtons & 1 == 0 else { return }
                    Bewegung.ueberblende(self.scroll, dauer: Bewegung.schweben); self.baue(); return
                }
                guard self.seite == "Quelle" else { return }
                if self.abgleichSpaeter || self.quelleSignatur() != self.gebauteSignatur { self.abgleichen() }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        abgleichTakt = t
    }

    /// Werte haben sich geändert: Seite Quelle an Ort und Stelle nachführen (andere Seiten: wie bisher neu aufbauen)
    func abgleichen() {
        Hauptfaden.ort("Einstellungen: Abgleich Seite " + seite)
        guard seite == "Quelle", superview != nil, window != nil, !Bewegung.still else { baue(); return }
        // nicht unter einem offenen Aufklappmenü (seine Einträge gehören zum alten Stand) oder mitten im Klick – der Takt holt es nach
        if Menue.offen != nil || NSEvent.pressedMouseButtons & 1 != 0 { abgleichSpaeter = true; return }
        neuGeplant = false; abgleichSpaeter = false
        // (Abschnitte, die gerade ausblenden, zählen nicht mehr; Reihenfolge = Lage auf der Seite)
        let alt = dokument.subviews.filter { $0.alphaValue > 0.01 }.sorted { $0.frame.minY < $1.frame.minY }
        let kopfVorher = kopfUnter + "|" + kopfTitel
        let neu = seiteQuelle()
        let signatur = quelleSignatur()
        guard tauscheBloecke(alt: alt, neu: neu) else {
            // unbekannter Aufbau (z. B. Remote-Play-Seite mit eigenen Teilen): wie bisher weich neu aufbauen
            Bewegung.ueberblende(scroll, dauer: Bewegung.schweben); baue(); return
        }
        gebauteSignatur = signatur
        if kopfUnter + "|" + kopfTitel != kopfVorher { Bewegung.ueberblende(kopf, dauer: Bewegung.normal); kopf.needsDisplay = true; beschriftungen() }
        statusZeile.needsDisplay = true; karteText.needsDisplay = true
    }

    private func blockArt(_ v: NSView) -> String? {
        if let m = v as? EModul {
            let erwartet = m.stapel.count + (m.titel != nil ? (m.linien ? 2 : 1) : 0)
            guard m.subviews.count == erwartet, m.stapel.allSatisfy({ $0 is EZeile || ($0 is PunktAnsicht && $0.frame.height <= 1) }) else { return nil }
            return "M:" + (m.titel ?? "") + ":" + m.zeilen.map(\.titel).joined(separator: "|")
        }
        if let n = v as? ENotiz { return "N:" + n.schluessel }
        return nil
    }

    /// alte Abschnitte behalten, wo der neue Stand denselben Aufbau hat (nur Zeilen nachführen); neue blenden ein, alte aus,
    /// der Rest rückt weich nach. false = Aufbau unbekannt (nichts geändert)
    private func tauscheBloecke(alt: [NSView], neu: [NSView]) -> Bool {
        let altArt = alt.map(blockArt), neuArt = neu.map(blockArt)
        guard !altArt.contains(where: { $0 == nil }), !neuArt.contains(where: { $0 == nil }) else { return false }
        var frei = Array(alt.indices), ab = 0
        var paare: [(NSView?, NSView)] = []
        for (j, n) in neu.enumerated() {
            if let k = frei.firstIndex(where: { $0 >= ab && altArt[$0] == neuArt[j] }) {
                let i = frei.remove(at: k); ab = i + 1
                paare.append((alt[i], n))
            } else { paare.append((nil, n)) }
        }
        // weggefallene Abschnitte blenden aus (und gehen dann)
        for i in frei {
            let v = alt[i]
            Bewegung.blende(v, auf: 0, dauer: Bewegung.kurz)
            DispatchQueue.main.asyncAfter(deadline: .now() + Bewegung.kurz + 0.02) { [weak self, weak v] in
                guard let self, let v, v.superview === self.dokument, v.alphaValue < 0.01 else { return }
                v.removeFromSuperview()
            }
        }
        var y: CGFloat = 0
        for (a, n) in paare {
            let block: NSView
            if let a {
                if let ma = a as? EModul, let mn = n as? EModul {
                    var anders = false
                    for (za, zn) in zip(ma.zeilen, mn.zeilen) { if zeileTauschen(za, zn, in: ma) { anders = true } }
                    if anders {
                        let h = ma.stapeln(animiert: true)
                        if h != ma.frame.height { ma.frame.size.height = h; ma.needsDisplay = true }
                    }
                }
                block = a
                let ziel = NSPoint(x: 0, y: y)
                if a.frame.origin != ziel { NSAnimationContext.runAnimationGroup { c in c.duration = Bewegung.normal; c.timingFunction = Bewegung.kurve; a.animator().setFrameOrigin(ziel) } }
            } else {
                block = n
                n.frame.origin = NSPoint(x: 0, y: y)
                // vor den weggehenden einordnen, damit die Reihenfolge der Ansichten der Reihenfolge auf der Seite folgt
                dokument.addSubview(n)
                n.alphaValue = 0
                Bewegung.blende(n, auf: 1, dauer: Bewegung.normal)
            }
            y += block.frame.height
        }
        let hoehe = max(scroll.contentSize.height, y + 24)
        if dokument.frame.height != hoehe { dokument.frame.size.height = hoehe }
        aktualisiereRand()
        return true
    }

    /// eine Zeile nachführen; true = ihre Höhe hat sich geändert (Abschnitt neu stapeln)
    private func zeileTauschen(_ za: EZeile, _ zn: EZeile, in m: EModul) -> Bool {
        za.toolTip = zn.toolTip; za.steuer?.toolTip = zn.steuer?.toolTip
        if za.schluessel == zn.schluessel { _ = steuerUebernehmen(za.steuer, zn.steuer); return false }
        let gleicheForm = za.frame.size == zn.frame.size && za.texte.count == zn.texte.count
            && zip(za.texte, zn.texte).allSatisfy { $0.frame == $1.frame }
            && (za.steuer?.frame ?? .zero) == (zn.steuer?.frame ?? .zero)
        if gleicheForm {
            for (g0, g1) in zip(za.texte, zn.texte) { tauscheText(g0, g1.text, g1.farbe) }
            if !steuerUebernehmen(za.steuer, zn.steuer), let s1 = zn.steuer {
                // anderes Bedienteil (z. B. Knopf mit anderem Titel): nur dieses tauschen, weich übergeblendet
                Bewegung.ueberblende(za, dauer: Bewegung.normal)
                if let s0 = za.steuer { za.replaceSubview(s0, with: s1) } else { za.addSubview(s1) }
                za.steuer = s1
            }
            za.schluessel = zn.schluessel
            return false
        }
        // anderer Aufbau der Zeile (Hinweis jetzt zweizeilig …): die ganze Zeile tauscht, weich übergeblendet
        guard let i = m.stapel.firstIndex(of: za) else { return false }
        zn.frame.origin = za.frame.origin
        Bewegung.ueberblende(m, dauer: Bewegung.normal)
        m.replaceSubview(za, with: zn)
        m.stapel[i] = zn
        return zn.frame.height != za.frame.height
    }

    /// Text tauschen: nur wenige Zeichen anders (Sekunden, Zähler) → weich überblenden, sonst Pixel-Tausch
    private func tauscheText(_ g: GlasText, _ t: String, _ farbe: NSColor) {
        guard g.text != t || g.farbe != farbe else { return }
        let gemeinsam = zip(g.text, t).prefix { $0 == $1 }.count
        let fast = gemeinsam >= Int(Double(max(g.text.count, t.count)) * 0.6)
        let altBild: CGImage? = !fast && g.window != nil && Mikro.bewegt ? Mikro.bild(g.bounds.size, skala: Mikro.skala(g)) { g.draw(g.bounds) } : nil
        if fast || altBild == nil { Bewegung.ueberblende(g, dauer: Bewegung.normal) }
        g.text = t; g.farbe = farbe; g.needsDisplay = true
        if let altBild, let l = g.layer, let sv = g.superview, let z = Mikro.ebene(sv) {
            Bewegung.pixelTausch(zelle: z, neu: l, altBild: altBild, altRahmen: l.frame)
        }
    }

    /// Stand und Aktionen des neuen Bedienteils in das alte übernehmen (es bewegt sich dabei wie bei einem Klick).
    /// false = nicht übertragbar (andere Art, andere Titel bzw. Größe)
    private func steuerUebernehmen(_ a: NSView?, _ n: NSView?) -> Bool {
        switch (a, n) {
        case (nil, nil): return true
        case let (s0 as ESegment, s1 as ESegment):
            guard s0.titel == s1.titel, s0.frame.size == s1.frame.size else { return false }
            s0.wahl = s1.wahl; s0.an = s1.an
            if s0.gewaehlt != s1.gewaehlt { s0.gewaehlt = s1.gewaehlt }
            return true
        case let (s0 as ESchalter, s1 as ESchalter):
            s0.wechsel = s1.wechsel; s0.an = s1.an
            if s0.wert != s1.wert { s0.wert = s1.wert }
            return true
        case let (s0 as EAuswahl, s1 as EAuswahl):
            guard s0.frame.size == s1.frame.size else { return false }
            let vorher = s0.anzeige
            s0.eintraege = s1.eintraege; s0.gewaehlt = s1.gewaehlt; s0.platzhalter = s1.platzhalter; s0.wahl = s1.wahl
            if s0.anzeige != vorher { Bewegung.ueberblende(s0, dauer: Bewegung.normal) }
            s0.an = s1.an; s0.needsDisplay = true
            return true
        case let (s0 as EKnopf, s1 as EKnopf):
            guard s0.titel == s1.titel, s0.symbol == s1.symbol, s0.art == s1.art, s0.frame.size == s1.frame.size else { return false }
            s0.klick = s1.klick; s0.dauert = s1.dauert; s0.an = s1.an
            if s0.laeuft != s1.laeuft { s0.laeuft = s1.laeuft }
            return true
        default: return false
        }
    }

    fileprivate static func steuerSchluessel(_ v: NSView?) -> String {
        switch v {
        case nil: return "-"
        case let s as ESegment: return "S:" + s.titel.joined(separator: ",") + "=\(s.gewaehlt)/\(s.an)"
        case let s as ESchalter: return "W:\(s.wert)/\(s.an)"
        case let a as EAuswahl: return "A:" + a.eintraege.map(\.titel).joined(separator: ",") + "=\(a.gewaehlt ?? -1)/\(a.an)"
        case let k as EKnopf: return "K:" + k.titel + "/\(k.symbol ?? "")/\(k.an)/\(k.laeuft)/\(k.dauert)"
        default: return "?" + String(UInt(bitPattern: ObjectIdentifier(v!).hashValue))
        }
    }
}


// MARK: - Live-Ansicht für Bild und Farbe, Signal-Zelle, Erkennung (29.11.)

extension EinstellungsFenster {
    /// Live-Ansicht wäre hier sinnvoll (Bild/Farbe, Metal, ein Spielbild läuft, kein Start-/Zustands-Bildschirm dahinter)
    fileprivate var kompaktGrundsaetzlich: Bool {
        seite == "Bild" && daten.metalDa && daten.darstellung != "system" && !daten.live.wartet
            && overlay.statusAnsicht.superview == nil && overlay.startRahmen?() == nil
    }
    fileprivate var kompaktMoeglich: Bool { kompaktGrundsaetzlich && !kompaktAbgewaehlt }

    /// Panel weich in die Live-Ansicht (rechts, schmal) bzw. zurück: Index, Raster-Beschriftungen und Karten-Zelle blenden,
    /// das Felder-Panel gleitet, Grund/Linien/Unschärfe gehen weg (bzw. kommen wieder)
    fileprivate func stelleKompakt(animiert: Bool) {
        let neu = kompaktMoeglich
        guard neu != kompakt else { return }
        kompakt = neu
        let ziel = raster.umrechnen(neu ? EinstellungsFenster.kompaktRahmen : EinstellungsFenster.buehneRahmen)
        let index: [NSView] = [indexFlaeche, zu, markierung, statusZeile] + eintraege
        let aussen: [NSView] = [rasterZusatz, karteZelle, raster, kreuzeOben]
        // beim Öffnen (Einstellungen noch zu, z. B. E gleich wieder nach E→Q): sofort – die Öffnen-Bewegung (Hülle/gleite)
        // übernimmt; eine eigene Rahmen-Animation liefe gegen deren gleitP und ließe das Panel in einem Bild springen (29.11.)
        let ohne = !animiert || Bewegung.ruhig || Bewegung.still || window == nil || !overlay.feldOffen
        if !neu { for v in index + aussen { v.isHidden = false } }
        verweis.isHidden = !neu
        teilSchild.isHidden = !(neu && daten.vergleich)
        if ohne {
            buehne.frame = ziel
            for v in index + aussen { v.alphaValue = neu ? 0 : 1; v.isHidden = neu }
            if !neu { markierung.isHidden = !eintraege.contains(where: { $0.gewaehlt }) }
        } else {
            NSAnimationContext.runAnimationGroup({ c in
                c.duration = 0.42; c.timingFunction = Bewegung.kurve; c.allowsImplicitAnimation = true
                buehne.animator().frame = ziel
                for v in index + aussen { v.animator().alphaValue = neu ? 0 : 1 }
            }, completionHandler: { [weak self] in
                guard let self, self.kompakt == neu else { return }
                for v in index + aussen { v.isHidden = neu }
                if !neu { self.markierung.isHidden = !self.eintraege.contains(where: { $0.gewaehlt }) }
            })
            Bewegung.ueberblende(kopf, dauer: Bewegung.normal)
        }
        kopf.needsDisplay = true
        passeGrundAn()
        overlay.kompaktWechsel?()
    }

    /// kurzes Pixel-Leuchten über dem sichtbaren Spiel: zeigt, dass die Änderung schon wirkt
    fileprivate func pixelBlitz() {
        guard kompakt, !Bewegung.ruhig, !Bewegung.still, window != nil else { return }
        var r = bounds
        r.size.width = max(0, buehne.frame.minX + (buehne.frame.width * EinstellungsFenster.indexBreite / EinstellungsFenster.breite) - 24)
        blitz.frame = r
        blitz.isHidden = false
        blitz.leuchte()
    }

    /// Karte hat neu erkannt (Eingang, Modus, Farbe): Seite Quelle nachführen
    func erkanntGeaendert() { if seite == "Quelle" { abgleichen() } }

    /// Zelle „Fig. 04“ oben rechts: Live-Signal (Auflösung · Hz · HDR, Latenz, Takt der letzten 30 s); ohne Bild ruhige Pixel
    /// Signal-Zelle bei Remote Play (1.12.): Strom, Codec, Gesamt-Schätzung und Netz-Werte statt Karte → Bildschirm
    private func zeichneFernZelle(_ r: NSRect, _ l: OverlayLive, _ rp: FernWerte) {
        Raster.beschrift((l.route.isEmpty ? "REMOTE PLAY" : l.route.replacingOccurrences(of: " · VRR", with: "").uppercased()) + (rp.netzArt.isEmpty ? "" : " · " + rp.netzArt.uppercased()), x: 16, mitteY: 28)
        let fps = rp.bildFPS > 0 ? rp.bildFPS : l.kartenFPS
        Zeichnen.text("\(rp.aufloesung.isEmpty ? "—" : rp.aufloesung) · \(fps) fps", Raster.schrift(26, .light), Raster.text, x: 16, mitteY: 66)
        // Codec + HDR/SDR als Schild
        let schild = rp.codec.isEmpty ? (l.hdr ? "HDR" : "SDR") : rp.codec
        let sw = Zeichnen.groesse(schild, Raster.monoSchrift(10)).width + 14
        let sr = NSRect(x: 16, y: 92, width: sw, height: 18)
        Raster.rahmen(sr, Raster.rand)
        Zeichnen.text(schild, Raster.monoSchrift(10), Raster.text, x: sr.midX, mitteY: sr.midY, ausrichtung: 0.5)
        Raster.beschrift((l.hdr ? "HDR" : "SDR") + (rp.mbit > 0 ? " · \(komma(rp.mbit)) MBIT/S" : ""), x: sr.maxX + 10, mitteY: sr.midY)
        // Gesamt-Schätzung
        let g = rp.gesamt(anzeigeMs: l.latenzMs)
        let ms = g.map { "≈\(Int($0.rounded()))" } ?? "–"
        let mw = Zeichnen.groesse(ms, Raster.schrift(40, .ultraLight)).width
        Zeichnen.text(ms, Raster.schrift(40, .ultraLight), Raster.text, x: 16, mitteY: 150)
        Zeichnen.text("ms", Raster.schrift(13), E.neben, x: 16 + mw + 4, mitteY: 158)
        Raster.beschrift("NET + DECODE + SCREEN", x: 16, mitteY: 184)
        // Netz-Werte in vier Spalten: Ping, Jitter, Verlust, Dekodieren (Warnwerte gelb)
        let werte: [(String, String, Bool)] = [
            ("PING", rp.pingMs.map { FernWerte.ms($0) + " ms" } ?? "—", (rp.pingMs ?? 0) > 40),
            ("JITTER", rp.jitterMs.map { FernWerte.ms($0) + " ms" } ?? "—", (rp.jitterMs ?? 0) > 20),
            ("LOSS", rp.verlust.map { FernWerte.prozent($0) + "%" } ?? "—", (rp.verlust ?? 0) > 2),
            ("DECODE", rp.dekodierMs.map { FernWerte.ms($0) + " ms" } ?? "—", false),
        ]
        let gx: CGFloat = 16, gw = r.width - 32, sp = gw / 4
        Raster.linieH(x: gx, y: 206, breite: gw, Raster.rand)
        for (i, w) in werte.enumerated() {
            let x = gx + CGFloat(i) * sp
            Raster.beschrift(w.0, x: x, mitteY: 222, groesse: 9)
            Zeichnen.text(w.1, Raster.schrift(14, .light), w.2 ? E.gelb : Raster.text, x: x, mitteY: 242)
        }
    }

    fileprivate func zeichneSignalZelle(_ r: NSRect) {
        let l = daten.live
        let fuss = r.height - 20
        Raster.beschrift("Fig. 04 — Signal", x: 16, mitteY: fuss)
        Raster.beschrift(kartenAngabe(), x: r.width - 16, mitteY: fuss, ausrichtung: 1)
        guard !l.wartet, l.kartenFPS > 0 || l.signalHz > 0 else {
            Raster.beschrift("WAITING FOR A SIGNAL", x: 16, mitteY: 28)
            return
        }
        if let rp = l.rp { zeichneFernZelle(r, l, rp); return }
        Raster.beschrift(l.route.isEmpty ? "SIGNAL" : l.route.uppercased(), x: 16, mitteY: 28)
        let hz = l.signalHz > 0 ? l.signalHz : l.kartenFPS
        let aufl = l.aufloesung.isEmpty ? "—" : l.aufloesung
        Zeichnen.text("\(aufl) · \(hz) Hz", Raster.schrift(26, .light), Raster.text, x: 16, mitteY: 66)
        // HDR / SDR als kleines Schild, daneben die Bits
        let bits = l.hdr ? max(10, daten.farbErkannt?.bits ?? 10) : (daten.farbErkannt?.bits ?? 8)
        let schild = l.hdr ? "HDR" : "SDR"
        let sw = Zeichnen.groesse(schild, Raster.monoSchrift(10)).width + 14
        let sr = NSRect(x: 16, y: 92, width: sw, height: 18)
        if l.hdr { Raster.text.setFill(); sr.fill() } else { Raster.rahmen(sr, Raster.rand) }
        Zeichnen.text(schild, Raster.monoSchrift(10), l.hdr ? E.tinte : Raster.text, x: sr.midX, mitteY: sr.midY, ausrichtung: 0.5)
        Raster.beschrift("\(bits)-BIT", x: sr.maxX + 10, mitteY: sr.midY)
        // Latenz
        let ms = l.latenzMs > 0 ? "\(Int(l.latenzMs.rounded()))" : "–"
        let mw = Zeichnen.groesse(ms, Raster.schrift(40, .ultraLight)).width
        Zeichnen.text(ms, Raster.schrift(40, .ultraLight), Raster.text, x: 16, mitteY: 150)
        Zeichnen.text("ms", Raster.schrift(13), E.neben, x: 16 + mw + 4, mitteY: 158)
        Raster.beschrift("CARD → SCREEN", x: 16, mitteY: 184)
        // Takt: je Sekunde eine Pixel-Säule (Höhe = Bilder/s im Verhältnis zur Signalrate), Einbrüche hell
        let werte = Array(l.verlauf.suffix(30))
        guard !werte.isEmpty else { return }
        let gx: CGFloat = 16, gw = r.width - 32, gy: CGFloat = 206, gh: CGFloat = 52
        let spalte = (gw / 30).rounded(.down), luecke: CGFloat = 2, zelle: CGFloat = 4
        Raster.linieH(x: gx, y: gy + gh, breite: gw, Raster.rand)
        let soll = CGFloat(max(1, hz))
        for (i, v) in werte.enumerated() {
            let x = gx + CGFloat(30 - werte.count + i) * spalte
            let n = Int((min(1, CGFloat(v) / soll) * gh / (zelle + 1)).rounded())
            let einbruch = CGFloat(v) < soll * 0.9
            (einbruch ? E.gelb : Raster.text.withAlphaComponent(i == werte.count - 1 ? 1 : 0.55)).setFill()
            for k in 0..<n { NSRect(x: x, y: gy + gh - 2 - CGFloat(k + 1) * (zelle + 1) + 1, width: spalte - luecke, height: zelle).fill() }
        }
    }
}

/// „‹ All settings“ im Kopf der Live-Ansicht
fileprivate final class EVerweis: EKlick {
    let titel: String
    init(_ titel: String) {
        self.titel = titel
        super.init(frame: NSRect(x: 0, y: 0, width: 150, height: 30))
        setAccessibilityRole(.button); setAccessibilityLabel(titel)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func druckWirkung(_ unten: Bool) {}
    override func zeichne() {
        let ink = schwebt || gedrueckt ? Raster.text : E.neben
        let m = bounds.midY.rounded(), dx: CGFloat = schwebt ? -2 : 0
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 13 + dx, y: m - 4)); p.line(to: NSPoint(x: 9 + dx, y: m)); p.line(to: NSPoint(x: 13 + dx, y: m + 4))
        p.lineWidth = Raster.haar; ink.setStroke(); p.stroke()
        Raster.beschrift(titel.uppercased(), x: 22, mitteY: m, farbe: ink)
        if schwebt { Raster.linieH(x: 22, y: m + 9, breite: Zeichnen.groesse(titel.uppercased(), Raster.monoSchrift(10)).width, Raster.text) }
    }
}

/// gerastertes Leuchten (Pixel-Gitter), blendet kurz auf und ab – nur Ebene, klickt nicht
fileprivate final class BlitzRaster: NSView {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.opacity = 0; setAccessibilityElement(false) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func draw(_ r: NSRect) {
        let s: CGFloat = 16, g: CGFloat = 2
        NSColor.white.withAlphaComponent(0.42).setFill()
        var y = (bounds.minY + s / 2).rounded()
        var zeile = 0
        while y < bounds.maxY {
            var x = (bounds.minX + (zeile % 2 == 0 ? s / 2 : s)).rounded()
            while x < bounds.maxX { NSRect(x: x, y: y, width: g, height: g).fill(); x += s * 2 }
            y += s; zeile += 1
        }
    }
    func leuchte() {
        needsDisplay = true
        guard let l = layer else { return }
        Mikro.spiele(l, "opacity", [Float(l.presentation()?.opacity ?? 0), 1, 0], zeiten: [0, 0.18, 1], dauer: 0.55, name: "blitz") { [weak self] in
            if self?.layer?.animation(forKey: "blitz") == nil { self?.isHidden = true }
        }
    }
}


/// Equalizer-Feld: 10 Bänder als Pixel-Säulen ab der 0-dB-Linie (±12 dB), dahinter das Live-Spektrum als blasse Pixel;
/// Ziehen stellt ein Band (0,5-dB-Schritte), Doppelklick setzt es auf 0, Schweben zeigt den Wert
fileprivate final class EEqualizer: Steuer {
    private(set) var werte: [Float]
    var aendert: ((Int, Float, Bool) -> Void)?
    private var spek: [Float] = Array(repeating: -100, count: 10)
    private var zieht: Int?
    private var schwebBand: Int? { didSet { if schwebBand != oldValue { needsDisplay = true } } }
    private let rand: CGFloat = 30, oben: CGFloat = 20, unten: CGFloat = 22
    init(_ werte: [Float], an: Bool, breite: CGFloat) {
        self.werte = werte.count == 10 ? werte : Array(repeating: 0, count: 10)
        super.init(frame: NSRect(x: 0, y: 0, width: breite, height: 196))
        translatesAutoresizingMaskIntoConstraints = true
        self.an = true
        aktiv = an
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityRole(.group); setAccessibilityLabel("Equalizer bands")
    }
    required init?(coder: NSCoder) { fatalError() }
    /// EQ wirkt (sonst Säulen grau)
    var aktiv = true { didSet { needsDisplay = true } }
    private var flaeche: NSRect { NSRect(x: rand, y: oben, width: bounds.width - rand, height: bounds.height - oben - unten) }
    private var spalte: CGFloat { flaeche.width / 10 }
    private func y(_ db: Float) -> CGFloat { flaeche.midY - CGFloat(db / TonEQEinstellung.grenzeDB) * flaeche.height / 2 }
    private func db(_ y: CGFloat) -> Float {
        let v = Float((flaeche.midY - y) / (flaeche.height / 2)) * TonEQEinstellung.grenzeDB
        return max(-TonEQEinstellung.grenzeDB, min(TonEQEinstellung.grenzeDB, (v * 2).rounded() / 2))
    }
    private func band(_ x: CGFloat) -> Int? { x < rand - 6 ? nil : max(0, min(9, Int((x - rand) / spalte))) }

    /// neues Spektrum (dBFS je Band): Anstieg sofort, Abfall weich – neu gezeichnet wird nur bei sichtbarer Änderung
    func spektrum(_ neu: [Float]) {
        guard neu.count >= 10 else { return }
        var anders = false
        for i in 0..<10 {
            let v = neu[i].isFinite ? max(-100, neu[i]) : -100
            let z = v > spek[i] ? v : max(v, spek[i] - 1.8)
            if abs(z - spek[i]) > 0.4 { anders = true }
            spek[i] = z
        }
        if anders { setNeedsDisplay(flaeche) }
    }
    func setze(_ i: Int, _ v: Float) { werte[i] = v; needsDisplay = true }

    override func zeichne() {
        let f = flaeche, sp = spalte
        // Raster: ±12, ±6 als Haarlinie, 0 dB heller
        for dbw: Float in [12, 6, 0, -6, -12] {
            let yy = y(dbw).rounded()
            Raster.linieH(x: f.minX, y: yy, breite: f.width, dbw == 0 ? NSColor.white.withAlphaComponent(0.32) : Raster.rand)
            if dbw.truncatingRemainder(dividingBy: 12) == 0 {
                Raster.beschrift(dbw > 0 ? "+12" : (dbw < 0 ? "−12" : "0"), x: rand - 8, mitteY: yy, ausrichtung: 1, groesse: 9, farbe: NSColor.white.withAlphaComponent(0.32))
            }
        }
        let zelle: CGFloat = 4, fuge: CGFloat = 2
        for i in 0..<10 {
            let x0 = (f.minX + CGFloat(i) * sp).rounded()
            let bw = (sp - 10).rounded(.down)
            let xm = x0 + ((sp - bw) / 2).rounded()
            // Spektrum dahinter (−90 … 0 dBFS über die ganze Höhe), blasse Pixel
            let anteil = max(0, min(1, CGFloat((spek[i] + 90) / 90)))
            let n = Int((anteil * f.height / (zelle + fuge)).rounded(.down))
            NSColor.white.withAlphaComponent(0.07).setFill()
            for k in 0..<n { NSRect(x: xm, y: f.maxY - CGFloat(k + 1) * (zelle + fuge) + fuge, width: bw, height: zelle).fill() }
            if n > 0 { NSColor.white.withAlphaComponent(0.16).setFill(); NSRect(x: xm, y: f.maxY - CGFloat(n) * (zelle + fuge) + fuge, width: bw, height: zelle).fill() }
            // Band: Pixel ab 0 dB bis zum Wert
            let v = werte[i], y0 = y(0), y1 = y(v)
            let hell = zieht == i || schwebBand == i
            let farbe = aktiv ? (hell ? Raster.text : Raster.text.withAlphaComponent(0.78)) : NSColor.white.withAlphaComponent(0.3)
            farbe.setFill()
            let schritte = Int((abs(y1 - y0) / (zelle + fuge)).rounded())
            for k in 0..<schritte {
                let yy = v > 0 ? y0 - CGFloat(k + 1) * (zelle + fuge) + fuge : y0 + CGFloat(k) * (zelle + fuge) + fuge
                NSRect(x: xm + 3, y: yy.rounded(), width: bw - 6, height: zelle).fill()
            }
            // Griff
            let g = NSRect(x: xm, y: (y1 - 1.5).rounded(), width: bw, height: 3)
            (aktiv ? Raster.text : NSColor.white.withAlphaComponent(0.4)).setFill(); g.fill()
            if hell {
                let t = (v > 0 ? "+" : (v < 0 ? "−" : "")) + String(format: v.truncatingRemainder(dividingBy: 1) == 0 ? "%.0f" : "%.1f", abs(v))
                Raster.beschrift(t, x: x0 + sp / 2, mitteY: 9, ausrichtung: 0.5, farbe: Raster.text)
            }
            Raster.beschrift(TonEQEinstellung.bandNamen[i], x: x0 + sp / 2, mitteY: bounds.height - 9, ausrichtung: 0.5, groesse: 9, farbe: hell ? Raster.text : NSColor.white.withAlphaComponent(0.42))
        }
    }
    override func mouseMoved(with e: NSEvent) { if zieht == nil { schwebBand = band(punkt(e).x) } }
    override func mouseExited(with e: NSEvent) { super.mouseExited(with: e); if zieht == nil { schwebBand = nil } }
    override func mouseDown(with e: NSEvent) {
        guard an, let i = band(punkt(e).x) else { return }
        if e.clickCount >= 2 { werte[i] = 0; zieht = nil; needsDisplay = true; aendert?(i, 0, true); return }
        zieht = i; schwebBand = i
        werte[i] = db(punkt(e).y); needsDisplay = true
        aendert?(i, werte[i], false)
    }
    override func mouseDragged(with e: NSEvent) {
        guard let i = zieht else { return }
        let v = db(punkt(e).y)
        if v != werte[i] { werte[i] = v; needsDisplay = true; aendert?(i, v, false) }
    }
    override func mouseUp(with e: NSEvent) {
        guard let i = zieht else { return }
        zieht = nil; needsDisplay = true
        aendert?(i, werte[i], true)
    }
}
