// bausteine.swift – Steuerelemente im Stil von stil.swift. Alles wird selbst gezeichnet (draw), damit es überall
// gleich aussieht und auch in cacheDisplay (Vorschau-Bilder) erscheint. Federn laufen nur, solange sie sich bewegen.
import AppKit
import CoreImage

final class Aktion: NSObject {
    let f: (NSObject) -> Void
    init(_ f: @escaping (NSObject) -> Void) { self.f = f }
    @objc func los(_ s: NSObject) { f(s) }
}

class Flipped: NSView { override var isFlipped: Bool { true } }

/// Gefüllte, abgerundete Fläche – gezeichnet (nicht per Ebene), damit sie auch in cacheDisplay erscheint
final class Flaeche: NSView {
    var farbe: NSColor { didSet { needsDisplay = true } }
    var rand: NSColor? { didSet { needsDisplay = true } }
    var radius: CGFloat
    init(_ farbe: NSColor, radius: CGFloat, rand: NSColor? = nil) {
        self.farbe = farbe; self.radius = radius; self.rand = rand
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) { Zeichnen.flaeche(bounds, radius, farbe, rand: rand) }
}

/// Dunkles Glas: Unschärfe (.hudWindow) + gezeichnete Tönung, runde Ecken
class Glas: NSVisualEffectView {
    let toenung: Flaeche
    init(radius: CGFloat, toenung farbe: NSColor = Stil.dialog.withAlphaComponent(0.92), rand: NSColor = Stil.glasRand) {
        toenung = Flaeche(farbe, radius: radius, rand: rand)
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        material = .hudWindow; blendingMode = .withinWindow; state = .active
        appearance = Stil.dunkel
        maskImage = Glas.maske(radius)
        toenung.translatesAutoresizingMaskIntoConstraints = false
        addSubview(toenung)
        NSLayoutConstraint.activate([
            toenung.leadingAnchor.constraint(equalTo: leadingAnchor), toenung.trailingAnchor.constraint(equalTo: trailingAnchor),
            toenung.topAnchor.constraint(equalTo: topAnchor), toenung.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    static func maske(_ r: CGFloat) -> NSImage {
        let d = r * 2 + 2
        let bild = NSImage(size: NSSize(width: d, height: d), flipped: false) { rect in
            NSColor.black.setFill(); NSBezierPath(roundedRect: rect, xRadius: eckig(r), yRadius: eckig(r)).fill(); return true
        }
        bild.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        bild.resizingMode = .stretch
        return bild
    }
}

func etikett(_ t: String, _ g: CGFloat = 12.5, _ w: NSFont.Weight = .regular, _ c: NSColor = Stil.tLabel) -> NSTextField {
    let l = NSTextField(labelWithString: t)
    l.font = Stil.schrift(g, w); l.textColor = c
    l.lineBreakMode = .byTruncatingTail
    l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return l
}
func mehrzeilig(_ t: String, breite: CGFloat, _ g: CGFloat = 11.5, _ c: NSColor = Stil.t3) -> NSTextField {
    let l = NSTextField(wrappingLabelWithString: t)
    l.font = Stil.schrift(g); l.textColor = c
    l.isSelectable = false
    l.preferredMaxLayoutWidth = breite
    l.translatesAutoresizingMaskIntoConstraints = false
    l.widthAnchor.constraint(equalToConstant: breite).isActive = true
    return l
}
func symbol(_ name: String, _ pt: CGFloat = 15, _ w: NSFont.Weight = .medium) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: pt, weight: w))
}

// MARK: - Feder (leichtes Überschwingen, ~4 %)

final class Feder {
    private(set) var wert: CGFloat
    private var start: CGFloat = 0, ziel: CGFloat, t0 = 0.0, dauer = 0.5
    private var takt: Timer?
    var schritt: ((CGFloat) -> Void)?
    init(_ w: CGFloat) { wert = w; ziel = w }
    func setze(_ z: CGFloat, animiert: Bool = true, dauer d: Double = 0.5) {
        if !animiert || Stil.ruhig || d <= 0 {
            takt?.invalidate(); takt = nil; wert = z; ziel = z; schritt?(z); return
        }
        guard z != ziel else { return }
        start = wert; ziel = z; t0 = CACurrentMediaTime(); dauer = d
        if takt == nil {
            let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common); takt = t
        }
    }
    private func tick() {
        let t = (CACurrentMediaTime() - t0) / dauer
        if t >= 1 { wert = ziel; takt?.invalidate(); takt = nil } else { wert = start + (ziel - start) * Feder.kurve(t) }
        schritt?(wert)
    }
    /// gedämpfte Feder (Dämpfung 0,7 → ca. 4,6 % Überschwingen), normiert auf 0…1
    static func kurve(_ t: Double) -> CGFloat {
        let z = 0.7, w = 8.6, wd = w * (1 - z * z).squareRoot()
        return CGFloat(1 - exp(-z * w * t) * (cos(wd * t) + z * w / wd * sin(wd * t)))
    }
    deinit { takt?.invalidate() }
}

// MARK: - Grundlage für gezeichnete Steuerelemente

/// Zustände (28.11., „man sieht oft nicht, dass man drüber ist – oder drei Sachen wirken ausgewählt“) – EIN Modell für alle:
/// gewählt/aktiv = invertiert · Schweben = Fläche 0,07 + Haarlinie 0,35 · gedrückt = Fläche 0,18 bzw. kurz invertiert ·
/// Tastatur-/Controller-Fokus = 1 pt weiße Linie 2 pt innen (nur nach Tastatur/Controller, weg bei Mausbewegung) · aus = 40 %.
/// Es gibt immer nur EIN Schweben: das neue löscht das alte; bewegte Ansichten und offene Aufklappmenüs löschen es auch.
class Steuer: NSView {
    override var isFlipped: Bool { true }
    /// das eine Bedienteil, über dem die Maus gerade ist
    private(set) static weak var schwebend: Steuer?
    var an = true { didSet { if an != oldValue { Bewegung.ueberblende(self); if !an { schwebt = false } }; needsDisplay = true } }
    var schwebt = false { didSet {
        guard schwebt != oldValue else { return }
        if schwebt {
            if let a = Steuer.schwebend, a !== self { a.schwebt = false }
            Steuer.schwebend = self
        } else if Steuer.schwebend === self { Steuer.schwebend = nil }
        if an { Bewegung.ueberblende(self, dauer: Bewegung.schweben) }
        needsDisplay = true
        schwebenGeaendert()
    } }
    var gedrueckt = false { didSet { if gedrueckt != oldValue { druckWirkung(gedrueckt); needsDisplay = true } } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    /// unter einem offenen Aufklappmenü schwebt nichts (Tracking-Bereiche melden sich auch darunter)
    override func mouseEntered(with e: NSEvent) {
        if let m = Menue.offen, !isDescendant(of: m) { return }
        guard an else { return }
        schwebt = true
    }
    override func mouseExited(with e: NSEvent) { schwebt = false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { schwebt = false; if gedrueckt { gedrueckt = false } }
    }
    override func viewDidHide() { super.viewDidHide(); schwebt = false }
    final override func draw(_ r: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if !an { ctx.saveGState(); ctx.setAlpha(0.4); ctx.beginTransparencyLayer(auxiliaryInfo: nil) }
        Raster.mitHaar(self) { zeichne() }
        if !an { ctx.endTransparencyLayer(); ctx.restoreGState() }
    }
    func zeichne() {}
    /// eigene Druck-Bewegung je Bedienteil (Standard: auf 0,97 und zurück)
    func druckWirkung(_ unten: Bool) { Bewegung.druecke(self, unten) }
    func schwebenGeaendert() {}
    func punkt(_ e: NSEvent) -> NSPoint { convert(e.locationInWindow, from: nil) }

    /// Maus bewegt (App.mausBewegt): liegt das schwebende Teil nicht mehr unter der Maus (Ansicht weggeglitten, Seite neu
    /// aufgebaut, Menü darüber), wird sein Schweben gelöscht – kein „hängendes“ Schweben mehr
    static func pruefeSchweben(_ e: NSEvent) {
        guard let s = schwebend else { return }
        guard let w = s.window, e.window === w, let cv = w.contentView, !s.isHiddenOrHasHiddenAncestor else { s.schwebt = false; return }
        let p = s.convert(e.locationInWindow, from: nil)
        let treffer = cv.hitTest(cv.superview?.convert(e.locationInWindow, from: nil) ?? e.locationInWindow)
        if !s.visibleRect.contains(p) || !(treffer?.isDescendant(of: s) ?? false) { s.schwebt = false }
    }
    static func schwebenWeg() { schwebend?.schwebt = false }
}

/// Segmente (28.11. spät): Schweben je Feld – für Kontaktbogen und Vorschau von außen setzbar
protocol FeldSchweben: AnyObject {
    func schwebeFeld(_ i: Int?)
}

/// Klick-Steuerelement: gedrückt beim Drücken, Auslösen beim Loslassen über dem Element
class KlickSteuer: Steuer {
    var klick: (() -> Void)?
    override func mouseDown(with e: NSEvent) { guard an else { return }; gedrueckt = true }
    override func mouseDragged(with e: NSEvent) { gedrueckt = bounds.contains(punkt(e)) }
    override func mouseUp(with e: NSEvent) {
        let los = gedrueckt && an
        gedrueckt = false
        if los { ausloesen() }
    }
    /// Maus, Tastatur oder Controller: erst die eigene Bewegung des Bedienteils, dann die Aktion
    func ausloesen() { ausgeloest(); klick?() }
    /// eigene Mikro-Bewegung beim Auslösen (jedes Bedienteil eine andere)
    func ausgeloest() {}
}

// MARK: - Mikro-Bewegungen (28.11., „jeder Klick sollte etwas anderes machen“)

/// Kurze, gezielte Bewegungen je Bedienteil: höchstens 0,25 s, Kurve 0.2, 0.8, 0.2, 1, nur Ebenen (kein Neuzeichnen je Bild).
/// „Bewegung reduzieren“: keine Bewegung, sofort der Endstand. Vorschau-Bilder: gar keine (Bewegung.still).
/// Für den Kontaktbogen (vorschau.swift) lassen sich die Bahnen sammeln statt abspielen (`aufnahme`).
enum Mikro {
    static let kurve = Bewegung.kurve
    static let ohneAktion: [String: CAAction] = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "opacity": NSNull(),
                                                 "transform": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull(), "path": NSNull(), "strokeEnd": NSNull(),
                                                 "strokeStart": NSNull(), "sublayers": NSNull(), "mask": NSNull()]
    /// > 0: der nächste Textwechsel einer GlasText-Zahl rollt nach oben, < 0 nach unten, 0: nicht
    static var rollen = 0
    struct Bahn { let ebene: CALayer; let pfad: String; let werte: [Any]; let zeiten: [Double]; let dauer: Double; let beginn: Double }
    /// Kontaktbogen: Bahnen sammeln statt abspielen
    static var aufnahme: [Bahn]?
    static var aufnahmeEnde: [() -> Void] = []
    /// Kontaktbogen: Zeitversatz neuer Bahnen (s) – ein Ziehen über mehrere Ereignisse als Zeitachse aufnehmen
    static var aufnahmeVersatz = 0.0

