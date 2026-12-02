// erststart.swift – Intro beim allerersten Start („Boot“, Entwurf E01, 29.11.): ein Selbsttest in Mono tippt echte Werte
// dieses Macs (Bildschirm-Hz, HDR, Capture Card, USB-Verbindung, Controller), das Raster kalibriert sich Linie für Linie
// mit Messstrichen und Fadenkreuzen („GRID LOCKED“), ein gerasterter Abtaststrahl läuft durch, das „b“ setzt sich aus
// versetzten Bildzeilen zusammen (Sprite-Streifen bypass-logo-sheet) und dreht eine Runde, „Bypass“ rastert sich herein;
// dann fällt alles wie ein alter Röhrenbildschirm auf eine Linie zusammen, aus der Kapitel 01 des Setups aufgeht.
// Nur beim allerersten Start (vor dem Setup); spätere Starts behalten das kurze Intro (intro.swift).
// Taste oder Klick überspringt; „Bewegung reduzieren“: kurze Überblendung.
//
// Leistung: alles sind Ebenen mit fertigen Bildern; der ganze Ablauf steht als Keyframe-Animationen im Render-Server
// (Ablauf.spiele) – kein Takt, kein Neuzeichnen auf dem Hauptfaden. Für das Vorschau-Video wertet derselbe Ablauf
// Bild für Bild aus (Ablauf.zeige).
import AppKit
import QuartzCore
import GameController

// MARK: - Ablauf: EINE Zeitachse für Ebenen-Werte – live als CAKeyframeAnimation, im Vorschau-Video Bild für Bild

final class Ablauf {
    final class Bahn {
        let ebene: CALayer, pfad: String
        /// (Zeit, Wert, Sprung): Sprung = bis t gilt der vorige Wert, dann sofort dieser
        var punkte: [(t: Double, v: Any, sprung: Bool)] = []
        init(_ e: CALayer, _ p: String) { ebene = e; pfad = p }
    }
    private(set) var bahnen: [Bahn] = []
    var dauer: Double { bahnen.compactMap { $0.punkte.last?.t }.max() ?? 0 }

    private func bahn(_ l: CALayer, _ p: String) -> Bahn {
        if let b = bahnen.first(where: { $0.ebene === l && $0.pfad == p }) { return b }
        let b = Bahn(l, p); bahnen.append(b); return b
    }
    private func dazu(_ b: Bahn, _ neu: [(t: Double, v: Any, sprung: Bool)]) {
        b.punkte += neu
        b.punkte.sort { $0.t < $1.t }
    }
    /// feste Stufen: ab t gilt v (vorher der vorige Wert bzw. der erste)
    func stufen(_ l: CALayer, _ p: String, _ werte: [(Double, Any)]) {
        dazu(bahn(l, p), werte.map { (t: $0.0, v: $0.1, sprung: true) })
    }
    /// Verlauf zwischen ta und tb; `kurve` auf 0…1; `schritte`: in so vielen Stufen (wie CSS steps(n, end)), sonst glatt (120 Hz)
    func verlauf(_ l: CALayer, _ p: String, _ ta: Double, _ tb: Double, schritte: Int? = nil, kurve: (Double) -> Double = { $0 },
                 _ wert: (Double) -> Any) {
        var neu: [(t: Double, v: Any, sprung: Bool)] = []
        if let n = schritte, n > 0 {
            for i in 0...n { neu.append((ta + (tb - ta) * Double(i) / Double(n), wert(kurve(Double(i) / Double(n))), true)) }
        } else {
            let n = max(2, Int(((tb - ta) * 120).rounded(.up)))
            neu.append((ta, wert(kurve(0)), true))
            for i in 1...n { neu.append((ta + (tb - ta) * Double(i) / Double(n), wert(kurve(Double(i) / Double(n))), false)) }
        }
        dazu(bahn(l, p), neu)
    }
    /// Werte einer Bahn zur Zeit t
    static func wert(_ b: Bahn, _ t: Double) -> Any? {
        guard let erst = b.punkte.first else { return nil }
        if t < erst.t { return erst.v }
        var i = 0
        while i + 1 < b.punkte.count && b.punkte[i + 1].t <= t { i += 1 }
        let a = b.punkte[i]
        guard i + 1 < b.punkte.count else { return a.v }
        let c = b.punkte[i + 1]
        if c.sprung || c.t <= a.t { return a.v }
        return mische(a.v, c.v, CGFloat((t - a.t) / (c.t - a.t)))
    }
    static func mische(_ a: Any, _ b: Any, _ k: CGFloat) -> Any {
        if let x = a as? NSNumber, let y = b as? NSNumber { return NSNumber(value: Double(CGFloat(x.doubleValue) + (CGFloat(y.doubleValue) - CGFloat(x.doubleValue)) * k)) }
        guard let x = a as? NSValue, let y = b as? NSValue else { return a }
        let typ = String(cString: x.objCType)
        func m(_ p: CGFloat, _ q: CGFloat) -> CGFloat { p + (q - p) * k }
        if typ.contains("CATransform3D") {
            let p = x.caTransform3DValue, q = y.caTransform3DValue
            var r = q
            r.m11 = m(p.m11, q.m11); r.m22 = m(p.m22, q.m22); r.m41 = m(p.m41, q.m41); r.m42 = m(p.m42, q.m42)
            return NSValue(caTransform3D: r)
        }
        return a
    }
    /// live: alle Bahnen als Keyframe-Animationen ab `start` (CACurrentMediaTime); das Modell steht auf dem Endwert
    func spiele(ab start: CFTimeInterval) {
        let D = max(0.01, dauer)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for b in bahnen {
            guard let erst = b.punkte.first else { continue }
            var werte: [Any] = [], zeiten: [NSNumber] = []
            func setze(_ t: Double, _ v: Any) { werte.append(v); zeiten.append(NSNumber(value: min(1, max(0, t / D)))) }
            if erst.t > 0 { setze(0, erst.v) }
            var vorher = erst.v
            for p in b.punkte {
                if p.sprung && p.t > 0 && !werte.isEmpty { setze(max(0, p.t - 0.0004), vorher) }
                setze(p.t, p.v); vorher = p.v
            }
            if b.punkte.last!.t < D { setze(D, vorher) }
            let a = CAKeyframeAnimation(keyPath: b.pfad)
            a.values = werte; a.keyTimes = zeiten; a.duration = D
            a.calculationMode = .linear
            a.beginTime = b.ebene.convertTime(start, from: nil)
            a.fillMode = .both; a.isRemovedOnCompletion = false
            b.ebene.setValue(vorher, forKeyPath: b.pfad)
            b.ebene.add(a, forKey: "ablauf:" + b.pfad)
        }
        CATransaction.commit()
    }
    /// Vorschau-Video: Stand zur Zeit t (s) ins Modell
    func zeige(_ t: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for b in bahnen { if let v = Ablauf.wert(b, t) { b.ebene.setValue(v, forKeyPath: b.pfad) } }
        CATransaction.commit()
    }
    /// Animationen weg, Endstand im Modell
    func halt() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for b in bahnen {
            b.ebene.removeAnimation(forKey: "ablauf:" + b.pfad)
            if let v = b.punkte.last?.v { b.ebene.setValue(v, forKeyPath: b.pfad) }
        }
        CATransaction.commit()
    }
}

