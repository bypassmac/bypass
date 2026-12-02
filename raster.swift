// raster.swift – Look „Raster“ (26.11.): reines Schwarz, Haarlinien-Raster mit Fadenkreuzen, flache Panels ohne Ecken,
// leichte Grotesk, kleine Versal-Beschriftung in Mono, Auswahl = invertiert, Grün nur als einzelner Live-Punkt.
// Gerasterte 1-Bit-Pixelbilder kommen als Sprite-Streifen aus Contents/Resources/grafik (Ebene mit contentsRect, „nearest“).
import AppKit
import QuartzCore

// MARK: - Stil

enum Raster {
    static let schwarz = NSColor.black
    static let panel = Stil.farbe(0x0E0E0E)
    static let rand = NSColor.white.withAlphaComponent(0.14)
    static let linie = NSColor.white.withAlphaComponent(0.08)
    static let linieGestrichelt = NSColor.white.withAlphaComponent(0.07)
    static let trenner = NSColor.white.withAlphaComponent(0.10)
    static let kreuz = NSColor.white.withAlphaComponent(0.2)   // 28.11.: dezenter (war 0,42)
    static let text = Stil.farbe(0xF2F2F2)
    static let grau = Stil.farbe(0x8A8A8A)
    static let mono = NSColor.white.withAlphaComponent(0.42)
    static let gruen = Stil.farbe(0x89F52A)