    /// Ebene der Ansicht, wenn Bewegung erlaubt ist (im Fenster, keine Vorschau)
    static func ebene(_ v: NSView) -> CALayer? {
        guard v.window != nil, !Bewegung.still else { return nil }
        v.wantsLayer = true; return v.layer
    }
    static var bewegt: Bool { !Bewegung.ruhig }
    /// Bildpunkte je logischer Einheit von `v` (für scharfe Ebenen-Bilder in skalierten Ansichten)
    static func skala(_ v: NSView) -> CGFloat { (v.window?.backingScaleFactor ?? 2) / Raster.haarFuer(v) }
    /// +1: Ebenen-y wächst nach oben, −1: nach unten (gespiegelte Ebene)
    static func oben(_ l: CALayer) -> CGFloat { l.contentsAreFlipped() ? -1 : 1 }
    /// Rechteck in den Koordinaten der Ansicht `v` → Koordinaten ihrer Ebene
    static func rahmen(_ r: NSRect, in v: NSView) -> CGRect {
        guard let l = v.layer else { return r }
        let ebeneUnten = oben(l) < 0
        return v.isFlipped == ebeneUnten ? r : CGRect(x: r.minX, y: v.bounds.height - r.maxY, width: r.width, height: r.height)
    }
    /// Bild für eine Ebene (gespiegelt gezeichnet wie die Ansichten), `skala` Bildpunkte je Einheit
    static func bild(_ g: NSSize, skala: CGFloat, _ zeichne: () -> Void) -> CGImage? {
        let w = max(1, Int((g.width * skala).rounded(.up))), h = max(1, Int((g.height * skala).rounded(.up)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: skala, y: -skala)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        zeichne()
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
    /// Ebene obenauf in `v` (wiederverwendet, je Name eine)
    static func deckel(_ v: NSView, _ name: String, _ neu: (CALayer) -> Void = { _ in }) -> CALayer? {
        guard let l = ebene(v) else { return nil }
        if let d = l.sublayers?.first(where: { $0.name == name }) {
            if l.sublayers?.last !== d { d.removeFromSuperlayer(); l.addSublayer(d) }
            return d
        }
        let d = CALayer(); d.name = name; d.actions = ohneAktion
        neu(d)
        l.addSublayer(d)
        return d
    }
    static func formDeckel(_ v: NSView, _ name: String) -> CAShapeLayer? {
        guard let l = ebene(v) else { return nil }
        if let d = l.sublayers?.first(where: { $0.name == name }) as? CAShapeLayer {
            if l.sublayers?.last !== d { d.removeFromSuperlayer(); l.addSublayer(d) }
            return d
        }
        let d = CAShapeLayer(); d.name = name; d.actions = ohneAktion
        l.addSublayer(d)
        return d
    }
    /// Differenz-Mischung: Weiß kehrt um, was darunter liegt (Blitz, Fokus)
    static func differenz(_ l: CALayer) { l.compositingFilter = CIFilter(name: "CIDifferenceBlendMode") }

    /// Bahn abspielen (Endstand steht danach in der Ebene); `fertig` nach dem Ende
    static func spiele(_ l: CALayer, _ pfad: String, _ werte: [Any], zeiten: [Double]? = nil, dauer: Double = 0.22, beginn: Double = 0,
                       kurve k: CAMediaTimingFunction = kurve, name: String, fertig: (() -> Void)? = nil) {
        guard werte.count >= 2 else { return }
        let z = zeiten ?? (0..<werte.count).map { Double($0) / Double(werte.count - 1) }
        if aufnahme != nil {
            aufnahme?.append(Bahn(ebene: l, pfad: pfad, werte: werte, zeiten: z, dauer: dauer, beginn: beginn + aufnahmeVersatz))
            if let fertig { aufnahmeEnde.append(fertig) }
            return
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let fertig { CATransaction.setCompletionBlock(fertig) }
        l.setValue(werte.last, forKeyPath: pfad)
        if bewegt {
            let a = CAKeyframeAnimation(keyPath: pfad)
            a.values = werte; a.keyTimes = z.map { NSNumber(value: $0) }; a.duration = dauer
            a.timingFunctions = Array(repeating: k, count: werte.count - 1)
            if beginn > 0 { a.beginTime = l.convertTime(CACurrentMediaTime(), from: nil) + beginn; a.fillMode = .backwards }
            l.add(a, forKey: name)
        }
        CATransaction.commit()
    }
    /// Kontaktbogen: alle gesammelten Bahnen auf den Stand zur Zeit `t` (s) setzen
    static func probe(_ t: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for b in aufnahme ?? [] {
            let lokal = min(1, max(0, (t - b.beginn) / b.dauer))
            let k = Double(AufbauKurve.weich(lokal))
            var i = 0
            while i < b.zeiten.count - 2 && k > b.zeiten[i + 1] { i += 1 }
            let a = b.zeiten[i], e = b.zeiten[min(i + 1, b.zeiten.count - 1)]
            let f = e > a ? CGFloat(min(1, max(0, (k - a) / (e - a)))) : 1
            b.ebene.setValue(mische(b.werte[i], b.werte[min(i + 1, b.werte.count - 1)], f), forKeyPath: b.pfad)
        }
        CATransaction.commit()
    }
    private static func mische(_ a: Any, _ b: Any, _ f: CGFloat) -> Any {
        func m(_ p: CGFloat, _ q: CGFloat) -> CGFloat { p + (q - p) * f }
        if let x = a as? NSNumber, let y = b as? NSNumber { return NSNumber(value: Double(m(CGFloat(x.doubleValue), CGFloat(y.doubleValue)))) }
        if let x = a as? NSValue, let y = b as? NSValue {
            let typ = String(cString: x.objCType)
            if typ.contains("CATransform3D") {
                let p = x.caTransform3DValue, q = y.caTransform3DValue
                var r = p
                r.m11 = m(p.m11, q.m11); r.m22 = m(p.m22, q.m22); r.m41 = m(p.m41, q.m41); r.m42 = m(p.m42, q.m42)
                r.m12 = m(p.m12, q.m12); r.m21 = m(p.m21, q.m21)
                return NSValue(caTransform3D: r)
            }
            if typ.contains("CGRect") || typ.contains("NSRect") {
                let p = x.rectValue, q = y.rectValue
                return NSValue(rect: NSRect(x: m(p.minX, q.minX), y: m(p.minY, q.minY), width: m(p.width, q.width), height: m(p.height, q.height)))
            }
            if typ.contains("CGPoint") || typ.contains("NSPoint") { let p = x.pointValue, q = y.pointValue; return NSValue(point: NSPoint(x: m(p.x, q.x), y: m(p.y, q.y))) }
            if typ.contains("CGSize") || typ.contains("NSSize") { let p = x.sizeValue, q = y.sizeValue; return NSValue(size: NSSize(width: m(p.width, q.width), height: m(p.height, q.height))) }
        }
        return f < 0.5 ? a : b
    }
    /// Knopf: 1 pt nach innen (je Kante), um die Mitte, auf die eigene Transformation der Ebene
    private static func innen(_ v: NSView, _ l: CALayer) -> CATransform3D {
        let b = l.bounds, ap = l.anchorPoint, h = Raster.haarFuer(v)
        let sx = max(0.5, (b.width - 2 * h) / max(1, b.width)), sy = max(0.5, (b.height - 2 * h) / max(1, b.height))
        let dx = (0.5 - ap.x) * b.width, dy = (0.5 - ap.y) * b.height
        return CATransform3DConcat(CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(dx, dy, 0), sx, sy, 1), -dx, -dy, 0), l.transform)
    }
    /// Knopf gedrückt: 1 pt hinein (bleibt, solange gedrückt), losgelassen: zurück
    static func knopfDruck(_ v: NSView, _ unten: Bool) {
        guard let l = ebene(v), bewegt else { return }
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = l.presentation()?.transform ?? l.transform
        a.toValue = unten ? innen(v, l) : l.transform
        a.duration = unten ? 0.08 : Bewegung.kurz; a.timingFunction = Bewegung.kurve
        if unten { a.fillMode = .forwards; a.isRemovedOnCompletion = false }
        l.add(a, forKey: "druck")
    }
    /// Knopf ausgelöst: einmal hinein und heraus + invertierter Blitz (Weiß in Differenz-Mischung, verblasst)
    static func knopfBlitz(_ v: NSView) {
        guard let l = ebene(v) else { return }
        l.removeAnimation(forKey: "druck")
        spiele(l, "transform", [innen(v, l), l.transform].map { NSValue(caTransform3D: $0) }, dauer: 0.2, name: "druck")
        guard let blitz = deckel(v, "blitz", { d in d.backgroundColor = NSColor.white.cgColor; differenz(d) }) else { return }
        blitz.frame = l.bounds
        spiele(blitz, "opacity", [1, 1, 0], zeiten: [0, 0.3, 1], dauer: 0.24, name: "blitz")
    }

    /// zufälliges 1-Bit-Pixelmuster (2-pt-Punkte), wird von rechts nach links verdichtet – für das Wischen der Quellen-Zeilen
    static func pixelMuster(_ g: NSSize, skala: CGFloat, farbe: NSColor = .white) -> CGImage? {
        var zufall: UInt64 = 0x9E3779B97F4A7C15
        func r() -> Double { zufall ^= zufall << 13; zufall ^= zufall >> 7; zufall ^= zufall << 17; return Double(zufall % 1000) / 1000 }
        return bild(g, skala: skala) {
            farbe.setFill()
            let k: CGFloat = 2
            var x: CGFloat = 0
            while x < g.width {
                let dichte = 0.08 + 0.7 * Double(x / max(1, g.width))   // links dünn, rechts dicht (läuft nach links)
                var y: CGFloat = 0
                while y < g.height { if r() < dichte { NSRect(x: x, y: y, width: k, height: k).fill() }; y += k }
                x += k
            }
        }
    }
}

// MARK: - Pixel-Spur (28.11. spät, „alle Regler cool animiert beim Sliden, irgendwie pixelartig“)

/// EINE Spur für alle Regler (Einstellungen, Tab-Menü-Ton, Lautstärke-Hinweis): eine Reihe quadratischer Zellen
/// (3 × 3 Einheiten, 1 Lücke, auf ganze Bildpunkte gelegt). Gefüllt = weiß, leer = 0,13; die Randzelle zeigt Teilwerte als
/// geordnetes 3×3-Dither (1-Bit-Look); über 100 % (Verstärkung) Schachbrett-Dither. Griff = volles Quadrat über zwei Zellen,
/// eine Zelle höher als die Spur, springt Zelle für Zelle.
/// Bewegung (nur Ebenen, je Änderung nur die geänderten Zellen): jede Zelle kippt mit kurzem Pop (an: wächst um eine Lücke und
/// setzt sich, aus: blitzt und sinkt ab, ~50 ms), beim Ziehen sprühen 2–4 Dither-Funken hinter dem Griff (150 ms), ein Klick
/// füllt/leert die Zellen als schnelle Welle vom alten zum neuen Wert (8 ms je Zelle, höchstens 0,25 s).
/// „Bewegung reduzieren“: sofort der Endstand, keine Funken. Vorschau-Bilder: gezeichnet (`zeichne`), gleiche Maße.
final class PixelSpur {
    enum Art: Hashable { case aus, an, boost, rand(Int) }
    struct Mass: Equatable {
        var x0: CGFloat, y0: CGFloat, einheit: CGFloat
        var zellePx: Int, abstandPx: Int, n: Int
        var zelle: CGFloat { CGFloat(zellePx) * einheit }
        var abstand: CGFloat { CGFloat(abstandPx) * einheit }
        var schritt: CGFloat { zelle + abstand }
        var breite: CGFloat { CGFloat(n) * schritt - abstand }
        func zelleRahmen(_ i: Int) -> NSRect { NSRect(x: x0 + CGFloat(i) * schritt, y: y0, width: zelle, height: zelle) }
        /// Griff über den Zellen kk, kk+1; eine Zelle höher als die Spur (je Seite eine halbe)
        func griffRahmen(_ kk: Int, gross: Bool) -> NSRect {
            let hoch = CGFloat((zellePx + abstandPx) / 2) * einheit, s = 2 * zelle + abstand
            let r = NSRect(x: x0 + CGFloat(kk) * schritt, y: y0 - hoch, width: s, height: s)
            return gross ? r.insetBy(dx: -abstand, dy: -abstand) : r
        }
    }