/// Kurven wie CSS cubic-bezier
enum Kurve {
    static func bezier(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> (Double) -> Double { { AufbauKurve.bezier(a, b, c, d, $0) } }
    static let weich = bezier(0.2, 0.8, 0.2, 1)
    static let rein = bezier(0.7, 0, 0.84, 0)
    static let strahl = bezier(0.45, 0, 0.25, 1)
    static let aus = bezier(0, 0, 0.58, 1)
}

func zahl(_ v: Double) -> NSNumber { NSNumber(value: v) }
func skalaX(_ x: CGFloat, _ y: CGFloat = 1) -> NSValue { NSValue(caTransform3D: CATransform3DMakeScale(max(x, 0.0001), max(y, 0.0001), 1)) }
func schub(_ x: CGFloat, _ y: CGFloat = 0) -> NSValue { NSValue(caTransform3D: CATransform3DMakeTranslation(x, y, 0)) }

// MARK: - Raster-Bilder (Bayer-Dither), einmal gebaut

enum Dither {
    static let bayer4: [Int] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
    /// Graustufen-Bild (weiß, Alpha = Wert) aus einer Funktion je Zelle; 1 Bildpunkt je Zelle (Ebene skaliert „nearest“)
    static func bild(_ w: Int, _ h: Int, _ f: (Int, Int) -> UInt8) -> CGImage? {
        guard w > 0, h > 0 else { return nil }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let a = f(x, y)
            let i = (y * w + x) * 4
            px[i] = a; px[i + 1] = a; px[i + 2] = a; px[i + 3] = a
        } }
        guard let d = CFDataCreate(nil, px, px.count), let q = CGDataProvider(data: d) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: q, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }
    /// gerastert sichtbar, wenn Dichte d (0…1) über der Bayer-Schwelle der Zelle liegt
    static func an(_ x: Int, _ y: Int, _ d: Double) -> Bool { Double(bayer4[(y & 3) * 4 + (x & 3)]) + 0.5 < d * 16 }
    /// Abtaststrahl (Boot): Dichte steigt nach rechts in drei Stufen bis zur festen Kante
    static func strahl(_ zellen: Int, _ zeilen: Int) -> CGImage? {
        bild(zellen, zeilen) { x, y in
            let u = Double(x) / Double(max(1, zellen - 1))
            let d = u < 0.33 ? 0.06 : (u < 0.62 ? 0.16 : 0.34)
            return an(x, y, d * (0.6 + 0.4 * u)) ? 200 : 0
        }
    }
    /// Auflöse-Maske des Schriftzugs: Stufe k von 8 (Bayer 4 × 4, je Stufe zwei Zellen mehr)
    static func aufloesen(_ zellen: Int, _ zeilen: Int, stufe k: Int) -> CGImage? {
        bild(zellen, zeilen) { x, y in bayer4[(y & 3) * 4 + (x & 3)] < 2 * k ? 255 : 0 }
    }
    /// Kante des Kapitel-Wechsels (Setup): links gerasterter Auslauf, Mitte voll, rechts verstreute Punkte
    static func kante(_ zellen: Int, _ zeilen: Int, voll: ClosedRange<Int>) -> CGImage? {
        var z: UInt64 = 0x2545F4914F6CDD1D
        func zufall() -> Double { z ^= z << 13; z ^= z >> 7; z ^= z << 17; return Double(z % 10_000) / 10_000 }
        let werte = (0..<(zellen * zeilen)).map { _ in zufall() }
        return bild(zellen, zeilen) { x, y in
            if voll.contains(x) { return 255 }
            if x < voll.lowerBound {
                let u = Double(x) / Double(max(1, voll.lowerBound))
                return an(x, y, u * u * 0.95) ? 255 : 0
            }
            let u = 1 - Double(x - voll.upperBound) / Double(max(1, zellen - voll.upperBound))
            return werte[y * zellen + x] < u * u * 0.4 ? 255 : 0
        }
    }
    /// Remote Play (Setup Kapitel 03, 1.12.): Netz-Signal – Punkt unten, drei Bögen darüber; eine Welle läuft nach außen.
    /// 24 Bilder à 320 × 320 (wie die anderen Sprite-Streifen), Endlosschleife.
    static func netz() -> CGImage? {
        let n = 24, s = 320
        let mx = 160.0, my = 236.0
        let boegen: [Double] = [66, 112, 158]
        return bild(n * s, s) { gx, y in
            let bildNr = gx / s, x = gx % s
            let dx = Double(x) + 0.5 - mx, dy = Double(y) + 0.5 - my
            // Quelle: Quadrat (Signal-Pixel)
            if abs(dx) <= 18 && abs(dy) <= 18 { return 255 }
            guard dy < -8 else { return 0 }
            let r = (dx * dx + dy * dy).squareRoot(), w = atan2(-dy, dx)          // 90° = senkrecht nach oben
            guard abs(w - .pi / 2) < 0.82 else { return 0 }
            let welle = Double(bildNr) / Double(n) * 3                              // Phase 0…3 = Bogen 1…3
            for (i, b) in boegen.enumerated() where abs(r - b) < 10 {
                // Helligkeit: Welle trifft den Bogen → voll, sonst gedämpft (gerastert)
                var a = welle - Double(i); while a < 0 { a += 3 }; while a >= 3 { a -= 3 }
                let hell = a < 1 ? 1 - a * 0.55 : 0.35
                if abs(r - b) < 7 { return an(x >> 1, y >> 1, hell) || hell > 0.9 ? 255 : 0 }
                return an(x, y, hell * 0.5) ? 200 : 0
            }
            return 0
        }
    }
    /// Aufnahme (Setup Kapitel 04, 1.12.): Aufnahmeknopf – voller Punkt, der leicht atmet, Ring, außen gestrichelter Kranz, der sich dreht
    static func aufnahme() -> CGImage? {
        let n = 24, s = 320, m = 160.0
        return bild(n * s, s) { gx, y in
            let bildNr = gx / s, x = gx % s
            let t = Double(bildNr) / Double(n)
            let dx = Double(x) + 0.5 - m, dy = Double(y) + 0.5 - m
            let r = (dx * dx + dy * dy).squareRoot()
            let kern = 72 + 6 * sin(t * 2 * .pi)
            if r < kern - 6 { return 255 }
            if r < kern { return an(x >> 1, y >> 1, 0.6) ? 255 : 0 }
            if abs(r - 108) < 5 { return 230 }
            if abs(r - 140) < 6 {
                var w = atan2(dy, dx) / (2 * .pi) - t / 12; w -= w.rounded(.down)
                return (w * 36).truncatingRemainder(dividingBy: 1) < 0.5 ? 200 : 0
            }
            return 0
        }
    }
    /// Radar als Sprite-Streifen (Heimnetz, Setup Kapitel 03): 24 Bilder à 320 × 320 (wie die anderen Sprite-Streifen)
    static func radar() -> CGImage? {
        let n = 24, s = 320, m = 160.0
        let ziele: [(Double, Double)] = [(0.9, 104), (2.6, 60), (4.4, 132), (5.5, 88)]
        return bild(n * s, s) { gx, y in
            let bildNr = gx / s, x = gx % s
            let dx = Double(x) + 0.5 - m, dy = Double(y) + 0.5 - m
            let r = (dx * dx + dy * dy).squareRoot()
            guard r < 150 else { return 0 }
            let w = atan2(dy, dx), sweep = Double(bildNr) / Double(n) * 2 * .pi
            var hinter = sweep - w; while hinter < 0 { hinter += 2 * .pi }; while hinter >= 2 * .pi { hinter -= 2 * .pi }
            // Ringe (gepunktet) und Achsen
            for ring in [50.0, 96.0, 138.0] where abs(r - ring) < 0.7 { return (x + y) % 4 == 0 ? 220 : 0 }
            if r > 148.6 { return (x + y) % 2 == 0 ? 255 : 0 }
            if (abs(dx) < 0.6 || abs(dy) < 0.6) && Int(r) % 6 < 2 { return 110 }
            // Strahl: harte Kante, dahinter gerasterter Auslauf (~70°)
            if hinter < 0.02 { return 255 }
            if hinter < 1.2 && an(x >> 1, y >> 1, (1 - hinter / 1.2) * 0.7) && (x + y) % 2 == 0 { return 255 }
            // Ziele: leuchten auf, wenn der Strahl vorbeigeht, und klingen ab
            for (a, d) in ziele {
                let zx = m + cos(a) * d, zy = m + sin(a) * d
                if abs(Double(x) + 0.5 - zx) < 4 && abs(Double(y) + 0.5 - zy) < 4 && (x + y) % 2 == 0 {
                    var seit = sweep - a; while seit < 0 { seit += 2 * .pi }
                    return seit < 3.6 ? 255 : (seit < 5 ? 110 : 40)
                }
            }
            return 0
        }
    }
}

