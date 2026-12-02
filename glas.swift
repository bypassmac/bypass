// glas.swift – Milchglas-Look: Glas-Karten mit weichen Ecken, einfache Glas-Bedienteile.
// Alles wird selbst gezeichnet (draw/zeichne), Layout mit festen Rahmen. Nur die Unschärfe kommt von NSVisualEffectView.
import AppKit

// MARK: - Stil

enum GlasStil {
    static let rKarte: CGFloat = 44
    static let rKachel: CGFloat = 24
    static let innen: CGFloat = 32
    static let neben = NSColor.white.withAlphaComponent(0.86)
    static let klein = NSColor.white.withAlphaComponent(0.14)
    static let kleinSchwebt = NSColor.white.withAlphaComponent(0.22)
    static let kleinRand = NSColor.white.withAlphaComponent(0.22)
    static let kartenRand = NSColor.white.withAlphaComponent(0.18)
    static let dunkel = Stil.farbe(0x15161A)
    static let blass = NSColor.white.withAlphaComponent(0.34)
    /// Farbe der leuchtenden Punkte (ud "glasAkzent": weiss | gruen | bernstein)
    static var akzent: NSColor {
        switch ud.string(forKey: "glasAkzent") {
        case "gruen": return Stil.akzent
        case "bernstein": return Stil.farbe(0xFFD27A)
        default: return .white
        }
    }
    static func titel() -> NSFont { Stil.schrift(24, .medium) }
    static func gruppe() -> NSFont { Stil.schrift(16, .medium) }
    static func unter() -> NSFont { Stil.schrift(14) }
    static func wert() -> NSFont { Stil.schrift(19, .medium) }
    static func beschriftung() -> NSFont { Stil.schrift(12.5) }
    static func knopf() -> NSFont { Stil.schrift(14.5, .medium) }
}

// MARK: - Weiche Ecken

enum GlasPfad {
    /// Rechteck mit weichen Ecken (Kurve läuft länger in die Kante aus als ein Kreisbogen)
    static func weich(_ r: NSRect, radius: CGFloat) -> NSBezierPath {
        let p = NSBezierPath()
        let rr = min(eckig(radius), min(r.width, r.height) / 2)
        let e = min(rr * 1.28, min(r.width, r.height) / 2)   // Strecke, ab der die Ecke beginnt
        let k = rr * 0.62                                     // Zug der Kontrollpunkte
        let (x0, y0, x1, y1) = (r.minX, r.minY, r.maxX, r.maxY)
        p.move(to: NSPoint(x: x0 + e, y: y0))
        p.line(to: NSPoint(x: x1 - e, y: y0))
        p.curve(to: NSPoint(x: x1, y: y0 + e), controlPoint1: NSPoint(x: x1 - e + k, y: y0), controlPoint2: NSPoint(x: x1, y: y0 + e - k))
        p.line(to: NSPoint(x: x1, y: y1 - e))
        p.curve(to: NSPoint(x: x1 - e, y: y1), controlPoint1: NSPoint(x: x1, y: y1 - e + k), controlPoint2: NSPoint(x: x1 - e + k, y: y1))
        p.line(to: NSPoint(x: x0 + e, y: y1))
        p.curve(to: NSPoint(x: x0, y: y1 - e), controlPoint1: NSPoint(x: x0 + e - k, y: y1), controlPoint2: NSPoint(x: x0, y: y1 - e + k))
        p.line(to: NSPoint(x: x0, y: y0 + e))
        p.curve(to: NSPoint(x: x0 + e, y: y0), controlPoint1: NSPoint(x: x0, y: y0 + e - k), controlPoint2: NSPoint(x: x0 + e - k, y: y0))
        p.close()
        return p
    }
    static func pille(_ r: NSRect) -> NSBezierPath { NSBezierPath(roundedRect: r, xRadius: eckig(r.height / 2), yRadius: eckig(r.height / 2)) }
    /// echte Pille (nur für Schalter)
    static func rund(_ r: NSRect) -> NSBezierPath { NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2) }
    static func maske(_ radius: CGFloat) -> NSImage {
        let k = ceil(radius * 1.3) + 1
        let g = NSSize(width: k * 2 + 2, height: k * 2 + 2)
        let bild = NSImage(size: g, flipped: false) { r in
            NSColor.black.setFill(); weich(r, radius: radius).fill(); return true
        }
        bild.capInsets = NSEdgeInsets(top: k, left: k, bottom: k, right: k)
        bild.resizingMode = .stretch
        return bild
    }
}

// MARK: - Glas-Karte

/// Milchglas-Karte über dem Spielbild. Inhalt kommt in `inhalt` (gespiegelt, Rahmen-Layout).
final class GlasKarte: NSView {
    enum Art { case milch, rauch }
    let inhalt = Flipped()
    let radius: CGFloat
    var art: Art { didSet { decke.needsDisplay = true } }
    private let effekt = NSVisualEffectView()
    private let decke: GlasDecke
    /// nur für Vorschau-Bilder: unscharfes Bild des ganzen Fensters (die Effekt-Ansicht zeichnet außerhalb eines Fensters nichts)
    static var vorschau: CGImage?
    init(radius: CGFloat = GlasStil.rKarte, art: Art = .milch) {
        self.radius = radius; self.art = art
        decke = GlasDecke(radius: radius)
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        effekt.material = .hudWindow; effekt.blendingMode = .withinWindow; effekt.state = .active
        effekt.appearance = Stil.dunkel; effekt.maskImage = GlasPfad.maske(radius)
        decke.karte = self
        for v in [effekt, decke, inhalt] as [NSView] { v.frame = bounds; v.autoresizingMask = [.width, .height]; addSubview(v) }
        effekt.isHidden = GlasKarte.vorschau != nil
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
}

private final class GlasDecke: NSView {
    let radius: CGFloat
    weak var karte: GlasKarte?
    init(radius: CGFloat) { self.radius = radius; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) {
        let pfad = GlasPfad.weich(bounds, radius: radius)
        NSGraphicsContext.saveGraphicsState()
        pfad.addClip()
        if let bild = GlasKarte.vorschau {
            // Vorschau: Ausschnitt des unscharfen Hintergrunds selbst malen
            let oben: NSView = sequence(first: self as NSView, next: { $0.superview }).reversed().first ?? self
            let inOben = convert(bounds, to: oben)
            let sk = CGFloat(bild.width) / oben.bounds.width
            let quelle = CGRect(x: inOben.minX * sk, y: (oben.isFlipped ? inOben.minY : oben.bounds.height - inOben.maxY) * sk,
                                width: inOben.width * sk, height: inOben.height * sk)
            if let teil = bild.cropping(to: quelle) { NSImage(cgImage: teil, size: bounds.size).draw(in: bounds) }
            NSColor.black.withAlphaComponent(0.30).setFill(); bounds.fill()
        }
        let rauch = karte?.art == .rauch
        let unten = rauch ? Stil.farbe(0x1C1A22, 0.55) : NSColor.black.withAlphaComponent(0.12)
        unten.setFill(); bounds.fill(using: .sourceOver)
        NSGradient(starting: NSColor.white.withAlphaComponent(rauch ? 0.05 : 0.13), ending: NSColor.white.withAlphaComponent(rauch ? 0.0 : 0.03))?.draw(in: bounds, angle: 90)
        NSGraphicsContext.restoreGraphicsState()
        let rand = GlasPfad.weich(bounds.insetBy(dx: 0.5, dy: 0.5), radius: radius - 0.5)
        rand.lineWidth = 1; GlasStil.kartenRand.setStroke(); rand.stroke()
    }
}

// MARK: - Zeichen-Ansicht

/// Ansicht, die nur eine Zeichen-Closure ausführt
final class PunktAnsicht: Flipped {
    var zeichne: (NSRect) -> Void
    /// nur Zeichnung (Haarlinie obenauf, Schild): Maus und Klicks gehen an die Ansichten darunter
    var durchlaessig = false
    init(_ r: NSRect, zeichne: @escaping (NSRect) -> Void) { self.zeichne = zeichne; super.init(frame: r) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) { Raster.mitHaar(self) { zeichne(bounds) } }
    override func hitTest(_ p: NSPoint) -> NSView? { durchlaessig ? nil : super.hitTest(p) }
}

/// ruhiger dunkler Grund, solange noch kein Spielbild läuft
enum GlasGrund {
    static func zeichne(_ r: NSRect) {
        Stil.farbe(0x0B0C10).setFill(); r.fill()
        for (x, y, rad, f) in [(0.28, 0.32, 0.55, Stil.farbe(0x3A4A78, 0.35)), (0.76, 0.70, 0.50, Stil.farbe(0x6A5020, 0.30))] {
            let m = NSPoint(x: r.minX + r.width * x, y: r.minY + r.height * y), rr = max(r.width, r.height) * rad
            NSGradient(starting: f, ending: f.withAlphaComponent(0))?.draw(fromCenter: m, radius: 0, toCenter: m, radius: rr, options: [])
        }
    }
}

// MARK: - Bedienteile

/// Textknopf als Pille (gewählt = weiß mit dunkler Schrift)
final class GlasPille: KlickSteuer {
    var titel: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var gewaehlt = false { didSet { if gewaehlt != oldValue { Bewegung.ueberblende(self) }; needsDisplay = true } }
    var unterstrichen = false
    init(_ titel: String) { self.titel = titel; super.init(frame: .zero); setAccessibilityRole(.button); setAccessibilityLabel(titel) }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: Zeichnen.groesse(titel, GlasStil.knopf()).width + 36, height: 44) }
    override func zeichne() {
        if unterstrichen {
            let a: [NSAttributedString.Key: Any] = [.font: GlasStil.knopf(), .foregroundColor: NSColor.white.withAlphaComponent(schwebt ? 1 : 0.92), .underlineStyle: NSUnderlineStyle.single.rawValue]
            let g = (titel as NSString).size(withAttributes: a)
            (titel as NSString).draw(at: NSPoint(x: bounds.maxX - g.width, y: bounds.midY - g.height / 2), withAttributes: a)
            return
        }
        let p = GlasPfad.pille(bounds.insetBy(dx: 0.5, dy: 0.5))
        if gewaehlt { NSColor.white.withAlphaComponent(gedrueckt ? 0.85 : 1).setFill(); p.fill() }
        else { (schwebt ? GlasStil.kleinSchwebt : GlasStil.klein).setFill(); p.fill(); GlasStil.kleinRand.setStroke(); p.lineWidth = 1; p.stroke() }
        Zeichnen.text(titel, GlasStil.knopf(), gewaehlt ? GlasStil.dunkel : .white, x: bounds.midX, mitteY: bounds.midY, ausrichtung: 0.5)
    }
}

/// runder Symbol-Knopf 44 × 44
final class GlasSymbolKnopf: KlickSteuer {
    private let symbol: String
    init(_ symbol: String, _ hilfe: String) {
        self.symbol = symbol
        super.init(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
        toolTip = hilfe; setAccessibilityRole(.button); setAccessibilityLabel(hilfe)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: 44, height: 44) }
    override func zeichne() {
        let p = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        (schwebt ? GlasStil.kleinSchwebt : GlasStil.klein).setFill(); p.fill(); GlasStil.kleinRand.setStroke(); p.stroke()
        Zeichnen.symbol(symbol, 15, .semibold, .white, mitte: NSPoint(x: bounds.midX, y: bounds.midY))
    }
}

