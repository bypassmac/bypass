// intro.swift – Intro beim Start im Raster-Look (neu 27.11.): Schwarz → ein Fadenkreuz in der Mitte → die Haarlinien des
// Startbildschirms ziehen sich von der Mitte nach außen → gerasterte Punkte lösen sich von den Linien und fliegen auf geraden
// Bahnen ins „b“, wo sie im Raster einrasten (Reihenfolge nach Bayer-Schwelle: das „b“ „rastert“ sich hell) → das „b“ dreht
// eine schnelle Runde, läuft dabei auf das Tempo des Startbildschirms aus und gleitet genau an seinen Platz im Startbildschirm.
// Dort übernimmt das „b“ des Startbildschirms ohne Sprung (gleiches Bild, gleiche Uhr), und das Panel baut sich um es herum auf
// (StartKarte.aufbauStarten). Gut 2 s bis zur Übergabe, danach 1 s Aufbau. Klick oder Taste überspringt; „Bewegung reduzieren“:
// nur eine kurze Überblendung vom „b“ auf Schwarz zum fertigen Startbildschirm. Kein Leuchten, kein Grün.
import AppKit
import QuartzCore

final class IntroAnsicht: NSView {
    var fertig: (() -> Void)?

    // Ablauf (Sekunden)
    static let kreuzVon = 0.05
    static let linienVon = 0.16
    static let flugVon = 0.42, flugStreuung = 0.56, flugDauer = 0.30
    static let drehVon = 1.32, drehDauer = 0.76
    /// ab hier zeigt der Startbildschirm das „b“
    static var uebergabe: Double { drehVon + drehDauer }
    /// Länge bis der Startbildschirm fertig aufgebaut ist
    static var dauer: Double { uebergabe + StartKarte.aufbauDauer }
    private static let bilder = 24
    /// Bild des „b“, mit dem das Intro endet und der Startbildschirm weiterdreht (vorne)
    static let endBild = 0
    /// Tempo des „b“ auf dem Startbildschirm (24 Bilder in 6 s)
    private static let ruheTempo = 24.0 / 6

    private weak var start: StartKarte?
    private let ruhig: Bool
    /// Vorschau-Video: keine eigene Uhr, Bild für Bild von außen (zeige(t:))
    private let video: Bool

    private let wurzel = CALayer()             // y nach unten wie der Startbildschirm
    private var senkrecht: [CAShapeLayer] = []
    private var waagerecht: [CAShapeLayer] = []
    private let kreuzeH = CAShapeLayer(), kreuzeV = CAShapeLayer()
    /// 30.11.: jeder Bildpunkt einmal, wie Raster.gitter – die Linien setzen an Kreuzungen und unter den Armen der Fadenkreuze
    /// aus. Solange die kreuzende Linie bzw. das Kreuz noch nicht da ist, füllt ein kleines Stück die Lücke (sonst sähe man sie).
    private struct Lueckenfueller { let ebene = CALayer(); var linie: Int; var senkrecht: Bool; var lage: CGFloat; var kreuzt: Int?; var kreuztLage: CGFloat; var arm: Bool }
    private var fueller: [Lueckenfueller] = []
    /// je Linie: Stücke entlang der Linie (für den Anteil am Pfad, den strokeStart/strokeEnd meinen)
    private var stueckeS: [[(CGFloat, CGFloat)]] = [], stueckeW: [[(CGFloat, CGFloat)]] = []
    private let mitte = CAShapeLayer()
    private let flug = CALayer()               // fliegende Punkte (Bitmap, je Bild neu)
    private let logo = CALayer()               // das „b“: erst die eingerasteten Punkte, dann der Sprite-Streifen
    private let blatt = Raster.bild("bypass-logo-sheet")

    /// ein Punkt des „b“ (Bild 0): Ziel im Sprite (u, v), Start auf einer Linie (logisch), sichtbar ab (s), Abflug (s)
    private struct Teilchen { var u: Int32; var v: Int32; var sx: Float; var sy: Float; var da: Float; var ab: Float }
    private var teilchen: [Teilchen] = []