// MARK: - echte Werte für den Selbsttest

struct BootWerte {
    var version = "1.1"
    var zeilen: [(String, String)] = []

    static func lesen(karte: (name: String, gbit: Double)?) -> BootWerte {
        var b = BootWerte()
        b.version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1"
        let mac = MacDaten.jetzt
        let edr = NSScreen.screens.map(\.maximumPotentialExtendedDynamicRangeColorComponentValue).max() ?? 1
        func kurz(_ s: String, _ n: Int = 24) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }
        let pad = GCController.controllers().first
        b.zeilen = [
            ("Mac", kurz(mac.modell.isEmpty ? "Mac" : mac.modell)),
            ("Chip", kurz(mac.chip + (mac.ramGB > 0 ? " · \(mac.ramGB) GB" : ""))),
            ("Display", "\(mac.maxHz) Hz"),
            ("HDR", mac.hdr ? "On · EDR \(Int(edr.rounded()))×" : "Off"),
            ("Capture card", karte.map { Kartenwissen.anzeigeName($0.name) } ?? "Not connected"),
            ("USB link", karte.map { $0.gbit > 0 ? gbitText($0.gbit).replacingOccurrences(of: "USB ", with: "") : "Detected" } ?? "—"),
            ("Controller", pad.map { kurz($0.vendorName ?? "Ready") } ?? "None found"),
        ]
        return b
    }
}

// MARK: - Boot-Ansicht

final class ErststartAnsicht: NSView {
    /// alles fertig (Ansicht entfernen)
    var fertig: (() -> Void)?
    /// Setup steht ganz offen: der gemeinsame Grund (Linien, Fadenkreuze, Haufen) soll jetzt darunter stehen
    var grundUebergabe: (() -> Void)?
    private(set) var grundDa = false

    /// Zeitachse des Entwurfs (Prozent einer 10-s-Schleife) → Sekunden, um 20 % gestreckt (gut 9 s)
    static func T(_ p: Double) -> Double { p * 0.12 }
    /// ab hier ist Kapitel 01 ganz offen
    static var uebergabe: Double { T(73.5) }
    static var dauer: Double { uebergabe + 0.5 }
    static let ruhigDauer = 1.7

    private weak var setup: SetupAnsicht?
    private let werte: BootWerte
    private let ruhig: Bool, video: Bool
    private let wurzel = CALayer()
    private var ablauf = Ablauf()
    private var startZeit: CFTimeInterval = 0
    private var gebautFuer = NSSize.zero
    private var uhren: [Timer] = []
    private var beendet = false, laeuft = false
    private let maske = CALayer()
    private let blatt = Raster.bild("bypass-logo-sheet")

    init(frame: NSRect, setup: SetupAnsicht?, werte: BootWerte, ruhig: Bool? = nil, video: Bool = false) {
        self.setup = setup; self.werte = werte
        self.ruhig = ruhig ?? Bewegung.ruhig
        self.video = video
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        wurzel.isGeometryFlipped = true
        wurzel.actions = ["bounds": NSNull(), "position": NSNull(), "sublayers": NSNull()]
        layer?.addSublayer(wurzel)
        setAccessibilityElement(true); setAccessibilityRole(.image); setAccessibilityLabel("Bypass – first launch")
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with e: NSEvent) { ueberspringen() }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    // MARK: Lage (logisch 1200 × 750 wie RasterGrund)

    private var f: CGFloat { max(0.5, min(bounds.width / 1200, bounds.height / 750)) }
    private var o: CGPoint { CGPoint(x: ((bounds.width - 1200 * f) / 2).rounded(), y: ((bounds.height - 750 * f) / 2).rounded()) }
    private func X(_ x: CGFloat) -> CGFloat { (o.x + x * f).rounded() }
    private func Y(_ y: CGFloat) -> CGFloat { (o.y + y * f).rounded() }
    private func R(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        let x0 = X(x), y0 = Y(y)
        return CGRect(x: x0, y: y0, width: max(1, X(x + w) - x0), height: max(1, Y(y + h) - y0))
    }
    private var punkte: CGFloat { window?.backingScaleFactor ?? 2 }

    private func ebene(_ in_: CALayer, _ r: CGRect = .zero, farbe: NSColor? = nil) -> CALayer {
        let l = CALayer()
        l.frame = r
        if let farbe { l.backgroundColor = farbe.cgColor }
        l.magnificationFilter = .nearest; l.minificationFilter = .nearest
        l.contentsGravity = .resize
        in_.addSublayer(l)
        return l
    }
    /// Bild-Ebene aus Text/Zeichnung (logische Größe g, in Ansichtspunkten gezeichnet)
    private func bildEbene(_ in_: CALayer, _ r: CGRect, _ zeichne: @escaping (CGSize) -> Void) -> CALayer {
        let l = ebene(in_, r)
        l.contents = Mikro.bild(r.size, skala: punkte) { zeichne(r.size) }
        l.minificationFilter = .linear; l.magnificationFilter = .linear
        return l
    }
    private func monoText(_ teile: [(String, NSColor)], groesse: CGFloat) -> NSAttributedString {
        let m = NSMutableAttributedString()
        let font = NSFont.monospacedSystemFont(ofSize: groesse, weight: .regular)
        for (s, c) in teile { m.append(NSAttributedString(string: s.uppercased(), attributes: [.font: font, .foregroundColor: c, .kern: groesse * 0.08])) }
        return m
    }
    /// Maske, die eine Ebene von links (bzw. oben) in n Stufen aufdeckt
    private func aufdecken(_ l: CALayer, _ ta: Double, _ tb: Double, schritte: Int, senkrecht: Bool = false) {
        let m = CALayer()
        m.backgroundColor = NSColor.black.cgColor
        m.anchorPoint = senkrecht ? CGPoint(x: 0.5, y: 0) : CGPoint(x: 0, y: 0.5)
        m.bounds = CGRect(origin: .zero, size: l.bounds.size)
        m.position = senkrecht ? CGPoint(x: l.bounds.midX, y: 0) : CGPoint(x: 0, y: l.bounds.midY)
        l.mask = m
        ablauf.verlauf(m, "transform", ta, tb, schritte: schritte) { senkrecht ? skalaX(1, CGFloat($0)) : skalaX(CGFloat($0)) }
    }