/// Kachel in einer Karte: oben optional eine Grafik (in Schriftfarbe), darunter Name und optional zweite Zeile
final class GlasKachel: KlickSteuer {
    var titel: String { didSet { needsDisplay = true } }
    var unter: String? { didSet { needsDisplay = true } }
    var gewaehlt = false { didSet { if gewaehlt != oldValue { Bewegung.ueberblende(self) }; needsDisplay = true } }
    private let grafikHoehe: CGFloat
    private let grafik: ((NSRect, NSColor) -> Void)?
    init(titel: String, unter: String? = nil, grafikHoehe: CGFloat = 0, grafik: ((NSRect, NSColor) -> Void)? = nil) {
        self.titel = titel; self.unter = unter; self.grafikHoehe = grafikHoehe; self.grafik = grafik
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        setAccessibilityRole(.button); setAccessibilityLabel(titel)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func zeichne() {
        let p = GlasPfad.weich(bounds.insetBy(dx: 0.5, dy: 0.5), radius: GlasStil.rKachel)
        if gewaehlt { NSColor.white.withAlphaComponent(gedrueckt ? 0.85 : 1).setFill(); p.fill() }
        else { (schwebt ? GlasStil.kleinSchwebt : GlasStil.klein).setFill(); p.fill(); GlasStil.kleinRand.setStroke(); p.lineWidth = 1; p.stroke() }
        let f = gewaehlt ? GlasStil.dunkel : NSColor.white
        if let grafik {
            let g = NSRect(x: bounds.midX - 42, y: 16, width: 84, height: grafikHoehe)
            grafik(g, f)
            Zeichnen.text(titel, GlasStil.knopf(), f, x: bounds.midX, mitteY: g.maxY + 18, ausrichtung: 0.5)
        } else {
            let mitte = unter == nil ? bounds.midY : bounds.midY - 10
            Zeichnen.text(titel, GlasStil.knopf(), f, x: 16, mitteY: mitte)
            if let unter { Zeichnen.text(unter, GlasStil.beschriftung(), gewaehlt ? GlasStil.dunkel : GlasStil.neben, x: 16, mitteY: mitte + 21) }
        }
    }
}

/// einfache Textzeile (gezeichnet)
final class GlasText: Flipped {
    /// Zahl rollt (28.11.): beim Klick auf einen Regler gleitet der neue Wert von unten herein, der alte nach oben hinaus
    var text: String { didSet { if text != oldValue { if Mikro.rollen != 0 { rolle(alt: oldValue, hoch: Mikro.rollen > 0) }; needsDisplay = true } } }
    var schrift: NSFont, farbe: NSColor, ausrichtung: CGFloat
    init(_ text: String, _ schrift: NSFont, _ farbe: NSColor = .white, ausrichtung: CGFloat = 0) {
        self.text = text; self.schrift = schrift; self.farbe = farbe; self.ausrichtung = ausrichtung
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) {
        let ab = NSMutableParagraphStyle(); ab.lineBreakMode = .byWordWrapping
        ab.alignment = ausrichtung == 0.5 ? .center : (ausrichtung == 1 ? .right : .left)
        (text as NSString).draw(with: bounds, options: [.usesLineFragmentOrigin], attributes: [.font: schrift, .foregroundColor: farbe, .paragraphStyle: ab])
    }
    private func rolle(alt: String, hoch: Bool) {
        guard let sv = superview, let l = Mikro.ebene(self), let sl = Mikro.ebene(sv), !Bewegung.ruhig else { return }
        let ab = NSMutableParagraphStyle(); ab.lineBreakMode = .byWordWrapping
        ab.alignment = ausrichtung == 0.5 ? .center : (ausrichtung == 1 ? .right : .left)
        let b = bounds, f = schrift, c = farbe
        guard let bild = Mikro.bild(b.size, skala: Mikro.skala(self), { (alt as NSString).draw(with: b, options: [.usesLineFragmentOrigin], attributes: [.font: f, .foregroundColor: c, .paragraphStyle: ab]) }) else { return }
        let g = CALayer()
        g.actions = Mikro.ohneAktion
        g.contents = bild; g.contentsGravity = .resize
        g.frame = Mikro.rahmen(frame, in: sv)
        sl.addSublayer(g)
        let d = (b.height * 0.7).rounded() * (hoch ? 1 : -1)
        let oben = Mikro.oben(sl)   // Ebenen-y nach oben = minus in gespiegelten Ebenen
        Mikro.spiele(g, "transform", [CATransform3DIdentity, CATransform3DMakeTranslation(0, d * oben, 0)].map { NSValue(caTransform3D: $0) }, dauer: 0.2, name: "rollAlt")
        Mikro.spiele(g, "opacity", [1, 0], dauer: 0.16, name: "rollAltO") { g.removeFromSuperlayer() }
        let selbst = l.transform
        Mikro.spiele(l, "transform", [CATransform3DConcat(selbst, CATransform3DMakeTranslation(0, -d * oben, 0)), selbst].map { NSValue(caTransform3D: $0) }, dauer: 0.22, name: "rollNeu")
        Mikro.spiele(l, "opacity", [0, 1], dauer: 0.2, name: "rollNeuO")
    }
    func hoehe(breite: CGFloat) -> CGFloat {
        ceil((text as NSString).boundingRect(with: NSSize(width: breite, height: 1000), options: [.usesLineFragmentOrigin], attributes: [.font: schrift]).height)
    }
}

// eckig(_:) steht seit dem Raster-Look in raster.swift (immer 0)

// MARK: - Bewegung (Wunsch 26.11.: jede Bedienung sanft animiert, macOS-artig)

/// Gemeinsame Animationen der Oberfläche. Nur Ebenen-Animationen bzw. alphaValue – der Endzustand der Ansichten bleibt
/// unverändert (Vorschau-Bilder sehen gleich aus). Das Spielbild (Metal) wird nie berührt.
enum Bewegung {
    static let kurz = 0.18, normal = 0.25, schweben = 0.15
    /// sanftes Auslaufen (wie eine weiche Feder ohne Überschwingen)
    static let kurve = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
    static let weg = CAMediaTimingFunction(controlPoints: 0.4, 0, 1, 1)
    /// „Bewegung reduzieren“ (System oder App): nur kurze Überblendungen
    static var ruhig: Bool { ruhigTest || (!ruhigAus && (Stil.ruhig || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) }
    /// Kontaktbogen (--mikro): „Bewegung reduzieren“ vorführen, ohne die Einstellung zu ändern
    static var ruhigTest = false
    /// Vorschau-Bilder: gar keine Animation
    static var still: Bool { GlasKarte.vorschau != nil }
    private static var nr = 0

    private static func ebene(_ v: NSView) -> CALayer? {
        guard !still, v.window != nil else { return nil }
        v.wantsLayer = true; return v.layer
    }
    /// Skalierung um die Mitte der Ebene (unabhängig vom Ankerpunkt), AUF die eigene Transformation der Ebene.
    /// Wichtig (27.11., „geht kleiner auf und popt größer auf“): AppKit legt die Skalierung einer Ansicht mit eigenen
    /// bounds (z. B. die Einstellungen-Bühne, logisch 760 × 622, im Fenster ×1,5 … ×3) in layer.transform. Eine absolute
    /// Animation überschrieb das – die Karte lief in logischer Größe auf und sprang am Ende auf die echte.
    static func skala(_ l: CALayer, _ s: CGFloat) -> CATransform3D {
        let b = l.bounds, ap = l.anchorPoint
        let dx = (0.5 - ap.x) * b.width, dy = (0.5 - ap.y) * b.height
        let um = CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(dx, dy, 0), s, s, 1), -dx, -dy, 0)
        return CATransform3DConcat(um, l.transform)
    }
    private static func skaliere(_ l: CALayer, von: CGFloat, nach: CGFloat, dauer: Double, kurve k: CAMediaTimingFunction, bleibt: Bool) -> Int {
        nr += 1
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = skala(l, von); a.toValue = skala(l, nach); a.duration = dauer; a.timingFunction = k
        if bleibt { a.fillMode = .forwards; a.isRemovedOnCompletion = false }
        a.setValue(nr, forKey: "nr")
        l.add(a, forKey: "bewegungSkala")
        return nr
    }