    /// Maße für eine Spur der Breite `breite` (logisch) mit Mitte `mitteY`; `einheit` = logische Einheiten je Bildpunkt.
    /// Mit `ansicht` im Fenster wird die Ecke auf einen ganzen Bildpunkt gelegt.
    static func mass(breite: CGFloat, links: CGFloat = 0, mitteY: CGFloat, einheit e: CGFloat, ansicht: NSView? = nil, zelle: CGFloat = 3, luecke: CGFloat = 1) -> Mass {
        var zp = max(2, Int((zelle / e).rounded())); let ap = max(1, Int((luecke / e).rounded()))
        let breitePx = max(0, Int((breite / e).rounded(.down)))
        var n = (breitePx + ap) / (zp + ap)
        while n > 160 { zp += 1; n = (breitePx + ap) / (zp + ap) }
        n = max(3, n)
        let belegtPx = n * (zp + ap) - ap
        var x0 = links + CGFloat(max(0, breitePx - belegtPx) / 2) * e
        var y0 = mitteY - CGFloat(zp) * e / 2
        if let v = ansicht, let w = v.window {
            let s = w.backingScaleFactor
            let p = v.convert(NSPoint(x: x0, y: y0), to: nil)
            let q = v.convert(NSPoint(x: (p.x * s).rounded() / s, y: (p.y * s).rounded() / s), from: nil)
            x0 = q.x; y0 = q.y
        } else {
            x0 = (x0 / e).rounded() * e; y0 = (y0 / e).rounded() * e
        }
        return Mass(x0: x0, y0: y0, einheit: e, zellePx: zp, abstandPx: ap, n: n)
    }

    /// Zustand je Zelle: gefüllt von Anteil `a` bis `f` (0…1), Randzellen gedithert; ab `boost` (0…1) Schachbrett
    static func arten(n: Int, f: CGFloat, a: CGFloat, boost: CGFloat?) -> [Art] {
        let F = max(0, min(1, f)) * CGFloat(n), A = max(0, min(1, a)) * CGFloat(n)
        let lo = min(F, A), hi = max(F, A), B = boost.map { $0 * CGFloat(n) }
        return (0..<n).map { i in
            let c = max(0, min(hi, CGFloat(i + 1)) - max(lo, CGFloat(i)))
            if c >= 0.94 { return B.map { CGFloat(i) + 0.5 > $0 } == true ? .boost : .an }
            if c <= 0.06 { return .aus }
            return .rand(max(1, min(8, Int((c * 9).rounded()))))
        }
    }
    /// erste der beiden Griff-Zellen: gleich hinter dem gefüllten Teil (die Randzelle bleibt sichtbar)
    static func griffZelle(n: Int, f: CGFloat, a: CGFloat) -> Int {
        let F = max(0, min(1, f)) * CGFloat(n), A = max(0, min(1, a)) * CGFloat(n)
        let k = F >= A ? Int((F - 0.06).rounded(.up)) : Int((F + 0.06).rounded(.down)) - 2
        return max(0, min(n - 2, k))
    }

    // MARK: Zellbilder (winzig, je Art/Farbe/Größe einmal)
    private static var bilder: [String: CGImage] = [:]
    /// geordnetes 3×3-Dither: Stufe L zündet die Teilpunkte mit Wert < L
    private static let matrix = [[0, 7, 3], [6, 5, 2], [4, 1, 8]]
    static func bild(_ art: Art, _ farbe: NSColor, aus: CGFloat, px: Int) -> CGImage? {
        let c = farbe.usingColorSpace(.sRGB) ?? farbe
        let key = "\(art)|\(px)|\(Int(aus * 1000))|\(Int(c.redComponent * 255)),\(Int(c.greenComponent * 255)),\(Int(c.blueComponent * 255)),\(Int(c.alphaComponent * 255))"
        if let b = bilder[key] { return b }
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        func grenze(_ k: Int) -> Int { k * px / 3 }
        for j in 0..<3 { for i in 0..<3 {
            let an: Bool
            var alpha = aus
            switch art {
            case .aus: an = false
            case .an: an = true
            case .boost: an = (i + j) % 2 == 0; if !an { alpha = 0.3 }
            case .rand(let l): an = matrix[j][i] < l
            }
            ctx.setFillColor(c.withAlphaComponent(c.alphaComponent * (an ? 1 : alpha)).cgColor)
            ctx.fill(CGRect(x: grenze(i), y: grenze(j), width: grenze(i + 1) - grenze(i), height: grenze(j + 1) - grenze(j)))
        } }
        guard let b = ctx.makeImage() else { return nil }
        if bilder.count > 4000 { bilder.removeAll() }
        bilder[key] = b
        return b
    }

    /// gezeichnet (Vorschau-Bilder, Hinweis-Toast): Zellen + Griff im aktuellen Zeichen-Kontext
    static func zeichne(_ m: Mass, _ arten: [Art], griff kk: Int?, farbe: (Int) -> NSColor, aus: CGFloat, haar: CGFloat, gross: Bool = false) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState(); ctx.interpolationQuality = .none
        for i in 0..<min(m.n, arten.count) {
            if let b = bild(arten[i], farbe(i), aus: aus, px: m.zellePx) { ctx.draw(b, in: m.zelleRahmen(i)) }
        }
        ctx.restoreGState()
        if let kk {
            let r = m.griffRahmen(kk, gross: gross)
            NSColor.black.setFill(); r.insetBy(dx: -haar, dy: -haar).fill()
            Raster.text.setFill(); r.fill()
        }
    }

    // MARK: Ebenen (im Fenster)
    private weak var ansicht: NSView?
    private let wurzel = CALayer()
    private var zellen: [CALayer] = []
    private var stand: [Art] = []
    private var standBild: [CGImage?] = []
    private let griff = CALayer()
    private var funken: [CALayer] = []
    private var funkeNr = 0, letzterFunke = 0.0
    private var mass: Mass?
    private var griffK = -1
    var farbe: (Int, Int) -> NSColor = { _, _ in Raster.text }
    var ausAlpha: (Bool) -> CGFloat = { $0 ? 0.22 : 0.13 }
    enum Modus { case sofort, ziehen, sprung }

    init(_ v: NSView, _ l: CALayer) {
        ansicht = v
        wurzel.actions = Mikro.ohneAktion; wurzel.frame = l.bounds; wurzel.name = "pixelSpur"
        griff.actions = Mikro.ohneAktion
        griff.backgroundColor = Raster.text.cgColor; griff.borderColor = NSColor.black.cgColor
        l.addSublayer(wurzel)
    }
    func weg() { wurzel.removeFromSuperlayer() }
    func aus(_ aus: Bool) { wurzel.opacity = aus ? 0.4 : 1 }

    private func rahmen(_ r: NSRect) -> CGRect { ansicht.map { Mikro.rahmen(r, in: $0) } ?? r }