    static func schrift(_ g: CGFloat, _ w: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: g, weight: w) }
    static func monoSchrift(_ g: CGFloat = 10) -> NSFont { .monospacedSystemFont(ofSize: g, weight: .regular) }

    /// kleine Versal-Beschriftung in Mono mit Sperrung (0,08 em); ausrichtung 0 links, 0.5 Mitte, 1 rechts
    @discardableResult
    static func beschrift(_ s: String, x: CGFloat, mitteY: CGFloat, ausrichtung: CGFloat = 0, groesse: CGFloat = 10, farbe: NSColor = mono) -> CGFloat {
        Zeichnen.text(s.uppercased(with: Locale(identifier: "de_DE")), monoSchrift(groesse), farbe, x: x, mitteY: mitteY, ausrichtung: ausrichtung, kern: groesse * 0.08)
    }
    static func beschriftBreite(_ s: String, groesse: CGFloat = 10) -> CGFloat {
        Zeichnen.groesse(s.uppercased(with: Locale(identifier: "de_DE")), monoSchrift(groesse), kern: groesse * 0.08).width
    }
    /// einzeilig mit „…“
    static func zeile(_ s: String, _ f: NSFont, _ c: NSColor, x: CGFloat, mitteY: CGFloat, breite: CGFloat, ausrichtung: NSTextAlignment = .left, kern: CGFloat = 0) {
        guard breite > 4 else { return }
        let ab = NSMutableParagraphStyle(); ab.lineBreakMode = .byTruncatingTail; ab.alignment = ausrichtung
        var a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: c, .paragraphStyle: ab]
        if kern != 0 { a[.kern] = kern }
        let h = ceil(f.ascender - f.descender + f.leading)
        (s as NSString).draw(with: NSRect(x: x, y: (mitteY - h / 2).rounded(), width: breite, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: a)
    }
    /// Absatz mit fester Zeilenhöhe
    static func absatz(_ s: String, _ f: NSFont, _ c: NSColor, in r: NSRect, zeilenhoehe: CGFloat) {
        let ab = NSMutableParagraphStyle(); ab.minimumLineHeight = zeilenhoehe; ab.maximumLineHeight = zeilenhoehe; ab.lineBreakMode = .byWordWrapping
        (s as NSString).draw(with: r, options: [.usesLineFragmentOrigin], attributes: [.font: f, .foregroundColor: c, .paragraphStyle: ab])
    }
    // MARK: Haarlinien (28.11., „die Einstellungen haben mehr Kontur als das Tab-Menü“): die Einstellungen-Bühne ist
    // logisch 760 × 622 und wird im Fenster ×1,5 … ×3 skaliert – eine Linie von 1 logischen Punkt wurde so 1,5 … 3 pt dick.
    // Jetzt ist jede Haarlinie genau 1 pt im Fenster (wie Tab-Menü und Hülle), egal wie die Ansicht skaliert ist.

    /// Dicke einer Haarlinie im aktuellen Zeichnen (logische Einheiten = 1 pt im Fenster); gesetzt von mitHaar
    static var haar: CGFloat = 1
    private static weak var haarAnsicht: NSView?
    /// 1 pt im Fenster, ausgedrückt in den Einheiten von `v`
    static func haarFuer(_ v: NSView) -> CGFloat {
        let s = abs(v.convert(NSSize(width: 1, height: 1), to: nil).width)
        return s > 0.01 ? 1 / s : 1
    }
    /// zeichnen mit Haarlinien passend zu `v`
    static func mitHaar(_ v: NSView, _ f: () -> Void) {
        let alt = haar, altV = haarAnsicht
        haar = haarFuer(v); haarAnsicht = v
        f()
        haar = alt; haarAnsicht = altV
    }
    /// Rechteck auf ganze Bildpunkte gelegt (scharfe Haarlinien auch bei krummer Skalierung)
    static func buendig(_ r: NSRect) -> NSRect {
        guard let v = haarAnsicht, r.width > 0, r.height > 0 else { return r }
        let b = v.backingAlignedRect(r, options: .alignAllEdgesNearest)
        return b.width > 0 && b.height > 0 ? b : r
    }
    /// waagerechte / senkrechte Haarlinie ab (x, y) – oben bzw. links bündig in der Zeile y bzw. Spalte x
    static func linieH(x: CGFloat, y: CGFloat, breite: CGFloat, _ c: NSColor = rand) { c.setFill(); buendig(NSRect(x: x, y: y, width: breite, height: haar)).fill() }
    static func linieV(x: CGFloat, y: CGFloat, hoehe: CGFloat, _ c: NSColor = rand) { c.setFill(); buendig(NSRect(x: x, y: y, width: haar, height: hoehe)).fill() }
    /// Haarlinien-Rahmen innen an `r` (je Kante genau eine Linie, Ecken nicht doppelt)
    static func rahmen(_ r: NSRect, _ c: NSColor = rand) {
        let h = haar
        c.setFill()
        buendig(NSRect(x: r.minX, y: r.minY, width: r.width, height: h)).fill()
        buendig(NSRect(x: r.minX, y: r.maxY - h, width: r.width, height: h)).fill()
        buendig(NSRect(x: r.minX, y: r.minY + h, width: h, height: max(0, r.height - 2 * h))).fill()
        buendig(NSRect(x: r.maxX - h, y: r.minY + h, width: h, height: max(0, r.height - 2 * h))).fill()
    }

    // MARK: Zustände (28.11.): EIN Modell für alle Bedienteile
    /// Schweben: leichte Fläche, Haarlinie heller
    static let schwebeFlaeche = NSColor.white.withAlphaComponent(0.07)
    static let schwebeRand = NSColor.white.withAlphaComponent(0.35)
    /// Ruhe-Rand der Felder (Auswahl, Segment, Knopf)
    static let feldRand = NSColor.white.withAlphaComponent(0.18)
    /// gedrückt: kurz kräftigere Fläche
    static let druckFlaeche = NSColor.white.withAlphaComponent(0.18)
    /// gewählt + schwebt: invertiert, Weiß leicht grau (kein zusätzlicher Rahmen)
    static let gewaehltSchwebt = Stil.farbe(0xD4D4D4)

    /// Haarlinie (1 pt, auf halbe Punkte gelegt)
    static func haarlinieH(_ y: CGFloat, von x0: CGFloat, bis x1: CGFloat, _ c: NSColor = rand, gestrichelt: Bool = false) {
        let p = NSBezierPath(); p.move(to: NSPoint(x: x0, y: y.rounded() + 0.5)); p.line(to: NSPoint(x: x1, y: y.rounded() + 0.5))
        p.lineWidth = 1
        if gestrichelt { p.setLineDash([4, 4], count: 2, phase: 0) }
        c.setStroke(); p.stroke()
    }
    static func haarlinieV(_ x: CGFloat, von y0: CGFloat, bis y1: CGFloat, _ c: NSColor = rand) {
        let p = NSBezierPath(); p.move(to: NSPoint(x: x.rounded() + 0.5, y: y0)); p.line(to: NSPoint(x: x.rounded() + 0.5, y: y1))
        p.lineWidth = 1; c.setStroke(); p.stroke()
    }
    /// Fadenkreuz 11 × 11 an einem Schnittpunkt – jeder Bildpunkt genau einmal (Mitte nicht doppelt, 30.11.)
    static func fadenkreuz(_ m: NSPoint, _ c: NSColor = kreuz) {
        c.setFill()
        for r in kreuzStuecke(NSPoint(x: m.x.rounded(), y: m.y.rounded())) { r.fill() }
    }
    /// die drei Balken eines Fadenkreuzes um den Bildpunkt `m` (ganze Punkte): waagerecht 11 × 1, senkrecht 1 × 5 darüber
    /// und darunter – die Mitte deckt nur der waagerechte Balken
    static func kreuzStuecke(_ m: NSPoint) -> [NSRect] {
        [NSRect(x: m.x - 5, y: m.y, width: 11, height: 1), NSRect(x: m.x, y: m.y - 5, width: 1, height: 5), NSRect(x: m.x, y: m.y + 1, width: 1, height: 5)]
    }
    /// Lücke eines Fadenkreuzes in den Linien durch seinen Mittelpunkt (halboffene Bereiche)
    static let kreuzArm: CGFloat = 5

    /// Haarlinien-Raster in Stücken (30.11., „die Plusse werden immer noch heller“): jeder Bildpunkt wird genau EINMAL
    /// gedeckt. Senkrechte Linien lassen die Zeilen der waagerechten aus (Kreuzung einmal), alle Linien lassen unter den
    /// Armen eines Fadenkreuzes eine Lücke (`luecken`: auch wenn das Kreuz selbst eine andere Ebene zeichnet) – sonst lag
    /// das Kreuz (0,2) auf der Linie (0,08) und war dort heller als über einem Panel.
    /// Alle Lagen in ganzen Punkten der Ansicht (gespiegelt egal: alles symmetrisch).
    struct GitterStuecke {
        var linien: [NSRect] = []
        /// gestrichelte Zeilen: y und die Stücke (x0, x1)
        var gestrichelt: [(y: CGFloat, stuecke: [(CGFloat, CGFloat)])] = []
        var kreuze: [NSRect] = []
    }
    /// [a, b) ohne die Bereiche `ohne`
    static func abschnitte(_ a: CGFloat, _ b: CGFloat, ohne: [(CGFloat, CGFloat)]) -> [(CGFloat, CGFloat)] {
        var r: [(CGFloat, CGFloat)] = [(a, b)]
        for (o0, o1) in ohne {
            r = r.flatMap { s -> [(CGFloat, CGFloat)] in
                guard o1 > s.0, o0 < s.1 else { return [s] }
                return [(s.0, min(s.1, o0)), (max(s.0, o1), s.1)].filter { $0.1 - $0.0 > 0.001 }
            }
        }
        return r
    }
    static func gitter(xs: [CGFloat], ys: [(y: CGFloat, gestrichelt: Bool)], kreuze: [NSPoint], luecken: [NSPoint], breite: CGFloat, hoehe: CGFloat) -> GitterStuecke {
        var g = GitterStuecke()
        let arm = kreuzArm
        for x in xs {
            var ohne = ys.map { ($0.y, $0.y + 1) }
            for p in luecken where p.x == x { ohne.append((p.y - arm, p.y + arm + 1)) }
            for (y0, y1) in abschnitte(0, hoehe, ohne: ohne) { g.linien.append(NSRect(x: x, y: y0, width: 1, height: y1 - y0)) }
        }
        for (y, gestrichelt) in ys {
            let ohne = luecken.filter { $0.y == y }.map { ($0.x - arm, $0.x + arm + 1) }
            let st = abschnitte(0, breite, ohne: ohne)
            if gestrichelt { g.gestrichelt.append((y, st)) } else { for (x0, x1) in st { g.linien.append(NSRect(x: x0, y: y, width: x1 - x0, height: 1)) } }
        }
        g.kreuze = kreuze.flatMap { kreuzStuecke($0) }
        return g
    }
    /// gestrichelte Zeile als Pfad (Mitte der Bildpunkt-Zeile y)
    static func strichelPfad(_ y: CGFloat, _ st: [(CGFloat, CGFloat)]) -> CGPath {
        let p = CGMutablePath()
        for (x0, x1) in st { p.move(to: CGPoint(x: x0, y: y + 0.5)); p.addLine(to: CGPoint(x: x1, y: y + 0.5)) }
        return p
    }
    /// flache Fläche mit Haarlinien-Rand, ohne Ecken
    static func flaeche(_ r: NSRect, _ fuellung: NSColor? = panel, rand: NSColor? = rand) {
        if let fuellung { fuellung.setFill(); r.fill() }
        if let rand { rahmen(r, rand) }
    }

    // MARK: Grafiken

    private static var bilder: [String: CGImage] = [:]
    /// PNG aus Contents/Resources/grafik (beim Bauen kopiert); nil, wenn es fehlt
    static func bild(_ name: String) -> CGImage? {
        if let b = bilder[name] { return b }
        var orte: [URL] = []
        if let r = Bundle.main.resourceURL { orte.append(r.appendingPathComponent("grafik/\(name).png")) }
        orte.append(URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("grafik/\(name).png"))
        for u in orte {
            if let b = dekodiert(u) { bilder[name] = b; return b }
        }
        return nil
    }
    /// PNG gleich fertig dekodieren (sonst dekodiert Core Animation erst beim ersten Zeigen auf dem Hauptfaden, 33–38 ms Ruckler)
    private static func dekodiert(_ u: URL) -> CGImage? {
        guard let q = CGImageSourceCreateWithURL(u as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateImageAtIndex(q, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
    /// beim Start: alle Sprite-Bögen im Hintergrund dekodieren und dann (Hauptfaden) in den Zwischenspeicher legen –
    /// wer vorher fragt, lädt wie bisher selbst; bereits Geladenes wird nicht ersetzt.
    /// Nur die Bögen, die der Code wirklich zeigt (bypass-landscape wird nirgends benutzt: sonst 3,6 MB dauerhaft umsonst)
    static let vorladeNamen = ["bypass-capture-sheet", "bypass-controller-sheet", "bypass-logo-sheet", "bypass-dither-clusters"]
    static func vorladen() {
        guard let r = Bundle.main.resourceURL?.appendingPathComponent("grafik") else { return }
        DispatchQueue.global(qos: .utility).async {
            var fertig: [(String, CGImage)] = []
            for n in vorladeNamen {
                if let b = dekodiert(r.appendingPathComponent("\(n).png")) { fertig.append((n, b)) }
            }
            DispatchQueue.main.async { for (n, b) in fertig where bilder[n] == nil { bilder[n] = b } }
        }
    }
    /// im Code erzeugtes Pixelbild unter einem Namen ablegen (z. B. das Radar des Setups)
    static func merke(_ name: String, _ b: CGImage) { bilder[name] = b }
    /// Pixelbild ohne Glättung zeichnen (Punkte bleiben scharf)
    static func zeichnePixel(_ b: CGImage, in r: NSRect, ausschnitt: CGRect? = nil, deckkraft: CGFloat = 1) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let teil = ausschnitt.flatMap { b.cropping(to: $0) } ?? b
        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.setAlpha(deckkraft)
        if NSGraphicsContext.current?.isFlipped == true {
            ctx.translateBy(x: r.minX, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
            ctx.draw(teil, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
        } else { ctx.draw(teil, in: r) }
        ctx.restoreGState()
    }
}

/// Kantigere Ecken → Raster: gar keine Ecken mehr (echte Schalter-Pillen nutzen GlasPfad.rund)
func eckig(_ r: CGFloat) -> CGFloat { 0 }

// MARK: - Grund: Schwarz, Haarlinien-Raster, Fadenkreuze, Pixel-Haufen

/// Rastergrund in einer logischen Fläche (z. B. 1200 × 750), gleichmäßig auf die Ansicht skaliert und mittig.
/// Linien laufen über die ganze Ansicht (randlos), Beschriftungen und Haufen sitzen in der logischen Fläche.
///
/// Leistung (27.11., „Einstellungen offen → Bild ruckelt“): früher zeichnete die Ansicht alles per CPU in EINE
/// fenstergroße Ebene – samt Pixel-Haufen über das ganze Fenster (gemessen 70–130 ms je Neuzeichnen auf dem Hauptfaden,
/// plus 30–60 MB Textur an den WindowServer), und das bei jedem Neuaufbau der Einstellungen (neue Ecken-Beschriftung).
/// Jetzt: Grund = Hintergrundfarbe der Ebene, Haufen = Bild als Ebenen-Inhalt (GPU skaliert, „nearest“), Linien und
/// Fadenkreuze = schmale Farb-Ebenen, Beschriftungen = kleine Bild-Ebenen, nur neu gerendert, wenn sich ihr Text ändert.
/// Keine fenstergroße Textur mehr, nichts tickt. Vorschau-Bilder (cacheDisplay zeichnet keine eigenen Ebenen): wie früher per draw.
final class RasterGrund: Flipped {
    struct Linie: Equatable { var pos: CGFloat; var gestrichelt = false }
    struct Beschriftung: Equatable { var text: String; var x: CGFloat; var y: CGFloat; var ausrichtung: CGFloat = 0 }
    var logisch = NSSize(width: 1200, height: 750) { didSet { if logisch != oldValue { needsDisplay = true } } }
    var senkrecht: [Linie] = [] { didSet { if senkrecht != oldValue { needsDisplay = true } } }
    var waagerecht: [Linie] = [] { didSet { if waagerecht != oldValue { needsDisplay = true } } }
    var kreuze: [NSPoint] = [] { didSet { if kreuze != oldValue { needsDisplay = true } } }
    /// wo die Linien für ein Fadenkreuz aussetzen (nil = an den eigenen `kreuze`); die gemeinsamen Linien lassen die Lücken
    /// für die Kreuze der gemeinsamen Kreuz-Ebene über den Bildschirmen (GrundDimmer.kreuze)
    var kreuzLuecken: [NSPoint]? = nil { didSet { if kreuzLuecken != oldValue { needsDisplay = true } } }
    var beschriftungen: [Beschriftung] = [] { didSet { if beschriftungen != oldValue { needsDisplay = true } } }
    /// gerasterte Pixel-Haufen (bypass-dither-clusters) über die logische Fläche
    var haufen = true { didSet { if haufen != oldValue { needsDisplay = true } } }
    /// Haufen nur in Vorschau-Bildern zeichnen (im Betrieb liegen sie EINMAL fest im Wirt, GrundDimmer.haufen – 30.11.)
    var haufenNurVorschau = false { didSet { if haufenNurVorschau != oldValue { needsDisplay = true } } }
    /// Deckkraft der Haufen – überall gleich (Startbildschirm, Einstellungen, gemeinsame Ebene), unabhängig von `grund`
    static let haufenDeckkraft: CGFloat = 0.26
    /// Deckkraft des schwarzen Grunds und der Haufen (läuft ein Spielbild, scheint es leicht durch)
    var grund: CGFloat = 1 { didSet { if grund != oldValue { needsDisplay = true } } }
    /// schwarzen Grund selbst füllen (false: kommt vom gemeinsamen GrundDimmer; Vorschau-Bilder füllen immer)
    var fuellen = true { didSet { if fuellen != oldValue { needsDisplay = true } } }
    /// was gezeichnet wird: alles, nur Grund + Linien + Fadenkreuze, oder nur Haufen + Beschriftungen (für den Aufbau nach dem Intro getrennt)
    enum Teile { case alles, linien, zusatz }
    var teile = Teile.alles { didSet { if teile != oldValue { needsDisplay = true } } }

    var skala: CGFloat { max(0.5, min(bounds.width / logisch.width, bounds.height / logisch.height)) }
    var versatz: NSPoint {
        let f = skala
        return NSPoint(x: ((bounds.width - logisch.width * f) / 2).rounded(), y: ((bounds.height - logisch.height * f) / 2).rounded())
    }
    /// logisches Rechteck → Ansicht
    func umrechnen(_ r: NSRect) -> NSRect {
        let f = skala, o = versatz
        return NSRect(x: (o.x + r.minX * f).rounded(), y: (o.y + r.minY * f).rounded(), width: (r.width * f).rounded(), height: (r.height * f).rounded())
    }

    // MARK: Ebenen (normaler Betrieb)

    /// Raster der Zellen (logisch), in denen Beschriftungen und Haufen sitzen – dieselben Linien wie im Grund
    static let gitterSenkrecht: [CGFloat] = [80, 360, 840, 1120]
    static let gitterWaagerecht: [CGFloat] = [64, 375, 686]
    /// nur für Vorschau-Bilder zeichnen (im Betrieb stehen die Linien EINMAL im Wirt, GrundDimmer.linien – 28.11.)
    var nurVorschau = false { didSet { if nurVorschau != oldValue { needsDisplay = true } } }

    private let behaelter = CALayer()
    private var striche: [CALayer] = []
    private var strichel: [CAShapeLayer] = []
    /// je Beschriftung: Zelle (schneidet ab, gleitet mit Bewegung.zellen) und darin das Schild
    private var schildZellen: [CALayer] = []
    private var schilder: [CALayer] = []
    /// je Schild: womit es zuletzt gerendert wurde (Text, Ausrichtung, Skala, Pixeldichte, Lage) – sonst bleibt das Bild
    private var schildStand: [String] = []
    /// je Schild: zuletzt gezeigter Text, Maßstab und Rahmen (Ansicht) – für den Pixel-Tausch bei geändertem Text (29.11.)
    private var schildText: [String] = [], schildGeo: [String] = [], schildRahmen: [NSRect] = []
    /// geänderter Text wechselt sofort (statt in Pixeln) – z. B. wenn die Beschriftung gerade unsichtbar ist
    var tauschAus = false
    /// Zellen ohne Raster: jede Beschriftung in einer Zelle über die ganze Ansicht (Tab-Menü)
    var zellenGanz = false
    /// Pixel-Haufen: je Rasterzelle ein Ausschnitt (Zelle schneidet ab, darin das ganze Bild an seinem Platz)
    private var haufenZellen: [CALayer] = []
    private var haufenBilder: [CALayer] = []
    /// Seiteninhalt steht gerade draußen (neue Zellen kommen dann gleich unsichtbar)
    private var draussen = false
    private let aus: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "opacity": NSNull(), "hidden": NSNull(),
                                           "backgroundColor": NSNull(), "path": NSNull(), "frame": NSNull(), "contentsScale": NSNull(), "strokeColor": NSNull(),
                                           "sublayerTransform": NSNull(), "transform": NSNull()]

    override init(frame: NSRect) {
        super.init(frame: frame)
        behaelter.actions = aus
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { !Bewegung.still }
    /// reine Zeichnung: Klicks gehen an das, was darunter liegt (die Kreuz-Ebenen liegen ÜBER den Bedienteilen)
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func setFrameSize(_ s: NSSize) {
        let alt = frame.size
        super.setFrameSize(s)
        if alt != s { needsDisplay = true }
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); schildStand = []; needsDisplay = true }

    private var pixel: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    /// Rasterzelle (Ansichts-Koordinaten, innerhalb der Haarlinien) um einen logischen Punkt; außen bis an den Rand der Ansicht
    func zelle(um p: NSPoint) -> NSRect {
        if zellenGanz { return bounds }
        let f = skala, o = versatz
        let xs = RasterGrund.gitterSenkrecht.map { (o.x + $0 * f).rounded() }, ys = RasterGrund.gitterWaagerecht.map { (o.y + $0 * f).rounded() }
        let px = o.x + p.x * f, py = o.y + p.y * f
        let x0 = xs.last(where: { $0 <= px }).map { $0 + 1 } ?? 0, x1 = xs.first(where: { $0 > px }) ?? bounds.width
        let y0 = ys.last(where: { $0 <= py }).map { $0 + 1 } ?? 0, y1 = ys.first(where: { $0 > py }) ?? bounds.height
        return NSRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }
    /// alle Zellen der Fläche (Zeilen × Spalten), für die Haufen
    private func alleZellen() -> [NSRect] {
        let f = skala, o = versatz
        let xs = [CGFloat(0)] + RasterGrund.gitterSenkrecht.map { (o.x + $0 * f).rounded() } + [bounds.width]
        let ys = [CGFloat(0)] + RasterGrund.gitterWaagerecht.map { (o.y + $0 * f).rounded() } + [bounds.height]
        var r: [NSRect] = []
        for j in 0..<(ys.count - 1) {
            for i in 0..<(xs.count - 1) {
                let x0 = i == 0 ? xs[i] : xs[i] + 1, y0 = j == 0 ? ys[j] : ys[j] + 1
                r.append(NSRect(x: x0, y: y0, width: max(0, xs[i + 1] - x0), height: max(0, ys[j + 1] - y0)))
            }
        }
        return r
    }
    private func neueZelle() -> CALayer {
        let z = CALayer(); z.actions = aus; z.masksToBounds = true
        if draussen { z.opacity = 0 }
        behaelter.addSublayer(z)
        return z
    }

    override func updateLayer() {
        guard let l = layer else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if behaelter.superlayer !== l { l.insertSublayer(behaelter, at: 0) }
        behaelter.isHidden = nurVorschau
        guard !nurVorschau else { l.backgroundColor = nil; return }
        l.backgroundColor = teile != .zusatz && fuellen ? Raster.schwarz.withAlphaComponent(grund).cgColor : nil
        behaelter.frame = l.bounds
        let f = skala, o = versatz, px = pixel
        // Haufen (je Zelle ein Ausschnitt desselben Bilds)
        let haufenAn = teile != .linien && haufen && !haufenNurVorschau && grund > 0
        let zellen = haufenAn ? alleZellen() : []
        if haufenAn, let b = Raster.bild("bypass-dither-clusters") {
            let ganz = umrechnen(NSRect(origin: .zero, size: logisch))
            while haufenZellen.count < zellen.count {
                let z = neueZelle()
                let e = CALayer(); e.actions = aus; e.contentsGravity = .resize; e.magnificationFilter = .nearest; e.minificationFilter = .nearest
                e.contents = b
                z.addSublayer(e)
                haufenZellen.append(z); haufenBilder.append(e)
            }
            for (i, z) in haufenZellen.enumerated() {
                z.frame = zellen[i]
                haufenBilder[i].frame = ganz.offsetBy(dx: -zellen[i].minX, dy: -zellen[i].minY)
                haufenBilder[i].opacity = Float(RasterGrund.haufenDeckkraft)   // Hintergrund-Haufen nur angedeutet
            }
        }
        for z in haufenZellen { z.isHidden = !haufenAn || zellen.isEmpty }
        // Linien und Fadenkreuze (1 pt breite Farb-Ebenen; gestrichelt als schmale Form-Ebene)
        var rechtecke: [(NSRect, NSColor)] = []
        var gestrichelt: [(y: CGFloat, stuecke: [(CGFloat, CGFloat)])] = []
        if teile != .zusatz {
            let g = stuecke(f, o)
            rechtecke = g.linien.map { ($0, Raster.linie) } + g.kreuze.map { ($0, Raster.kreuz) }
            gestrichelt = g.gestrichelt
        }
        while striche.count < rechtecke.count { let e = CALayer(); e.actions = aus; behaelter.addSublayer(e); striche.append(e) }
        for (i, e) in striche.enumerated() {
            e.isHidden = i >= rechtecke.count
            if i < rechtecke.count { e.frame = rechtecke[i].0; e.backgroundColor = rechtecke[i].1.cgColor }
        }
        while strichel.count < gestrichelt.count {
            let e = CAShapeLayer(); e.actions = aus
            e.lineWidth = 1; e.lineDashPattern = [4, 4]; e.fillColor = nil
            behaelter.addSublayer(e); strichel.append(e)
        }
        for (i, e) in strichel.enumerated() {
            e.isHidden = i >= gestrichelt.count
            guard i < gestrichelt.count else { continue }
            e.frame = NSRect(x: 0, y: gestrichelt[i].y, width: bounds.width, height: 1)
            e.contentsScale = px
            e.path = Raster.strichelPfad(0, gestrichelt[i].stuecke); e.strokeColor = Raster.linieGestrichelt.cgColor
        }
        // Beschriftungen: je eine kleine Bild-Ebene in ihrer Zelle, gerendert nur bei Änderung
        let liste = teile != .linien ? beschriftungen : []
        while schilder.count < liste.count {
            let z = neueZelle()
            let e = CALayer(); e.actions = aus; e.contentsGravity = .resize
            z.addSublayer(e); schildZellen.append(z); schilder.append(e)
        }
        while schildStand.count < schilder.count { schildStand.append("") }
        while schildText.count < schilder.count { schildText.append(""); schildGeo.append(""); schildRahmen.append(.zero) }
        for (i, e) in schilder.enumerated() {
            let warDa = !schildZellen[i].isHidden
            schildZellen[i].isHidden = i >= liste.count
            guard i < liste.count else { continue }
            let b = liste[i]
            let tw = Raster.beschriftBreite(b.text)
            // logischer Rahmen (großzügig), in Ansichts-Punkte auf ganze Pixel gelegt
            let lx = b.x - tw * b.ausrichtung - 4, ly = b.y + 6 - 10
            let r = NSRect(x: o.x + lx * f, y: o.y + ly * f, width: (tw + 8) * f, height: 20 * f)
            let rr = NSRect(x: (r.minX * px).rounded(.down) / px, y: (r.minY * px).rounded(.down) / px,
                            width: (r.width * px + 2).rounded(.up) / px, height: (r.height * px + 2).rounded(.up) / px)
            let stand = "\(b.text)|\(b.x)|\(b.y)|\(b.ausrichtung)|\(f)|\(px)|\(o.x)|\(o.y)"
            let z = zelle(um: NSPoint(x: b.x - tw * (b.ausrichtung - 0.5), y: b.y + 6))
            schildZellen[i].frame = z
            e.frame = rr.offsetBy(dx: -z.minX, dy: -z.minY)
            if schildStand[i] != stand {
                // anderer Text bei gleichem Maßstab, sichtbar: der alte zerfällt in Pixel, der neue setzt sich zusammen (Bewegung.pixelTausch)
                let geo = "\(f)|\(px)|\(o.x)|\(o.y)"
                let zl = schildZellen[i]
                let altBild = e.contents, altRahmen = schildRahmen[i]
                let tauschen = !tauschAus && !draussen && warDa && window != nil && !Bewegung.still && altBild != nil && schildGeo[i] == geo
                    && schildText[i] != b.text && zl.opacity > 0.5 && zl.animation(forKey: "zelleO") == nil
                schildStand[i] = stand; schildText[i] = b.text; schildGeo[i] = geo; schildRahmen[i] = rr
                e.contentsScale = px
                e.contents = RasterGrund.schild(b, rahmen: rr, f: f, o: o, px: px)
                if tauschen, let altBild { Bewegung.pixelTausch(zelle: zl, neu: e, altBild: altBild, altRahmen: altRahmen.offsetBy(dx: -z.minX, dy: -z.minY)) }
            }
        }
    }

    // MARK: Seiteninhalt gleitet (28.11., „der Inhalt muss verschwinden und kommen – animiert“)

    /// Ebenen sofort anlegen bzw. auf den Stand bringen (sonst erst beim nächsten Zeichnen)
    func jetztAnlegen() {
        guard !Bewegung.still else { return }
        if layer == nil { wantsLayer = true }   // eben eingefügt: AppKit legt die Ebene sonst erst beim Zeichnen an
        guard layer != nil else { return }
        updateLayer()
        needsDisplay = false
    }
    /// die Zellen mit Inhalt (Beschriftungen, Haufen-Ausschnitte) für Bewegung.zellen; `draussen`: neuer Stand
    func zellTeile(draussen d: Bool) -> [Bewegung.ZellTeil] {
        jetztAnlegen()
        draussen = d
        let f = skala, o = versatz
        // Beschriftungen in der linken/rechten Spalte (zwischen den waagerechten Linien) kommen seitlich aus dem Kasten,
        // die Ecken-Beschriftungen oben/unten wie bisher; die Haufen stehen still (gleich in E und Q)
        func art(_ z: CALayer) -> Bewegung.ZellArt {
            let x = (z.frame.midX - o.x) / f, y = (z.frame.midY - o.y) / f
            guard y > RasterGrund.gitterWaagerecht.first!, y < RasterGrund.gitterWaagerecht.last! else { return .auto }
            if x < RasterGrund.gitterSenkrecht[1] { return .links }
            if x > RasterGrund.gitterSenkrecht[2] { return .rechts }
            return .auto
        }
        let sichtbar = { (z: CALayer) in !z.isHidden && z.bounds.width > 0 && z.bounds.height > 0 }
        // Beschriftungen zerfallen in Pixel (Bewegung.pixel), statt zu gleiten
        return schildZellen.indices.filter { sichtbar(schildZellen[$0]) }.map {
            Bewegung.ZellTeil(ebene: schildZellen[$0], art: art(schildZellen[$0]), schild: schilder[$0], text: $0 < beschriftungen.count ? beschriftungen[$0].text : nil)
        } + haufenZellen.filter(sichtbar).map { Bewegung.ZellTeil(ebene: $0, art: .fest) }
    }
    /// sichtbare Beschriftungen: Bild-Ebene, Zelle, Text (für Bewegung.pixel)
    func schildPaare() -> [(schild: CALayer, zelle: CALayer, text: String)] {
        let liste = teile != .linien ? beschriftungen : []
        return (0..<min(liste.count, schilder.count)).filter { !schildZellen[$0].isHidden }.map { (schilder[$0], schildZellen[$0], liste[$0].text) }
    }
    /// Messlauf: wie viel Text gerade zu sehen ist (größte Zelle; Zellen-Deckkraft × Pixel-Anteil, Tausch = Summe)
    func textSichtbar() -> CGFloat {
        var g: CGFloat = 0
        for z in schildZellen where !z.isHidden {
            var s: CGFloat = 0
            for e in z.sublayers ?? [] where !e.isHidden && e.contents != nil { s += Bewegung.pixelSichtbar(e) }
            g = max(g, CGFloat((z.presentation() ?? z).opacity) * min(1, s))
        }
        return g
    }

    /// nur lesen (Messlauf --wechsel-echt): die sichtbaren Haufen-Bilder (Zelle, Bild)
    func haufenLesen() -> [(zelle: CALayer, bild: CALayer)] {
        zip(haufenZellen, haufenBilder).filter { !$0.0.isHidden && $0.0.bounds.width > 0 && $0.0.bounds.height > 0 }.map { ($0.0, $0.1) }
    }
    /// nur lesen (Messlauf --wechsel-echt): die sichtbaren Zellen, ohne den Stand zu ändern
    func zellenLesen() -> [CALayer] { (schildZellen + haufenZellen).filter { !$0.isHidden && $0.bounds.width > 0 && $0.bounds.height > 0 } }
    /// eine Beschriftung als Bild: gleiche Zeichnung wie draw(), nur in ein kleines Bitmap (Ansichts-Rahmen rr)
    private static func schild(_ b: Beschriftung, rahmen rr: NSRect, f: CGFloat, o: NSPoint, px: CGFloat) -> CGImage? {
        let w = max(1, Int((rr.width * px).rounded())), h = max(1, Int((rr.height * px).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        // gespiegelt wie die Ansicht (y nach unten), dann Pixel → Punkte → Lage im Fenster → logisches Maß
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: px, y: -px)
        ctx.translateBy(x: -rr.minX, y: -rr.minY)
        ctx.translateBy(x: o.x, y: o.y); ctx.scaleBy(x: f, y: f)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        Raster.beschrift(b.text, x: b.x, mitteY: b.y + 6, ausrichtung: b.ausrichtung)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    // MARK: Vorschau-Bilder (cacheDisplay): wie früher gezeichnet

    override func draw(_ r: NSRect) {
        guard Bewegung.still else { return }
        let f = skala, o = versatz
        if teile != .zusatz { Raster.schwarz.withAlphaComponent(grund).setFill(); bounds.fill() }
        if teile != .linien, haufen, grund > 0, let b = Raster.bild("bypass-dither-clusters") {
            Raster.zeichnePixel(b, in: umrechnen(NSRect(origin: .zero, size: logisch)), deckkraft: RasterGrund.haufenDeckkraft)   // Hintergrund-Haufen nur angedeutet
        }
        if teile != .zusatz { linienZeichnen(f, o) }
        guard teile != .linien, !beschriftungen.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        let t = NSAffineTransform(); t.translateX(by: o.x, yBy: o.y); t.scale(by: f); t.concat()
        for b in beschriftungen { Raster.beschrift(b.text, x: b.x, mitteY: b.y + 6, ausrichtung: b.ausrichtung) }
        NSGraphicsContext.restoreGraphicsState()
    }
    /// Linien und Fadenkreuze in Stücken, jeder Bildpunkt einmal (Raster.gitter)
    private func stuecke(_ f: CGFloat, _ o: NSPoint) -> Raster.GitterStuecke {
        let lage = { (p: NSPoint) in NSPoint(x: (o.x + p.x * f).rounded(), y: (o.y + p.y * f).rounded()) }
        return Raster.gitter(xs: senkrecht.map { (o.x + $0.pos * f).rounded() }, ys: waagerecht.map { ((o.y + $0.pos * f).rounded(), $0.gestrichelt) },
                             kreuze: kreuze.map(lage), luecken: (kreuzLuecken ?? kreuze).map(lage), breite: bounds.width, hoehe: bounds.height)
    }
    private func linienZeichnen(_ f: CGFloat, _ o: NSPoint) {
        let g = stuecke(f, o)
        Raster.linie.setFill(); for r in g.linien { r.fill() }
        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            ctx.setStrokeColor(Raster.linieGestrichelt.cgColor); ctx.setLineWidth(1); ctx.setLineDash(phase: 0, lengths: [4, 4])
            for z in g.gestrichelt { ctx.addPath(Raster.strichelPfad(z.y, z.stuecke)); ctx.strokePath() }
            ctx.restoreGState()
        }
        Raster.kreuz.setFill(); for r in g.kreuze { r.fill() }
    }
}

// MARK: - Panel

/// flaches Panel #0E0E0E mit Haarlinien-Rand, ohne Ecken. Inhalt in `inhalt` (gespiegelt; Bounds dürfen logisch skaliert sein).
final class RasterPanel: Flipped {
    let inhalt = Flipped()
    /// zusätzlich gezeichnet (im logischen Maß von `inhalt`)
    var zeichne: ((NSRect) -> Void)? { didSet { needsDisplay = true } }
    /// Haarlinien-Rand (beim Aufbau nach dem Intro zeichnet ihn eine eigene, wachsende Ebene)
    var rahmen = true { didSet { if rahmen != oldValue { needsDisplay = true } } }
    /// nur der Inhalt, ohne Fläche und Außenrand (Wechsel E ↔ Q: die Hülle zeichnet beides, Bewegung.gleite)
    var nurInhalt = false { didSet { if nurInhalt != oldValue { needsDisplay = true } } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        inhalt.frame = bounds; inhalt.autoresizingMask = [.width, .height]
        addSubview(inhalt)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) {
        if !nurInhalt { Raster.panel.setFill(); bounds.fill() }
        if let zeichne {
            NSGraphicsContext.saveGraphicsState()
            let sx = bounds.width / max(1, inhalt.bounds.width), sy = bounds.height / max(1, inhalt.bounds.height)
            let t = NSAffineTransform(); t.scaleX(by: sx, yBy: sy); t.concat()
            zeichne(inhalt.bounds)
            NSGraphicsContext.restoreGraphicsState()
        }
        // 28.11.: Fenster ohne Außenkontur (an den Rasterlinien wirkte sie doppelt/heller)
    }
}

/// weiche Kurven für Intro und Aufbau (wie CSS cubic-bezier), Zeit in Sekunden
enum AufbauKurve {
    static func klemme(_ x: Double) -> Double { min(1, max(0, x)) }
    /// Anteil 0…1 zwischen a und b
    static func abschnitt(_ t: Double, _ a: Double, _ b: Double) -> Double { klemme((t - a) / (b - a)) }
    /// cubic-bezier(x1, y1, x2, y2) an der Stelle x
    static func bezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ x: Double) -> Double {
        if x <= 0 { return 0 }; if x >= 1 { return 1 }
        func bx(_ t: Double) -> Double { 3 * (1 - t) * (1 - t) * t * x1 + 3 * (1 - t) * t * t * x2 + t * t * t }
        func by(_ t: Double) -> Double { 3 * (1 - t) * (1 - t) * t * y1 + 3 * (1 - t) * t * t * y2 + t * t * t }
        var lo = 0.0, hi = 1.0, t = x
        for _ in 0..<30 { t = (lo + hi) / 2; if bx(t) < x { lo = t } else { hi = t } }
        return by(t)
    }
    /// sanftes Auslaufen (wie Bewegung.kurve)
    static func weich(_ x: Double) -> Double { bezier(0.2, 0.8, 0.2, 1, x) }
    /// weich an- und auslaufend
    static func gleiten(_ x: Double) -> Double { bezier(0.65, 0, 0.35, 1, x) }
}

// MARK: - Sprite (gerasterte Pixel-Animation)

/// zeigt einen waagerechten Sprite-Streifen (Bilder nebeneinander) als Ebene; contentsRect springt Bild für Bild weiter.
/// „Bewegung reduzieren“: steht auf dem ersten Bild. Vorschau-Bilder: Bild wird direkt gezeichnet.
final class PunktSprite: NSView {
    let name: String, bilder: Int
    var dauer: Double { didSet { starte() } }
    /// Standbild (für Vorschau und „Bewegung reduzieren“)
    var standbild = 0 { didSet { setzeStand(); needsDisplay = true } }
    /// Deckkraft des Bilds (auf der Bild-Ebene selbst, nicht als Gruppen-Deckkraft der Ansicht)
    var deckkraft: CGFloat = 1 { didSet { ebene.opacity = Float(deckkraft); needsDisplay = true } }
    private let ebene = CALayer()
    private let bild: CGImage?
    init(_ name: String, bilder: Int = 24, dauer: Double = 6, frame: NSRect = .zero) {
        self.name = name; self.bilder = bilder; self.dauer = dauer
        bild = Raster.bild(name)
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        ebene.contents = bild
        ebene.contentsGravity = .resize
        ebene.magnificationFilter = .nearest
        ebene.minificationFilter = .nearest
        ebene.actions = ["contentsRect": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull()]
        layer?.addSublayer(ebene)
        setzeStand()
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    /// eigene Ebene ohne gezeichneten Inhalt: AppKit legt dann keine (oft fenstergroße) leere Textur an
    override var wantsUpdateLayer: Bool { !Bewegung.still }
    override func updateLayer() {}
    static func rechteck(_ i: Int, von n: Int) -> CGRect { CGRect(x: CGFloat(i) / CGFloat(n), y: 0, width: 1 / CGFloat(n), height: 1) }
    private func setzeStand() { gezeigt = -1; ebene.contentsRect = PunktSprite.rechteck(((standbild % bilder) + bilder) % bilder, von: bilder) }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ebene.frame = bounds
        CATransaction.commit()
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); starte() }
    /// versatz: so viele Sekunden ist der Umlauf schon „gelaufen“ (Übergabe vom Intro ohne Sprung)
    /// Schritt-Takt statt Dauer-Animation (27.11.): eine laufende CA-Animation hält den WindowServer bei jeder
    /// Bildschirm-Wiederholung (60/120 Hz) am Neu-Zusammensetzen des ganzen Fensters – auch über dem Spielbild.
    /// Der Sprite springt nur alle dauer/bilder Sekunden (≈ 3–4 Bilder/s): genau dann ein kleiner Ebenen-Wechsel, sonst Ruhe.
    func starte(versatz: Double = 0) {
        ebene.removeAnimation(forKey: "sprite")
        takt?.invalidate(); takt = nil
        ebene.isHidden = Bewegung.still
        guard window != nil, !Bewegung.still, !Bewegung.ruhig, bilder > 1 else { setzeStand(); return }
        startZeit = CACurrentMediaTime() - versatz
        let schritt = dauer / Double(bilder)
        let t = Timer(timeInterval: schritt, repeats: true) { [weak self] _ in self?.weiter() }
        t.tolerance = schritt * 0.05
        RunLoop.main.add(t, forMode: .common)
        takt = t
        weiter()
    }
    private var takt: Timer?
    private var startZeit = 0.0
    private var gezeigt = -1
    private func weiter() {
        guard window != nil else { takt?.invalidate(); takt = nil; return }
        let n = Int(((CACurrentMediaTime() - startZeit) / dauer * Double(bilder) + 0.001).rounded(.down))
        let i = (((standbild + n) % bilder) + bilder) % bilder
        guard i != gezeigt else { return }
        gezeigt = i
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ebene.contentsRect = PunktSprite.rechteck(i, von: bilder)
        CATransaction.commit()
    }
    deinit { takt?.invalidate() }
    /// nur Vorschau (cacheDisplay zeichnet keine eigenen Ebenen): Standbild direkt malen
    override func draw(_ r: NSRect) {
        guard Bewegung.still, let bild else { return }
        let w = CGFloat(bild.width) / CGFloat(bilder)
        Raster.zeichnePixel(bild, in: bounds, ausschnitt: CGRect(x: (w * CGFloat(standbild % bilder)).rounded(), y: 0, width: w.rounded(), height: CGFloat(bild.height)), deckkraft: deckkraft)
    }
}

/// Ausschnitt mit festem Rand (für Sprites, die über ihre Zelle hinausragen)
final class RasterZelle: Flipped {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.masksToBounds = true }
    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Knöpfe

/// Raster-Knopf: Haupt = weiße Fläche mit schwarzer Schrift, sonst schwarz mit Haarlinie. Gedrückt = invertiert.
final class RasterKnopf: KlickSteuer {
    enum Art { case haupt, neben }
    var titel: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    let art: Art
    /// kleine Mono-Angabe rechts (z. B. „↵“)
    var kuerzel: String? { didSet { needsDisplay = true } }
    var schrift: NSFont { Raster.schrift(art == .haupt ? 14 : 13, art == .haupt ? .medium : .regular) }
    init(_ titel: String, _ art: Art = .haupt) {
        self.titel = titel; self.art = art
        super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = true
        setAccessibilityRole(.button); setAccessibilityLabel(titel)
    }
    required init?(coder: NSCoder) { fatalError() }
    var breite: CGFloat { Zeichnen.groesse(titel, schrift).width + 32 + (kuerzel != nil ? 24 : 0) }
    // Bewegung wie EKnopf: 1 pt hinein, beim Auslösen invertierter Blitz
    override func druckWirkung(_ unten: Bool) { Mikro.knopfDruck(self, unten) }
    override func ausgeloest() { Mikro.knopfBlitz(self) }
    override var intrinsicContentSize: NSSize { NSSize(width: breite, height: art == .haupt ? 42 : 32) }
    override func zeichne() {
        let hell = (art == .haupt) != gedrueckt
        let fuell: NSColor = hell ? (schwebt && !gedrueckt ? Raster.gewaehltSchwebt : Raster.text) : (gedrueckt ? Raster.druckFlaeche : (schwebt ? Raster.schwebeFlaeche : Raster.schwarz))
        Raster.flaeche(bounds, fuell, rand: hell ? nil : (art == .haupt ? Raster.text : (schwebt ? Raster.schwebeRand : Raster.feldRand)))
        let ink: NSColor = hell ? .black : Raster.text
        Zeichnen.text(titel, schrift, ink, x: bounds.midX, mitteY: bounds.midY, ausrichtung: 0.5, kern: -0.07)
        if let kuerzel { Raster.beschrift(kuerzel, x: bounds.maxX - 14, mitteY: bounds.midY, ausrichtung: 1, farbe: ink.withAlphaComponent(0.5)) }
    }
}

// MARK: - Ladebalken (27.11.): sichtbar, dass Bypass gerade verbindet

/// Stand einer Verbindung für die Ladeanzeige. Stufen bekannt = bestimmter Balken, sonst wandernder Abschnitt.
struct Ladestand: Equatable {
    /// start: Quelle verbindet · neustart: Capture Card neu starten · wechsel: Modus/HDR im laufenden Spiel
    enum Art: Equatable { case start, neustart, wechsel }
    var art: Art = .start
    var text: String
    var stufen: [String] = []
    var stufe = 0
    /// Beginn (CACurrentMediaTime) – für die Sekunden
    var seit: Double

    var sekunden: Int { max(0, Int(CACurrentMediaTime() - seit)) }
    static func sekundenText(_ s: Int) -> String { s < 60 ? "\(s) s" : String(format: "%d:%02d", s / 60, s % 60) }
    /// „02 / 04 · Übernehmen“ bzw. der Text, wenn keine Stufen bekannt sind
    var stufenText: String {
        guard !stufen.isEmpty else { return text }
        let i = max(0, min(stufe, stufen.count - 1))
        return String(format: "%02d / %02d", i + 1, stufen.count) + " · " + stufen[i]
    }
}

/// 2-pt-Haarlinie: Spur weiß 14 %, Füllung weiß, Stufengrenzen als 1-pt-Lücke in der Grundfarbe.
/// Bestimmt: gleitet weich zur Stufe, kriecht in der laufenden Stufe langsam weiter, ein heller Schimmer läuft durch den Rest
/// der Stufe. Unbestimmt: ein Abschnitt wandert von links nach rechts. „Bewegung reduzieren“: kein Schimmer, kein Wandern.
final class LadeBalken: Flipped {
    var stand: Ladestand? { didSet { geaendert(oldValue) } }
    /// auf weißem Grund (gewählte Zeile): schwarze Tinte
    var invertiert = false { didSet { needsDisplay = true } }
    /// Farbe hinter dem Balken (für die Lücken an den Stufengrenzen)
    var grundFarbe: NSColor = Raster.panel { didSet { needsDisplay = true } }
    /// bei jedem Takt (z. B. Sekunden daneben neu zeichnen)
    var takt: (() -> Void)?
    private var anzeige: CGFloat = 0
    private var stufeSeit = CACurrentMediaTime()
    private let null = CACurrentMediaTime()
    private var uhr: Timer?
    private var zuletzt = CACurrentMediaTime()

    override init(frame: NSRect) { super.init(frame: frame); setAccessibilityRole(.progressIndicator) }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    private var bewegt: Bool { !Bewegung.still && !Bewegung.ruhig }
    /// Ziel der Füllung (0…1): fertige Stufen + langsames Kriechen in der laufenden (höchstens 80 % der Stufe)
    private var ziel: CGFloat {
        guard let s = stand, !s.stufen.isEmpty else { return 0 }
        let n = CGFloat(s.stufen.count), i = CGFloat(max(0, min(s.stufe, s.stufen.count - 1)))
        let t = Bewegung.still ? 1.5 : CACurrentMediaTime() - stufeSeit
        return (i + 0.8 * CGFloat(1 - exp(-t / 2.5))) / n
    }
    private func geaendert(_ alt: Ladestand?) {
        let neu = alt == nil || stand?.seit != alt?.seit || stand?.stufen != alt?.stufen || (stand?.stufe ?? 0) < (alt?.stufe ?? 0)
        if stand?.stufe != alt?.stufe || neu { stufeSeit = CACurrentMediaTime() }
        // neue Verbindung (oder Stufe zurück): gleich am Anfang der Stufe beginnen, nicht von 0 hochlaufen
        if neu, let s = stand, !s.stufen.isEmpty { anzeige = CGFloat(max(0, min(s.stufe, s.stufen.count - 1))) / CGFloat(s.stufen.count) }
        if Bewegung.still { anzeige = ziel }
        setAccessibilityValue(stand?.stufenText)
        uhrStellen(); needsDisplay = true
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); uhrStellen() }
    private func uhrStellen() {
        let soll = stand != nil && window != nil && !Bewegung.still
        if !soll { uhr?.invalidate(); uhr = nil; return }
        guard uhr == nil else { return }
        zuletzt = CACurrentMediaTime()
        // ruhig: einmal je Sekunde (Kriechen + Sekunden), sonst flüssig
        let t = Timer(timeInterval: bewegt ? 1.0 / 60 : 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        uhr = t
    }
    private func tick() {
        let jetzt = CACurrentMediaTime(), dt = jetzt - zuletzt
        zuletzt = jetzt
        if bewegt { anzeige += (ziel - anzeige) * CGFloat(1 - exp(-dt / 0.22)) } else { anzeige = ziel }
        needsDisplay = true
        takt?()
    }
    private static func sanft(_ x: Double) -> CGFloat { CGFloat(x * x * (3 - 2 * x)) }

    /// erstes Bild ist da (28.11. spät, „gegen Ende beim Verbinden ist die Animation langsam“): Balken läuft in `dauer`
    /// ganz voll – als EINE Ebene (Core Animation), kein Neuzeichnen je Bild; der 60-Hz-Takt steht ab hier
    func vollenden(dauer: Double = 0.12) {
        uhr?.invalidate(); uhr = nil; takt = nil
        let w = bounds.width
        let fx = (w * min(1, max(0, anzeige))).rounded()
        anzeige = 1
        guard let l = Mikro.ebene(self), Mikro.bewegt, w > 8 else { needsDisplay = true; return }
        let f = CALayer()
        f.actions = Mikro.ohneAktion
        f.backgroundColor = (invertiert ? NSColor.black : Raster.text).cgColor
        f.anchorPoint = .zero
        let r = Mikro.rahmen(bounds, in: self)
        f.position = r.origin
        l.addSublayer(f)
        Mikro.spiele(f, "bounds", [CGRect(x: 0, y: 0, width: fx, height: r.height), CGRect(x: 0, y: 0, width: w, height: r.height)].map { NSValue(rect: $0) },
                     dauer: dauer, kurve: CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1), name: "voll")
    }

    override func draw(_ r: NSRect) {
        let b = bounds, w = b.width, h = b.height
        let ink: NSColor = invertiert ? .black : Raster.text
        (invertiert ? NSColor.black.withAlphaComponent(0.14) : Raster.rand).setFill(); b.fill()
        guard let s = stand, w > 8 else { return }
        let zeit = Bewegung.still ? 0.5 : (CACurrentMediaTime() - null)
        if s.stufen.isEmpty {
            // unbestimmt: 24 % breiter Abschnitt wandert (ruhig: steht mittig)
            let sw = (w * 0.24).rounded()
            let p: CGFloat = bewegt ? LadeBalken.sanft((zeit / 1.6).truncatingRemainder(dividingBy: 1)) : 0.5
            let x = (-sw + (w + sw) * p).rounded()
            ink.setFill(); NSRect(x: x, y: 0, width: sw, height: h).intersection(b).fill()
            return
        }
        let n = CGFloat(s.stufen.count)
        let fx = (w * min(1, max(0, anzeige))).rounded()
        ink.setFill(); NSRect(x: 0, y: 0, width: fx, height: h).fill()
        // Schimmer: läuft vom Ende der Füllung bis zum Ende der laufenden Stufe
        let ende = (w * CGFloat(max(0, min(s.stufe, s.stufen.count - 1)) + 1) / n).rounded()
        if (bewegt || Bewegung.still) && ende - fx > 8 {
            let sw = min(48, ((ende - fx) * 0.45).rounded())
            let p: CGFloat = bewegt ? LadeBalken.sanft((zeit / 1.3).truncatingRemainder(dividingBy: 1)) : 0.5
            ink.withAlphaComponent(0.45).setFill()
            NSRect(x: (fx + (ende - fx - sw) * p).rounded(), y: 0, width: sw, height: h).fill()
        }
        // Stufengrenzen
        grundFarbe.setFill()
        for k in 1..<max(1, s.stufen.count) { NSRect(x: (w * CGFloat(k) / n).rounded(), y: 0, width: 1, height: h).fill() }
    }
}