    /// Öffnen: Deckkraft 0 → 1 und (ohne „Bewegung reduzieren“) Größe 0,96 → 1 – `skaliert` ist z. B. nur die Karte.
    /// Bildschirme mit Raster (GrundBildschirm): nur ihr Panel blendet/skaliert, der Seiteninhalt gleitet in seine Zellen
    /// Tab-Menü im Spiel aus dem Nichts / ins Nichts: sehr kurz (28.11.: „viel schneller, man macht das ja ingame“)
    static let imSpiel: Double = 0.1, imSpielZu: Double = 0.07
    static func oeffne(_ v: NSView, skaliert: NSView? = nil, dauer: Double = normal) {
        guard !still else { v.alphaValue = 1; return }
        v.layer?.removeAnimation(forKey: "bewegungDeck")
        guard let l = ebene(v) else {
            v.alphaValue = 0
            NSAnimationContext.runAnimationGroup { c in c.duration = ruhig ? kurz : dauer; c.timingFunction = kurve; v.animator().alphaValue = 1 }
            return
        }
        if let g = v as? GrundBildschirm { oeffneGrund(v, g, dauer: dauer); return }
        if let ts = v as? TeilSchirm { oeffneTeile(v, ts, skaliert: skaliert, dauer: dauer); return }
        // als Ebenen-Animation (statt NSAnimationContext): gleiche Kurve, aber auch in den Prüfbildern sichtbar
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.removeAnimation(forKey: "opacity")
        v.alphaValue = 1
        haenge(l, "opacity", [NSNumber(value: Float(0)), NSNumber(value: Float(1))], dauer: ruhig ? kurz : dauer, kurve: kurve, name: "bewegungDeck")
        if !ruhig, let s = ebene(skaliert ?? v) {
            haenge(s, "transform", [NSValue(caTransform3D: skala(s, 0.96)), NSValue(caTransform3D: s.transform)], dauer: dauer, kurve: kurve, name: "bewegungSkala")
        }
        CATransaction.commit()
    }
    /// Tab-Menü (TeilSchirm): Panel + eigene Linien blenden auf, die Texte setzen sich aus Pixeln zusammen
    private static func oeffneTeile(_ v: NSView, _ ts: TeilSchirm, skaliert: NSView?, dauer: Double) {
        let teile = ts.blendTeile
        for t in teile { _ = ebene(t); t.layer?.removeAnimation(forKey: "bewegungDeck"); t.alphaValue = 0 }
        ts.texte(rein: false, beginn: 0, sofort: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        v.layer?.removeAnimation(forKey: "bewegungDeck"); v.layer?.removeAnimation(forKey: "opacity")
        v.alphaValue = 1
        for t in teile { deckkraft(t, [0, 1], [0, 1], dauer: ruhig ? kurz : dauer, kurve: kurve) }
        if !ruhig, let s = ebene(skaliert ?? v) {
            haenge(s, "transform", [NSValue(caTransform3D: skala(s, 0.96)), NSValue(caTransform3D: s.transform)], dauer: dauer, kurve: kurve, name: "bewegungSkala")
        }
        ts.texte(rein: true, beginn: dauer < 0.15 ? 0 : 0.06, sofort: dauer < 0.15)
        CATransaction.commit()
    }
    private static func schliesseTeile(_ v: NSView, _ ts: TeilSchirm, skaliert z: NSView, dauer: Double, fertig: @escaping () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var abschluss: () -> Void = {}; if spuren == nil { CATransaction.setCompletionBlock { abschluss() } }
        v.layer?.removeAnimation(forKey: "bewegungDeck"); v.layer?.removeAnimation(forKey: "opacity")
        v.alphaValue = 1
        for t in ts.blendTeile where ebene(t) != nil {
            let a = sichtbareDeckkraft(t)
            t.layer?.removeAnimation(forKey: "bewegungDeck")
            deckkraft(t, [a, 0], [0, 1], dauer: dauer, kurve: weg)
        }
        var meine = -1
        if !ruhig, let s = ebene(z) {
            meine = haenge(s, "transform", [NSValue(caTransform3D: skala(s, 1)), NSValue(caTransform3D: skala(s, 0.97))], dauer: dauer, kurve: weg, bleibt: true, name: "bewegungSkala")
        }
        ts.texte(rein: false, beginn: 0, sofort: dauer < 0.15)
        let ende = { fertig(); entferne(z.layer, "bewegungSkala", wenn: meine) }
        if spuren != nil { abschluesse?.append(ende) } else { abschluss = ende }
        CATransaction.commit()
    }
    /// Panel (+ Begleiter) gleichmäßig auf `anteil` um die Mitte des Panels (Wirt = Eltern-Ansicht des Bildschirms)
    private static func panelSkala(_ v: NSView, _ teile: [NSView], _ anteil: CGFloat) -> [(CALayer, CATransform3D)] {
        guard !ruhig, let w = v.superview, let z = teile.first, let r = rahmen(z, in: w) else { return [] }
        let d = (1 - anteil) / 2
        return verwandlungen(z, mit: Array(teile.dropFirst()), nach: r.insetBy(dx: r.width * d, dy: r.height * d), wirt: w) ?? []
    }
    private static func oeffneGrund(_ v: NSView, _ g: GrundBildschirm, dauer: Double) {
        let teile = g.panelTeile
        // erst alles Sichtbare auf Anfang (der Bildschirm steht noch auf 0), dann in einem Zug Deckkraft 1 + Bewegung
        for t in teile { t.layer?.removeAnimation(forKey: "bewegungDeck"); t.alphaValue = 0 }
        g.inhalt(rein: false, beginn: 0, sofort: true)
        let liste = panelSkala(v, teile, 0.96)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        v.layer?.removeAnimation(forKey: "opacity")
        v.alphaValue = 1
        for t in teile where ebene(t) != nil { deckkraft(t, [0, 1], [0, 1], dauer: ruhig ? kurz : dauer, kurve: kurve) }
        for (l, t) in liste { haenge(l, "transform", [NSValue(caTransform3D: t), NSValue(caTransform3D: l.transform)], dauer: dauer, kurve: kurve, name: "bewegungSkala") }
        // seitlicher Inhalt erst, wenn das Panel steht (Abfolge, phaseSeite)
        g.inhalt(rein: true, beginn: 0.04, seitlich: ruhig ? 0 : dauer - phaseUeberlapp, sofort: false)
        CATransaction.commit()
    }
    /// Schließen (schneller): Deckkraft → 0, leicht kleiner; `fertig` danach (Ansicht entfernen)
    static func schliesse(_ v: NSView, skaliert: NSView? = nil, dauer: Double = kurz, fertig: @escaping () -> Void) {
        guard !still, v.window != nil else { fertig(); return }
        let z = skaliert ?? v
        if let g = v as? GrundBildschirm, ebene(v) != nil { schliesseGrund(v, g, dauer: dauer, fertig: fertig); return }
        if let ts = v as? TeilSchirm, ebene(v) != nil { schliesseTeile(v, ts, skaliert: z, dauer: dauer, fertig: fertig); return }
        if let l = ebene(v) {
            // Ebenen-Animation (auch in den Prüfbildern sichtbar)
            let a = sichtbareDeckkraft(v)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Abschluss-Block VOR den Animationen setzen: er wartet nur auf danach angehängte (28.11.: hinterher gesetzt lief er sofort – Bewegung weg)
            var abschluss: () -> Void = {}; if spuren == nil { CATransaction.setCompletionBlock { abschluss() } }
            l.removeAnimation(forKey: "bewegungDeck"); l.removeAnimation(forKey: "opacity")
            v.alphaValue = 0
            let nd = haenge(l, "opacity", [NSNumber(value: Float(a)), NSNumber(value: Float(0))], dauer: dauer, kurve: weg, name: "bewegungDeck")
            var meine = -1
            if !ruhig, let s = ebene(z) {
                meine = haenge(s, "transform", [NSValue(caTransform3D: skala(s, 1)), NSValue(caTransform3D: skala(s, 0.97))], dauer: dauer, kurve: weg, bleibt: true, name: "bewegungSkala")
            }
            let ende = {
                fertig()
                entferne(z.layer, "bewegungSkala", wenn: meine)
                entferne(l, "bewegungDeck", wenn: nd)
            }
            if spuren != nil { abschluesse?.append(ende) } else { abschluss = ende }
            CATransaction.commit()
            return
        }
        if let l = v.layer, l.animation(forKey: "bewegungDeck") != nil { v.alphaValue = sichtbareDeckkraft(v); l.removeAnimation(forKey: "bewegungDeck") }
        var meine = -1
        if !ruhig, let l = ebene(z) { meine = skaliere(l, von: 1, nach: 0.97, dauer: dauer, kurve: weg, bleibt: true) }
        NSAnimationContext.runAnimationGroup({ c in c.duration = dauer; c.timingFunction = weg; v.animator().alphaValue = 0 }, completionHandler: {
            fertig()
            if let l = z.layer, l.animation(forKey: "bewegungSkala")?.value(forKey: "nr") as? Int == meine { l.removeAnimation(forKey: "bewegungSkala") }
        })
    }
    /// Bildschirm mit Raster schließt: Panel blendet aus und wird etwas kleiner, der Seiteninhalt gleitet aus seinen
    /// Zellen; der Bildschirm selbst blendet nicht (Linien und Grund stehen im Wirt). `fertig`, wenn alles draußen ist.
    private static func schliesseGrund(_ v: NSView, _ g: GrundBildschirm, dauer: Double, fertig: @escaping () -> Void) {
        let teile = g.panelTeile
        let liste = panelSkala(v, teile, 0.97)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Abschluss-Block VOR den Animationen setzen: er wartet nur auf danach angehängte (28.11.: hinterher gesetzt lief er sofort – Bewegung weg)
        var abschluss: () -> Void = {}; if spuren == nil { CATransaction.setCompletionBlock { abschluss() } }
        if let l = v.layer, l.animation(forKey: "bewegungDeck") != nil { l.removeAnimation(forKey: "bewegungDeck") }
        v.alphaValue = 1
        // Abfolge (phaseSeite): erst gleitet der seitliche Inhalt in den Kasten, dann schließt das Panel
        seitlichBewegt = false
        g.inhalt(rein: false, beginn: 0, seitlich: 0, sofort: false)
        let vl = !ruhig && seitlichBewegt ? phaseSeite - phaseUeberlapp : 0
        var deck: [(NSView, Int)] = []
        for t in teile {
            let a = sichtbareDeckkraft(t)
            t.layer?.removeAnimation(forKey: "bewegungDeck")
            deck.append((t, deckkraft(t, [a, 0], [0, 1], dauer: dauer, beginn: vl, kurve: weg)))
        }
        var nummern: [(CALayer, Int)] = []
        for (l, t) in liste {
            let von = l.presentation()?.transform ?? l.transform
            nummern.append((l, haenge(l, "transform", [NSValue(caTransform3D: von), NSValue(caTransform3D: t)], dauer: dauer, beginn: vl, kurve: weg, bleibt: true, name: "bewegungSkala")))
        }
        let ende = {
            fertig()
            for (l, n) in nummern { entferne(l, "bewegungSkala", wenn: n) }
            panelZurueck(deck)
        }
        if spuren != nil { abschluesse?.append(ende) } else { abschluss = ende }
        CATransaction.commit()
    }
    /// nach dem Weggehen: Panel-Teile wieder auf 1 (der Bildschirm ist dann entfernt; die Einstellungen werden wiederverwendet) –
    /// nur, wenn seitdem keine neue Bewegung sie übernommen hat
    private static func panelZurueck(_ deck: [(NSView, Int)]) {
        for (t, n) in deck {
            guard letzteDeck[ObjectIdentifier(t)] == n else { continue }
            letzteDeck[ObjectIdentifier(t)] = nil
            t.layer?.removeAnimation(forKey: "bewegungDeck")
            t.alphaValue = 1
        }
    }
    // MARK: Verwandeln (27.11.: Tab ↔ E ↔ Q – EIN Fenster ändert seine Form, keine Überblendung)
    //
    // Unter beiden Panels läuft eine flache „Hülle“ (Panel-Fläche + Haarlinie) vom alten auf den neuen Rahmen – sie trägt
    // die durchgehende Form. Die Panels selbst laufen gleichmäßig skaliert mit (Mitte folgt der Hülle): das alte blendet
    // früh aus, das neue spät ein. Alles nur Ebenen-Animationen, kein Neu-Layout je Bild.
    //
    // Sprung-Fehler (27.11., „Tab-Menü springt von oben in die Position“): die Rahmen wurden über Ansichts-Koordinaten
    // gerechnet, die Verschiebung aber im Raum der Eltern-Ebene angewandt. Hatte die Eltern-Ansicht (SpielMenue,
    // gespiegelt) noch keine eigene Ebene, hing das Panel erst an der (ungespiegelten) Wirt-Ebene und kam beim nächsten
    // Zeichnen unter die gespiegelte – das y der Verschiebung kippte. Jetzt: Eltern bekommen vorher eine Ebene, und
    // Rahmen wie Mitte kommen aus dem Ebenenbaum selbst (CALayer.convert kennt Spiegelung und Bühnen-Skalierung).

    static let verwandeln = 0.38
    /// Messlauf (--wechsel-echt): nach jedem erzwungenen Abschluss des Ebenenbaums – was dann schon auf dem Bildschirm stünde
    static var flushBeobachter: (() -> Void)?
    /// Prüfbilder (--wechsel-bilder): Animationen nicht anhängen, nur als Spuren sammeln (vorschau.swift wertet sie aus)
    static var spuren: [Spur]?
    /// Prüfbilder: „Bewegung reduzieren“ des Systems übergehen
    static var ruhigAus = false
    struct Spur {
        let ebene: CALayer; let pfad: String; let werte: [Any]; let zeiten: [Double]; let kurve: CAMediaTimingFunction; let dauer: Double
        /// Verzögerung (s) ab dem Auslösen; bis dahin gilt der erste Wert
        var beginn = 0.0
        var name = ""
    }

    @discardableResult
    private static func haenge(_ l: CALayer, _ pfad: String, _ werte: [Any], zeiten: [Double]? = nil, dauer: Double, beginn: Double = 0, ab t0: CFTimeInterval? = nil,
                               kurve k: CAMediaTimingFunction, bleibt: Bool = false, name: String) -> Int {
        nr += 1
        let z = zeiten ?? (0..<werte.count).map { Double($0) / Double(max(1, werte.count - 1)) }
        if spuren != nil { spuren?.append(Spur(ebene: l, pfad: pfad, werte: werte, zeiten: z, kurve: k, dauer: dauer, beginn: beginn, name: name)); return nr }
        let a: CAPropertyAnimation
        if werte.count == 2 && zeiten == nil {
            let b = CABasicAnimation(keyPath: pfad); b.fromValue = werte[0]; b.toValue = werte[1]; a = b
        } else {
            let f = CAKeyframeAnimation(keyPath: pfad); f.values = werte; f.keyTimes = z.map { NSNumber(value: $0) }; a = f
        }
        a.duration = dauer; a.timingFunction = k
        if bleibt { a.fillMode = .forwards; a.isRemovedOnCompletion = false }
        if beginn > 0 {
            // bis zum Beginn gilt schon der erste Wert (sonst stünde die Ebene so lange auf ihrem Endwert)
            // `ab`: gemeinsamer Nullpunkt (Hülle + Masken + Inhalte einer verzögerten Abfolge laufen so auf das Bild gleich)
            a.beginTime = l.convertTime(t0 ?? CACurrentMediaTime(), from: nil) + beginn
            a.fillMode = bleibt ? .both : .backwards
        }
        a.setValue(nr, forKey: "nr")
        l.add(a, forKey: name)
        return nr
    }
    // MARK: Zellen (28.11., „die Linien bleiben fest, der Inhalt verschwindet und kommt – animiert, nicht überblendet“)
    //
    // Seiteninhalte der Raster-Bildschirme (Ecken-Beschriftungen, „Zuletzt gespielt“, Tipps, Fig.-Bilder, Pixel-Haufen)
    // sitzen je in einer Zelle, die an den Haarlinien abschneidet. Rein/raus verschiebt nur den Inhalt der Zelle
    // (sublayerTransform der Zellen-Ebene): er gleitet aus der Zelle hinaus bzw. in sie hinein, zum näheren Rand des
    // Bildschirms (obere Hälfte nach oben, untere nach unten). Deckkraft nur ganz am Ende des Hinausgleitens bzw. ganz am
    // Anfang des Hereingleitens, damit nichts stehen bleibt. Der Endstand steht in der Ebene selbst (kein Füllmodus),
    // die Animation läuft vom gerade sichtbaren Stand aus. „Bewegung reduzieren“: sofort.

    static let zelleRaus = 0.22, zelleRein = 0.32, zelleStaffel = 0.04
    /// seitliche Zellen (linke/rechte Spalte, aus dem bzw. in den Kasten) laufen etwa so lange wie die Hülle; stehende nur Deckkraft
    static let zelleSeitlichRein = 0.26, zelleSeitlichRaus = 0.26, zelleFest = 0.34
    /// Abfolge (28.11. spät, „die Seiten-Animationen erst, wenn das Fenster seine Größe fertig geändert hat“):
    /// Seiteninhalt (linke/rechte Spalte) und Größenänderung der Hülle laufen NACHEINANDER – wächst das Fenster, gleitet
    /// erst der Seiteninhalt in den Kasten, dann wächst die Hülle; schrumpft es, erst die Hülle, dann kommt der neue
    /// Seiteninhalt heraus. Phase je ≈ 0,26 s, höchstens `phaseUeberlapp` Überlappung.
    static let phaseSeite = zelleSeitlichRein, phaseUeberlapp = 0.03
    /// zuletzt in `zellen`: bewegte sich dabei wirklich eine seitliche Zelle (sonst muss niemand auf sie warten)
    private(set) static var seitlichBewegt = false
    /// eine Zelle: ihre Ebene (schneidet ab) und – falls sie zu einer Ansicht gehört – die Ansicht (Deckkraft über alphaValue)
    /// Weg einer Zelle (28.11. abends, „rechts bleibt, was gleich ist; der Rest kommt aus dem Kasten“):
    /// `auto` = zum näheren oberen/unteren Rand (Ecken-Beschriftungen); `links` = linke Spalte: kommt aus der linken Kante
    /// des Panels (x = 360) nach links heraus bzw. gleitet nach rechts in sie zurück; `rechts` = rechte Spalte: aus der
    /// rechten Kante (x = 840) nach rechts heraus bzw. nach links zurück; `fest` = steht still (Pixel-Haufen), nur Deckkraft
    enum ZellArt { case auto, links, rechts, fest }
    struct ZellTeil {
        let ebene: CALayer
        weak var ansicht: NSView?
        var art: ZellArt = .auto
        /// Text (Bild-Ebene in der Zelle): zerfällt in Pixel bzw. setzt sich aus ihnen zusammen, statt zu gleiten (29.11.)
        var schild: CALayer?
        var text: String?
        init(ebene: CALayer, ansicht: NSView? = nil, art: ZellArt = .auto, schild: CALayer? = nil, text: String? = nil) {
            self.ebene = ebene; self.ansicht = ansicht; self.art = art; self.schild = schild; self.text = text
        }
        init?(_ v: NSView, art: ZellArt = .auto) {
            guard v.window != nil || spuren != nil else { return nil }
            if v.layer == nil { v.wantsLayer = true }
            guard let l = v.layer else { return nil }
            ebene = l; ansicht = v; self.art = art
        }
        var deckkraft: CGFloat {
            get { ansicht?.alphaValue ?? CGFloat(ebene.opacity) }
            nonmutating set { if let a = ansicht { a.alphaValue = newValue } else { ebene.opacity = Float(newValue) } }
        }
    }
    /// „nach unten auf dem Bildschirm“ im eigenen Raum der Ebene (kennt Spiegelung und Skalierung aller Eltern)
    private static func unten(in l: CALayer) -> CGPoint {
        var w = l; while let s = w.superlayer { w = s }
        let a = l.convert(CGPoint.zero, from: w), b = l.convert(CGPoint(x: 0, y: -1), from: w)
        let d = CGPoint(x: b.x - a.x, y: b.y - a.y), n = max(1e-6, hypot(d.x, d.y))
        return CGPoint(x: d.x / n, y: d.y / n)
    }
    /// „nach rechts auf dem Bildschirm“ im eigenen Raum der Ebene
    private static func rechts(in l: CALayer) -> CGPoint {
        var w = l; while let s = w.superlayer { w = s }
        let a = l.convert(CGPoint.zero, from: w), b = l.convert(CGPoint(x: 1, y: 0), from: w)
        let d = CGPoint(x: b.x - a.x, y: b.y - a.y), n = max(1e-6, hypot(d.x, d.y))
        return CGPoint(x: d.x / n, y: d.y / n)
    }
    /// liegt die Ebene in der unteren Hälfte von `schirm`?
    private static func unterhalb(_ l: CALayer, _ schirm: CALayer) -> Bool {
        let p = schirm.convert(CGPoint(x: l.bounds.midX, y: l.bounds.midY), from: l)
        let u = unten(in: schirm)
        return (p.x - schirm.bounds.midX) * u.x + (p.y - schirm.bounds.midY) * u.y > 0
    }
    /// Zellen rein/raus; `weg`: Weg in Bildschirm-Punkten. Rückgabe: Dauer bis zum Ende der letzten Zelle (s)
    @discardableResult
    static func zellen(_ teile: [ZellTeil], rein: Bool, schirm: NSView, weg d: CGFloat, beginn b0: Double = 0, seitlich bs: Double? = nil, sofort: Bool = false) -> Double {
        seitlichBewegt = false
        guard !still, !teile.isEmpty, let sl = schirm.layer else { return 0 }
        let seitlich = teile.filter { $0.art == .links || $0.art == .rechts }.count
        let schritt = min(zelleStaffel, 0.16 / Double(max(1, teile.count - seitlich - 1)))
        var ende = 0.0
        var n = -1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for t in teile {
            let l = t.ebene
            // Texte (29.11., „die Texte sollen nicht neu angeordnet werden – sie zerfallen in Pixel und kommen wieder“):
            // an Ort und Stelle, keine Bewegung. Neuer Text erst, wenn der alte zerfallen ist; seitliche mit ihrer Phase
            if let s = t.schild, t.art != .fest {
                if !sofort { huellenMaske(l) }
                l.removeAnimation(forKey: "zelleT")
                l.sublayerTransform = CATransform3DIdentity
                let seite = t.art != .auto
                var b = seite ? (bs ?? b0) : b0
                if rein && !seite { b = max(b, pixelRaus - 0.03) }
                // gleicher Text an gleicher Stelle im anderen Bildschirm (z. B. „@bypass“ in E und Q): steht einfach still
                if !sofort && !ruhig && !still, let text = t.text, !text.isEmpty, gleicherText(text, s, l, rein) { continue }
                ende = max(ende, b + pixel(s, zelle: l, rein: rein, beginn: b, sofort: sofort))
                continue
            }
            let draussen: CATransform3D
            var dauer = rein ? zelleRein : zelleRaus
            var b = b0
            switch t.art {
            case .auto:
                let u = unten(in: l), s: CGFloat = unterhalb(l, sl) ? 1 : -1
                draussen = CATransform3DMakeTranslation(u.x * s * d, u.y * s * d, 0)
                n += 1; b = b0 + schritt * Double(n)
            case .links, .rechts:
                // ganz hinter die Kante zum Panel (um die eigene Breite): die Zelle schneidet dort ab – er kommt aus dem Kasten
                let r = rechts(in: l), s: CGFloat = t.art == .links ? 1 : -1, w = l.bounds.width
                draussen = CATransform3DMakeTranslation(r.x * s * w, r.y * s * w, 0)
                dauer = rein ? zelleSeitlichRein : zelleSeitlichRaus
                b = bs ?? b0
            case .fest:
                draussen = CATransform3DIdentity
                dauer = zelleFest
            }
            // Reihenfolge (28.11. abends, „das Fenster ist unter der Animation“): kein Seiteninhalt über der Hülle bzw. dem Panel
            if !sofort { huellenMaske(l) }
            let laeuft = l.animation(forKey: "zelleT") != nil || l.animation(forKey: "zelleO") != nil
            let istDraussen = t.deckkraft < 0.5
            let p = l.presentation()
            let vonT = laeuft ? (p?.sublayerTransform ?? l.sublayerTransform) : (istDraussen ? draussen : CATransform3DIdentity)
            let vonO = laeuft ? CGFloat(p?.opacity ?? l.opacity) : (istDraussen ? 0 : 1)
            l.removeAnimation(forKey: "zelleT"); l.removeAnimation(forKey: "zelleO")
            let nachT = rein ? CATransform3DIdentity : draussen
            l.sublayerTransform = nachT
            t.deckkraft = rein ? 1 : 0
            if sofort || ruhig || (!laeuft && istDraussen != rein) { continue }   // steht schon so
            if t.art == .links || t.art == .rechts, abs(vonT.m41 - nachT.m41) + abs(vonT.m42 - nachT.m42) > 0.5 { seitlichBewegt = true }
            if t.art == .fest {
                // steht still: nur Deckkraft (gleichmäßig über die Dauer), keine Bewegung
                haenge(l, "opacity", [NSNumber(value: Float(vonO)), NSNumber(value: Float(rein ? 1 : 0))], dauer: dauer, beginn: b, kurve: CAMediaTimingFunction(name: .linear), name: "zelleO")
                ende = max(ende, b + dauer)
                continue
            }
            haenge(l, "sublayerTransform", [NSValue(caTransform3D: vonT), NSValue(caTransform3D: nachT)], dauer: dauer, beginn: b, kurve: kurve, name: "zelleT")
            let seite = t.art != .auto
            // seitlich: die Zelle schneidet an der Panel-Kante ab – voll deckend herausgleiten, erst ganz am Ende des Zurückgleitens aus
            let o: [CGFloat] = rein ? [vonO, 1, 1] : [vonO, vonO, 0]
            haenge(l, "opacity", o.map { NSNumber(value: Float($0)) }, zeiten: rein ? [0, seite ? 0.08 : 0.3, 1] : [0, seite ? 0.9 : 0.72, 1], dauer: dauer, beginn: b, kurve: kurve, name: "zelleO")
            ende = max(ende, b + dauer)
        }
        CATransaction.commit()
        return ende
    }
    // MARK: Pixel-Zerfall der Texte (29.11.)
    //
    // Kleine Texte (Ecken-Beschriftungen, Fig.-Beschriftungen, gemeinsame Fußzeile, Beschriftung am Tab-Menü) blenden nicht:
    // der alte Text zerfällt in 4-pt-Pixel (je Stufe ein Zehntel, Reihenfolge fest gemischt), dann setzt sich der neue
    // im selben Muster zusammen. Billig: je Textgröße 11 kleine Masken-Bilder (ein Pixel je Zelle, „nearest“ vergrößert),
    // die Maske der Text-Ebene wechselt sie mit einer diskreten Bild-Animation – nichts wird je Bild neu gezeichnet.
    // „Bewegung reduzieren“: sofort. Prüfbilder (render(in:) kennt keine Masken): fertig maskierte Bilder als Spur.

    static let pixelRaus = 0.18, pixelRein = 0.22, pixelStufen = 10
    static let pixelKante: CGFloat = 4
    private struct PixelMaske { let bilder: [CGImage]; let schwelle: [Int]; let spalten: Int; let zeilen: Int }
    private static var pixelMasken: [String: PixelMaske] = [:]
    private struct PixelLauf {
        let nr: Int; let stufen: [Int]; let schritt: Double; let start: CFTimeInterval; let nach: Int
        func anteil(_ t: CFTimeInterval) -> CGFloat {
            guard t >= start else { return CGFloat(stufen[0]) / CGFloat(pixelStufen) }
            let i = Int((t - start) / max(1e-6, schritt))
            return CGFloat(i < stufen.count ? stufen[i] : nach) / CGFloat(pixelStufen)
        }
    }
    private static var pixelLaeufe: [ObjectIdentifier: PixelLauf] = [:]
    private static let ohneAktion: [String: CAAction] = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "frame": NSNull(),
                                                         "opacity": NSNull(), "hidden": NSNull(), "contentsScale": NSNull(), "mask": NSNull()]
    /// Messlauf: wie viel des Texts gerade zu sehen ist (0 … 1)
    static func pixelSichtbar(_ s: CALayer) -> CGFloat { pixelLaeufe[ObjectIdentifier(s)]?.anteil(CACurrentMediaTime()) ?? 1 }
    /// Messlauf: wie oft ein Text beim Wechsel stehen blieb (gleicher Text an gleicher Stelle)
    private(set) static var gleicheTexte = 0