    func stelle(_ m: Mass, _ neu: [Art], griff kk: Int, hell: Bool, gross: Bool, modus: Modus) {
        guard let v = ansicht else { return }
        if let l = v.layer, wurzel.frame != l.bounds { CATransaction.begin(); CATransaction.setDisableActions(true); wurzel.frame = l.bounds; CATransaction.commit() }
        let ausA = ausAlpha(hell)
        let haar = Raster.haarFuer(v)
        func bildFuer(_ i: Int, _ a: Art) -> CGImage? { PixelSpur.bild(a, farbe(i, m.n), aus: ausA, px: m.zellePx) }
        let neuBilder = neu.indices.map { bildFuer($0, neu[$0]) }
        // neue Maße: Zellen neu anlegen, ohne Bewegung
        if mass != m || zellen.count != neu.count {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            zellen.forEach { $0.removeFromSuperlayer() }
            zellen = neu.indices.map { i in
                let z = CALayer(); z.actions = Mikro.ohneAktion
                z.contentsGravity = .resize; z.magnificationFilter = .nearest; z.minificationFilter = .nearest
                z.frame = rahmen(m.zelleRahmen(i)); z.contents = neuBilder[i]
                wurzel.addSublayer(z); return z
            }
            if griff.superlayer == nil { wurzel.addSublayer(griff) } else { griff.removeFromSuperlayer(); wurzel.addSublayer(griff) }
            funken.forEach { $0.removeFromSuperlayer(); wurzel.addSublayer($0) }
            setzeGriff(m, kk, gross: gross, haar: haar)
            CATransaction.commit()
            mass = m; stand = neu; standBild = neuBilder; griffK = kk
            return
        }
        let bewegt = Mikro.bewegt && modus != .sofort
        // geänderte Zellen, geordnet vom alten Griff aus (Welle läuft zum neuen Wert)
        var geaendert: [Int] = []
        var nurHell: [Int] = []
        for i in neu.indices {
            if neu[i] != stand[i] { geaendert.append(i) }
            else if neuBilder[i] !== standBild[i] { nurHell.append(i) }
        }
        let start = griffK
        geaendert.sort { abs($0 - start) < abs($1 - start) }
        let schritt = geaendert.isEmpty ? 0 : min(0.008, 0.25 / Double(geaendert.count))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for i in nurHell { zellen[i].contents = neuBilder[i] }
        if !bewegt { for i in geaendert { zellen[i].removeAllAnimations(); zellen[i].contents = neuBilder[i] } }
        CATransaction.commit()
        if bewegt {
            let pop = (m.zelle + 2 * m.abstand) / max(0.001, m.zelle)
            for (k, i) in geaendert.enumerated() {
                let z = zellen[i], beginn = Double(k) * schritt
                let alt: Any = standBild[i] ?? NSNull(), nb: Any = neuBilder[i] ?? NSNull()
                let warAn = stand[i] == .an || stand[i] == .boost, wirdAn = neu[i] == .an || neu[i] == .boost
                if wirdAn && !warAn {
                    // an: wächst um eine Lücke, setzt sich
                    Mikro.spiele(z, "contents", [alt, nb, nb], zeiten: [0, 0.2, 1], dauer: 0.05, beginn: beginn, name: "pz")
                    Mikro.spiele(z, "transform", [CATransform3DIdentity, CATransform3DMakeScale(pop, pop, 1), CATransform3DIdentity].map { NSValue(caTransform3D: $0) }, zeiten: [0, 0.05, 1], dauer: 0.06, beginn: beginn, name: "pzPop")
                } else if warAn && !wirdAn {
                    // aus: kurz heller Blitz (voll + Pop), dann sinkt sie ab
                    Mikro.spiele(z, "contents", [alt, alt, nb], zeiten: [0, 0.35, 1], dauer: 0.06, beginn: beginn, name: "pz")
                    Mikro.spiele(z, "transform", [CATransform3DIdentity, CATransform3DMakeScale(pop, pop, 1), CATransform3DIdentity].map { NSValue(caTransform3D: $0) }, zeiten: [0, 0.05, 1], dauer: 0.05, beginn: beginn, name: "pzPop")
                } else {
                    Mikro.spiele(z, "contents", [alt, nb], dauer: 0.04, beginn: beginn, name: "pz")
                }
            }
        }
        // Griff
        let altPos = griff.position
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if modus != .sprung { griff.removeAnimation(forKey: "gp"); Mikro.aufnahme?.removeAll { $0.ebene === griff } }
        setzeGriff(m, kk, gross: gross, haar: haar)
        CATransaction.commit()
        if modus == .sprung && bewegt && kk != griffK {
            let dauer = max(0.05, min(0.25, Double(abs(kk - griffK)) * 0.008))
            Mikro.spiele(griff, "position", [NSValue(point: altPos), NSValue(point: griff.position)], dauer: dauer,
                         kurve: CAMediaTimingFunction(name: .linear), name: "gp")
        }
        if modus == .ziehen && bewegt && !geaendert.isEmpty && kk != griffK { funke(m, kk, rechts: kk > griffK) }
        stand = neu; standBild = neuBilder; griffK = kk
    }

    private func setzeGriff(_ m: Mass, _ kk: Int, gross: Bool, haar: CGFloat) {
        let r = m.griffRahmen(kk, gross: gross).insetBy(dx: -haar, dy: -haar)
        griff.frame = rahmen(r); griff.borderWidth = haar
    }

    /// 2–4 Dither-Funken gleich hinter dem Griff (gegen die Zugrichtung), verlöschen in 150 ms
    private func funke(_ m: Mass, _ kk: Int, rechts: Bool) {
        let jetzt = CACurrentMediaTime()
        guard jetzt - letzterFunke > 0.03 || Mikro.aufnahme != nil else { return }
        letzterFunke = jetzt
        while funken.count < 12 {
            let f = CALayer(); f.actions = Mikro.ohneAktion; f.backgroundColor = Raster.text.cgColor; f.opacity = 0
            wurzel.insertSublayer(f, below: griff); funken.append(f)
        }
        let punktPx = max(1, m.zellePx / 3), punkt = CGFloat(punktPx) * m.einheit
        let g = m.griffRahmen(kk, gross: false)
        let anzahl = 2 + Int.random(in: 0...2)
        for _ in 0..<anzahl {
            let f = funken[funkeNr % funken.count]; funkeNr += 1
            let weit = CGFloat(Int.random(in: 1...Int(max(2, (2.5 * m.schritt / punkt).rounded())))) * punkt
            let x = rechts ? g.minX - weit - punkt : g.maxX + weit
            let y = m.y0 + CGFloat(Int.random(in: -Int((m.schritt / punkt).rounded())...Int(((m.zelle + m.schritt) / punkt).rounded()))) * punkt
            let r = NSRect(x: ((x - m.x0) / punkt).rounded() * punkt + m.x0, y: ((y - m.y0) / punkt).rounded() * punkt + m.y0, width: punkt, height: punkt)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            f.removeAllAnimations(); f.frame = rahmen(r)
            CATransaction.commit()
            let p = f.position, d = CGFloat(Int.random(in: -1...1)) * punkt
            Mikro.spiele(f, "opacity", [1, 0.9, 0], zeiten: [0, 0.4, 1], dauer: 0.15, kurve: CAMediaTimingFunction(name: .linear), name: "funke")
            Mikro.spiele(f, "position", [NSValue(point: p), NSValue(point: NSPoint(x: p.x, y: p.y + d))], dauer: 0.15, name: "funkeP")
        }
    }
}

/// Grundlage aller Regler: Wert als Anteil 0…1, Füllung ab `neutralAnteil`, ab `boostAb` Verstärkung; optional Farbverlauf
/// je Zelle. Unterklassen setzen `anteil` und `zieht` (Ziehen = Griff folgt sofort + Funken, sonst Welle).
class PixelRegler: Steuer {
    var anteil: CGFloat = 0 { didSet { if anteil != oldValue { stelle(zieht ? .ziehen : (window != nil ? .sprung : .sofort)) } } }
    var neutralAnteil: CGFloat = 0 { didSet { if neutralAnteil != oldValue { stelle(.sofort) } } }
    var boostAb: CGFloat? { didSet { stelle(.sofort) } }
    var farbVerlauf: NSGradient? { didSet { stelle(.sofort) } }
    var zieht = false
    private(set) var spur: PixelSpur?
    override var an: Bool { didSet { spur?.aus(!an) } }

    func zellMass() -> PixelSpur.Mass {
        let e = Raster.haarFuer(self) / (window?.backingScaleFactor ?? 2)
        return PixelSpur.mass(breite: bounds.width, mitteY: bounds.midY, einheit: e, ansicht: self)
    }
    /// Anteil an der Stelle px (Mausposition, logisch)
    func anteil(bei px: CGFloat) -> CGFloat { let m = zellMass(); return max(0, min(1, (px - m.x0) / max(1, m.breite))) }
    /// x-Mitte des Anteils (für Marken auf der Spur)
    func x(anteil a: CGFloat) -> CGFloat { let m = zellMass(); return m.x0 + m.breite * max(0, min(1, a)) }
    private func farbe(_ i: Int, _ n: Int) -> NSColor {
        guard let g = farbVerlauf else { return Raster.text }
        return g.interpolatedColor(atLocation: (CGFloat(i) + 0.5) / CGFloat(max(1, n)))
    }
    private func ausAlpha(_ hell: Bool) -> CGFloat { farbVerlauf != nil ? (hell ? 0.4 : 0.3) : (hell ? 0.22 : 0.13) }
    func stelle(_ modus: PixelSpur.Modus) {
        guard let s = spur else { needsDisplay = true; return }
        let m = zellMass()
        let arten = PixelSpur.arten(n: m.n, f: anteil, a: neutralAnteil, boost: boostAb)
        s.stelle(m, arten, griff: PixelSpur.griffZelle(n: m.n, f: anteil, a: neutralAnteil), hell: schwebt && an, gross: (schwebt || gedrueckt) && an, modus: modus)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let l = Mikro.ebene(self) {
            if spur == nil {
                let s = PixelSpur(self, l)
                s.farbe = { [weak self] i, n in self?.farbe(i, n) ?? Raster.text }
                s.ausAlpha = { [weak self] h in self?.ausAlpha(h) ?? 0.13 }
                spur = s
            }
            spur?.aus(!an)
        } else { spur?.weg(); spur = nil }
        stelle(.sofort); needsDisplay = true
    }
    override func setFrameSize(_ s: NSSize) { let alt = frame.size; super.setFrameSize(s); if alt != s { stelle(.sofort) } }
    override func schwebenGeaendert() { stelle(.sofort) }
    override func druckWirkung(_ unten: Bool) { stelle(.sofort) }
    /// fest Gezeichnetes unter den Zellen (Marken)
    func zeichneGrund() {}
    override func zeichne() {
        zeichneGrund()
        guard spur == nil else { return }
        let m = zellMass()
        PixelSpur.zeichne(m, PixelSpur.arten(n: m.n, f: anteil, a: neutralAnteil, boost: boostAb), griff: PixelSpur.griffZelle(n: m.n, f: anteil, a: neutralAnteil),
                          farbe: { farbe($0, m.n) }, aus: ausAlpha(schwebt), haar: Raster.haar, gross: schwebt || gedrueckt)
    }
}

// MARK: - Symbol-Knopf (Leiste, Schließen)