    private var link: CADisplayLink?
    private var startZeit: CFTimeInterval = 0
    private var abbruchUm: CFTimeInterval?
    private var abbruchDeckkraft: CGFloat = 1
    private var beendet = false
    private var pfadGroesse = NSSize.zero

    init(frame: NSRect, start: StartKarte?, ruhig: Bool? = nil, video: Bool = false) {
        self.start = start
        self.ruhig = ruhig ?? (NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Stil.ruhig)
        self.video = video
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        baue()
        setAccessibilityElement(true); setAccessibilityRole(.image); setAccessibilityLabel("Bypass")
        zeige(t: 0)
    }
    convenience override init(frame: NSRect) { self.init(frame: frame, start: nil) }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Aufbau

    private func baue() {
        guard let w = layer else { return }
        wurzel.isGeometryFlipped = true
        wurzel.actions = ["bounds": NSNull(), "position": NSNull()]
        w.addSublayer(wurzel)
        let stumm: [String: CAAction] = ["strokeStart": NSNull(), "strokeEnd": NSNull(), "path": NSNull(), "opacity": NSNull(),
                                          "contents": NSNull(), "contentsRect": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "hidden": NSNull()]
        for _ in StartKarte.linienSenkrecht { let l = CAShapeLayer(); senkrecht.append(l) }
        for (_, gestrichelt) in StartKarte.linienWaagerecht {
            let l = CAShapeLayer()
            if gestrichelt { l.lineDashPattern = [4, 4]; l.lineDashPhase = 0 }
            waagerecht.append(l)
        }
        for (l, gestrichelt) in senkrecht.map({ ($0, false) }) + zip(waagerecht, StartKarte.linienWaagerecht.map(\.1)).map({ ($0, $1) }) {
            l.strokeColor = (gestrichelt ? Raster.linieGestrichelt : Raster.linie).cgColor
            l.fillColor = nil; l.lineWidth = 1; l.lineCap = .butt
            l.actions = stumm
            wurzel.addSublayer(l)
        }
        for l in [kreuzeH, kreuzeV, mitte] {
            l.fillColor = Raster.kreuz.cgColor; l.strokeColor = nil; l.actions = stumm
            wurzel.addSublayer(l)
        }
        mitte.fillColor = NSColor.white.withAlphaComponent(0.7).cgColor
        flug.magnificationFilter = .nearest; flug.minificationFilter = .nearest
        flug.contentsGravity = .resize
        flug.actions = stumm
        wurzel.addSublayer(flug)
        logo.magnificationFilter = .nearest; logo.minificationFilter = .nearest
        logo.contentsGravity = .resize
        logo.actions = stumm
        wurzel.addSublayer(logo)
        teilchenBauen()
    }

    /// Punkte des „b“ (Bild 0) mit Bayer-Rang und Start auf einer der Haarlinien
    private func teilchenBauen() {
        guard let blatt, let roh = IntroAnsicht.rgba(blatt, bild: IntroAnsicht.endBild, von: IntroAnsicht.bilder) else { return }
        let bayer: [Int] = [0, 32, 8, 40, 2, 34, 10, 42, 48, 16, 56, 24, 50, 18, 58, 26, 12, 44, 4, 36, 14, 46, 6, 38, 60, 28, 52, 20, 62, 30, 54, 22,
                            3, 35, 11, 43, 1, 33, 9, 41, 51, 19, 59, 27, 49, 17, 57, 25, 15, 47, 7, 39, 13, 45, 5, 37, 63, 31, 55, 23, 61, 29, 53, 21]
        var zufall: UInt64 = 0x9E3779B97F4A7C15
        func z() -> Float { zufall ^= zufall << 13; zufall ^= zufall >> 7; zufall ^= zufall << 17; return Float(zufall % 100_000) / 100_000 }
        let K = IntroAnsicht.self
        for v in 0..<320 { for u in 0..<320 where roh[(v * 320 + u) * 4 + 3] > 127 {
            // Rang: Bayer-Schwelle der 2-px-Zelle (das Raster des „b“ ist 2 px), etwas Streuung
            let rang = (Float(bayer[((v >> 1) & 7) * 8 + ((u >> 1) & 7)]) + z()) / 64 * 0.82 + z() * 0.18
            let ab = Float(K.flugVon) + rang * Float(K.flugStreuung)
            // Start: liegt erst als Punkt auf einer Linie – in dem Teil, den die Linie beim Erscheinen schon gezogen hat –,
            // dann Abflug; nicht direkt am „b“
            var sx: Float = 600, sy: Float = 375
            let da = max(ab - 0.34, Float(K.linienVon) + 0.12)
            for _ in 0..<8 {
                let n = Int(z() * 7) % 7
                let s = (z() * 2 - 1)
                if n < 4 {
                    let a = Float(K.linie(Double(da), senkrecht: n))
                    sx = Float(StartKarte.linienSenkrecht[n]); sy = 375 + s * a * 375
                } else {
                    let a = Float(K.linie(Double(da), waagerecht: n - 4))
                    sy = Float(StartKarte.linienWaagerecht[n - 4].0); sx = 600 + s * a * 640
                }
                if abs(sx - 600) > 150 || abs(sy - 375) > 170 { break }
            }
            teilchen.append(Teilchen(u: Int32(u), v: Int32(v), sx: sx, sy: sy, da: da, ab: ab))
        } }
    }