    private static func pixelMaske(_ spalten: Int, _ zeilen: Int, saat: Int) -> PixelMaske {
        let key = "\(spalten)x\(zeilen)#\(saat)"
        if let m = pixelMasken[key] { return m }
        let n = spalten * zeilen, N = pixelStufen
        // fest gemischte Reihenfolge (splitmix64), über den Rang gleichmäßig auf die Stufen verteilt
        let zufall = (0..<n).map { i -> UInt64 in
            var x = UInt64(i) &* 0x9E3779B97F4A7C15 &+ UInt64(saat + 1) &* 0xD1B54A32D192ED03
            x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9; x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
            return x ^ (x >> 31)
        }
        var schwelle = [Int](repeating: N, count: n)
        for (rang, i) in (0..<n).sorted(by: { zufall[$0] < zufall[$1] }).enumerated() { schwelle[i] = 1 + rang * N / max(1, n) }
        var bilder: [CGImage] = []
        let farbraum = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        for k in 0...N {
            var d = [UInt8](repeating: 0, count: n * 4)
            for i in 0..<n where schwelle[i] <= k { d[i * 4] = 255; d[i * 4 + 1] = 255; d[i * 4 + 2] = 255; d[i * 4 + 3] = 255 }
            if let q = CGDataProvider(data: Data(d) as CFData),
               let b = CGImage(width: spalten, height: zeilen, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: spalten * 4, space: farbraum,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: q, decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
                bilder.append(b)
            }
        }
        let m = PixelMaske(bilder: bilder, schwelle: schwelle, spalten: spalten, zeilen: zeilen)
        if pixelMasken.count > 400 { pixelMasken.removeAll() }
        pixelMasken[key] = m
        return m
    }
    /// Prüfbilder: Text-Bild mit Stufe k der Maske (nur ganze Zellen sichtbar)
    private static func gebacken(_ bild: CGImage, _ m: PixelMaske, stufe k: Int, groesse g: CGSize) -> CGImage? {
        let w = bild.width, h = bild.height
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let p = ctx.data else { return bild }
        ctx.draw(bild, in: CGRect(x: 0, y: 0, width: w, height: h))
        let d = p.bindMemory(to: UInt8.self, capacity: w * h * 4)
        let sx = Double(g.width) / Double(w) / Double(pixelKante), sy = Double(g.height) / Double(h) / Double(pixelKante)
        for y in 0..<h {
            let zr = min(m.zeilen - 1, Int(Double(y) * sy))
            for x in 0..<w {
                let zs = min(m.spalten - 1, Int(Double(x) * sx))
                if m.schwelle[zr * m.spalten + zs] > k { let o = (y * w + x) * 4; d[o] = 0; d[o + 1] = 0; d[o + 2] = 0; d[o + 3] = 0 }
            }
        }
        return ctx.makeImage()
    }
    /// Text-Ebene `s` zerfällt (rein = false) bzw. setzt sich zusammen; `zelle`: ihre Zelle (Deckkraft = Endstand, 0 erst
    /// wenn der Text ganz zerfallen ist). Läuft schon ein Zerfall, geht es von seinem sichtbaren Stand aus weiter.
    /// `von`: Ausgangsstand, falls nichts läuft (sonst aus der Zelle). Rückgabe: Dauer ab `beginn` (s)
    @discardableResult
    static func pixel(_ s: CALayer, zelle z: CALayer?, rein: Bool, von v0: CGFloat? = nil, beginn b: Double = 0, sofort: Bool = false,
                      saat: Int? = nil, nachher: (() -> Void)? = nil) -> Double {
        let id = ObjectIdentifier(s), jetzt = CACurrentMediaTime()
        let f0: CGFloat = pixelLaeufe[id]?.anteil(jetzt) ?? v0 ?? (z.map { $0.isHidden || $0.opacity < 0.5 ? 0 : 1 } ?? 1)
        nr += 1; let n = nr
        pixelLaeufe[id] = nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        s.mask?.removeAnimation(forKey: "pixelM"); s.removeAnimation(forKey: "pixelC"); z?.removeAnimation(forKey: "zelleO")
        if spuren != nil { spuren?.removeAll { ($0.ebene === s && $0.name == "pixelC") || (z != nil && $0.ebene === z && $0.name == "zelleO") } }
        let N = pixelStufen
        let k0 = min(N, max(0, Int((f0 * CGFloat(N)).rounded()))), k1 = rein ? N : 0
        guard !sofort, !ruhig, !still, k0 != k1, s.bounds.width > 0.5, s.bounds.height > 0.5 else {
            s.mask = nil; z?.opacity = rein ? 1 : 0
            nachher?(); return 0
        }
        let spalten = max(1, Int((s.bounds.width / pixelKante).rounded(.up))), zeilen = max(1, Int((s.bounds.height / pixelKante).rounded(.up)))
        let m = pixelMaske(spalten, zeilen, saat: saat ?? Int(UInt(bitPattern: ObjectIdentifier(s).hashValue) >> 4 % 6))
        guard m.bilder.count == N + 1 else { s.mask = nil; z?.opacity = rein ? 1 : 0; nachher?(); return 0 }
        let folge = [k0] + (rein ? Array((k0 + 1)...N) : Array((0...(k0 - 1)).reversed()))
        let schritt = (rein ? pixelRein : pixelRaus) / Double(N)
        let dauer = schritt * Double(folge.count)
        z?.opacity = rein ? 1 : 0
        // hinaus: die Zelle bleibt sichtbar, bis der letzte Pixel weg ist (Endstand 0 steht in der Ebene)
        if !rein, let z { haenge(z, "opacity", [1, 1, 0].map { NSNumber(value: Float($0)) }, zeiten: [0, 0.995, 1], dauer: b + dauer, kurve: CAMediaTimingFunction(name: .linear), name: "zelleO") }
        if spuren != nil {
            guard let basis = s.contents, CFGetTypeID(basis as CFTypeRef) == CGImage.typeID else { nachher?(); return dauer }
            let bild = basis as! CGImage
            let werte: [Any] = folge.map { gebacken(bild, m, stufe: $0, groesse: s.bounds.size) ?? bild }
            let zeiten = (0..<werte.count).map { Double($0) / Double(max(1, werte.count - 1)) }
            spuren?.append(Spur(ebene: s, pfad: "contents", werte: werte, zeiten: zeiten, kurve: CAMediaTimingFunction(name: .linear), dauer: dauer, beginn: b, name: "pixelC"))
            abschluesse?.append { s.contents = basis; nachher?() }
            return dauer
        }
        let mk = CALayer()
        mk.actions = ohneAktion
        mk.frame = CGRect(x: s.bounds.minX, y: s.bounds.minY, width: CGFloat(spalten) * pixelKante, height: CGFloat(zeilen) * pixelKante)
        mk.contentsGravity = .resize; mk.magnificationFilter = .nearest; mk.minificationFilter = .nearest
        mk.contents = m.bilder[k1]
        s.mask = mk
        let a = CAKeyframeAnimation(keyPath: "contents")
        a.values = folge.map { m.bilder[$0] }
        a.keyTimes = (0...folge.count).map { NSNumber(value: Double($0) / Double(folge.count)) }
        a.calculationMode = .discrete
        a.duration = dauer
        if b > 0 { a.beginTime = s.convertTime(jetzt, from: nil) + b }
        a.fillMode = .backwards
        mk.add(a, forKey: "pixelM")
        pixelLaeufe[id] = PixelLauf(nr: n, stufen: folge, schritt: schritt, start: jetzt + b, nach: k1)
        DispatchQueue.main.asyncAfter(deadline: .now() + b + dauer + 0.03) {
            guard pixelLaeufe[id]?.nr == n else { return }
            pixelLaeufe[id] = nil
            CATransaction.begin(); CATransaction.setDisableActions(true)
            if s.mask === mk { s.mask = nil }
            CATransaction.commit()
            nachher?()
        }
        return dauer
    }
    /// Text wechselt an Ort und Stelle (z. B. Fußzeile „E / Esc“ → „Q / Esc“): das alte Bild zerfällt als eigene Ebene, das neue
    /// (schon in `neu`) setzt sich im selben Muster zusammen
    static func pixelTausch(zelle z: CALayer, neu e: CALayer, altBild: Any, altRahmen: CGRect) {
        guard !still, !ruhig else { return }
        let saat = Int(UInt(bitPattern: ObjectIdentifier(e).hashValue) >> 4 % 6)
        // war der alte Text selbst erst halb da (schneller Wechsel E → Q → E), zerfällt er von dort aus
        let alt = pixelSichtbar(e)
        pixelLaeufe[ObjectIdentifier(e)] = nil   // der neue Text beginnt bei 0, nicht beim Stand des alten
        defer { pixel(e, zelle: nil, rein: true, von: 0, beginn: pixelRaus - pixelRein / Double(pixelStufen), saat: saat) }   // 28.11. spät: erste neue Stufe genau, wenn die letzte alte geht – vorher an der Naht je nach Bild ganz aus (Ein-Bild-Zustand)
        guard alt > 0.05 else { return }
        let g = CALayer()
        g.actions = ohneAktion
        g.contentsGravity = .resize; g.contentsScale = e.contentsScale
        g.contents = altBild
        g.frame = altRahmen
        z.addSublayer(g)
        pixel(g, zelle: nil, rein: false, von: alt, saat: saat) { g.removeFromSuperlayer() }
    }
    private static var pixelKandidaten: [(key: String, s: CALayer, z: CALayer, rein: Bool, zeit: CFTimeInterval)] = []
    /// gleicher Text an gleicher Stelle geht im einen Bildschirm und kommt im anderen (im selben Augenblick): beide sofort
    /// auf ihren Endstand – auf dem Bildschirm ändert sich nichts
    private static func gleicherText(_ text: String, _ s: CALayer, _ z: CALayer, _ rein: Bool) -> Bool {
        let jetzt = CACurrentMediaTime()
        pixelKandidaten.removeAll { jetzt - $0.zeit > 0.1 || $0.s === s }
        var w: CALayer = s
        while let p = w.superlayer { w = p }
        let r = w.convert(s.bounds, from: s)
        let key = "\(text)@\(Int(r.midX.rounded()))/\(Int(r.midY.rounded()))/\(Int(r.width.rounded()))"
        if let i = pixelKandidaten.firstIndex(where: { $0.key == key && $0.rein != rein && $0.z !== z }) {
            let p = pixelKandidaten.remove(at: i)
            pixel(p.s, zelle: p.z, rein: p.rein, sofort: true)
            pixel(s, zelle: z, rein: rein, sofort: true)
            gleicheTexte += 1
            return true
        }
        pixelKandidaten.append((key, s, z, rein, jetzt))
        return false
    }