final class SymbolKnopf: KlickSteuer {
    var aktiv = false { didSet { if aktiv != oldValue { Bewegung.ueberblende(self) }; needsDisplay = true } }
    private var name: String
    private let pt: CGFloat, groesse: NSSize
    var hover = Stil.kapselHover
    init(_ name: String, _ tipp: String, pt: CGFloat = 15, breite: CGFloat = 32, hoehe: CGFloat = 30) {
        self.name = name; self.pt = pt; groesse = NSSize(width: breite, height: hoehe)
        super.init(frame: NSRect(origin: .zero, size: groesse))
        toolTip = tipp
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { groesse }
    func setzeSymbol(_ n: String) { name = n; needsDisplay = true }
    override func zeichne() {
        // Raster: aktiv = invertiert (weiße Fläche, schwarzes Symbol), Schweben = leichte Fläche, keine Ecken
        if aktiv { Raster.text.setFill(); bounds.fill() }
        else if gedrueckt { NSColor.white.withAlphaComponent(0.14).setFill(); bounds.fill() }
        else if schwebt { NSColor.white.withAlphaComponent(0.07).setFill(); bounds.fill() }
        let f: NSColor = aktiv ? .black : (schwebt ? Raster.text : Raster.grau)
        Zeichnen.symbol(name, gedrueckt ? pt * 0.86 : pt, .regular, f, mitte: NSPoint(x: bounds.midX, y: bounds.midY))
    }
}

// MARK: - Knopf (normal, ghost, Akzent)

final class Knopf: KlickSteuer {
    enum Art { case normal, ghost, akzent, gefahr }
    var titel: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    let art: Art
    let sym: String?
    private var schrift: NSFont { Stil.schrift(12.5, art == .akzent ? .semibold : .medium) }
    init(_ titel: String, _ art: Art = .normal, symbol: String? = nil) {
        self.titel = titel; self.art = art; sym = symbol
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize {
        let tw = titel.isEmpty ? 0 : Zeichnen.groesse(titel, schrift).width
        if titel.isEmpty { return NSSize(width: Stil.hoehe, height: Stil.hoehe) }
        return NSSize(width: tw + (sym != nil ? 20 : 0) + 26, height: Stil.hoehe)
    }
    override func zeichne() {
        let r = bounds
        let text: NSColor
        switch art {
        case .akzent:
            Zeichnen.flaeche(r, Stil.rSteuer, gedrueckt ? Stil.akzent.blended(withFraction: 0.15, of: .black)! : (schwebt ? Stil.akzent.blended(withFraction: 0.08, of: .white)! : Stil.akzent))
            text = Stil.akzentInk
        case .normal:
            Zeichnen.flaeche(r, Stil.rSteuer, gedrueckt ? Stil.karte : (schwebt ? Stil.karte3 : Stil.karte2), rand: Stil.strich2)
            text = Stil.t1
        case .ghost:
            if schwebt || gedrueckt { Zeichnen.flaeche(r, Stil.rSteuer, Stil.ink(gedrueckt ? 0.09 : 0.06)) }
            text = schwebt ? Stil.t1 : Stil.t2
        case .gefahr:
            Zeichnen.flaeche(r, Stil.rSteuer, schwebt ? Stil.fehlerNotiz : Stil.karte2, rand: Stil.strich2)
            text = Stil.err
        }
        if titel.isEmpty {
            if let sym { Zeichnen.symbol(sym, 13, .semibold, text, mitte: NSPoint(x: r.midX, y: r.midY)) }
            return
        }
        let tw = Zeichnen.groesse(titel, schrift).width
        var x = (r.width - tw - (sym != nil ? 20 : 0)) / 2
        if let sym { Zeichnen.symbol(sym, 12, .semibold, text, mitte: NSPoint(x: x + 7, y: r.midY)); x += 20 }
        Zeichnen.text(titel, schrift, text, x: x, mitteY: r.midY)
    }
}

// MARK: - Segment (Reiter und Auswahl weniger Werte)

final class Segment: Steuer {
    let optionen: [String]
    private(set) var gewaehlt: Int
    var aus: Set<Int> = [] { didSet { needsDisplay = true } }
    var wahl: ((Int) -> Void)?
    private let breiteFest: CGFloat?
    private let schrift: NSFont
    private let fx = Feder(0), fb = Feder(0)
    private var bereit = false
    init(_ optionen: [String], _ gewaehlt: Int, breite: CGFloat? = nil, groesse g: CGFloat = 12.5) {
        self.optionen = optionen; self.gewaehlt = gewaehlt; breiteFest = breite
        schrift = Stil.schrift(g, .medium)
        super.init(frame: .zero)
        fx.schritt = { [weak self] _ in self?.needsDisplay = true }
        fb.schritt = { [weak self] _ in self?.needsDisplay = true }
    }
    required init?(coder: NSCoder) { fatalError() }
    private var textBreiten: [CGFloat] { optionen.map { Zeichnen.groesse($0, schrift).width } }
    override var intrinsicContentSize: NSSize {
        NSSize(width: breiteFest ?? (textBreiten.reduce(0, +) + CGFloat(optionen.count) * 20 + 6), height: Stil.hoehe)
    }
    /// Felder: Text + gleicher Zuschlag, so dass die ganze Breite gefüllt ist
    private func felder() -> [NSRect] {
        let tb = textBreiten
        let n = CGFloat(max(1, optionen.count))
        let frei = bounds.width - 6 - tb.reduce(0, +)
        let gleich = breiteFest != nil && (tb.max() ?? 0) + 16 <= (bounds.width - 6) / n
        var x: CGFloat = 3
        return tb.map { w in
            let b = gleich ? (bounds.width - 6) / n : w + frei / n
            defer { x += b }
            return NSRect(x: x, y: 3, width: b, height: bounds.height - 6)
        }
    }
    func waehle(_ i: Int, animiert: Bool = true) {
        gewaehlt = i
        let f = felder()
        guard i >= 0, i < f.count else { needsDisplay = true; return }
        fx.setze(f[i].minX, animiert: animiert && bereit); fb.setze(f[i].width, animiert: animiert && bereit)
        needsDisplay = true
    }
    override func layout() {
        super.layout()
        waehle(gewaehlt, animiert: false); bereit = true
    }
    override func mouseDown(with e: NSEvent) {
        guard an else { return }
        let p = punkt(e)
        guard let i = felder().firstIndex(where: { $0.insetBy(dx: 0, dy: -3).contains(p) }), !aus.contains(i), i != gewaehlt else { return }
        waehle(i)
        wahl?(i)
    }
    override func zeichne() {
        Zeichnen.flaeche(bounds, Stil.rSteuer, Stil.ink(0.05), rand: Stil.strich)
        let f = felder()
        if gewaehlt >= 0 && gewaehlt < f.count {
            let r = NSRect(x: fx.wert, y: 3, width: fb.wert, height: bounds.height - 6)
            Zeichnen.flaeche(r, Stil.rAnzeiger, Stil.karte3)
            Stil.ink(0.06).setFill(); NSBezierPath(rect: NSRect(x: r.minX + 6, y: r.minY + 0.5, width: max(0, r.width - 12), height: 1)).fill()
        }
        for (i, r) in f.enumerated() {
            var c = i == gewaehlt ? Stil.t1 : Stil.t2
            if aus.contains(i) { c = c.withAlphaComponent(c.alphaComponent * 0.4) }
            Zeichnen.text(optionen[i], schrift, c, x: r.midX, mitteY: r.midY, ausrichtung: 0.5)
        }
    }
}

// MARK: - Schalter

final class Schalter: Steuer {
    private(set) var wert: Bool
    var wechsel: ((Bool) -> Void)?
    private let pos: Feder
    init(_ wert: Bool) {
        self.wert = wert; pos = Feder(wert ? 1 : 0)
        super.init(frame: NSRect(x: 0, y: 0, width: 34, height: 20))
        pos.schritt = { [weak self] _ in self?.needsDisplay = true }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: 34, height: 20) }
    override func mouseDown(with e: NSEvent) { guard an else { return }; gedrueckt = true }
    override func mouseUp(with e: NSEvent) {
        guard gedrueckt else { return }
        gedrueckt = false
        guard bounds.insetBy(dx: -6, dy: -6).contains(punkt(e)) else { return }
        wert.toggle(); pos.setze(wert ? 1 : 0)
        wechsel?(wert)
    }
    override func zeichne() {
        let p = max(0, min(1.05, pos.wert))
        let grund = Stil.ink(0.14).blended(withFraction: min(1, p), of: Stil.akzent) ?? Stil.akzent
        let r = NSRect(x: 0, y: 0, width: 34, height: 20)
        Zeichnen.flaeche(r, 10, grund)
        let kb: CGFloat = gedrueckt ? 18 : 14
        let x = 3 + (34 - 6 - kb) * p
        let knopf = (NSColor.white.blended(withFraction: min(1, p), of: Stil.akzentInk) ?? .white)
        knopf.setFill(); NSBezierPath(roundedRect: NSRect(x: x, y: 3, width: kb, height: 14), xRadius: 7, yRadius: 7).fill()
    }
}

// MARK: - Regler (Spur, Füllung oder Verlauf, Zurücksetzen-Pfeil, Wert)

final class Regler: Steuer {
    var wert: Float { didSet { needsDisplay = true } }
    let von: Float, bis: Float, neutral: Float
    /// Füllung von der Mitte (Helligkeit, Farbe) statt vom Anfang
    var mitte: Bool
    var verlauf: [NSColor]?
    var text: (Float) -> String
    /// (Wert, fertig) – fertig = Maus losgelassen
    var aendert: ((Float, Bool) -> Void)?
    var mitWert = true
    private var ziehen = false
    private let wertBreite: CGFloat = 44, pfeil: CGFloat = 22
    init(_ wert: Float, _ von: Float, _ bis: Float, neutral: Float, mitte: Bool = false, verlauf: [NSColor]? = nil, text: @escaping (Float) -> String) {
        self.wert = wert; self.von = von; self.bis = bis; self.neutral = neutral; self.mitte = mitte; self.verlauf = verlauf; self.text = text
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 24) }
    private var spur: NSRect {
        let rechts = (mitWert ? wertBreite : 0) + pfeil + 8
        return NSRect(x: 7, y: bounds.midY - 2, width: max(20, bounds.width - rechts - 14), height: 4)
    }
    private var pfeilRect: NSRect { NSRect(x: spur.maxX + 10, y: bounds.midY - 10, width: pfeil, height: 20) }
    private func x(_ v: Float) -> CGFloat { spur.minX + spur.width * CGFloat((v - von) / (bis - von)) }
    private func wert(bei px: CGFloat) -> Float {
        var v = von + Float((px - spur.minX) / spur.width) * (bis - von)
        v = max(von, min(bis, v))
        if abs(v - neutral) < (bis - von) * 0.015 { v = neutral }   // rastet bei neutral ein
        return v
    }
    override func mouseDown(with e: NSEvent) {
        guard an else { return }
        let p = punkt(e)
        if pfeilRect.insetBy(dx: -2, dy: -2).contains(p) { if wert != neutral { wert = neutral; aendert?(wert, true) }; return }
        guard p.x <= spur.maxX + 8 else { return }
        if e.clickCount == 2 { wert = neutral; aendert?(wert, true); return }
        ziehen = true; gedrueckt = true
        wert = wert(bei: p.x); aendert?(wert, false)
    }
    override func mouseDragged(with e: NSEvent) { guard ziehen else { return }; wert = wert(bei: punkt(e).x); aendert?(wert, false) }
    override func mouseUp(with e: NSEvent) { guard ziehen else { return }; ziehen = false; gedrueckt = false; aendert?(wert, true) }
    override func zeichne() {
        let s = spur
        if let verlauf { Zeichnen.verlauf(s, 2, verlauf) }
        else {
            Zeichnen.flaeche(s, 2, Stil.ink(0.12))
            let a = mitte ? x(neutral) : s.minX, b = x(wert)
            if abs(b - a) > 0.5 { Stil.akzent.setFill(); NSBezierPath(roundedRect: NSRect(x: min(a, b), y: s.minY, width: abs(b - a), height: 4), xRadius: eckig(2), yRadius: eckig(2)).fill() }
            if mitte { Stil.ink(0.30).setFill(); NSBezierPath(rect: NSRect(x: x(neutral) - 0.5, y: s.minY - 3, width: 1, height: 10)).fill() }
        }
        let k: CGFloat = gedrueckt ? 15 : 13
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: x(wert) - k / 2, y: bounds.midY - k / 2, width: k, height: k)).fill()
        if wert != neutral {
            let pr = pfeilRect
            if schwebt { Zeichnen.flaeche(pr, 6, Stil.ink(0.06)) }
            Zeichnen.symbol("arrow.counterclockwise", 10.5, .semibold, Stil.t3, mitte: NSPoint(x: pr.midX, y: pr.midY))
        }
        if mitWert {
            Zeichnen.text(text(wert), Stil.mono(11, .medium), Stil.t2, x: bounds.width, mitteY: bounds.midY, ausrichtung: 1)
        }
    }
}