/// Ladebalken mit Mono-Zeile darüber: links „02 / 04 · Übernehmen“, rechts die Sekunden (Zustands-Bildschirme)
final class LadeZeile: Flipped {
    let balken = LadeBalken(frame: .zero)
    var stand: Ladestand? { didSet { balken.stand = stand; isHidden = stand == nil; needsDisplay = true } }
    private var sekundenZuletzt = -1
    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(balken)
        balken.takt = { [weak self] in
            guard let self, let s = self.stand, s.sekunden != self.sekundenZuletzt else { return }
            self.needsDisplay = true
        }
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); balken.frame = NSRect(x: 0, y: bounds.maxY - LadeZeile.balkenH, width: bounds.width, height: LadeZeile.balkenH) }
    override func resizeSubviews(withOldSize s: NSSize) { super.resizeSubviews(withOldSize: s); layout() }
    static let balkenH: CGFloat = 2
    override func draw(_ r: NSRect) {
        guard let s = stand else { return }
        sekundenZuletzt = s.sekunden
        // im logischen Maß gezeichnet: Ansicht kann skaliert sein (bounds bleiben logisch)
        let m = (bounds.height - LadeZeile.balkenH - 10) / 2
        let rechts = Ladestand.sekundenText(s.sekunden)
        let rb = Raster.beschriftBreite(rechts)
        Raster.beschrift(rechts, x: bounds.maxX, mitteY: m, ausrichtung: 1, farbe: Raster.text)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: max(0, bounds.width - rb - 16), height: bounds.height)).addClip()
        Raster.beschrift(s.stufenText, x: 0, mitteY: m)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Hinweis im Spiel oben am Rand (Neustart der Karte, Modus- oder HDR-Wechsel bis zum ersten neuen Bild):