    // MARK: Hülle über dem Seiteninhalt (28.11. abends)
    //
    // Die Zellen eines Bildschirms liegen in seiner Ansicht, die Hülle tiefer im Wirt (unter beiden Bildschirmen, damit
    // die Panel-Inhalte über ihr liegen). Ohne Gegenmittel lag deshalb z. B. die linke Spalte des Startbildschirms
    // (81…360) ÜBER der wachsenden Hülle bzw. über dem Index der Einstellungen. Jetzt bekommt jede Zelle, solange die
    // Hülle läuft, eine Maske „Zelle ohne Hülle“: ein Streifen bis an die Kante der Hülle, der mit derselben Zeit und
    // Kurve wie die Hülle läuft (Kanten linear in Rahmen-Werten → deckungsgleich). Sichtbare Reihenfolge damit überall:
    // Grund < Linien < Seiteninhalt < Hülle < Panel-Inhalt.

    struct HuellenLauf { let gen: Int; let von: CGRect; let nach: CGRect; let dauer: Double; let seit: CFTimeInterval; weak var wirt: NSView?; var beginn = 0.0 }
    private(set) static var huellenLauf: HuellenLauf?
    /// Masken, die die laufende Hülle gesetzt hat (gehen mit ihr weg)
    private static var huellenMasken: [(ebene: CALayer, maske: CALayer, gen: Int)] = []
    private static func huellenMaske(_ l: CALayer) {
        // alte Maske einer früheren Hülle weg (sonst schnitte sie die Zelle auf einen veralteten Stand)
        if let i = huellenMasken.firstIndex(where: { $0.ebene === l }) {
            let alt = huellenMasken.remove(at: i)
            if l.mask === alt.maske { l.mask = nil }
        }
        guard let h = huellenLauf, let w = h.wirt, let wl = w.layer, CACurrentMediaTime() - h.seit < 0.05, haengt(l, an: wl) else { return }
        let cw = wl.convert(l.bounds, from: l)
        // berührt die Hülle die Zelle nie, braucht es keine Maske
        guard cw.intersects(h.von) || cw.intersects(h.nach) || cw.intersects(h.von.union(h.nach)) else { return }
        // Zelle ohne Hülle = vier Streifen um die Hülle (links, rechts, darüber, darunter) in einem großen Außenrahmen –
        // jede Kante eines Streifens IST eine Kante der Hülle oder fest, läuft also mit ihr deckungsgleich
        let h0 = l.convert(h.von, from: wl), h1 = l.convert(h.nach, from: wl)
        let o = l.bounds.union(h0).union(h1).insetBy(dx: -8, dy: -8)
        func baender(_ r: CGRect) -> [CGRect] {
            [CGRect(x: o.minX, y: o.minY, width: r.minX - o.minX, height: o.height),
             CGRect(x: r.maxX, y: o.minY, width: o.maxX - r.maxX, height: o.height),
             CGRect(x: r.minX, y: o.minY, width: r.width, height: r.minY - o.minY),
             CGRect(x: r.minX, y: r.maxY, width: r.width, height: o.maxY - r.maxY)]
        }
        let aus: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "sublayers": NSNull()]
        let m = CALayer()
        m.actions = aus
        m.frame = l.bounds; m.bounds = l.bounds
        for (b0, b1) in zip(baender(h0), baender(h1)) {
            let s = CALayer(); s.actions = aus
            s.backgroundColor = NSColor.black.cgColor
            s.frame = b1
            m.addSublayer(s)
            laufe(s, von: b0, dauer: h.dauer, beginn: h.beginn, ab: h.seit, name: "huellenMaske")
        }
        l.mask = m
        huellenMasken.append((l, m, h.gen))
    }
    /// Hülle fertig: ihre Masken weg (die Zellen stehen dann neben dem echten Panel)
    private static func huellenMaskenWeg(_ gen: Int) {
        huellenMasken.removeAll { e in
            guard e.gen == gen else { return false }
            if e.ebene.mask === e.maske { e.ebene.mask = nil }
            return true
        }
    }

    /// Spur nach außen (GrundDimmer: Deckkraft des Grunds und der Linien – auch in den Prüfbildern)
    @discardableResult
    static func spur(_ l: CALayer, _ pfad: String, von: Any, nach: Any, dauer: Double, beginn: Double = 0, kurve k: CAMediaTimingFunction = kurve, name: String) -> Int {
        haenge(l, pfad, [von, nach], dauer: dauer, beginn: beginn, kurve: k, name: name)
    }
    private static func entferne(_ l: CALayer?, _ name: String, wenn n: Int) {
        guard let l, l.animation(forKey: name)?.value(forKey: "nr") as? Int == n else { return }
        l.removeAnimation(forKey: name)
    }

    /// Ebene mit fester Eltern-Ebene (siehe Sprung-Fehler oben)
    private static func morphEbene(_ v: NSView) -> CALayer? {
        guard !still, v.window != nil else { return nil }
        if let s = v.superview, !s.wantsLayer { s.wantsLayer = true; s.layoutSubtreeIfNeeded() }
        v.wantsLayer = true
        return v.layer
    }
    /// Rahmen einer Ansicht (samt Skalierung ihrer bounds) in den Koordinaten des Wirts. `sichtbar`: wie gerade auf dem
    /// Bildschirm (mitten in einer Bewegung), sonst die Ruhelage.
    static func rahmen(_ v: NSView, in w: NSView, sichtbar: Bool = false) -> CGRect? {
        guard v.window != nil, v.window === w.window else { return nil }
        var r = w.convert(v.bounds, from: v)
        if let l = morphEbene(v), let wl = w.layer, angehaengt(l, an: wl) {
            if sichtbar, let pl = l.presentation(), let pw = wl.presentation() { r = pw.convert(pl.bounds, from: pl) }
            else { r = wl.convert(l.bounds, from: l) }
        }
        return r.width > 1 && r.height > 1 ? r : nil
    }
    /// liegt `l` (schon) im Ebenenbaum unter `w`? Sonst rechnet convert ins Leere → lieber Überblendung
    private static func haengt(_ l: CALayer, an w: CALayer) -> Bool {
        var x: CALayer? = l.superlayer
        while let y = x { if y === w { return true }; x = y.superlayer }
        return false
    }
    /// AppKit hängt die Ebene einer eben eingefügten Ansicht erst beim nächsten Abschluss der Ebenen-Transaktion in den
    /// Baum (bis dahin rechnet convert ins Leere – das war der Sprung). Dann jetzt abschließen; die neue Ansicht steht
    /// dabei schon auf Deckkraft 0 (siehe Aufrufer), es blitzt also nichts auf.
    private static func angehaengt(_ l: CALayer, an w: CALayer) -> Bool {
        if !haengt(l, an: w) { CATransaction.flush(); flushBeobachter?() }
        return haengt(l, an: w)
    }
    /// gleichmäßige Abbildung eines Rahmens auf einen anderen (passt hinein, Mitte auf Mitte)
    private struct Abbild {
        let s: CGFloat, von: CGPoint, nach: CGPoint
        init(_ a: CGRect, _ b: CGRect) {
            s = max(0.05, min(b.width / a.width, b.height / a.height))
            von = CGPoint(x: a.midX, y: a.midY); nach = CGPoint(x: b.midX, y: b.midY)
        }
        func bild(_ r: CGRect) -> CGRect {
            let m = CGPoint(x: nach.x + s * (r.midX - von.x), y: nach.y + s * (r.midY - von.y))
            return CGRect(x: m.x - s * r.width / 2, y: m.y - s * r.height / 2, width: s * r.width, height: s * r.height)
        }
    }
    /// Transformation, mit der die Ebene von `z` (Ruhelage) auf `ziel` (Wirt-Koordinaten) liegt: gleichmäßig um die eigene
    /// Mitte skaliert (AUF die eigene Transformation, siehe skala), dann verschoben – Mitten aus dem Ebenenbaum
    private static func verwandlung(_ z: NSView, nach ziel: CGRect, wirt w: NSView) -> (CALayer, CATransform3D)? {
        guard let r = rahmen(z, in: w), let l = morphEbene(z), let sl = l.superlayer, let wl = w.layer, angehaengt(l, an: wl) else { return nil }
        let s = max(0.05, min(ziel.width / r.width, ziel.height / r.height))
        let p0 = sl.convert(CGPoint(x: l.bounds.midX, y: l.bounds.midY), from: l)
        let p1 = sl.convert(CGPoint(x: ziel.midX, y: ziel.midY), from: wl)
        return (l, CATransform3DConcat(skala(l, s), CATransform3DMakeTranslation(p1.x - p0.x, p1.y - p0.y, 0)))
    }
    /// `z` und seine Begleiter (z. B. das „b“ des Startbildschirms, das neben dem Panel liegt) mit derselben Abbildung
    private static func verwandlungen(_ z: NSView, mit: [NSView], nach ziel: CGRect, wirt w: NSView) -> [(CALayer, CATransform3D)]? {
        guard let r = rahmen(z, in: w), let haupt = verwandlung(z, nach: ziel, wirt: w) else { return nil }
        let a = Abbild(r, ziel)
        return [haupt] + mit.compactMap { c in rahmen(c, in: w).flatMap { verwandlung(c, nach: a.bild($0), wirt: w) } }
    }

    // Hülle: flache Panel-Form unter den Panels, eine für alle Wechsel
    private static let huelle = MorphHuelle(frame: .zero)
    private static var huelleGen = 0
    private static var huelleSeit: CFTimeInterval = -1
    private static var huelleZiel = CGRect.zero
    private static var huelleStart = CGRect.zero
    /// laufende Hülle: Verzögerung bis zu ihrem Beginn (s) und ob sie ihre Größe/Lage wirklich ändert
    private static var huelleVorlauf = 0.0, huelleBewegt = false
    /// Rückgabe: der Rahmen, von dem die Hülle tatsächlich ausgeht (bei schnellem Wechsel ihre sichtbare Lage), nil = keine
    @discardableResult
    private static func huelle(von a0: CGRect, nach b: CGRect, wirt w: NSView, unter v: NSView, dauer: Double, wachsVorlauf: Bool = false, vorlauf: Double? = nil) -> CGRect? {
        guard !still, w.window != nil, let wl = w.layer else { return nil }
        let h = huelle, jetzt = CACurrentMediaTime()
        // tief legen: direkt über dem gemeinsamen Grund (unter allen Bildschirmen), sonst unter `v`
        func lege() {
            if let g = w.subviews.first(where: { $0 is GrundDimmer }) {
                // liegen die gemeinsamen Linien direkt über dem Grund, kommt die Hülle über sie (Linien laufen unter dem Panel durch)
                var unten: NSView = g
                if let d = g as? GrundDimmer, d.linien.superview === w, w.subviews.firstIndex(of: d.linien) == (w.subviews.firstIndex(of: g) ?? -9) + 1 { unten = d.linien }
                if h.superview !== w || w.subviews.firstIndex(of: h) != (w.subviews.firstIndex(of: unten) ?? 0) + 1 { w.addSubview(h, positioned: .above, relativeTo: unten) }
            } else if h.superview !== w || (w.subviews.firstIndex(of: h) ?? 0) > (w.subviews.firstIndex(of: v) ?? 0) {
                w.addSubview(h, positioned: .below, relativeTo: v)
            }
        }
        // derselbe Wechsel (entfalte + verwandle im selben Augenblick): nur die Lage prüfen
        if h.superview === w, jetzt - huelleSeit < 0.05, abs(huelleZiel.minX - b.minX) + abs(huelleZiel.minY - b.minY) + abs(huelleZiel.width - b.width) + abs(huelleZiel.height - b.height) < 2 {
            lege(); return huelleStart
        }
        // läuft noch eine Hülle: von ihrer sichtbaren Lage weiter (kein Sprung bei schnellem Tab-E-Tab)
        var a = a0
        if h.superview === w, let p = h.layer?.presentation(), let pw = wl.presentation(), h.layer?.animationKeys()?.isEmpty == false {
            a = pw.convert(p.bounds, from: p)
        }
        huelleGen += 1; let g = huelleGen
        huelleSeit = jetzt; huelleZiel = b; huelleStart = a
        // Abfolge (siehe phaseSeite): ändert sich die Größe wirklich? Wächst sie, wartet die Hülle auf den Seiteninhalt
        huelleBewegt = abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height) > 4
        let waechst = b.width * b.height > a.width * a.height * 1.02
        huelleVorlauf = vorlauf.map { !ruhig && huelleBewegt ? $0 : 0 } ?? (wachsVorlauf && !ruhig && huelleBewegt && waechst ? phaseSeite - phaseUeberlapp : 0)
        let vl = huelleVorlauf
        // erst versteckt einhängen (und den Ebenenbaum abschließen), dann in einem Zug Rahmen + Bewegung
        if h.superview !== w { h.isHidden = true }
        lege()
        guard let l = morphEbene(h), angehaengt(l, an: wl) else { h.removeFromSuperview(); return nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        h.frame = b
        h.isHidden = false
        let ap = l.anchorPoint
        // Ebenen-Koordinaten des Wirts (wl) = Ansichts-Koordinaten (ungespiegelt, bounds ab 0)
        let pVon = CGPoint(x: a.minX + ap.x * a.width, y: a.minY + ap.y * a.height)
        // erst einen Augenblick nach dem Ende weg: das Panel zeichnet seinen eigenen Rahmen (gleiche Pixel) dann sicher schon
        let weg = { if huelleGen == g { h.removeFromSuperview() } }
        huellenLauf = HuellenLauf(gen: g, von: a, nach: b, dauer: dauer, seit: jetzt, wirt: w, beginn: vl)
        if spuren != nil { abschluesse?.append({ huellenMaskenWeg(g); weg() }) }
        else {
            // erst weg, wenn das Panel seinen Rahmen wieder selbst zeichnet (gleite: rahmenAus(false) beim Ende der Bewegung);
            // die Masken der Zellen mit ihr (am Ende = Zelle ohne Panel-Rahmen, deckt sich mit dem echten Panel)
            CATransaction.setCompletionBlock { huelleWegWennFrei(g, weg) }
        }
        haenge(l, "bounds", [NSValue(rect: CGRect(origin: l.bounds.origin, size: a.size)), NSValue(rect: l.bounds)], dauer: dauer, beginn: vl, ab: jetzt, kurve: kurve, name: "huelleB")
        haenge(l, "position", [NSValue(point: pVon), NSValue(point: l.position)], dauer: dauer, beginn: vl, ab: jetzt, kurve: kurve, name: "huelleP")
        CATransaction.commit()
        return a
    }
    /// je Hülle: wie viele Gleit-Bewegungen noch ohne eigenen Panel-Rahmen laufen (rahmenAus) – solange bleibt die Hülle
    private static var huelleBraucht: [Int: Int] = [:]
    private static var huelleFertig: Set<Int> = []
    /// Flackern (28.11. abends): die Hülle ging 50 ms nach IHREM Ende weg, die Gleit-Bewegung endete aber erst mit den
    /// letzten Zellen (bis ≈ 0,56 s) – dazwischen zeichnete niemand Fläche und Rand des Panels (Inhalt frei auf dem Grund).
    private static func huelleWegWennFrei(_ g: Int, _ weg: @escaping () -> Void) {
        huelleFertig.insert(g)
        guard (huelleBraucht[g] ?? 0) <= 0 else { return }
        huelleAbbauen(g)
    }
    private static func huelleHalten(_ g: Int) { huelleBraucht[g, default: 0] += 1 }
    private static func huelleLoslassen(_ g: Int) {
        huelleBraucht[g, default: 0] -= 1
        guard (huelleBraucht[g] ?? 0) <= 0, huelleFertig.contains(g) else { return }
        huelleAbbauen(g)
    }
    /// einen Augenblick nach dem Ende: das Panel zeichnet seinen eigenen Rahmen (gleiche Pixel) dann sicher schon
    private static func huelleAbbauen(_ g: Int) {
        huelleFertig.remove(g); huelleBraucht[g] = nil
        let h = huelle
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            if huelleGen == g { h.removeFromSuperview() }
            huellenMaskenWeg(g)
            for b in huelleDanach.removeValue(forKey: g) ?? [] { b() }
            CATransaction.commit()
        }
    }
    /// was erst nach der Hülle geschehen darf (je Hülle)
    private static var huelleDanach: [Int: [() -> Void]] = [:]
    private static func nachHuelle(_ g: Int, _ b: @escaping () -> Void) {
        if spuren != nil { abschluesse?.append(b); return }
        huelleDanach[g, default: []].append(b)
    }

    /// Deckkraft-Spur (linear in der Zeit): `werte` zu `zeiten` (Anteile von `dauer`)
    @discardableResult
    private static func deckkraft(_ v: NSView, _ werte: [CGFloat], _ zeiten: [Double], dauer: Double, beginn: Double = 0, ab t0: CFTimeInterval? = nil, kurve k: CAMediaTimingFunction = CAMediaTimingFunction(name: .linear)) -> Int {
        guard let l = v.layer else { return -1 }
        v.alphaValue = werte.last ?? 1
        let n = haenge(l, "opacity", werte.map { NSNumber(value: Float($0)) }, zeiten: zeiten, dauer: dauer, beginn: beginn, ab: t0, kurve: k, name: "bewegungDeck")
        letzteDeck[ObjectIdentifier(v)] = n
        return n
    }
    /// je Ansicht: Nummer der letzten Deckkraft-Spur (panelZurueck stellt nur zurück, was seitdem niemand übernommen hat)
    private static var letzteDeck: [ObjectIdentifier: Int] = [:]
    private static func sichtbareDeckkraft(_ v: NSView) -> CGFloat {
        CGFloat(v.layer?.presentation()?.opacity ?? Float(v.alphaValue))
    }

    /// Öffnen aus einem anderen Rahmen heraus: das Panel `z` (+ Begleiter `mit`) läuft von `von` (Wirt-Koordinaten) auf
    /// seine Lage, die Hülle darunter ebenso; `v` blendet spät ein. „Bewegung reduzieren“: nur Überblendung.
    static func entfalte(_ v: NSView, skaliert z: NSView, mit: [NSView] = [], von: CGRect, wirt w: NSView, dauer: Double = verwandeln) {
        guard !still else { v.alphaValue = 1; return }
        let g = v as? GrundBildschirm
        let ts = v as? TeilSchirm
        // bis die Bewegung steht: nichts zu sehen (Raster-Bildschirm: Panel aus, Seiteninhalt draußen, er selbst bleibt stehen)
        let teile = g != nil ? [z] + mit : (ts?.blendTeile ?? [v])
        if !ruhig {
            for t in teile { t.layer?.removeAnimation(forKey: "bewegungDeck"); t.alphaValue = 0 }
            g?.inhalt(rein: false, beginn: 0, sofort: true)
            ts?.texte(rein: false, beginn: 0, sofort: true)
        }
        guard !ruhig, let r = rahmen(z, in: w), morphEbene(v) != nil, let liste = verwandlungen(z, mit: mit, nach: von, wirt: w) else {
            oeffne(v, skaliert: z); return
        }
        // Tab-Menü aus E/Q (29.11., „das Tab-Menü kommt zu früh“): wie E ↔ Q nacheinander – erst gleitet der Seiteninhalt des
        // alten Bildschirms in den Kasten, dann ändert die Hülle ihre Form, erst dann kommen Panel, Linien und Texte des Menüs
        huelle(von: von, nach: r, wirt: w, unter: v, dauer: dauer, vorlauf: ts != nil ? phaseSeite - phaseUeberlapp : nil)
        let vl = huelleVorlauf, t0 = huelleSeit
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if g != nil || ts != nil { v.layer?.removeAnimation(forKey: "bewegungDeck"); v.alphaValue = 1 }
        if let ts {
            // steht die Hülle auf dem Rahmen des Menüs, blendet es auf ihr auf (gleiche Fläche, gleicher Rand); die Hülle bleibt so lange
            let an = vl + dauer
            for t in teile { _ = morphEbene(t); deckkraft(t, [0, 1], [0, 1], dauer: tabEin, beginn: an, ab: t0) }
            ts.texte(rein: true, beginn: an, sofort: false)
            let hg = huelleGen
            huelleHalten(hg)
            if spuren != nil { abschluesse?.append { huelleLoslassen(hg) } }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + an + tabEin) { huelleLoslassen(hg) } }
            CATransaction.commit()
            return
        }
        for t in teile { deckkraft(t, [0, 0, 1], [0, 0.22, 0.8], dauer: dauer) }
        g?.inhalt(rein: true, beginn: 0.06, seitlich: dauer - phaseUeberlapp, sofort: false)
        for (l, t) in liste { haenge(l, "transform", [NSValue(caTransform3D: t), NSValue(caTransform3D: l.transform)], dauer: dauer, kurve: kurve, name: "bewegungSkala") }
        CATransaction.commit()
    }
    /// Tab-Menü: Aufblenden, wenn die Hülle angekommen ist (s)
    static let tabEin = 0.14
    /// Schließen in einen anderen Rahmen hinein: `z` (+ Begleiter) läuft auf `nach`, die Hülle ebenso, `v` blendet früh
    /// aus; `fertig` danach (Ansicht entfernen)
    static func verwandle(_ v: NSView, skaliert z: NSView, mit: [NSView] = [], nach: CGRect, wirt w: NSView, dauer: Double = verwandeln, fertig: @escaping () -> Void) {
        guard !still, v.window != nil else { fertig(); return }
        guard !ruhig, let r = rahmen(z, in: w, sichtbar: true), morphEbene(v) != nil, let liste = verwandlungen(z, mit: mit, nach: nach, wirt: w) else {
            schliesse(v, skaliert: z, fertig: fertig); return
        }
        huelle(von: r, nach: nach, wirt: w, unter: v, dauer: dauer)
        // E/Q → Tab: die Hülle wartet auf den Seiteninhalt (entfalte des Menüs hat sie so angelegt) – das Panel bleibt so lange stehen
        let vl = huelleVorlauf, t0 = huelleSeit
        let g = v as? GrundBildschirm
        let ts = v as? TeilSchirm
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Abschluss-Block VOR den Animationen setzen: er wartet nur auf danach angehängte (28.11.: hinterher gesetzt lief er sofort – Bewegung weg)
        var abschluss: () -> Void = {}; if spuren == nil { CATransaction.setCompletionBlock { abschluss() } }
        // Raster-Bildschirm: nur Panel (+ Begleiter) blenden, Seiteninhalt gleitet hinaus; Tab-Menü: Panel + Linien; sonst der ganze Bildschirm
        var deck: [(NSView, Int)] = []
        for t in g != nil ? [z] + mit : (ts?.blendTeile ?? [v]) {
            let a = sichtbareDeckkraft(t)
            t.layer?.removeAnimation(forKey: "bewegungDeck")
            // Tab-Menü (29.11., „geht zu früh“): bleibt ganz da, bis die Hülle von ihm aus losläuft, dann erst blendet es in sie hinein
            deck.append((t, ts != nil ? deckkraft(t, [a, a, 0], [0, 0.16, 0.58], dauer: dauer, beginn: vl, ab: t0)
                                      : deckkraft(t, [a, 0], [0, 0.42], dauer: dauer, beginn: vl, ab: t0)))
        }
        if g != nil || ts != nil { v.layer?.removeAnimation(forKey: "bewegungDeck"); v.alphaValue = 1 }
        // Tab-Menü → E/Q (30.11.): seine Linien und Fadenkreuze liegen je nach Fenstergröße (16:10) genau auf den gemeinsamen –
        // die gemeinsamen kommen dann genau gegenläufig zu seinen (Deckkräfte zusammen 1), nie beide zugleich ganz da (= heller)
        if ts != nil, let d = w.subviews.first(where: { $0 is GrundDimmer }) as? GrundDimmer, d.ziel > 0, d.linien.alphaValue > 0 {
            for e in [d.linien.layer, d.kreuze.layer].compactMap({ $0 }) {
                e.removeAnimation(forKey: "grundL")
                haenge(e, "opacity", [NSNumber(value: 0), NSNumber(value: 0), NSNumber(value: 1)], zeiten: [0, 0.16, 0.58], dauer: dauer, beginn: vl, ab: t0,
                       kurve: CAMediaTimingFunction(name: .linear), name: "grundL")
            }
        }
        g?.inhalt(rein: false, beginn: 0, sofort: false)
        ts?.texte(rein: false, beginn: 0, sofort: false)
        var nummern: [(CALayer, Int)] = []
        for (l, t) in liste {
            let von = l.presentation()?.transform ?? l.transform
            nummern.append((l, haenge(l, "transform", [NSValue(caTransform3D: von), NSValue(caTransform3D: t)], dauer: dauer, beginn: vl, ab: t0, kurve: kurve, bleibt: true, name: "bewegungSkala")))
        }
        let ende = {
            fertig()
            for (l, n) in nummern { entferne(l, "bewegungSkala", wenn: n) }
            if g != nil { panelZurueck(deck) } else { for (t, n) in deck { entferne(t.layer, "bewegungDeck", wenn: n) } }
        }
        if spuren != nil { if g != nil { abschluesse?.append(ende) } } else { abschluss = ende }
        CATransaction.commit()
    }
    // MARK: Gleiten (28.11.: E ↔ Q – „EIN Menü, das nur seine Größe anpasst, der Inhalt kommt von der Seite“)
    //
    // Sichtbar ist genau EIN Rahmen: die Hülle (Fläche + Haarlinie) läuft vom alten auf den neuen Rahmen. Beide Panels
    // zeichnen dabei weder Fläche noch Außenrand (rahmenAus). Ihre Inhalte werden NICHT skaliert: der alte gleitet zur
    // Seite hinaus und blendet früh aus, der neue steht an seinem Platz, kommt von der anderen Seite und blendet spät ein –
    // beide an der Hülle beschnitten (Maske je Inhalt, läuft mit der Hülle). Damit das Raster eines Bildschirms nicht
    // durch die randlose Fläche scheint, liegt in jedem Bildschirm direkt unter seinem Panel eine Deckfläche, die der
    // Hülle deckungsgleich folgt (gleiche Fläche, gleiche Haarlinie – übereinander nicht zu unterscheiden). Am Ende stimmen Hülle und echter Rahmen auf den Pixel überein; Hülle, Masken und
    // Deckflächen gehen weg, die Panels zeichnen wieder selbst.

    static let gleiten = 0.3
    /// Prüfbilder: was am Ende der Bewegung geschähe (vorschau.swift ruft es für das Bild „Ruhe“ auf)
    static var abschluesse: [() -> Void]?
    private static var gleitNr: [ObjectIdentifier: Int] = [:]
    private static var flaechen: [ObjectIdentifier: MorphHuelle] = [:]
    /// seitlicher Weg der Inhalte (Wirt-Punkte): logisch 48 von 622 Höhe; „Bewegung reduzieren“: 0 (nur Überblendung)
    private static func versatz(_ r: CGRect) -> CGFloat { ruhig ? 0 : (48 * r.height / 622).rounded() }

    /// Ebene `l` (Ruhelage = Rahmen `r1` im Raum ihrer Eltern-Ebene) läuft von `r0` aus dorthin (bounds + position)
    private static func laufe(_ l: CALayer, von r0: CGRect, dauer: Double, beginn: Double = 0, ab t0: CFTimeInterval? = nil, name: String) {
        let ap = l.anchorPoint
        let p0 = CGPoint(x: r0.minX + ap.x * r0.width, y: r0.minY + ap.y * r0.height)
        haenge(l, "bounds", [NSValue(rect: CGRect(origin: l.bounds.origin, size: r0.size)), NSValue(rect: l.bounds)], dauer: dauer, beginn: beginn, ab: t0, kurve: kurve, name: name + "B")
        haenge(l, "position", [NSValue(point: p0), NSValue(point: l.position)], dauer: dauer, beginn: beginn, ab: t0, kurve: kurve, name: name + "P")
    }
    /// Deckfläche im Bildschirm `v` direkt unter `c` (wie die Hülle: Fläche + Haarlinie, deckt auch die Rasterlinien auf
    /// dem Rand), folgt der Hülle (h0 → h1, Wirt-Koordinaten)
    /// einhängen (vor der Transaktion der Bewegung: der Ebenenbaum muss dafür abgeschlossen werden können)
    private static func flaecheEinhaengen(_ v: NSView, unter c: NSView, wirt w: NSView) -> MorphHuelle? {
        guard let wl = w.layer, c.superview === v else { return nil }
        let key = ObjectIdentifier(v)
        let f = flaechen[key] ?? MorphHuelle(frame: .zero)
        flaechen[key] = f
        if f.superview !== v { f.isHidden = true }
        if f.superview !== v || (v.subviews.firstIndex(of: f) ?? -9) + 1 != v.subviews.firstIndex(of: c) { v.addSubview(f, positioned: .below, relativeTo: c) }
        guard let l = morphEbene(f), angehaengt(l, an: wl) else { f.removeFromSuperview(); flaechen[key] = nil; return nil }
        return f
    }
    private static func gleitFlaeche(_ f: MorphHuelle?, in v: NSView, von h0: CGRect, nach h1: CGRect, wirt w: NSView, dauer: Double, beginn: Double = 0, ab t0: CFTimeInterval? = nil) {
        guard let f, let wl = w.layer, let l = f.layer, let sl = l.superlayer else { return }
        f.frame = v.convert(h1, from: w)
        f.isHidden = false
        laufe(l, von: sl.convert(h0, from: wl), dauer: dauer, beginn: beginn, ab: t0, name: "flaeche")
    }
    /// Inhalt `c` gleitet um a0 → a1 Wirt-Punkte waagerecht (ohne Skalierung); Maske = Hülle (h0 → h1)
    private static func gleitInhalt(_ c: NSView, von h0: CGRect, nach h1: CGRect, versatz a0: CGFloat, _ a1: CGFloat, wirt w: NSView, dauer: Double, beginn vl: Double = 0, ab t0: CFTimeInterval? = nil) {
        guard let wl = w.layer, let l = morphEbene(c), let sl = l.superlayer, angehaengt(l, an: wl) else { return }
        l.removeAnimation(forKey: "bewegungSkala")
        let e0 = sl.convert(CGPoint.zero, from: wl), e1 = sl.convert(CGPoint(x: 1, y: 0), from: wl)
        let ex = CGPoint(x: e1.x - e0.x, y: e1.y - e0.y)
        let p = l.position
        func lage(_ a: CGFloat) -> NSValue { NSValue(point: CGPoint(x: p.x + ex.x * a, y: p.y + ex.y * a)) }
        haenge(l, "position", [lage(a0), lage(a1)], dauer: dauer, beginn: vl, ab: t0, kurve: kurve, name: "gleitP")
        // Maske im Raum der Ebene (kennt Bühnen-Skalierung und Spiegelung): Hülle minus eigener Versatz
        func lokal(_ h: CGRect, _ a: CGFloat) -> CGRect { l.convert(h.offsetBy(dx: -a, dy: 0), from: wl) }
        let m = l.mask ?? CALayer()
        m.backgroundColor = NSColor.black.cgColor
        m.frame = lokal(h1, a1)
        l.mask = m
        let r0 = lokal(h0, a0)
        haenge(m, "bounds", [NSValue(rect: CGRect(origin: m.bounds.origin, size: r0.size)), NSValue(rect: m.bounds)], dauer: dauer, beginn: vl, ab: t0, kurve: kurve, name: "maskeB")
        haenge(m, "position", [NSValue(point: CGPoint(x: r0.midX, y: r0.midY)), NSValue(point: m.position)], dauer: dauer, beginn: vl, ab: t0, kurve: kurve, name: "maskeP")
    }
    /// sichtbarer waagerechter Versatz (Wirt-Punkte), falls `c` gerade noch gleitet
    private static func jetzigerVersatz(_ c: NSView, wirt w: NSView) -> CGFloat {
        guard let l = c.layer, l.animation(forKey: "gleitP") != nil, let pl = l.presentation(), let sl = l.superlayer, let wl = w.layer else { return 0 }
        let a = wl.convert(pl.position, from: sl), b = wl.convert(l.position, from: sl)
        return a.x - b.x
    }

    /// E/Q kommt: `v` = Bildschirm (Raster, Beschriftungen blenden über), `inhalt[0]` = sein Panel, dazu Begleiter.
    /// `eigeneDeckkraft`: nur die Inhalte blenden (der Bildschirm bleibt stehen, z. B. Startbildschirm unter den Einstellungen)
    static func gleiteRein(_ v: NSView, inhalt: [NSView], rahmenAus: ((Bool) -> Void)?, von: CGRect, wirt w: NSView,
                           eigeneDeckkraft: Bool = false, dauer: Double = gleiten) {
        gleite(v, inhalt: inhalt, rahmenAus: rahmenAus, rein: true, anderer: von, wirt: w, eigene: eigeneDeckkraft, dauer: dauer, fertig: nil)
    }
    /// E/Q geht: Inhalte gleiten hinaus, die Hülle läuft auf `nach`; `fertig` danach (Ansicht entfernen)
    static func gleiteRaus(_ v: NSView, inhalt: [NSView], rahmenAus: ((Bool) -> Void)?, nach: CGRect, wirt w: NSView,
                           eigeneDeckkraft: Bool = false, dauer: Double = gleiten, fertig: @escaping () -> Void) {
        gleite(v, inhalt: inhalt, rahmenAus: rahmenAus, rein: false, anderer: nach, wirt: w, eigene: eigeneDeckkraft, dauer: dauer, fertig: fertig)
    }
    private static func gleite(_ v: NSView, inhalt: [NSView], rahmenAus: ((Bool) -> Void)?, rein: Bool, anderer: CGRect, wirt w: NSView,
                               eigene: Bool, dauer: Double, fertig: (() -> Void)?) {
        let schirm = v as? GrundBildschirm
        guard !still, v.window != nil, let c0 = inhalt.first else {
            if rein && !eigene { v.alphaValue = 1 }
            schirm?.inhalt(rein: rein, beginn: 0, sofort: true)
            fertig?(); return
        }
        // Raster-Bildschirm (28.11.): der Bildschirm selbst blendet nie – nur die Panel-Inhalte; sein Seiteninhalt gleitet
        // aus bzw. in seine Zellen, die Linien stehen fest im Wirt (GrundDimmer.linien)
        let teilweise = eigene || schirm != nil
        // Umlenken (28.11. spät): ein stehenbleibender Bildschirm, dessen Panel-Inhalt eben noch (verzögert) hinausgehen
        // sollte, ist noch zu sehen – sein Hereingleiten beginnt dann bei der sichtbaren Deckkraft, nicht bei 0
        let reinVon: CGFloat = rein && eigene ? CGFloat(c0.layer?.presentation()?.opacity ?? 0) : 0
        if rein && !teilweise { v.layer?.removeAnimation(forKey: "bewegungDeck"); v.layer?.removeAnimation(forKey: "opacity"); v.alphaValue = 0 }   // bis die Bewegung steht: nichts zu sehen
        if rein && !eigene && schirm != nil {
            for c in inhalt { c.layer?.removeAnimation(forKey: "bewegungDeck"); c.alphaValue = 0 }
            schirm?.inhalt(rein: false, beginn: 0, sofort: true)
            v.layer?.removeAnimation(forKey: "bewegungDeck"); v.layer?.removeAnimation(forKey: "opacity"); v.alphaValue = 1
        }
        let eigenerRahmen = rahmen(c0, in: w, sichtbar: !rein)
        let ziel = rein ? eigenerRahmen : anderer
        guard morphEbene(v) != nil, let r = eigenerRahmen, let ziel,
              let h0 = huelle(von: rein ? anderer : r, nach: ziel, wirt: w, unter: v, dauer: dauer, wachsVorlauf: true) else {
            if spuren == nil { protokoll("Bewegung.gleite: keine Hülle möglich – Ersatz-Überblendung (\(type(of: v)), \(rein ? "rein" : "raus"))") }
            if rein { if !eigene { oeffne(v, skaliert: c0) } else { schirm?.inhalt(rein: true, beginn: 0, sofort: false) } }
            else if eigene { schirm?.inhalt(rein: false, beginn: 0, sofort: false); fertig?() }
            else { schliesse(v, skaliert: c0, fertig: fertig ?? {}) }
            return
        }
        let key = ObjectIdentifier(c0)
        nr += 1; let g = nr; gleitNr[key] = g
        // Abfolge (phaseSeite): Hülle + Panel-Inhalte warten ggf. auf den Seiteninhalt (Fenster wächst); der neue
        // Seiteninhalt kommt erst, wenn die Hülle steht
        let vl = huelleVorlauf, t0 = huelleSeit
        let seiteRein = vl + (huelleBewegt && !ruhig ? dauer - phaseUeberlapp : 0)
        // Richtung: der alte Inhalt geht dorthin, wohin sich die Hülle verschiebt; der neue kommt von der anderen Seite
        let richtung: CGFloat = ziel.midX < h0.midX ? -1 : 1
        let d = versatz(ziel)
        // Deckfläche nur noch für Bildschirme mit eigenem Raster – die Raster-Bildschirme zeichnen keine Linien mehr (sie
        // stehen im Wirt unter der Hülle), eine Deckfläche würde dort nur den anderen Bildschirm verdecken (E über Q)
        let flaeche = schirm == nil ? flaecheEinhaengen(v, unter: c0, wirt: w) : nil
        // Inhalte VOR der Transaktion in den Ebenenbaum (angehaengt → flush): ein flush mitten in der Transaktion wirkt erst
        // nach ihr, gleitInhalt fände die Ebene dann nicht angehängt und ließe den Inhalt stehen (28.11., „Animation geht nicht“)
        if let wl = w.layer { for c in inhalt { if let l = morphEbene(c) { _ = angehaengt(l, an: wl) } } }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Abschluss-Block VOR den Animationen setzen: er wartet nur auf danach angehängte (28.11.: hinterher gesetzt lief er sofort – Bewegung weg)
        var abschluss: () -> Void = {}; if spuren == nil { CATransaction.setCompletionBlock { abschluss() } }
        v.layer?.allowsGroupOpacity = true   // Raster unter der Deckfläche scheint beim Überblenden nicht durch
        rahmenAus?(true)
        gleitFlaeche(flaeche, in: v, von: h0, nach: ziel, wirt: w, dauer: dauer, beginn: vl, ab: t0)
        let deck: ([CGFloat], [Double])
        var nd = -1
        if rein { deck = ([reinVon, reinVon, 1], [0, 0.35, 1]) }
        else {
            let a = teilweise ? CGFloat(c0.layer?.presentation()?.opacity ?? Float(c0.alphaValue)) : sichtbareDeckkraft(v)
            deck = ([a, 0], [0, 0.45])
        }
        if teilweise { for c in inhalt { c.layer?.removeAnimation(forKey: "bewegungDeck"); deckkraft(c, deck.0, deck.1, dauer: dauer, beginn: vl, ab: t0) } }
        else {
            v.layer?.removeAnimation(forKey: "bewegungDeck"); v.layer?.removeAnimation(forKey: "opacity")
            nd = deckkraft(v, deck.0, deck.1, dauer: dauer, beginn: vl, ab: t0)
        }
        for c in inhalt {
            if rein { gleitInhalt(c, von: h0, nach: ziel, versatz: -richtung * d, 0, wirt: w, dauer: dauer, beginn: vl, ab: t0) }
            else { gleitInhalt(c, von: h0, nach: ziel, versatz: jetzigerVersatz(c, wirt: w), richtung * d, wirt: w, dauer: dauer, beginn: vl, ab: t0) }
        }
        let hg = huelleGen
        huelleHalten(hg)
        let ende = {
            fertig?()
            defer { huelleLoslassen(hg) }
            guard gleitNr[key] == g else { return }
            gleitNr[key] = nil
            rahmenAus?(false)
            for c in inhalt {
                c.layer?.mask = nil
                c.layer?.removeAnimation(forKey: "gleitP")
                guard teilweise else { continue }
                c.layer?.removeAnimation(forKey: "bewegungDeck")
                // Flackern (28.11. abends): der hinausgeglittene Inhalt eines stehenbleibenden Bildschirms (Startbildschirm unter
                // den Einstellungen) stand hier sofort wieder auf 1 – endete diese Bewegung ein Bild vor der des neuen Panels,
                // schien er durch dessen noch randlose Fläche. Jetzt erst, wenn die Hülle weg ist (das neue Panel deckt dann).
                if rein || c.window == nil { c.alphaValue = 1 }
                else { nachHuelle(hg) { if gleitNr[key] == nil, c.layer?.animation(forKey: "bewegungDeck") == nil { c.alphaValue = 1 } } }
            }
            if !teilweise && !rein { entferne(v.layer, "bewegungDeck", wenn: nd) }
            if let flaeche, flaechen[ObjectIdentifier(v)] === flaeche { flaeche.removeFromSuperview(); flaechen[ObjectIdentifier(v)] = nil }
        }
        if spuren != nil { abschluesse?.append(ende) } else { abschluss = ende }
        CATransaction.commit()
        // Seiteninhalt: der alte gleitet gleich aus seinen Zellen, der neue kurz danach hinein – AUSSERHALB der Transaktion:
        // sonst wartete ihr Abschluss (rahmenAus(false)) auf die letzten Zellen (≈ 0,56 s), lange nach der Hülle
        // seitliche Zellen: der alte Seiteninhalt sofort (vor bzw. mit der Hülle), der neue erst, wenn die Hülle steht
        schirm?.inhalt(rein: rein, beginn: rein ? 0.08 : 0, seitlich: rein ? seiteRein : 0, sofort: false)
    }

    /// nur Deckkraft weich auf `a` (z. B. Startbildschirm hinter den Einstellungen)
    static func blende(_ v: NSView, auf a: CGFloat, dauer: Double = normal) {
        guard !still, v.window != nil else { v.alphaValue = a; return }
        if let l = v.layer, l.animation(forKey: "bewegungDeck") != nil { v.alphaValue = sichtbareDeckkraft(v); l.removeAnimation(forKey: "bewegungDeck") }
        NSAnimationContext.runAnimationGroup { c in c.duration = dauer; c.timingFunction = kurve; v.animator().alphaValue = a }
    }

    /// Inhalt wechselt (Zeichnung, Unteransichten): weiche Überblendung, auch bei „Bewegung reduzieren“
    static func ueberblende(_ v: NSView, dauer: Double = kurz) {
        guard !still, v.window != nil, let l = v.layer else { return }
        let t = CATransition(); t.type = .fade; t.duration = dauer; t.timingFunction = kurve
        l.add(t, forKey: "bewegungBlende")
    }
    /// kleines Hereingleiten (Seitenwechsel): Versatz in Punkten, nur Ebene
    static func gleite(_ v: NSView, dy: CGFloat, dauer: Double = normal) {
        guard !ruhig, let l = ebene(v) else { return }
        let a = CABasicAnimation(keyPath: "position.y"); a.isAdditive = true
        a.fromValue = dy; a.toValue = 0; a.duration = dauer; a.timingFunction = kurve
        l.add(a, forKey: "bewegungGleite")
    }
    /// Drücken: auf 0,97 und zurück
    static func druecke(_ v: NSView, _ unten: Bool) {
        guard !ruhig, let l = ebene(v) else { return }
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = l.presentation()?.transform ?? CATransform3DIdentity
        a.toValue = unten ? skala(l, 0.97) : l.transform
        a.duration = unten ? 0.1 : kurz; a.timingFunction = kurve
        if unten { a.fillMode = .forwards; a.isRemovedOnCompletion = false }
        l.add(a, forKey: "bewegungDruck")
    }
    /// Hinweis/Toast erscheint: einblenden und um `dy` Punkte (Ebenen-Koordinaten) hereingleiten
    static func toastRein(_ v: NSView, dy: CGFloat = -10) {
        guard let l = ebene(v) else { return }
        let o = CABasicAnimation(keyPath: "opacity"); o.fromValue = 0; o.toValue = 1; o.duration = normal; o.timingFunction = kurve
        l.add(o, forKey: "bewegungToastO")
        if !ruhig {
            let a = CABasicAnimation(keyPath: "position.y"); a.isAdditive = true
            a.fromValue = dy; a.toValue = 0; a.duration = normal; a.timingFunction = kurve
            l.add(a, forKey: "bewegungToastP")
        }
    }
    /// Hinweis/Toast verschwindet: ausblenden, zurückgleiten, dann `fertig`
    static func toastRaus(_ v: NSView, dy: CGFloat = -10, fertig: @escaping () -> Void) {
        guard let l = ebene(v) else { fertig(); return }
        CATransaction.begin()
        CATransaction.setCompletionBlock(fertig)
        let o = CABasicAnimation(keyPath: "opacity"); o.fromValue = 1; o.toValue = 0
        let a = CABasicAnimation(keyPath: "position.y"); a.isAdditive = true; a.fromValue = 0; a.toValue = ruhig ? 0 : dy
        for (x, k) in [(o, "bewegungToastO"), (a, "bewegungToastP")] {
            x.duration = kurz; x.timingFunction = weg; x.fillMode = .forwards; x.isRemovedOnCompletion = false
            l.add(x, forKey: k)
        }
        CATransaction.commit()
    }
}