    // MARK: Aufbau (für die aktuelle Größe; bei Größenwechsel neu, gleiche Uhr)

    private func baue() {
        gebautFuer = bounds.size
        ablauf.halt()
        ablauf = Ablauf()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        wurzel.frame = bounds
        wurzel.sublayers?.forEach { $0.removeFromSuperlayer() }
        if ruhig { baueRuhig(); return }
        let T = ErststartAnsicht.T
        let W = bounds.width, H = bounds.height

        // Boden: Schwarz, Linien, Ecken-Fadenkreuze – geht am Ende weich, wenn der gemeinsame Grund darunter steht
        let boden = ebene(wurzel, bounds, farbe: .black)
        let xs = StartKarte.linienSenkrecht.map(X), ys = StartKarte.linienWaagerecht.map { (y: Y($0.0), gestrichelt: $0.1) }
        let ecken = StartKarte.kreuzPunkte.map { CGPoint(x: X($0.x), y: Y($0.y)) }
        let g = Raster.gitter(xs: xs, ys: ys, kreuze: ecken, luecken: ecken, breite: W, hoehe: H)
        func linie(_ p: CGPath, gestrichelt: Bool, beginn: Double, ende: Float) {
            let l = CAShapeLayer()
            l.frame = bounds; l.path = p
            l.strokeColor = NSColor.white.cgColor; l.fillColor = nil; l.lineWidth = 1; l.lineCap = .butt
            if gestrichelt { l.lineDashPattern = [4, 4] }
            l.contentsScale = punkte
            boden.addSublayer(l)
            ablauf.stufen(l, "opacity", [(0, zahl(0)), (beginn, zahl(0.7))])
            ablauf.verlauf(l, "opacity", beginn + T(5), beginn + T(11), kurve: Kurve.aus) { zahl(0.7 + (Double(ende) - 0.7) * $0) }
            ablauf.stufen(l, "strokeEnd", [(0, zahl(0))])
            ablauf.verlauf(l, "strokeEnd", beginn, beginn + T(5), kurve: Kurve.weich) { zahl($0) }
        }
        // senkrechte Linien (oben → unten), dann waagerecht (links → rechts): oben, unten, gestrichelte Mitte
        for (n, x) in xs.enumerated() {
            let p = CGMutablePath()
            for r in g.linien where r.minX == x && r.width == 1 && r.height > 1 { p.move(to: CGPoint(x: x + 0.5, y: r.minY)); p.addLine(to: CGPoint(x: x + 0.5, y: r.maxY)) }
            linie(p, gestrichelt: false, beginn: T(17.2 + 1.2 * Double(n)), ende: Float(Raster.linie.alphaComponent))
        }
        for (n, (y, gestrichelt)) in ys.enumerated() {
            let p = CGMutablePath()
            if gestrichelt {
                for st in g.gestrichelt where st.y == y { for (x0, x1) in st.stuecke { p.move(to: CGPoint(x: x0, y: y + 0.5)); p.addLine(to: CGPoint(x: x1, y: y + 0.5)) } }
            } else {
                for r in g.linien where r.minY == y && r.height == 1 && r.width > 1 { p.move(to: CGPoint(x: r.minX, y: y + 0.5)); p.addLine(to: CGPoint(x: r.maxX, y: y + 0.5)) }
            }
            let beginn = n == 0 ? T(16) : (gestrichelt ? T(23.2) : T(22))
            linie(p, gestrichelt: gestrichelt, beginn: beginn, ende: Float(gestrichelt ? Raster.linieGestrichelt.alphaComponent : Raster.linie.alphaComponent))
        }
        // Fadenkreuze an allen Kreuzungen (blinken zweimal auf); die vier Ecken bleiben wie im Startbildschirm
        let messung = ebene(wurzel, bounds)
        var nr = 0
        for y in StartKarte.linienWaagerecht.map(\.0) { for x in StartKarte.linienSenkrecht {
            let ecke = StartKarte.kreuzPunkte.contains(NSPoint(x: x, y: y))
            let k = CAShapeLayer()
            k.frame = bounds
            let p = CGMutablePath()
            for r in Raster.kreuzStuecke(NSPoint(x: X(x), y: Y(y))) { p.addRect(r) }
            k.path = p; k.fillColor = NSColor.white.cgColor; k.strokeColor = nil
            (ecke ? boden : messung).addSublayer(k)
            let t = T(25.5 + 0.35 * Double(nr)), a = Raster.kreuz.alphaComponent
            var st: [(Double, Any)] = [(0, zahl(0)), (t, zahl(a)), (t + T(0.6), zahl(0)), (t + T(1.2), zahl(a))]
            // Ecken: der gemeinsame Grund übernimmt (eigene Kreuze weg, sonst lägen zwei übereinander)
            if ecke { st.append((ErststartAnsicht.uebergabe, zahl(0))) }
            ablauf.stufen(k, "opacity", st)
            nr += 1
        } }
        // Messstriche oben und links
        let lineal = bildEbene(messung, CGRect(x: X(80), y: Y(64) + 1, width: X(1121) - X(80), height: 4)) { s in
            NSColor.white.withAlphaComponent(0.35).setFill()
            var x: CGFloat = 0; while x < s.width { NSRect(x: x.rounded(), y: 0, width: 1, height: 4).fill(); x += 40 * self.f }
        }
        aufdecken(lineal, T(17.5), T(25), schritte: 26)
        ablauf.verlauf(lineal, "opacity", T(25), T(32)) { zahl(1 - 0.55 * $0) }
        let lineal2 = bildEbene(messung, CGRect(x: X(80) + 1, y: Y(64), width: 4, height: Y(687) - Y(64))) { s in
            NSColor.white.withAlphaComponent(0.35).setFill()
            var y: CGFloat = 0; while y < s.height { NSRect(x: 0, y: y.rounded(), width: 4, height: 1).fill(); y += 40 * self.f }
        }
        aufdecken(lineal2, T(18.5), T(25), schritte: 16, senkrecht: true)
        ablauf.verlauf(lineal2, "opacity", T(25), T(32)) { zahl(1 - 0.55 * $0) }
        ablauf.stufen(messung, "opacity", [(0, zahl(1)), (T(64), zahl(0.55)), (T(64.8), zahl(0.2)), (T(65.6), zahl(0))])

        // Inhalt, der am Ende auf eine Linie zusammenfällt
        let inhalt = ebene(wurzel, bounds)
        inhalt.anchorPoint = CGPoint(x: X(600) / max(1, W), y: Y(375) / max(1, H))
        inhalt.frame = bounds
        let gs = 10 * f
        let dim = NSColor.white.withAlphaComponent(0.55), punktFarbe = NSColor.white.withAlphaComponent(0.22)
        // Schreibmarke
        let marke = ebene(inhalt, R(96, 92, 6, 11), farbe: .white)
        ablauf.stufen(marke, "opacity", [(0, zahl(0)), (T(1.2), zahl(1)), (T(2.4), zahl(0)), (T(3.4), zahl(1)), (T(4.4), zahl(0))])
        // Selbsttest-Zeilen (echte Werte)
        var zeilen: [NSAttributedString] = [monoText([("Bypass v\(werte.version)", .white), ("  First launch", NSColor.white.withAlphaComponent(0.4))], groesse: gs)]
        for (k, v) in werte.zeilen {
            let n = max(3, 20 - k.count)
            zeilen.append(monoText([(k + " ", dim), (String(repeating: ".", count: n), punktFarbe), (" " + v, .white)], groesse: gs))
        }
        zeilen.append(monoText([("Calibrating grid ", dim), (String(repeating: ".", count: 4), punktFarbe), (" …", .white)], groesse: gs))
        for (i, a) in zeilen.enumerated() {
            let breite = ceil(a.size().width) + 2
            let l = bildEbene(inhalt, CGRect(x: X(96), y: Y(90 + 18 * CGFloat(i)), width: breite, height: ceil(14 * f))) { s in a.draw(at: NSPoint(x: 0, y: (s.height - a.size().height) / 2)) }
            let t = T(4.2 + 1.7 * Double(i) * (8.0 / Double(max(8, zeilen.count - 1))))
            aufdecken(l, t, t + T(1.6), schritte: 30)
        }
        let block = ebene(inhalt, R(96, 90 + 18 * CGFloat(zeilen.count) + 2, 6, 10), farbe: .white)
        ablauf.stufen(block, "opacity", [(0, zahl(0)), (T(19.5), zahl(1)), (T(21.5), zahl(0)), (T(23.5), zahl(1)), (T(25.5), zahl(0)), (T(27.5), zahl(1)), (T(29.5), zahl(0))])
        // Messwerte rechts
        let lesungen = ["H 064", "V 080", "V 360", "V 840", "V 1120", "H 686", "H 375 ·· dash"]
        for (i, t) in lesungen.enumerated() {
            let a = monoText([(t, NSColor.white.withAlphaComponent(0.5))], groesse: gs), b = monoText([("0.0 px ✓", .white)], groesse: gs)
            let l = bildEbene(inhalt, R(856, 90 + 18 * CGFloat(i), 248, 14)) { s in
                a.draw(at: NSPoint(x: 0, y: (s.height - a.size().height) / 2))
                b.draw(at: NSPoint(x: s.width - b.size().width, y: (s.height - b.size().height) / 2))
            }
            ablauf.stufen(l, "opacity", [(0, zahl(0)), (T(21 + 1.2 * Double(i)), zahl(1))])
        }
        let ok = monoText([("Grid locked", .black)], groesse: gs)
        let chip = bildEbene(inhalt, CGRect(x: X(856), y: Y(224), width: ceil(ok.size().width + 12 * f), height: ceil(18 * f))) { s in
            NSColor.white.setFill(); NSRect(origin: .zero, size: s).fill()
            ok.draw(at: NSPoint(x: 6 * self.f, y: (s.height - ok.size().height) / 2))
        }
        ablauf.stufen(chip, "opacity", [(0, zahl(0)), (T(29), zahl(1))])

        // das „b“: 20 Bildzeilen, jede versetzt, rasten in 6 Stufen ein; Abtastlinie läuft mit; dann eine Runde
        let versatz: [CGFloat] = [-40, 93, -146, 49, -102, 155, -58, 111, -164, 67, -120, 173, -76, 129, -182, 85, -138, 41, -94, 147]
        let zeilenN = 20
        for r in 0..<zeilenN {
            let l = ebene(inhalt, CGRect(x: X(440), y: Y(132) + (CGFloat(r) * 16 * f).rounded(), width: X(760) - X(440), height: (CGFloat(r + 1) * 16 * f).rounded() - (CGFloat(r) * 16 * f).rounded()))
            l.contents = blatt
            func rect(_ bild: Int) -> NSValue {
                NSValue(rect: CGRect(x: CGFloat(bild) / 24, y: CGFloat(r) / CGFloat(zeilenN), width: 1.0 / 24, height: 1 / CGFloat(zeilenN)))
            }
            l.contentsRect = rect(0).rectValue
            let t = T(42 + 0.45 * Double(r))
            ablauf.stufen(l, "opacity", [(0, zahl(0)), (t, zahl(1))])
            ablauf.stufen(l, "transform", [(0, schub(versatz[r] * f))])
            ablauf.verlauf(l, "transform", t, t + T(3), schritte: 6) { schub((versatz[r] * self.f * CGFloat(1 - $0)).rounded()) }
            var dreh: [(Double, Any)] = [(0, rect(0))]
            for i in 1...23 { dreh.append((T(54.5) + T(9) * Double(i) / 23, rect(i))) }
            dreh.append((T(63.6), rect(0)))
            ablauf.stufen(l, "contentsRect", dreh)
        }
        let abtast = ebene(inhalt, R(416, 132, 368, 2), farbe: .white)
        ablauf.stufen(abtast, "opacity", [(0, zahl(0)), (T(42), zahl(1)), (T(51.05), zahl(0))])
        ablauf.verlauf(abtast, "transform", T(42), T(51), schritte: 20) { schub(0, (320 * self.f * CGFloat($0)).rounded()) }
        let nummern = bildEbene(inhalt, R(372, 132, 30, 320)) { _ in
            for i in 0..<10 {
                let a = self.monoText([(String(format: "%02d", i * 2), NSColor.white.withAlphaComponent(0.35))], groesse: 9 * self.f)
                a.draw(at: NSPoint(x: 0, y: CGFloat(i) * 32 * self.f + (16 * self.f - a.size().height) / 2))
            }
        }
        ablauf.stufen(nummern, "opacity", [(0, zahl(0)), (T(42), zahl(1))])

        // Schriftzug: rastert sich in 8 Stufen herein, darunter die Zeile
        let wort = NSAttributedString(string: "Bypass", attributes: [.font: NSFont.systemFont(ofSize: 76 * f, weight: .light), .foregroundColor: Raster.text, .kern: -0.035 * 76 * f])
        let wortEbene = bildEbene(inhalt, R(360, 474, 480, 90)) { s in
            let g = wort.size(); wort.draw(at: NSPoint(x: (s.width - g.width) / 2, y: (s.height - g.height) / 2))
        }
        let wm = CALayer()
        wm.frame = wortEbene.bounds; wm.magnificationFilter = .nearest; wm.contentsGravity = .resize
        wortEbene.mask = wm
        var stufen: [(Double, Any)] = []
        for k in 0...8 {
            if let b = Dither.aufloesen(160, 30, stufe: k) { stufen.append((k == 0 ? 0 : T(54 + 0.786 * Double(k - 1)), b)) }
        }
        ablauf.stufen(wm, "contents", stufen)
        let zeile = monoText([("Console on Mac · v\(werte.version)", NSColor.white.withAlphaComponent(0.5))], groesse: gs)
        let zw = ceil(zeile.size().width) + 2
        let unter = bildEbene(inhalt, CGRect(x: (X(600) - zw / 2).rounded(), y: Y(574), width: zw, height: ceil(14 * f))) { s in zeile.draw(at: NSPoint(x: 0, y: (s.height - zeile.size().height) / 2)) }
        aufdecken(unter, T(60), T(63), schritte: 20)
        let skip = monoText([("Press any key to skip", NSColor.white.withAlphaComponent(0.3))], groesse: 9 * f)
        let sw = ceil(skip.size().width) + 2
        let hinweis = bildEbene(wurzel, CGRect(x: X(1104) - sw, y: Y(654), width: sw, height: ceil(14 * f))) { s in skip.draw(at: NSPoint(x: 0, y: (s.height - skip.size().height) / 2)) }
        ablauf.stufen(hinweis, "opacity", [(0, zahl(0)), (T(5), zahl(1)), (T(64), zahl(0))])

        // Zusammenfallen wie eine alte Röhre: auf 60 % Breite und eine Linie Höhe, dann die helle Linie
        ablauf.stufen(inhalt, "transform", [(0, NSValue(caTransform3D: CATransform3DIdentity))])
        ablauf.verlauf(inhalt, "transform", T(64), T(67.4), kurve: Kurve.rein) { NSValue(caTransform3D: CATransform3DMakeScale(1 - 0.4 * CGFloat($0), max(0.004, 1 - 0.996 * CGFloat($0)), 1)) }
        ablauf.stufen(inhalt, "opacity", [(0, zahl(1)), (T(67.41), zahl(0))])
        let strich = ebene(wurzel, R(240, 374, 720, 2), farbe: .white)
        ablauf.stufen(strich, "opacity", [(0, zahl(0)), (T(67.31), zahl(1))])
        ablauf.verlauf(strich, "transform", T(67.31), T(69), kurve: Kurve.weich) { skalaX(1 + 0.011 * CGFloat($0)) }
        ablauf.verlauf(strich, "opacity", T(69), T(69.6)) { zahl(1 - $0) }

        // Abtaststrahl (über allem, nur einmal)
        let sb = (160 * f).rounded()
        let strahl = ebene(wurzel, CGRect(x: 0, y: Y(64) + 1, width: sb, height: Y(686) - Y(64) - 1))
        strahl.contents = Dither.strahl(52, Int(((Y(686) - Y(64)) / (3 * f)).rounded()))
        let kante = ebene(strahl, CGRect(x: sb - 2, y: 0, width: 2, height: strahl.bounds.height), farbe: .white)
        _ = kante
        ablauf.stufen(strahl, "opacity", [(0, zahl(0)), (T(30), zahl(1)), (T(42.02), zahl(0))])
        ablauf.stufen(strahl, "transform", [(0, schub(-sb))])
        ablauf.verlauf(strahl, "transform", T(30), T(42), kurve: Kurve.strahl) { schub((-sb + (W + sb) * CGFloat($0)).rounded()) }

        // Boden geht, sobald der gemeinsame Grund darunter steht
        ablauf.stufen(boden, "opacity", [(0, zahl(1))])
        ablauf.verlauf(boden, "opacity", ErststartAnsicht.uebergabe, ErststartAnsicht.dauer, kurve: Kurve.weich) { zahl(1 - $0) }

        // Kapitel 01 geht aus der Linie auf (Maske auf dem Setup darüber)
        if let sl = setup?.layer {
            maske.backgroundColor = NSColor.black.cgColor
            maske.bounds = sl.bounds; maske.position = CGPoint(x: sl.bounds.midX, y: sl.bounds.midY)
            maske.actions = ["transform": NSNull(), "bounds": NSNull(), "position": NSNull()]
            sl.mask = maske
            let h = max(1, sl.bounds.height)
            ablauf.stufen(maske, "transform", [(0, skalaX(0.6, 2 / h))])
            // bis die Linie da ist, bleibt das Setup ganz verdeckt
            ablauf.stufen(maske, "opacity", [(0, zahl(0)), (T(68), zahl(1))])
            ablauf.verlauf(maske, "transform", T(68), T(73.5), kurve: Kurve.weich) { skalaX(0.6 + 0.4 * CGFloat($0), 2 / h + (1 - 2 / h) * CGFloat($0)) }
        }
    }