    /// RGBA-Pixel (oben zuerst) eines Bilds aus dem Sprite-Streifen
    private static func rgba(_ b: CGImage, bild: Int, von n: Int) -> [UInt8]? {
        let w = b.width / n, h = b.height
        guard let teil = b.cropping(to: CGRect(x: bild * w, y: 0, width: w, height: h)) else { return nil }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = px.withUnsafeMutableBytes { p in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(teil, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? px : nil
    }

    // MARK: Zeitverlauf der Teile

    /// gezogener Anteil (0…1, von der Mitte aus) der senkrechten Linie n: innen zuerst, außen etwas später
    static func linie(_ t: Double, senkrecht n: Int) -> Double {
        let b = linienVon + (n == 1 || n == 2 ? 0 : 0.12)
        return AufbauKurve.bezier(0.55, 0, 0.12, 1, AufbauKurve.abschnitt(t, b, b + 0.62))
    }
    /// waagerecht: die gestrichelte Mitte zuerst, dann oben und unten
    static func linie(_ t: Double, waagerecht n: Int) -> Double {
        let b = linienVon + (n == 1 ? 0.04 : 0.10)
        return AufbauKurve.bezier(0.55, 0, 0.12, 1, AufbauKurve.abschnitt(t, b, b + 0.66))
    }
    /// Drehung: eine Runde, die genau mit dem Tempo des Startbildschirms ausläuft (Bild-Position, fortlaufend)
    static func drehStand(_ t: Double) -> Double {
        let u = AufbauKurve.klemme((t - drehVon) / drehDauer)
        let ruhe = ruheTempo * drehDauer
        let rest = Double(bilder) - ruhe
        let k = 1 - u
        return Double(endBild) + ruhe * u + rest * (1 - k * k * k) + max(0, t - uebergabe) * ruheTempo
    }

    // MARK: Lage

    /// logisch (1200 × 750) → Ansicht (y nach unten), wie RasterGrund
    private var skala: CGFloat { max(0.5, min(bounds.width / 1200, bounds.height / 750)) }
    private var versatz: CGPoint {
        let f = skala
        return CGPoint(x: ((bounds.width - 1200 * f) / 2).rounded(), y: ((bounds.height - 750 * f) / 2).rounded())
    }
    /// Zielrahmen des „b“ (y nach unten): genau der des Startbildschirms
    private var ziel: CGRect {
        if let s = start, s.superview != nil {
            let r = s.logoRahmen(in: self)
            return CGRect(x: r.minX, y: isFlipped ? r.minY : bounds.height - r.maxY, width: r.width, height: r.height)
        }
        let f = skala, o = versatz
        return CGRect(x: (o.x + 361 * f).rounded() + (79 * f).rounded(), y: (o.y + 65 * f).rounded() + (-35 * f).rounded(),
                      width: (320 * f).rounded(), height: (320 * f).rounded())
    }
    /// Größe eines Sprite-Pixels beim Zusammensetzen (etwas größer als am Ziel, auf ganze Gerätepixel gerundet)
    private func einheit(_ z: CGRect) -> CGFloat {
        let s = window?.backingScaleFactor ?? (video ? 1 : 2)
        return max(1 / s, ((z.width / 320) * 1.3 * s).rounded() / s)
    }
    /// Rahmen beim Zusammensetzen: mittig, auf dem Raster der Einheit
    private func mitteRahmen(_ e: CGFloat) -> CGRect {
        let g = 320 * e
        return CGRect(x: ((bounds.width - g) / 2 / e).rounded() * e, y: ((bounds.height - g) / 2 / e).rounded() * e, width: g, height: g)
    }

    private func pfadeAnpassen() {
        guard bounds.size != pfadGroesse else { return }
        pfadGroesse = bounds.size
        let f = skala, o = versatz, w = bounds.width, h = bounds.height
        // Linien in Stücken wie Raster.gitter (Lücken an Kreuzungen und unter den Armen der Fadenkreuze)
        let xs = StartKarte.linienSenkrecht.map { (o.x + $0 * f).rounded() }
        let ys = StartKarte.linienWaagerecht.map { (o.y + $0.0 * f).rounded() }
        let kp = StartKarte.kreuzPunkte.map { CGPoint(x: (o.x + $0.x * f).rounded(), y: (o.y + $0.y * f).rounded()) }
        let arm = Raster.kreuzArm
        for e in fueller { e.ebene.removeFromSuperlayer() }
        fueller = []; stueckeS = []; stueckeW = []
        let stumm: [String: CAAction] = ["opacity": NSNull(), "hidden": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
        func neuerFueller(_ r: CGRect, _ farbe: NSColor, _ z: Lueckenfueller) {
            z.ebene.actions = stumm; z.ebene.frame = r; z.ebene.backgroundColor = farbe.cgColor; z.ebene.isHidden = true
            wurzel.insertSublayer(z.ebene, below: kreuzeH)
            fueller.append(z)
        }
        for (n, (l, x)) in zip(senkrecht, xs).enumerated() {
            let arme = kp.filter { $0.x == x }.map { ($0.y - arm, $0.y + arm + 1) }
            let st = Raster.abschnitte(0, h, ohne: ys.map { ($0, $0 + 1) } + arme)
            let p = CGMutablePath()
            for (y0, y1) in st { p.move(to: CGPoint(x: x + 0.5, y: y0)); p.addLine(to: CGPoint(x: x + 0.5, y: y1)) }
            l.frame = bounds; l.path = p; stueckeS.append(st)
            // Kreuzungen (nicht unter einem Arm): bis die waagerechte Linie dort ist
            for (m, y) in ys.enumerated() where !arme.contains(where: { y >= $0.0 && y < $0.1 }) {
                neuerFueller(CGRect(x: x, y: y, width: 1, height: 1), Raster.linie, Lueckenfueller(linie: n, senkrecht: true, lage: y, kreuzt: m, kreuztLage: x, arm: false))
            }
            // unter den Armen (ohne die Zeilen der waagerechten Linien – die füllt deren eigenes Stück): bis das Kreuz da ist
            for (a0, a1) in arme {
                for (y0, y1) in Raster.abschnitte(a0, a1, ohne: ys.map { ($0, $0 + 1) }) {
                    neuerFueller(CGRect(x: x, y: y0, width: 1, height: y1 - y0), Raster.linie, Lueckenfueller(linie: n, senkrecht: true, lage: y0, kreuzt: nil, kreuztLage: 0, arm: true))
                }
            }
        }
        for (n, ((l, y), g)) in zip(zip(waagerecht, ys), StartKarte.linienWaagerecht.map(\.1)).enumerated() {
            let arme = kp.filter { $0.y == y }.map { ($0.x - arm, $0.x + arm + 1) }
            let st = Raster.abschnitte(0, w, ohne: arme)
            let p = CGMutablePath()
            for (x0, x1) in st { p.move(to: CGPoint(x: x0, y: y + 0.5)); p.addLine(to: CGPoint(x: x1, y: y + 0.5)) }
            l.frame = bounds; l.path = p; stueckeW.append(st)
            for (a0, a1) in arme {
                neuerFueller(CGRect(x: a0, y: y, width: a1 - a0, height: 1), g ? Raster.linieGestrichelt : Raster.linie, Lueckenfueller(linie: n, senkrecht: false, lage: a0, kreuzt: nil, kreuztLage: 0, arm: true))
            }
        }
        // Fadenkreuze wie Raster.fadenkreuz: waagerechter Balken ganz, senkrechter ohne die Mitte (jeder Bildpunkt einmal)
        let ph = CGMutablePath(), pv = CGMutablePath()
        for k in StartKarte.kreuzPunkte {
            let m = CGPoint(x: (o.x + k.x * f).rounded(), y: (o.y + k.y * f).rounded())
            let st = Raster.kreuzStuecke(m)
            ph.addRect(st[0]); pv.addRect(st[1]); pv.addRect(st[2])
        }
        for (l, p) in [(kreuzeH, ph), (kreuzeV, pv)] { l.frame = bounds; l.path = p }
        mitte.frame = bounds
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        wurzel.frame = bounds
        CATransaction.commit()
        if !beendet && !video { zeige(t: jetzt) }
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let s = window?.backingScaleFactor ?? 2
        for l in senkrecht + waagerecht + [kreuzeH, kreuzeV, mitte] { l.contentsScale = s }
    }
    private var jetzt: Double { startZeit > 0 ? CACurrentMediaTime() - startZeit : 0 }

    // MARK: Bild zum Zeitpunkt t

    /// alle Ebenen auf den Stand t Sekunden nach dem Beginn
    func zeige(t: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        wurzel.frame = bounds
        pfadeAnpassen()
        let K = IntroAnsicht.self
        let z = ziel

        if ruhig {
            // Bewegung reduzieren: fertige Linien und das „b“ an seinem Platz; die Ansicht blendet nur aus
            for l in senkrecht + waagerecht { l.strokeStart = 0; l.strokeEnd = 1 }
            kreuzeH.opacity = 1; kreuzeV.opacity = 1; mitte.opacity = 0; flug.isHidden = true
            for e in fueller { e.ebene.isHidden = true }
            logo.contents = blatt; logo.contentsRect = PunktSprite.rechteck(K.endBild, von: K.bilder); logo.frame = z
            return
        }

        // Linien von der Mitte nach außen
        for (n, l) in senkrecht.enumerated() { let a = CGFloat(K.linie(t, senkrecht: n)); l.strokeStart = 0.5 - a / 2; l.strokeEnd = 0.5 + a / 2; l.isHidden = a <= 0 }
        for (n, l) in waagerecht.enumerated() { let a = CGFloat(K.linie(t, waagerecht: n)); l.strokeStart = 0.5 - a / 2; l.strokeEnd = 0.5 + a / 2; l.isHidden = a <= 0 }
        // Ecken-Fadenkreuze, sobald die äußeren Linien dort sind
        let ecke = Float(AufbauKurve.weich(AufbauKurve.abschnitt(t, 0.66, 0.84)))
        kreuzeH.opacity = ecke; kreuzeV.opacity = ecke
        // Lückenfüller: sichtbar, wo die eigene Linie schon ist, aber die kreuzende Linie bzw. das Kreuz noch nicht
        func anteil(_ st: [(CGFloat, CGFloat)], _ pos: CGFloat) -> CGFloat {
            let ganz = st.reduce(0) { $0 + $1.1 - $1.0 }
            guard ganz > 0 else { return 0 }
            return st.reduce(0) { $0 + max(0, min($1.1, pos) - $1.0) } / ganz
        }
        func da(_ senk: Bool, _ n: Int, _ pos: CGFloat) -> Bool {
            let a = CGFloat(senk ? K.linie(t, senkrecht: n) : K.linie(t, waagerecht: n))
            guard a > 0 else { return false }
            let s = anteil(senk ? stueckeS[n] : stueckeW[n], pos)
            return s >= 0.5 - a / 2 - 1e-4 && s <= 0.5 + a / 2 + 1e-4
        }
        for e in fueller {
            var sichtbar = e.linie < (e.senkrecht ? stueckeS.count : stueckeW.count) && da(e.senkrecht, e.linie, e.lage)
            if sichtbar, let m = e.kreuzt, m < stueckeW.count, da(false, m, e.kreuztLage) { sichtbar = false }
            e.ebene.isHidden = !sichtbar || (e.arm && ecke >= 1)
            e.ebene.opacity = e.arm ? 1 - ecke : 1
        }

        // Fadenkreuz in der Mitte: wächst aus einem Pixel, geht, wenn sich das „b“ füllt
        let mx = (bounds.width / 2).rounded(), my = (bounds.height / 2).rounded()
        let arm = (5 * AufbauKurve.weich(AufbauKurve.abschnitt(t, K.kreuzVon, K.kreuzVon + 0.28))).rounded()
        let pm = CGMutablePath()
        pm.addRect(CGRect(x: mx - arm, y: my, width: 2 * arm + 1, height: 1)); pm.addRect(CGRect(x: mx, y: my - arm, width: 1, height: arm))
        pm.addRect(CGRect(x: mx, y: my + 1, width: 1, height: arm))
        mitte.path = pm
        mitte.opacity = Float((t >= K.kreuzVon ? 1 : 0) * (1 - AufbauKurve.weich(AufbauKurve.abschnitt(t, 0.7, 1.05))))

        // das „b“: Rahmen (mitte → Ziel) und Inhalt
        let e = einheit(z)
        let r0 = mitteRahmen(e)
        let g = AufbauKurve.gleiten(AufbauKurve.abschnitt(t, K.drehVon, K.uebergabe))
        logo.frame = t >= K.uebergabe ? z : CGRect(x: r0.minX + (z.minX - r0.minX) * g, y: r0.minY + (z.minY - r0.minY) * g,
                                                   width: r0.width + (z.width - r0.width) * g, height: r0.height + (z.height - r0.height) * g)
        let zuletztAn = K.flugVon + K.flugStreuung + K.flugDauer
        if t < zuletztAn + 0.001 {
            zeichneFlug(t, e: e, r0: r0)
        } else {
            flug.isHidden = true
            logo.contents = blatt
            let nr = Int(floor(K.drehStand(t) + 1e-6)) % K.bilder
            logo.contentsRect = PunktSprite.rechteck(nr, von: K.bilder)
        }
    }

    /// fliegende Punkte (mit kurzer Spur) und die schon eingerasteten Punkte des „b“
    private func zeichneFlug(_ t: Double, e: CGFloat, r0: CGRect) {
        let K = IntroAnsicht.self
        let bw = Int((bounds.width / e).rounded(.up)) + 1, bh = Int((bounds.height / e).rounded(.up)) + 1
        guard bw > 0, bh > 0, bw * bh < 8_000_000 else { return }
        var punkte = [UInt8](repeating: 0, count: bw * bh * 4)
        var bpx = [UInt8](repeating: 0, count: 320 * 320 * 4)
        let f = skala, o = versatz
        let ox = r0.minX / e, oy = r0.minY / e
        let tf = Float(t), dauer = Float(K.flugDauer)
        func setze(_ x: Float, _ y: Float, _ a: UInt8) {
            let ix = Int(x), iy = Int(y)
            guard ix >= 0, iy >= 0, ix < bw, iy < bh else { return }
            let i = (iy * bw + ix) * 4
            if punkte[i + 3] < a { punkte[i] = a; punkte[i + 1] = a; punkte[i + 2] = a; punkte[i + 3] = a }
        }
        func lage(_ s: Teilchen, _ u: Float) -> (Float, Float) {
            // beschleunigt und rastet mit Schwung ein
            let q = max(0, min(1, u)), k = q * q * (0.35 + 0.65 * q)
            let sx = (Float(o.x) + s.sx * Float(f)) / Float(e), sy = (Float(o.y) + s.sy * Float(f)) / Float(e)
            let zx = Float(ox) + Float(s.u), zy = Float(oy) + Float(s.v)
            return (sx + (zx - sx) * k, sy + (zy - sy) * k)
        }
        for s in teilchen {
            let u = (tf - s.ab) / dauer
            if u >= 1 {
                let i = (Int(s.v) * 320 + Int(s.u)) * 4
                bpx[i] = 255; bpx[i + 1] = 255; bpx[i + 2] = 255; bpx[i + 3] = 255
                continue
            }
            // vor dem Abflug: liegt als Punkt auf der Linie (blendet ein)
            if u < 0 {
                if tf >= s.da { let (x, y) = lage(s, 0); setze(x, y, UInt8(120 * min(1, (tf - s.da) / 0.12))) }
                continue
            }
            // im Flug mit kurzer, schwacher Spur
            for (d, a) in [(Float(0.12), Float(45)), (Float(0), Float(170))] {
                let (x, y) = lage(s, u - d); setze(x, y, UInt8(a))
            }
        }
        flug.isHidden = false
        flug.frame = CGRect(x: 0, y: 0, width: CGFloat(bw) * e, height: CGFloat(bh) * e)
        flug.contents = IntroAnsicht.bild(punkte, bw, bh)
        logo.contents = IntroAnsicht.bild(bpx, 320, 320)
        logo.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    private static func bild(_ px: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        guard let d = CFDataCreate(nil, px, px.count), let q = CGDataProvider(data: d) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: q,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: Uhr

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, link == nil, !beendet, !video else { return }
        startZeit = CACurrentMediaTime()
        if ruhig { start?.zeigeAufbau(nil) }
        let l = displayLink(target: self, selector: #selector(schritt))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func schritt() {
        let t = CACurrentMediaTime() - startZeit
        if let a = abbruchUm {
            // übersprungen: schnell ausblenden (Startbildschirm darunter ist schon fertig)
            alphaValue = abbruchDeckkraft * CGFloat(1 - AufbauKurve.klemme((CACurrentMediaTime() - a) / 0.2))
            if alphaValue <= 0 { beende() }
            return
        }
        if ruhig {
            // Bewegung reduzieren: kurz stehen, dann weich ausblenden
            zeige(t: t)
            alphaValue = CGFloat(1 - AufbauKurve.weich(AufbauKurve.abschnitt(t, 0.35, 0.75)))
            if alphaValue <= 0 { beende() }
            return
        }
        if t >= IntroAnsicht.uebergabe {
            // Übergabe: das „b“ des Startbildschirms dreht mit demselben Bild und derselben Uhr weiter
            let v = t - IntroAnsicht.uebergabe
            let bild = Int(floor(IntroAnsicht.drehStand(IntroAnsicht.uebergabe) + 1e-6)) % IntroAnsicht.bilder
            CATransaction.begin(); CATransaction.setDisableActions(true)
            start?.aufbauStarten(bild: bild, versatz: v)
            isHidden = true
            CATransaction.commit()
            beende()
            return
        }
        zeige(t: t)
    }

    /// Klick oder Taste: Startbildschirm sofort fertig, Intro weich weg
    func ueberspringen() {
        guard abbruchUm == nil, !beendet else { return }
        start?.zeigeAufbau(nil)
        abbruchDeckkraft = alphaValue
        abbruchUm = CACurrentMediaTime()
        if video { beende() }
    }
    private func beende() {
        guard !beendet else { return }
        beendet = true
        link?.invalidate(); link = nil
        fertig?()
    }
    override func mouseDown(with e: NSEvent) { ueberspringen() }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    /// Vorschau: Bild zum Zeitpunkt t (ohne Fenster) als CGImage in doppelter Auflösung
    func bild(t: Double) -> CGImage? {
        zeige(t: t)
        guard let wurzel = layer else { return nil }
        let w = Int(bounds.width * 2), h = Int(bounds.height * 2)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: 2, y: 2)
        ctx.interpolationQuality = .none
        wurzel.render(in: ctx)
        return ctx.makeImage()
    }
}