/// Bildschirm mit Raster-Hintergrund (Einstellungen, Startbildschirm), 28.11.: die Linien stehen EINMAL fest im Wirt
/// (GrundDimmer.linien) und kommen/gehen nur mit dem Grund. Beim Öffnen/Schließen/Wechseln blendet nie der ganze
/// Bildschirm – nur sein Panel; der Seiteninhalt gleitet in seine Zellen hinein bzw. aus ihnen hinaus (Bewegung.zellen).
protocol GrundBildschirm: AnyObject {
    /// Panel und was mit ihm läuft (erstes = Panel)
    var panelTeile: [NSView] { get }
    /// Seiteninhalt rein/raus (`sofort`: ohne Bewegung, z. B. bevor der Bildschirm sichtbar wird); Rückgabe: Dauer (s)
    /// `seitlich`: eigener Beginn der seitlichen Zellen (linke/rechte Spalte), nil = wie `beginn`
    @discardableResult func inhalt(rein: Bool, beginn: Double, seitlich: Double?, sofort: Bool) -> Double
    /// Messlauf: zeichnet das Panel gerade weder Fläche noch Außenrand (die Hülle trägt sie)?
    var panelOhneRahmen: Bool { get }
    /// Messlauf: Zellen des Seiteninhalts (nur lesen)
    func pruefZellen() -> [CALayer]
}