    /// „Bewegung reduzieren“: fertiges Bild (Linien, „b“, Schriftzug), dann Überblendung ins Setup
    private func baueRuhig() {
        let boden = ebene(wurzel, bounds, farbe: .black)
        let b = ebene(boden, R(440, 132, 320, 320))
        b.contents = blatt; b.contentsRect = PunktSprite.rechteck(0, von: 24)
        let wort = NSAttributedString(string: "Bypass", attributes: [.font: NSFont.systemFont(ofSize: 76 * f, weight: .light), .foregroundColor: Raster.text, .kern: -0.035 * 76 * f])
        _ = bildEbene(boden, R(360, 474, 480, 90)) { s in let g = wort.size(); wort.draw(at: NSPoint(x: (s.width - g.width) / 2, y: (s.height - g.height) / 2)) }
        let t0 = 1.0
        ablauf.stufen(boden, "opacity", [(0, zahl(1))])
        ablauf.verlauf(boden, "opacity", t0, ErststartAnsicht.ruhigDauer) { zahl(1 - $0) }
        if let sl = setup?.layer {
            ablauf.stufen(sl, "opacity", [(0, zahl(0))])
            ablauf.verlauf(sl, "opacity", t0, ErststartAnsicht.ruhigDauer) { zahl($0) }
        }
    }