// MARK: - Auswahl (Ausklapp-Feld) + eigenes Menü

struct MenueEintrag {
    var titel: String
    var unter: String? = nil
    var symbol: String? = nil
    var an = true
    var haken = false
    var gefahr = false
    var trenner = false
    static let linie = MenueEintrag(titel: "", trenner: true)
}

final class Auswahl: KlickSteuer {
    var eintraege: [MenueEintrag]
    private(set) var gewaehlt: Int?
    var platzhalter = "—"
    var wahl: ((Int) -> Void)?
    private let breite: CGFloat
    init(_ eintraege: [MenueEintrag], _ gewaehlt: Int?, breite: CGFloat = 170) {
        self.eintraege = eintraege; self.gewaehlt = gewaehlt; self.breite = breite
        super.init(frame: .zero)
        klick = { [unowned self] in
            let liste = self.eintraege.enumerated().map { i, e -> MenueEintrag in var x = e; x.haken = i == self.gewaehlt; return x }
            Menue.zeige(an: self, liste, buendig: true) { [weak self] i in
                guard let self else { return }
                self.gewaehlt = i; self.needsDisplay = true; self.wahl?(i)
            }
        }
    }
    convenience init(_ titel: [String], _ i: Int, breite: CGFloat = 170) {
        self.init(titel.map { MenueEintrag(titel: $0) }, i >= 0 && i < titel.count ? i : nil, breite: breite)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: breite, height: Stil.hoehe) }
    override func zeichne() {
        Zeichnen.flaeche(bounds, Stil.rSteuer, Stil.ink(schwebt || gedrueckt ? 0.08 : 0.05), rand: Stil.strich)
        let t = gewaehlt.flatMap { $0 < eintraege.count ? eintraege[$0].titel : nil } ?? platzhalter
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: bounds.width - 28, height: bounds.height)).addClip()
        Zeichnen.text(t, Stil.schrift(12.5), gewaehlt == nil ? Stil.t3 : Stil.t1, x: 12, mitteY: bounds.midY)
        NSGraphicsContext.restoreGraphicsState()
        Zeichnen.symbol("chevron.down", 9.5, .semibold, Stil.t2, mitte: NSPoint(x: bounds.width - 15, y: bounds.midY + 0.5))
    }
}

/// Aufklappmenü im Raster-Look (28.11.): flach #0E0E0E, 1-pt-Haarlinie, keine Ecken, bündig unter dem Auslöser und genau so
/// breit; Zeilen 36 pt (12 pt Innenabstand), 14 pt Schrift, kleine Mono-Nummer „01“ links, gewählt = invertiert,
/// Schweben/Tastatur/Controller = leichte Fläche + Schrift ganz weiß. Öffnen: wächst aus dem Auslöser nach unten (beschnitten),
/// Zeilen nacheinander (25 ms); Schließen: klappt schnell nach oben zu. Hängt nur im Fenster, solange es offen ist; Klick daneben
/// oder Esc schließt (Esc zuerst das Menü, siehe Overlay.escape).
final class Menue: Flipped {
    static private(set) weak var offen: Menue?
    private var wahl: ((Int) -> Void)?
    private var zu: (() -> Void)?
    private let karte = MenueKarte(frame: .zero)
    private var zeilen: [MenueZeile] = []
    private var oben = false
    private var schliesst = false
    /// Tastatur/Controller: markierte Zeile (wie Schweben)
    private var fokus: Int?

    static let zeileH: CGFloat = 36, zeileUnterH: CGFloat = 50, innen: CGFloat = 12

    /// `buendig`: genau unter dem Auslöser und so breit wie er (Auswahllisten); sonst `breite`
    @discardableResult
    static func zeige(an anker: NSView, _ eintraege: [MenueEintrag], kopf: String? = nil, breite: CGFloat = 220, oben: Bool = false, buendig: Bool = false,
                      wahl: @escaping (Int) -> Void, zu: (() -> Void)? = nil) -> Menue? {
        offen?.schliesse()
        guard let wirt = anker.window?.contentView else { return nil }
        Steuer.schwebenWeg()
        let m = Menue(frame: wirt.bounds)
        m.autoresizingMask = [.width, .height]
        m.wahl = wahl; m.zu = zu
        let a = m.convert(anker.convert(anker.bounds, to: nil), from: nil)   // m ist gespiegelt
        // gleiche Größe wie der Auslöser: in einer skalierten Bühne (Einstellungen ×1,5 … ×3) wächst das Menü mit
        let sk = buendig ? max(1, 1 / Raster.haarFuer(anker)) : 1
        let w = buendig ? a.width.rounded() : breite
        m.baue(eintraege, kopf: kopf, breite: w / sk)
        if sk != 1 {
            let logisch = m.karte.frame.size
            m.karte.frame.size = NSSize(width: w, height: (logisch.height * sk).rounded())
            m.karte.bounds = NSRect(origin: .zero, size: logisch)
        }
        wirt.addSubview(m, positioned: .above, relativeTo: nil)
        let g = m.karte.frame.size
        // bündig: die obere Haarlinie des Menüs liegt auf der unteren des Auslösers (eine Linie, keine doppelte)
        let fuge: CGFloat = buendig ? -1 : 6
        var x = a.minX, y = oben ? a.minY - fuge - g.height : a.maxY + fuge
        var nachOben = oben
        if !oben && y + g.height > m.bounds.height - 8 { y = a.minY - fuge - g.height; nachOben = true }
        x = max(8, min(x, m.bounds.width - g.width - 8)); y = max(8, y)
        m.karte.frame.origin = NSPoint(x: x.rounded(), y: y.rounded())
        m.oben = nachOben
        m.karte.offenNachOben = nachOben
        offen = m
        m.aufklappen()
        return m
    }

    private func baue(_ eintraege: [MenueEintrag], kopf: String?, breite: CGFloat) {
        let inhalt = Flipped()
        var y: CGFloat = 1
        let w = breite
        if let kopf {
            let k = PunktAnsicht(NSRect(x: 0, y: y, width: w, height: 30)) { r in
                Raster.beschrift(kopf, x: Menue.innen, mitteY: r.midY)
                Raster.linieH(x: 0, y: r.maxY - Raster.haar, breite: r.width, Raster.trenner)
            }
            inhalt.addSubview(k); y += 30
        }
        var nr = 0
        for (i, e) in eintraege.enumerated() {
            if e.trenner {
                let t = PunktAnsicht(NSRect(x: 0, y: y, width: w, height: 9)) { r in Raster.linieH(x: 0, y: 4, breite: r.width, Raster.trenner) }
                inhalt.addSubview(t); y += 9; continue
            }
            nr += 1
            let z = MenueZeile(e, nummer: String(format: "%02d", nr))
            let h = e.unter != nil ? Menue.zeileUnterH : Menue.zeileH
            z.frame = NSRect(x: 1, y: y, width: w - 2, height: h)
            z.klick = { [weak self] in self?.waehle(i) }
            z.index = i
            inhalt.addSubview(z); zeilen.append(z); y += h
        }
        y += 1
        let maxH: CGFloat = 420
        let h = min(y, maxH)
        karte.frame = NSRect(x: 0, y: 0, width: w, height: h)
        addSubview(karte)
        if y > maxH {
            let sc = NSScrollView(frame: NSRect(x: 0, y: 0, width: w, height: h))
            sc.drawsBackground = false; sc.hasVerticalScroller = true; sc.scrollerStyle = .overlay; sc.autohidesScrollers = true
            inhalt.frame = NSRect(x: 0, y: 0, width: w, height: y)
            sc.documentView = inhalt; sc.appearance = Stil.dunkel
            karte.addSubview(sc)
            if let g = zeilen.first(where: { $0.e.haken }) { g.scrollToVisible(g.bounds.insetBy(dx: 0, dy: -Menue.zeileH)) }
        } else {
            inhalt.frame = NSRect(x: 0, y: 0, width: w, height: y)
            karte.addSubview(inhalt)
        }
        // Haarlinie obenauf (eigene Ansicht über dem Inhalt, damit invertierte Zeilen sie nicht verdecken)
        let r = PunktAnsicht(NSRect(x: 0, y: 0, width: w, height: h)) { [weak self] r in
            Raster.rahmen(r, Raster.rand)
            // Kante zum Auslöser in dessen „offen“-Helligkeit: Auslöser und Menü lesen sich als ein Teil
            if let self, !self.oben { Raster.linieH(x: 0, y: 0, breite: r.width, Raster.schwebeRand) }
            else { Raster.linieH(x: 0, y: r.height - Raster.haar, breite: r.width, Raster.schwebeRand) }
        }
        // 29.11.: die Haarlinie liegt über den Zeilen – sie darf Maus und Klick nicht abfangen (sonst löschte
        // Steuer.pruefeSchweben bei jeder Mausbewegung das Schweben der Zeile darunter: Markierung „verschwand sofort“)
        r.durchlaessig = true
        karte.addSubview(r)
        r.setAccessibilityElement(false)
    }