/// Ansicht ohne Raster, deren Teile einzeln blenden (Tab-Menü, 29.11.): `blendTeile` (Panel, eigene Linien) blenden bzw.
/// laufen mit, die Texte zerfallen in Pixel bzw. setzen sich zusammen (Bewegung.pixel); die Ansicht selbst bleibt auf 1
protocol TeilSchirm: AnyObject {
    var blendTeile: [NSView] { get }
    func texte(rein: Bool, beginn: Double, sofort: Bool)
}

extension GrundBildschirm {
    @discardableResult func inhalt(rein: Bool, beginn: Double, sofort: Bool) -> Double { inhalt(rein: rein, beginn: beginn, seitlich: nil, sofort: sofort) }
}

/// flache Panel-Form (Fläche + Haarlinie) unter den Panels, solange ein Fenster in ein anderes übergeht (Bewegung.huelle)
final class MorphHuelle: NSView {
    /// ohne Haarlinie: Deckfläche in einem Bildschirm (Bewegung.gleite), die dessen Raster unter der Hülle verdeckt
    let rand: Bool
    init(frame: NSRect, rand: Bool = true) {
        self.rand = rand
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
        updateLayer()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        guard let l = layer else { return }
        l.backgroundColor = Raster.panel.cgColor
        l.borderColor = Raster.rand.cgColor
        l.borderWidth = 0   // 28.11.: keine Außenkontur
    }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
}