/// flache Fläche wie die Toasts, Text, Sekunden in Mono, Balken als unterer Rand. Fängt keine Klicks.
final class LadeHinweis: Flipped {
    let balken = LadeBalken(frame: .zero)
    var stand: Ladestand? { didSet {
        balken.stand = stand
        if stand?.text != oldValue?.text { passeBreiteAn() }
        needsDisplay = true
    } }
    static let hoehe: CGFloat = 40
    private var sekundenZuletzt = -1
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        balken.grundFarbe = Stil.farbe(0x0E0E0E)
        addSubview(balken)
        balken.takt = { [weak self] in
            guard let self, let s = self.stand, s.sekunden != self.sekundenZuletzt else { return }
            self.needsDisplay = true
        }
        setAccessibilityRole(.progressIndicator)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    /// passende Breite für den Text (mindestens 300)
    var breite: CGFloat {
        guard let s = stand else { return 300 }
        let tw = min(520, Zeichnen.groesse(s.text, Stil.schrift(13)).width)
        let mono = Raster.beschriftBreite(s.stufen.isEmpty ? "0:00" : "00 / 00 · 0:00")
        return max(300, (14 + 6 + 10 + tw + 20 + mono + 16).rounded(.up))
    }
    private func passeBreiteAn() {
        let w = breite
        guard abs(frame.width - w) > 0.5 else { return }
        frame = NSRect(x: (frame.midX - w / 2).rounded(), y: frame.minY, width: w, height: LadeHinweis.hoehe)
    }
    override func layout() { super.layout(); balken.frame = NSRect(x: 1, y: bounds.maxY - 3, width: bounds.width - 2, height: 2) }
    override func resizeSubviews(withOldSize s: NSSize) { super.resizeSubviews(withOldSize: s); layout() }
    override func draw(_ r: NSRect) {
        let w = bounds.width, h = bounds.height
        Stil.farbe(0x0E0E0E, 0.96).setFill(); bounds.fill()
        Stil.ink(0.14).setStroke(); let rp = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)); rp.lineWidth = 1; rp.stroke()
        guard let s = stand else { return }
        sekundenZuletzt = s.sekunden
        let m = ((h - 2) / 2).rounded()
        Raster.text.setFill(); NSRect(x: 14, y: m - 3, width: 6, height: 6).fill()
        var rechts = Ladestand.sekundenText(s.sekunden)
        if !s.stufen.isEmpty { rechts = String(format: "%02d / %02d · ", min(s.stufe, s.stufen.count - 1) + 1, s.stufen.count) + rechts }
        let rb = Raster.beschrift(rechts, x: w - 16, mitteY: m, ausrichtung: 1)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: 30, y: 0, width: max(0, w - 30 - 16 - rb - 16), height: h)).addClip()
        Zeichnen.text(s.text, Stil.schrift(13), Raster.text, x: 30, mitteY: m)
        NSGraphicsContext.restoreGraphicsState()
    }
}