    // MARK: Uhr (live)

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !laeuft, !beendet, !video else { return }
        laeuft = true
        startZeit = CACurrentMediaTime()
        baue()
        ablauf.spiele(ab: startZeit)
        let ueber = ruhig ? 1.0 : ErststartAnsicht.uebergabe, ende = ruhig ? ErststartAnsicht.ruhigDauer : ErststartAnsicht.dauer
        for (t, f) in [(ueber, { [weak self] in self?.uebergeben() }), (ende, { [weak self] in self?.beende() })] as [(Double, () -> Void)] {
            let u = Timer(timeInterval: t, repeats: false) { _ in MainActor.assumeIsolated { f() } }
            RunLoop.main.add(u, forMode: .common)
            uhren.append(u)
        }
    }
    override func layout() {
        super.layout()
        guard laeuft, !beendet, bounds.size != gebautFuer else { return }
        // Größe geändert (z. B. Vollbild beim Start): neu aufbauen, gleiche Uhr
        baue()
        ablauf.spiele(ab: startZeit)
        if grundDa { CATransaction.begin(); CATransaction.setDisableActions(true); setup?.layer?.mask = nil; CATransaction.commit() }
    }
    private func uebergeben() {
        guard !grundDa else { return }
        grundDa = true
        grundUebergabe?()
    }
    private func beende() {
        guard !beendet else { return }
        beendet = true
        uebergeben()
        uhren.forEach { $0.invalidate() }; uhren = []
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if setup?.layer?.mask === maske { setup?.layer?.mask = nil }
        setup?.layer?.removeAnimation(forKey: "ablauf:opacity")
        setup?.layer?.opacity = 1
        CATransaction.commit()
        fertig?()
    }

    /// Taste oder Klick: Bild einfrieren und schnell ausblenden, Setup kommt sofort
    func ueberspringen() {
        guard !beendet else { return }
        if video { beende(); return }
        let jetzt = wurzel.convertTime(CACurrentMediaTime(), from: nil)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        wurzel.speed = 0; wurzel.timeOffset = jetzt
        if let sl = setup?.layer {
            maske.removeAllAnimations()
            if sl.mask === maske { sl.mask = nil }
            sl.removeAnimation(forKey: "ablauf:opacity"); sl.opacity = 1
            let a = CABasicAnimation(keyPath: "opacity"); a.fromValue = 0; a.toValue = 1; a.duration = 0.25; a.timingFunction = Bewegung.kurve
            sl.add(a, forKey: "erststartWeg")
        }
        CATransaction.commit()
        uebergeben()
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.beende() }
        let a = CABasicAnimation(keyPath: "opacity"); a.fromValue = 1; a.toValue = 0; a.duration = 0.22; a.timingFunction = Bewegung.weg
        layer?.opacity = 0
        layer?.add(a, forKey: "erststartWeg")
        CATransaction.commit()
    }

    // MARK: Vorschau-Video

    /// Stand t Sekunden nach dem Beginn (ohne eigene Uhr)
    func zeige(t: Double) {
        if bounds.size != gebautFuer { baue() }
        ablauf.zeige(t)
        if t >= (ruhig ? 1.0 : ErststartAnsicht.uebergabe) { uebergeben() }
        if t >= (ruhig ? ErststartAnsicht.ruhigDauer : ErststartAnsicht.dauer) {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            if setup?.layer?.mask === maske { setup?.layer?.mask = nil }
            isHidden = true
            CATransaction.commit()
        }
    }
}