// MARK: - Gemeinsamer Grund (27.11., „der Hintergrund popt auf“)

/// EINE schwarze Abdunklung für Einstellungen und Startbildschirm, direkt über dem Spielbild. Beim Wechsel E ↔ Q ↔ Tab
/// verschwindet sie nicht und kommt nicht neu, nur ihre Deckkraft läuft weich zwischen den Stufen (0,55 über dem Spiel,
/// 1 ohne Bild, 0 fürs Tab-Menü). Bei 0 ist sie versteckt (das Spielbild bleibt dann ohne Ebene darüber).
///
/// Darüber (28.11., „die Linien im Hintergrund sollen fest bleiben“): EINE Ebene mit den Haarlinien, gestrichelter Linie
/// und Fadenkreuzen für Einstellungen UND Startbildschirm (gleiche Lage). Sie steht, solange der Grund steht – kein
/// Aufbau, kein Blinken beim Wechsel; aus dem Nichts kommt sie mit dem Grund, und sie geht mit ihm.
final class GrundDimmer: NSView {
    private(set) var ziel: CGFloat = 0
    private var gen = 0
    let linien: RasterGrund = {
        let r = RasterGrund(frame: .zero)
        r.senkrecht = RasterGrund.gitterSenkrecht.map { .init(pos: $0) }
        r.waagerecht = [.init(pos: 64), .init(pos: 375, gestrichelt: true), .init(pos: 686)]
        r.kreuze = []; r.kreuzLuecken = StartKarte.kreuzPunkte   // Kreuze: eigene Ebene über den Bildschirmen (kreuze)
        r.teile = .linien; r.fuellen = false; r.haufen = false
        r.autoresizingMask = [.width, .height]
        r.wantsLayer = true
        r.alphaValue = 0; r.isHidden = true
        return r
    }()
    /// die Fadenkreuze an den Ecken (30.11., „die Plusse werden immer noch heller“): EINE Ebene für Einstellungen und
    /// Startbildschirm, direkt über dem obersten Bildschirm (die Kreuze liegen über dem Fenster, Wunsch 28.11.). Vorher
    /// zeichneten sie die Linien UND die Einstellungen (kreuzeOben) – wo das Panel das untere nicht ganz deckte, lagen zwei
    /// Kreuze übereinander. Kommt und geht genau wie die Linien (gleiche Deckkraft, gleiche Bewegung).
    let kreuze: RasterGrund = {
        let r = RasterGrund(frame: .zero)
        r.kreuze = StartKarte.kreuzPunkte
        r.teile = .linien; r.fuellen = false; r.haufen = false
        r.autoresizingMask = [.width, .height]
        r.wantsLayer = true
        r.alphaValue = 0; r.isHidden = true
        return r
    }()
    /// Kreuz-Ebene direkt über den obersten Bildschirm mit Raster (bzw. die Linien/Hülle), unter Tab-Menü, Leiste, Meldungen
    func kreuzeOrdnen(in w: NSView) {
        guard let bezug = w.subviews.last(where: { $0 !== kreuze && ($0 is GrundBildschirm || $0 is MorphHuelle || $0 === linien) }) else { return }
        if kreuze.superview === w, let i = w.subviews.firstIndex(of: kreuze), let j = w.subviews.firstIndex(of: bezug), i == j + 1 { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        kreuze.frame = w.bounds
        w.addSubview(kreuze, positioned: .above, relativeTo: bezug)
        // läuft gerade das Kommen/Gehen der Linien: dieselbe Bewegung (gleiche Startzeit) auch hier – nie eigene Deckkraft
        if let kl = kreuze.layer {
            kl.removeAnimation(forKey: "grundL")
            if let a = linien.layer?.animation(forKey: "grundL") { kl.add(a, forKey: "grundL") }
        }
        CATransaction.commit()
    }
    /// EINE Beschriftung unten in der Mitte für Einstellungen UND Startbildschirm (28.11. abends, „das soll immer unten
    /// stehen und nichts anderes“): liegt in den gemeinsamen Linien, gleitet also nie und wechselt beim Wechsel E ↔ Q nur
    /// ihren Text an Ort und Stelle. Kommt und geht mit den Linien; ist nichts zu schließen, steht dort nichts.
    let fuss: RasterGrund = {
        let r = RasterGrund(frame: .zero)
        r.teile = .zusatz; r.haufen = false; r.fuellen = false
        r.autoresizingMask = [.width, .height]
        r.wantsLayer = true
        return r
    }()
    private(set) var fussText: String?
    static let fussY: CGFloat = 706
    /// die Pixel-Haufen (30.11., „die laden auch neu, obwohl die bleiben könnten“): EIN Bild für Einstellungen UND
    /// Startbildschirm, an derselben logischen Stelle, fest in den gemeinsamen Linien (unter allen Bildschirmen: die Panels
    /// decken ab, was sie überdecken; Seiteninhalt liegt darüber). Kommt und geht nur mit den Linien, gleitet und blinkt nie
    /// beim Wechsel E ↔ Q ↔ Tab. Vorher zeichnete jeder Bildschirm seine eigenen Haufen (Q alle Zellen, E nur rechts oben).
    let haufen: RasterGrund = {
        let r = RasterGrund(frame: .zero)
        r.teile = .zusatz; r.haufen = true; r.fuellen = false; r.grund = 1
        r.autoresizingMask = [.width, .height]
        r.wantsLayer = true
        return r
    }()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        linien.addSubview(haufen)
        linien.addSubview(fuss, positioned: .above, relativeTo: haufen)
        layer?.backgroundColor = Raster.schwarz.cgColor
        alphaValue = 0; isHidden = true
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Raster.schwarz.cgColor }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }

    /// Deckkraft weich auf `z` (vom aktuellen sichtbaren Wert aus, auch mitten in einer Bewegung); die Linien stehen bei z > 0 ganz da
    /// Text unten in der Mitte (nil = nichts). Ohne Bewegung: bei stehenden Linien wechselt nur der Text an Ort und Stelle
    /// (kommt oder geht er ganz, blendet er kurz); kommen die Linien, ist er gleich mit ihnen da; gehen sie, geht er mit ihnen
    private func setzeFuss(_ t: String?, linienWarenAus: Bool, sofort: Bool) {
        guard let fl = fuss.layer else { return }
        if ziel <= 0 && linienWarenAus {
            if fussText != nil || fl.opacity != 0 { fussText = nil; fl.removeAnimation(forKey: "fuss"); fl.opacity = 0 }
            return
        }
        // 29.11.: der Text blendet nicht – er zerfällt in Pixel bzw. setzt sich zusammen (Bewegung.pixel); wechselt er bei
        // stehenden Linien (E ↔ Q), tauscht die Beschriftung selbst in Pixeln (RasterGrund → Bewegung.pixelTausch).
        // Gleicher Text: nichts tun (auch nicht mitten im Zusammensetzen – E → Q → E schnell)
        let soll = ziel > 0 ? t : nil
        guard soll != fussText else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        fuss.frame = linien.bounds
        let vorher = fussText
        fussText = soll
        let ohne = sofort || Bewegung.still || window == nil
        fl.removeAnimation(forKey: "fuss")
        if let soll {
            let warAus = fl.opacity < 0.5
            fuss.tauschAus = vorher == nil
            fuss.beschriftungen = [.init(text: soll, x: 600, y: GrundDimmer.fussY, ausrichtung: 0.5)]
            fuss.jetztAnlegen()
            fuss.tauschAus = false
            fl.opacity = 1
            if vorher == nil, let p = fuss.schildPaare().first {
                Bewegung.pixel(p.schild, zelle: p.zelle, rein: true, von: warAus ? 0 : nil, beginn: linienWarenAus ? 0.1 : 0, sofort: ohne)
            }
        } else if let p = fuss.schildPaare().first {
            Bewegung.pixel(p.schild, zelle: p.zelle, rein: false, sofort: ohne)
        }
    }
    /// `dauer`/`beginn` (28.11. spät, Übergabe Start → Spiel): eigene, kurze Zeit statt 0,35/0,3 s, auf Wunsch verzögert
    func setze(_ z: CGFloat, fuss text: String? = nil, in w: NSView, sofort: Bool = false, dauer eigeneDauer: Double? = nil, beginn: Double = 0) {
        let linienWarenAus = linien.isHidden || (linien.layer?.presentation()?.opacity ?? Float(linien.alphaValue)) < 0.01
        defer { setzeFuss(text, linienWarenAus: linienWarenAus, sofort: sofort) }
        if superview !== w {
            frame = w.bounds
            // direkt über dem Spielbild (erste Ansicht der Bühne), unter allen Overlays
            w.addSubview(self, positioned: .above, relativeTo: w.subviews.first { $0 !== self && $0 !== linien })
        }
        if linien.superview !== w || w.subviews.firstIndex(of: linien) != (w.subviews.firstIndex(of: self) ?? -9) + 1 {
            linien.frame = w.bounds
            w.addSubview(linien, positioned: .above, relativeTo: self)
        }
        kreuzeOrdnen(in: w)
        guard abs(z - ziel) > 0.001 else { return }
        let vorher: CGFloat = isHidden ? 0 : CGFloat(layer?.presentation()?.opacity ?? Float(alphaValue))
        let lVorher: CGFloat = linien.isHidden ? 0 : CGFloat(linien.layer?.presentation()?.opacity ?? Float(linien.alphaValue))
        let lZiel: CGFloat = z > 0 && !Bewegung.still ? 1 : 0   // Vorschau-Bilder: die Bildschirme zeichnen ihre Linien selbst
        ziel = z; gen += 1; let g = gen
        if z > 0 { isHidden = false }
        if lZiel > 0 {
            linien.isHidden = false; linien.jetztAnlegen(); kreuze.isHidden = false; kreuze.jetztAnlegen()
            if haufen.frame != linien.bounds { haufen.frame = linien.bounds }
            haufen.jetztAnlegen()
        }
        guard let l = layer, let ll = linien.layer, let kl = kreuze.layer, !sofort, !Bewegung.still, window != nil, abs(z - vorher) > 0.001 else {
            layer?.removeAnimation(forKey: "grund"); alphaValue = z; isHidden = z <= 0
            linien.layer?.removeAnimation(forKey: "grundL"); linien.alphaValue = lZiel; linien.isHidden = lZiel <= 0
            kreuze.layer?.removeAnimation(forKey: "grundL"); kreuze.alphaValue = lZiel; kreuze.isHidden = lZiel <= 0
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let ende = { [weak self] in
            guard let self, self.gen == g, self.ziel <= 0 else { return }
            self.isHidden = true; self.linien.isHidden = true; self.kreuze.isHidden = true
        }
        if Bewegung.spuren != nil { Bewegung.abschluesse?.append(ende) } else { CATransaction.setCompletionBlock(ende) }
        let dauer = eigeneDauer ?? (z > vorher ? 0.35 : 0.3)
        alphaValue = z
        l.removeAnimation(forKey: "grund")
        Bewegung.spur(l, "opacity", von: NSNumber(value: Float(vorher)), nach: NSNumber(value: Float(z)), dauer: dauer, beginn: beginn, name: "grund")
        // Linien: nur wenn sie kommen oder gehen – mit derselben Zeit und Kurve wie der Grund
        linien.alphaValue = lZiel; kreuze.alphaValue = lZiel
        if abs(lZiel - lVorher) > 0.001 {
            for e in [ll, kl] {
                e.removeAnimation(forKey: "grundL")
                Bewegung.spur(e, "opacity", von: NSNumber(value: Float(lVorher)), nach: NSNumber(value: Float(lZiel)), dauer: dauer, beginn: beginn, name: "grundL")
            }
        }
        CATransaction.commit()
    }
}