    /// wächst aus dem Auslöser (Höhe 0 → ganz, beschnitten), Zeilen erscheinen nacheinander von oben nach unten
    private func aufklappen() {
        guard let l = Mikro.ebene(karte), Mikro.bewegt else { return }
        let b = l.bounds
        let maske = CALayer(); maske.actions = Mikro.ohneAktion; maske.backgroundColor = NSColor.black.cgColor
        // Anker an der Kante zum Auslöser
        let anKante: CGFloat = (oben ? 1 : 0)
        let ebeneUnten = Mikro.oben(l) < 0
        let ay: CGFloat = ebeneUnten ? anKante : 1 - anKante
        maske.anchorPoint = CGPoint(x: 0.5, y: ay)
        maske.bounds = b
        maske.position = CGPoint(x: b.midX, y: b.minY + b.height * ay)
        l.mask = maske
        let hoch = NSValue(rect: b), flach = NSValue(rect: NSRect(x: b.minX, y: b.minY, width: b.width, height: 0))
        Mikro.spiele(maske, "bounds", [flach, hoch], dauer: 0.22, name: "auf") { [weak self, weak l] in
            if self?.schliesst != true, l?.mask === maske { l?.mask = nil }
        }
        let folge = oben ? Array(zeilen.reversed()) : zeilen
        for (n, z) in folge.enumerated() {
            guard let zl = Mikro.ebene(z) else { continue }
            let d: CGFloat = 6 * (oben ? 1 : -1) * Mikro.oben(zl) * -1
            Mikro.spiele(zl, "opacity", [0, 1], dauer: 0.16, beginn: 0.04 + 0.025 * Double(n), name: "zeileO")
            Mikro.spiele(zl, "transform", [CATransform3DMakeTranslation(0, d, 0), CATransform3DIdentity].map { NSValue(caTransform3D: $0) },
                         dauer: 0.2, beginn: 0.04 + 0.025 * Double(n), name: "zeileT")
        }
    }

    private func waehle(_ i: Int) { let f = wahl; schliesse(); f?(i) }
    /// schließt sofort für alle Abfragen (offen = nil, zu-Rückmeldung) – die Ebene klappt danach noch kurz nach oben zu
    func schliesse() {
        guard !schliesst else { return }
        schliesst = true
        if Menue.offen === self { Menue.offen = nil }
        let z = zu; zu = nil; z?()
        guard let l = Mikro.ebene(karte), Mikro.bewegt else { removeFromSuperview(); return }
        let b = l.bounds
        let maske = l.mask ?? {
            let m = CALayer(); m.actions = Mikro.ohneAktion; m.backgroundColor = NSColor.black.cgColor
            let ebeneUnten = Mikro.oben(l) < 0
            let ay: CGFloat = ebeneUnten ? (oben ? 1 : 0) : (oben ? 0 : 1)
            m.anchorPoint = CGPoint(x: 0.5, y: ay); m.bounds = b; m.position = CGPoint(x: b.midX, y: b.minY + b.height * ay)
            l.mask = m; return m
        }()
        let jetzt = maske.presentation()?.bounds ?? maske.bounds
        maske.removeAllAnimations()
        Mikro.spiele(maske, "bounds", [NSValue(rect: jetzt), NSValue(rect: NSRect(x: b.minX, y: b.minY, width: b.width, height: 0))], dauer: 0.12,
                     kurve: Bewegung.weg, name: "zu") { [weak self] in self?.removeFromSuperview() }
    }
    override func hitTest(_ p: NSPoint) -> NSView? { schliesst ? nil : super.hitTest(p) }
    override func mouseDown(with e: NSEvent) { if !karte.frame.contains(convert(e.locationInWindow, from: nil)) { schliesse() } }
    override func rightMouseDown(with e: NSEvent) { schliesse() }
    override func scrollWheel(with e: NSEvent) { if !karte.frame.contains(convert(e.locationInWindow, from: nil)) { schliesse() } else { super.scrollWheel(with: e) } }

    // MARK: Tastatur und Controller (Fokus = wie Schweben)
    /// ↑/↓ wandern, ↵/Leertaste wählt; true = verbraucht
    func taste(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 125: bewege(1); return true
        case 126: bewege(-1); return true
        case 36, 76, 49: waehleFokus(); return true
        default: return false
        }
    }
    func bewege(_ r: Int) {
        let aktiv = zeilen.indices.filter { zeilen[$0].an }
        guard !aktiv.isEmpty else { return }
        let jetzt = fokus ?? zeilen.firstIndex(where: { $0.schwebt }) ?? zeilen.firstIndex(where: { $0.e.haken }) ?? (r > 0 ? -1 : zeilen.count)
        let n = r > 0 ? aktiv.first(where: { $0 > jetzt }) ?? aktiv.last! : aktiv.last(where: { $0 < jetzt }) ?? aktiv.first!
        fokus = n
        zeilen[n].schwebt = true   // löscht jedes andere Schweben
        zeilen[n].scrollToVisible(zeilen[n].bounds)
    }
    func waehleFokus() {
        guard let i = fokus ?? zeilen.firstIndex(where: { $0.schwebt }), zeilen[i].an else { return }
        zeilen[i].ausloesen()
    }
}

/// Fläche des Aufklappmenüs (deckend, eigene Ebene für das Aufklappen)
private final class MenueKarte: Flipped {
    var offenNachOben = false
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) { Raster.panel.setFill(); bounds.fill() }
}

private final class MenueZeile: KlickSteuer {
    let e: MenueEintrag
    let nummer: String
    var index = 0
    init(_ e: MenueEintrag, nummer: String) {
        self.e = e; self.nummer = nummer
        super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = true; an = e.an
        setAccessibilityRole(.menuItem); setAccessibilityLabel(e.titel)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func druckWirkung(_ unten: Bool) {}
    override func zeichne() {
        let gewaehlt = e.haken
        // gewählt = invertiert (gewählt + schwebt: Weiß leicht grau), Schweben = leichte Fläche, gedrückt = kräftiger
        if gewaehlt { (schwebt || gedrueckt ? Raster.gewaehltSchwebt : Raster.text).setFill(); bounds.fill() }
        else if gedrueckt { Raster.druckFlaeche.setFill(); bounds.fill() }
        else if schwebt { NSColor.white.withAlphaComponent(0.08).setFill(); bounds.fill() }
        let i = Menue.innen
        let ink: NSColor = gewaehlt ? .black : (e.gefahr ? Stil.err : (schwebt ? Raster.text : NSColor.white.withAlphaComponent(0.78)))
        let mono: NSColor = gewaehlt ? NSColor.black.withAlphaComponent(0.5) : NSColor.white.withAlphaComponent(schwebt ? 0.5 : 0.32)
        let my = e.unter != nil ? 18 : bounds.midY
        Raster.beschrift(nummer, x: i, mitteY: my, groesse: 9, farbe: mono)
        var x = i + 26
        if let s = e.symbol { Zeichnen.symbol(s, 12, .regular, ink, mitte: NSPoint(x: x + 7, y: my)); x += 22 }
        Raster.zeile(e.titel, Raster.schrift(14), ink, x: x, mitteY: my, breite: bounds.width - x - i)
        if let u = e.unter {
            Raster.zeile(u, Raster.schrift(11.5), gewaehlt ? NSColor.black.withAlphaComponent(0.55) : Raster.grau, x: x, mitteY: 36, breite: bounds.width - x - i)
        }
    }
}

// MARK: - Eingabefeld

final class Eingabe: NSView, NSTextFieldDelegate {
    let feld = NSTextField()
    private let grund = Flaeche(Stil.dialog, radius: Stil.rKlein, rand: Stil.strich2)
    init(_ text: String, platzhalter: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        feld.stringValue = text
        feld.isBordered = false; feld.drawsBackground = false; feld.focusRingType = .none
        feld.font = Stil.schrift(12.5); feld.textColor = Stil.t1
        feld.placeholderAttributedString = NSAttributedString(string: platzhalter, attributes: [.font: Stil.schrift(12.5), .foregroundColor: Stil.t3])
        feld.cell?.usesSingleLineMode = true; feld.cell?.lineBreakMode = .byTruncatingTail
        for v in [grund, feld] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Stil.hoehe),
            grund.leadingAnchor.constraint(equalTo: leadingAnchor), grund.trailingAnchor.constraint(equalTo: trailingAnchor),
            grund.topAnchor.constraint(equalTo: topAnchor), grund.bottomAnchor.constraint(equalTo: bottomAnchor),
            feld.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), feld.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            feld.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Kleine Anzeigen

/// Symbol in einer runden Kachel (32 × 32, Radius 9); primär = Akzent-Grund
final class SymbolKachel: NSView {
    var name: String { didSet { needsDisplay = true } }
    var primaer: Bool { didSet { needsDisplay = true } }
    var farbe: NSColor?
    let kante: CGFloat
    init(_ name: String, primaer: Bool = false, groesse: CGFloat = 32, farbe: NSColor? = nil) {
        self.name = name; self.primaer = primaer; kante = groesse; self.farbe = farbe
        super.init(frame: NSRect(x: 0, y: 0, width: groesse, height: groesse))
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: kante, height: kante) }
    override func draw(_ r: NSRect) {
        let rad: CGFloat = kante >= 50 ? 14 : (kante <= 28 ? 8 : 9)
        if primaer { Zeichnen.flaeche(bounds, rad, Stil.akzent) }
        else if let farbe { Zeichnen.flaeche(bounds, rad, farbe.withAlphaComponent(0.16)) }
        else { Zeichnen.flaeche(bounds, rad, Stil.ink(0.06)) }
        let s = primaer ? Stil.akzentInk : (farbe ?? Stil.t1)
        Zeichnen.symbol(name, kante >= 50 ? 21 : (kante <= 28 ? 13 : 15), .semibold, s, mitte: NSPoint(x: bounds.midX, y: bounds.midY))
    }
}