// MARK: - App: erster Start

extension App {
    /// allererster Start: Boot-Intro, darunter schon das Setup (Kapitel 01 geht aus der Linie auf)
    func zeigeErststart() {
        guard erststart == nil, setup == nil else { return }
        let s = neuesSetup()
        s.gesperrt = true
        buehne.addSubview(s)
        setup = s
        s.layoutSubtreeIfNeeded()
        let karte = startKarteGefunden()
        let e = ErststartAnsicht(frame: buehne.bounds, setup: s, werte: BootWerte.lesen(karte: karte.map { ($0.name, $0.gbit) }))
        e.autoresizingMask = [.width, .height]
        e.grundUebergabe = { [weak self, weak s] in s?.gesperrt = false; self?.overlay.grundAbgleichen(sofort: true) }
        e.fertig = { [weak self, weak e] in
            e?.removeFromSuperview()
            if self?.erststart === e { self?.erststart = nil }
            self?.overlay.grundAbgleichen()
        }
        // unter dem Setup, über dem gemeinsamen Grund (der kommt erst bei der Übergabe)
        buehne.addSubview(e, positioned: .below, relativeTo: s)
        erststart = e
        setupTaktStarten()
        protokoll("Erster Start: Boot-Intro, danach Setup")
    }
}

// MARK: - Vorschau-Video des ersten Starts

/// Bewegungs-Spuren (Bewegung.spuren) zur Zeit t auswerten – wie die Prüfbilder (vorschau.swift)
func spurWert(_ sp: Bewegung.Spur, _ t: Double) -> Any {
    let p = min(1, max(0, (t - sp.beginn) / max(1e-6, sp.dauer)))
    var cp = [Float](repeating: 0, count: 2), c = [Double](repeating: 0, count: 4)
    sp.kurve.getControlPoint(at: 1, values: &cp); c[0] = Double(cp[0]); c[1] = Double(cp[1])
    sp.kurve.getControlPoint(at: 2, values: &cp); c[2] = Double(cp[0]); c[3] = Double(cp[1])
    let e = AufbauKurve.bezier(c[0], c[1], c[2], c[3], p)
    let z = sp.zeiten
    if e <= z[0] { return sp.werte[0] }
    for i in 1..<z.count where e <= z[i] {
        let k = (e - z[i - 1]) / max(1e-6, z[i] - z[i - 1])
        let a = sp.werte[i - 1], b = sp.werte[i]
        if let x = a as? NSNumber, let y = b as? NSNumber { return NSNumber(value: x.doubleValue + (y.doubleValue - x.doubleValue) * k) }
        guard let x = a as? NSValue, let y = b as? NSValue else { return b }
        let typ = String(cString: x.objCType)
        func m(_ p: CGFloat, _ q: CGFloat) -> CGFloat { p + (q - p) * CGFloat(k) }
        if typ.contains("CATransform3D") {
            let p = x.caTransform3DValue, q = y.caTransform3DValue
            var r = q
            r.m11 = m(p.m11, q.m11); r.m22 = m(p.m22, q.m22); r.m33 = m(p.m33, q.m33); r.m41 = m(p.m41, q.m41); r.m42 = m(p.m42, q.m42); r.m43 = m(p.m43, q.m43)
            r.m12 = m(p.m12, q.m12); r.m21 = m(p.m21, q.m21)
            return NSValue(caTransform3D: r)
        }
        if typ.contains("Rect") {
            let p = x.rectValue, q = y.rectValue
            return NSValue(rect: NSRect(x: m(p.minX, q.minX), y: m(p.minY, q.minY), width: m(p.width, q.width), height: m(p.height, q.height)))
        }
        let p = x.pointValue, q = y.pointValue
        return NSValue(point: NSPoint(x: m(p.x, q.x), y: m(p.y, q.y)))
    }
    return sp.werte.last!
}