/// Etikett (Tag): neutral, Akzent, ok, warn, Versuch
final class Tag: NSView {
    enum Art { case neutral, akzent, ok, warn, versuch }
    let text: String, art: Art
    init(_ text: String, _ art: Art = .neutral) { self.text = text; self.art = art; super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = false }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: Zeichnen.groesse(text, Stil.schrift(11, .semibold)).width + 14, height: 20) }
    override func draw(_ r: NSRect) {
        let (g, t): (NSColor, NSColor) = {
            switch art {
            case .neutral: return (Stil.ink(0.07), Stil.t2)
            case .akzent: return (Stil.akzentSoft, Stil.akzent)
            case .ok: return (Stil.ok.withAlphaComponent(0.16), Stil.ok)
            case .warn: return (Stil.warn.withAlphaComponent(0.16), Stil.warn)
            case .versuch: return (Stil.exp.withAlphaComponent(0.14), Stil.exp)
            }
        }()
        Zeichnen.flaeche(bounds, Stil.rTag, g)
        Zeichnen.text(text, Stil.schrift(11, .semibold), t, x: bounds.midX, mitteY: bounds.midY, ausrichtung: 0.5)
    }
}

/// Status-Punkt (7 px + Ring); warn pulsiert
final class StatusPunkt: NSView {
    var ton: Ton = .ok { didSet { needsDisplay = true; puls() } }
    init() { super.init(frame: NSRect(x: 0, y: 0, width: 13, height: 13)); translatesAutoresizingMaskIntoConstraints = false; wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 13, height: 13) }
    override func draw(_ r: NSRect) { Zeichnen.punkt(NSPoint(x: bounds.midX, y: bounds.midY), ton == .mittel ? Stil.warn : ton.farbe) }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); puls() }
    private func puls() {
        layer?.removeAnimation(forKey: "puls")
        guard ton == .mittel, window != nil, !Stil.ruhig else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1; a.toValue = 0.35; a.duration = 0.6; a.autoreverses = true; a.repeatCount = .infinity
        layer?.add(a, forKey: "puls")
    }
}

/// Reihe von Leistungs-Ringen (Karte/Spiel, Ausgabe, Latenz, Last)
final class OrbReihe: NSView {
    var werte: [(titel: String, wert: String, anteil: CGFloat?, ton: Ton)] = [] { didSet { needsDisplay = true } }
    let d: CGFloat, breite: CGFloat
    init(breite: CGFloat, d: CGFloat = 56) { self.breite = breite; self.d = d; super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = false }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: breite, height: d + 4 + 13) }
    override func draw(_ r: NSRect) {
        guard !werte.isEmpty else { return }
        let n = CGFloat(werte.count)
        let feld = bounds.width / n
        for (i, o) in werte.enumerated() {
            Zeichnen.orb(mitte: NSPoint(x: feld * (CGFloat(i) + 0.5), y: d / 2), d: d, strich: 5, anteil: o.anteil, ton: o.ton, wert: o.wert, beschriftung: o.titel)
        }
    }
}

/// Status-Licht: Streifen + Text in Tonfarbe
final class StatusLicht: NSView {
    var ton: Ton = .ok { didSet { needsDisplay = true } }
    var text = "" { didSet { needsDisplay = true } }
    let breite: CGFloat
    init(breite: CGFloat) { self.breite = breite; super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = false }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: breite, height: 16) }
    override func draw(_ r: NSRect) {
        let f = ton == .mittel ? Stil.warn : ton.farbe
        let sf = Stil.schrift(11, .medium)
        let tw = Zeichnen.groesse(text, sf).width
        Zeichnen.statusLicht(NSRect(x: 4, y: bounds.midY - 2, width: max(20, bounds.width - tw - 18), height: 4), f)
        Zeichnen.text(text, sf, f, x: bounds.width, mitteY: bounds.midY, ausrichtung: 1)
    }
}

/// Tastenkappe für die Tastenliste
final class Tastenkappe: NSView {
    let text: String
    init(_ t: String) { text = t; super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = false }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: max(24, Zeichnen.groesse(text, Stil.mono(11, .semibold)).width + 14), height: 22) }
    override func draw(_ r: NSRect) {
        Zeichnen.flaeche(bounds, 6, Stil.ink(0.06), rand: Stil.strich2)
        Zeichnen.text(text, Stil.mono(11, .semibold), Stil.t1, x: bounds.midX, mitteY: bounds.midY, ausrichtung: 0.5)
    }
}

// MARK: - Werkzeug-Kachel (Schnellwahl)

final class Kachel: KlickSteuer {
    var aktiv = false { didSet { kachel.primaer = primaer || aktiv; needsDisplay = true } }
    private let kachel: SymbolKachel
    private let primaer: Bool
    let titel: String, unter: String
    init(_ sym: String, _ titel: String, _ unter: String, primaer: Bool = false) {
        self.titel = titel; self.unter = unter; self.primaer = primaer
        kachel = SymbolKachel(sym, primaer: primaer)
        super.init(frame: .zero)
        addSubview(kachel)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 52),
            kachel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), kachel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func zeichne() {
        let grund = gedrueckt ? Stil.karte : (schwebt ? Stil.karte2 : Stil.karte)
        Zeichnen.flaeche(bounds, Stil.rGruppe, grund, rand: aktiv ? Stil.akzentGlow : (schwebt ? Stil.strich2 : Stil.strich))
        let x: CGFloat = 52
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: x, y: 0, width: bounds.width - x - 8, height: bounds.height)).addClip()
        Zeichnen.text(titel, Stil.schrift(12.5, .semibold), Stil.t1, NSPoint(x: x, y: 9))
        Zeichnen.text(unter, Stil.schrift(11), aktiv ? Stil.akzent : Stil.t3, NSPoint(x: x, y: 27))
        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - Farbrad (Farbton + Stärke)

final class Farbrad: Steuer {
    var winkel: Float { didSet { needsDisplay = true } }    // 0…360, 0 = Rot rechts, gegen den Uhrzeigersinn
    var staerke: Float { didSet { needsDisplay = true } }   // 0…1
    var aendert: ((Float, Float, Bool) -> Void)?
    let d: CGFloat
    private static var scheibe: [Int: CGImage] = [:]
    init(winkel: Float, staerke: Float, d: CGFloat = 132) {
        self.winkel = winkel; self.staerke = staerke; self.d = d
        super.init(frame: NSRect(x: 0, y: 0, width: d, height: d))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: d, height: d) }
    private var r: CGFloat { d / 2 - 7 }
    /// Scheibe einmal als Bild: Farbtöne rundum, zur Mitte hin grau
    private static func bild(_ px: Int) -> CGImage? {
        if let b = scheibe[px] { return b }
        var daten = [UInt8](repeating: 0, count: px * px * 4)
        let c = Double(px) / 2, rr = Double(px) / 2
        for y in 0..<px { for x in 0..<px {
            let dx = Double(x) + 0.5 - c, dy = c - (Double(y) + 0.5)
            let dist = (dx * dx + dy * dy).squareRoot() / rr
            guard dist <= 1.0 else { continue }
            var h = atan2(dy, dx) / (2 * .pi); if h < 0 { h += 1 }
            let (fr, fg, fb) = hsv(h, 0.55, 0.84)
            // radiale graue Mitte #D3D4D9 → transparent
            let m = max(0, 1 - dist * 1.25) * 0.9
            let g = (0.827, 0.831, 0.851)
            let rgb = (fr * (1 - m) + g.0 * m, fg * (1 - m) + g.1 * m, fb * (1 - m) + g.2 * m)
            let kante = min(1, (1 - dist) * rr)   // weiche Kante
            let i = (y * px + x) * 4
            daten[i] = UInt8(rgb.2 * 255 * kante); daten[i + 1] = UInt8(rgb.1 * 255 * kante); daten[i + 2] = UInt8(rgb.0 * 255 * kante); daten[i + 3] = UInt8(255 * kante)
        } }
        let b = daten.withUnsafeMutableBytes { roh -> CGImage? in
            CGContext(data: roh.baseAddress, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage()
        }
        scheibe[px] = b
        return b
    }
    static func hsv(_ h: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
        let i = Int(h * 6) % 6, f = h * 6 - Double(Int(h * 6))
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch i { case 0: return (v, t, p); case 1: return (q, v, p); case 2: return (p, v, t); case 3: return (p, q, v); case 4: return (t, p, v); default: return (v, p, q) }
    }
    private func setze(_ p: NSPoint, fertig: Bool) {
        let c = NSPoint(x: bounds.midX, y: bounds.midY)
        let dx = Double(p.x - c.x), dy = Double(c.y - p.y)
        var w = atan2(dy, dx) * 180 / .pi; if w < 0 { w += 360 }
        let s = min(1, (dx * dx + dy * dy).squareRoot() / Double(r))
        winkel = Float(w); staerke = s < 0.04 ? 0 : Float(s)
        aendert?(winkel, staerke, fertig)
    }
    override func mouseDown(with e: NSEvent) {
        guard an else { return }
        if e.clickCount == 2 { staerke = 0; aendert?(winkel, 0, true); return }
        gedrueckt = true; setze(punkt(e), fertig: false)
    }
    override func mouseDragged(with e: NSEvent) { guard gedrueckt else { return }; setze(punkt(e), fertig: false) }
    override func mouseUp(with e: NSEvent) { guard gedrueckt else { return }; gedrueckt = false; aendert?(winkel, staerke, true) }
    override func zeichne() {
        let c = NSPoint(x: bounds.midX, y: bounds.midY)
        Zeichnen.flaeche(bounds, d / 2, Stil.radRand, rand: Stil.strich2)
        let sk = window?.backingScaleFactor ?? 2
        if let b = Farbrad.bild(Int(r * 2 * sk)), let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            ctx.translateBy(x: 0, y: bounds.height); ctx.scaleBy(x: 1, y: -1)   // CGImage ist nicht gespiegelt
            ctx.draw(b, in: CGRect(x: c.x - r, y: bounds.height - c.y - r, width: r * 2, height: r * 2))
            ctx.restoreGState()
        }
        Stil.ink(0.10).setStroke()
        let kreuz = NSBezierPath(); kreuz.move(to: NSPoint(x: c.x - 5, y: c.y)); kreuz.line(to: NSPoint(x: c.x + 5, y: c.y))
        kreuz.move(to: NSPoint(x: c.x, y: c.y - 5)); kreuz.line(to: NSPoint(x: c.x, y: c.y + 5)); kreuz.lineWidth = 1; kreuz.stroke()
        let w = CGFloat(winkel) * .pi / 180, s = CGFloat(staerke) * r
        let p = NSPoint(x: c.x + cos(w) * s, y: c.y - sin(w) * s)
        Stil.radRand.setFill(); NSBezierPath(ovalIn: NSRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14)).fill()
        Stil.radPunkt.setFill(); NSBezierPath(ovalIn: NSRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)).fill()
    }
}