/// Bypass.app/Contents/MacOS/Bypass --erststart-video <Ordner>: Boot, Kapitel 01–05 (je mit Wechsel) und der Übergang
/// in den Startbildschirm, 60 Bilder/s in 1920 × 1200 (unsichtbares Fenster, Ebenen per render(in:))
func erststartVideoLaufen(ordner: String) {
    let groesse = NSRect(x: 0, y: 0, width: 1920, height: 1200)
    try? FileManager.default.createDirectory(atPath: ordner, withIntermediateDirectories: true)
    Bewegung.ruhigAus = true
    let fenster = NSWindow(contentRect: groesse, styleMask: [.borderless], backing: .buffered, defer: false)
    let buehne = NSView(frame: groesse)
    buehne.wantsLayer = true
    buehne.layer?.backgroundColor = NSColor.black.cgColor
    fenster.contentView = buehne
    // erste Ansicht der Bühne = Spielbild (der gemeinsame Grund legt sich direkt darüber, wie in der App)
    let spiel = NSView(frame: groesse); spiel.wantsLayer = true; spiel.layer?.backgroundColor = NSColor.black.cgColor
    buehne.addSubview(spiel)
    let o = Overlay(daten: VorschauDaten(), wirt: buehne)
    o.startGrund = { 1 }
    // Zustand wie bei einem echten ersten Start mit angesteckter Karte
    var z = SetupZustand()
    z.karte = "Capture card"; z.karteUnter = "Detected via USB"
    let s = SetupAnsicht(zustand: z, schritt: 0)
    s.frame = buehne.bounds; s.autoresizingMask = [.width, .height]; s.resizeSubviews(withOldSize: s.bounds.size)
    s.videoModus = true
    buehne.addSubview(s)
    let w = BootWerte.lesen(karte: ("Capture card", 10))
    let e = ErststartAnsicht(frame: buehne.bounds, setup: s, werte: w, ruhig: false, video: true)
    e.grundUebergabe = { o.grundAbgleichen(sofort: true) }
    buehne.addSubview(e, positioned: .below, relativeTo: s)
    func alleZeichnen(_ l: CALayer) { l.displayIfNeeded(); l.sublayers?.forEach(alleZeichnen) }
    var k = 0
    func bild() {
        buehne.layoutSubtreeIfNeeded(); buehne.displayIfNeeded(); CATransaction.flush()
        guard let wurzel = buehne.layer else { return }
        alleZeichnen(wurzel)
        guard let ctx = CGContext(data: nil, width: 1920, height: 1200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.interpolationQuality = .none
        ctx.setFillColor(NSColor.black.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 1920, height: 1200))
        wurzel.render(in: ctx)
        if let b = ctx.makeImage() {
            try? NSBitmapImageRep(cgImage: b).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: String(format: "%@/%04d.png", ordner, k)))
        }
        k += 1
    }
    var uhr = 0.0   // durchgehende Zeit (Sprites)
    let bootEnde = ErststartAnsicht.dauer
    // 1) Boot
    let nurEnde = ProcessInfo.processInfo.environment["ERSTSTART_NUR_ENDE"] != nil
    while uhr < bootEnde + 1.2 && !nurEnde {
        e.zeige(t: uhr)
        s.videoStand(uhr)
        bild(); uhr += 1.0 / 60
    }
    e.removeFromSuperview()
    // 2) Kapitel 02 … 05: Wechsel (Wischen), dann kurz stehen; im Netz-Kapitel findet die Suche eine PS5
    for n in 1..<SetupSchritte.anzahl where !nurEnde || n == SetupSchritte.anzahl - 1 {
        s.gehe(zu: n)
        if let (a, ende) = s.laufenderWechsel {
            let d = a.dauer
            var t = 0.0
            while t < d + 1.0 / 120 { a.zeige(t); s.videoStand(uhr); bild(); t += 1.0 / 60; uhr += 1.0 / 60 }
            ende()
        }
        let halten = n == SetupSchritte.anzahl - 1 ? 1.2 : 1.5
        var t = 0.0
        while t < halten {
            if n == 2 && t > 0.6 && t < 0.62 { var z2 = s.zustand; z2.netz = .gefunden(["PS5 “Living Room”"]); s.zustand = z2 }
            if n == 1 && t > 0.7 && t < 0.72 { var z2 = s.zustand; z2.kamera = .ja; z2.mikro = .ja; s.zustand = z2 }
            s.videoStand(uhr); bild(); t += 1.0 / 60; uhr += 1.0 / 60
        }
    }
    // 3) „Start playing“: Kapitel wischt hinaus, der Startbildschirm geht auf (Spuren der Bewegung, Bild für Bild)
    var sz = StartZustand()
    sz.quellen = [QuellenStatus(punkt: .bereit, zeile: "Capture card ready", unter: "4K · 60 Hz · HDR · 9 ms"),
                  QuellenStatus(punkt: .bereit, zeile: "PS5 paired", unter: "Wakes up on start · “Living Room”"),
                  QuellenStatus(punkt: .aus, zeile: "Not signed in", unter: "Takes a minute")]
    let start = StartKarte(letzte: "karte", bildLaeuft: false, zustand: sz, kartenGbit: 10)
    start.frame = buehne.bounds; start.autoresizingMask = [.width, .height]; start.resizeSubviews(withOldSize: start.bounds.size)
    start.halt()
    s.weg { }
    let (aus, ausEnde) = s.laufenderWechsel ?? (Ablauf(), {})
    start.alphaValue = 0
    buehne.addSubview(start)
    start.layoutSubtreeIfNeeded()
    o.grundAbgleichen(sofort: true)
    buehne.layoutSubtreeIfNeeded(); buehne.displayIfNeeded(); CATransaction.flush()
    Bewegung.spuren = []; Bewegung.abschluesse = []
    Bewegung.oeffne(start)
    let spuren = Bewegung.spuren ?? []
    let abschluesse = Bewegung.abschluesse ?? []
    Bewegung.spuren = nil; Bewegung.abschluesse = nil
    let verzug = SetupAnsicht.startNachWeg
    let oeffnenDauer = spuren.map { $0.beginn + $0.dauer }.max() ?? 0.3
    var t = 0.0
    func ohneAnimation(_ l: CALayer) { l.removeAllAnimations(); l.sublayers?.forEach(ohneAnimation) }
    if let l = start.layer { ohneAnimation(l) }
    for sp in spuren { sp.ebene.setValue(spurWert(sp, 0), forKeyPath: sp.pfad) }
    while t < max(aus.dauer, verzug + oeffnenDauer) + 1.4 {
        aus.zeige(t)
        start.zeigeAufbauVorschau(9, bild: Int(uhr / 6 * 24))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for sp in spuren { sp.ebene.setValue(spurWert(sp, max(0, t - verzug)), forKeyPath: sp.pfad) }
        CATransaction.commit()
        bild(); t += 1.0 / 60; uhr += 1.0 / 60
    }
    ausEnde()
    abschluesse.forEach { $0() }
    _ = fenster
    print("Erststart-Video: \(k) Bilder")
}

/// Vorschau-Bilder (--vorschau): einige Stände des Boot-Intros, mit dem Setup darüber (wie beim ersten Start)
func erststartStandbilder(ordner: String, nummer n: inout Int) {
    let groesse = NSRect(x: 0, y: 0, width: 1200, height: 750)
    let vorher = GlasKarte.vorschau
    GlasKarte.vorschau = nil   // echte Ebenen (kein Vorschau-Zeichnen), wie im Video
    defer { GlasKarte.vorschau = vorher }
    Bewegung.ruhigAus = true
    let fenster = NSWindow(contentRect: groesse, styleMask: [.borderless], backing: .buffered, defer: false)
    let buehne = NSView(frame: groesse)
    buehne.wantsLayer = true
    buehne.layer?.backgroundColor = NSColor.black.cgColor
    fenster.contentView = buehne
    let spiel = NSView(frame: groesse); spiel.wantsLayer = true; spiel.layer?.backgroundColor = NSColor.black.cgColor
    buehne.addSubview(spiel)
    let o = Overlay(daten: VorschauDaten(), wirt: buehne)
    o.startGrund = { 1 }
    var z = SetupZustand()
    z.karte = vorschauKartenname("Capture card"); z.karteUnter = "Detected via USB"
    let s = SetupAnsicht(zustand: z, schritt: 0)
    s.frame = buehne.bounds; s.resizeSubviews(withOldSize: s.bounds.size)
    s.videoModus = true
    buehne.addSubview(s)
    let e = ErststartAnsicht(frame: buehne.bounds, setup: s, werte: BootWerte.lesen(karte: (vorschauKartenname("Capture card"), 10)), ruhig: false, video: true)
    e.grundUebergabe = { o.grundAbgleichen(sofort: true) }
    buehne.addSubview(e, positioned: .below, relativeTo: s)
    func alleZeichnen(_ l: CALayer) { l.displayIfNeeded(); l.sublayers?.forEach(alleZeichnen) }
    for (name, t) in [("boot-1-selbsttest", 1.45), ("boot-2-raster", 3.5), ("boot-3-strahl", 4.4), ("boot-4-b-setzt-sich", 5.85),
                      ("boot-5-schriftzug", 7.4), ("boot-6-zusammenfallen", 8.0), ("boot-7-linie", 8.4), ("boot-8-kapitel-01", 9.6)] {
        e.zeige(t: t)
        s.videoStand(t)
        buehne.layoutSubtreeIfNeeded(); buehne.displayIfNeeded(); CATransaction.flush()
        guard let wurzel = buehne.layer else { continue }
        alleZeichnen(wurzel)
        guard let ctx = CGContext(data: nil, width: 2400, height: 1500, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
        ctx.scaleBy(x: 2, y: 2)
        ctx.interpolationQuality = .none
        ctx.setFillColor(NSColor.black.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 750))
        wurzel.render(in: ctx)
        n += 1
        if let b = ctx.makeImage() {
            try? NSBitmapImageRep(cgImage: b).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: String(format: "%@/%02d-%@.png", ordner, n, name)))
        }
    }
    _ = fenster
}
