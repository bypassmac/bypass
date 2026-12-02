// glasmenue.swift – Menü im Spiel (Taste Tab) im Raster-Look (Entwurf R02): flaches Haarlinien-Panel oben links mit
// Statuszeile, 2×2-Aktionen, Gefühl und Bild als invertierte Segmente, dünnem Ton-Balken und „Tab schließen“. Alles andere über „Mehr“ (Einstellungen, einstellungen.swift).
import AppKit

struct SpielMenueWerte: Equatable {
    var quelle = "Capture Card"
    var zeile = ""                  // z. B. „4K · 60 Hz · HDR“
    var verzoegerungMs = 0.0        // <= 0: „–“
    var bilderS = 0
    var gefuehl = 0                 // 0 Schnell, 1 Ausgewogen, 2 Flüssig
    var gefuehlMoeglich = true
    var bild = 0                    // 0 Natürlich, 1 Kräftig, 2 Heller, 3 Dunkel, -1 eigene
    var bildMoeglich = true
    var ton: Float = 1              // 0…4
    var tonDa = true
    var vollbild = false
    var anzeige = 0                 // Anzeige im Bild: 0 aus, sonst an
    var aufnahme = false            // Aufnahme läuft (R)
    var aufnahmeSek = 0
    var clips = true                // letzte 30 s bereit (⇧R)
    var mikrofon = false            // Mikrofon an die Konsole
    var mikrofonMoeglich = false    // nur bei Remote Play
}

// MARK: - Raster-Bausteine (Entwurf R02)

/// Aktions-Zelle im 2×2-Raster: oben kleine Mono-Nummer mit Kürzel, unten der Name. Aktiv/gedrückt = invertiert.
private final class AktionsZelle: KlickSteuer {
    var titel: String { didSet { if titel != oldValue { setAccessibilityLabel(titel == zeit ? "Recording" : titel); needsDisplay = true } } }
    let nummer: String
    var aktiv = false { didSet { if aktiv != oldValue { Bewegung.ueberblende(self) }; needsDisplay = true } }
    /// kleiner roter Punkt (Aufnahme läuft), Titel dann in Mono
    var aufnahme = false { didSet { needsDisplay = true } }
    var zeit = ""
    /// klein: einzeilig (zweite Reihe)
    let klein: Bool
    init(_ nummer: String, _ titel: String, klein: Bool = false) {
        self.nummer = nummer; self.titel = titel; self.klein = klein
        super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = true
        setAccessibilityRole(.button); setAccessibilityLabel(titel)
    }
    required init?(coder: NSCoder) { fatalError() }
    /// eigene Bewegung beim Auslösen (28.11.): Foto = Verschluss-Blitz, Clip = Haarlinie läuft im Uhrzeigersinn um die
    /// Zelle, Aufnahme = rotes Quadrat pulsiert einmal und bleibt, Vollbild = Eck-Klammern weiten sich nach außen
    enum Wirkung { case keine, blitz, umlauf, puls, ecken }
    var wirkung = Wirkung.keine
    override func druckWirkung(_ unten: Bool) {}
    override func ausgeloest() {
        guard let l = Mikro.ebene(self) else { return }
        let b = l.bounds, unten = Mikro.oben(l) < 0
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: b.minX + x, y: unten ? b.minY + y : b.maxY - y) }   // y wie auf dem Schirm (oben = 0)
        let w = b.width, h = b.height
        switch wirkung {
        case .keine: return
        case .blitz:
            // Verschluss: Weiß schließt sich von der Mitte zur vollen Höhe, dann verblasst es
            guard let d = Mikro.deckel(self, "blitz", { $0.backgroundColor = NSColor.white.cgColor }) else { return }
            d.frame = b
            Mikro.spiele(d, "transform", [CATransform3DMakeScale(1, 0.05, 1), CATransform3DIdentity, CATransform3DIdentity].map { NSValue(caTransform3D: $0) }, zeiten: [0, 0.3, 1], dauer: 0.22, name: "zu")
            Mikro.spiele(d, "opacity", [1, 0.95, 0], zeiten: [0, 0.3, 1], dauer: 0.22, name: "blitz")
        case .umlauf:
            guard let d = Mikro.formDeckel(self, "umlauf") else { return }
            let i = Raster.haarFuer(self) / 2
            let pfad = CGMutablePath()
            pfad.move(to: p(i, i)); pfad.addLine(to: p(w - i, i)); pfad.addLine(to: p(w - i, h - i)); pfad.addLine(to: p(i, h - i)); pfad.closeSubpath()
            d.frame = b; d.path = pfad; d.fillColor = nil; d.strokeColor = NSColor.white.cgColor; d.lineWidth = 2 * i
            Mikro.spiele(d, "strokeEnd", [0, 1], dauer: 0.25, kurve: CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1), name: "lauf")
            Mikro.spiele(d, "opacity", [1, 1, 0], zeiten: [0, 0.72, 1], dauer: 0.36, name: "weg")
        case .puls:
            guard !aufnahme, let d = Mikro.deckel(self, "puls", { $0.backgroundColor = Stil.err.cgColor }) else { return }
            let nb = Raster.beschriftBreite(nummer)
            let q = Mikro.rahmen(NSRect(x: (14 + nb + 6).rounded(), y: 15, width: 6, height: 6), in: self)
            d.bounds = CGRect(origin: .zero, size: q.size); d.position = CGPoint(x: q.midX, y: q.midY)
            Mikro.spiele(d, "transform", [0.4, 2.2, 1].map { NSValue(caTransform3D: CATransform3DMakeScale($0, $0, 1)) }, zeiten: [0, 0.45, 1], dauer: 0.25, name: "puls")
            Mikro.spiele(d, "opacity", [1, 1, 0], zeiten: [0, 0.9, 1], dauer: 0.5, name: "bleibt") { d.removeFromSuperlayer() }
        case .ecken:
            guard let d = Mikro.formDeckel(self, "ecken") else { return }
            let k: CGFloat = 10, i: CGFloat = 6
            let pfad = CGMutablePath()
            for (x, y, sx, sy) in [(i, i, 1.0, 1.0), (w - i, i, -1.0, 1.0), (w - i, h - i, -1.0, -1.0), (i, h - i, 1.0, -1.0)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
                pfad.move(to: p(x + k * sx, y)); pfad.addLine(to: p(x, y)); pfad.addLine(to: p(x, y + k * sy))
            }
            d.bounds = CGRect(origin: .zero, size: b.size); d.position = CGPoint(x: b.midX, y: b.midY)
            d.path = pfad; d.fillColor = nil; d.strokeColor = NSColor.white.cgColor; d.lineWidth = Raster.haarFuer(self)
            let s1 = min(1.25, 1 + 14 / max(1, min(w, h)))
            Mikro.spiele(d, "transform", [CATransform3DMakeScale(0.9, 0.9, 1), CATransform3DMakeScale(s1, s1, 1)].map { NSValue(caTransform3D: $0) }, dauer: 0.25, name: "weit")
            Mikro.spiele(d, "opacity", [1, 1, 0], zeiten: [0, 0.55, 1], dauer: 0.28, name: "weg")
        }
    }
    override func zeichne() {
        let hell = aktiv != gedrueckt
        if hell { (schwebt && !gedrueckt ? Raster.gewaehltSchwebt : Raster.text).setFill(); bounds.fill() }
        else if schwebt { Raster.schwebeFlaeche.setFill(); bounds.fill() }
        let ink: NSColor = hell ? .black : Raster.text
        let mono: NSColor = hell ? NSColor.black.withAlphaComponent(0.55) : Raster.mono
        if klein {
            Raster.zeile(titel, Raster.schrift(12), ink, x: 12, mitteY: bounds.midY, breite: bounds.width - 12 - (nummer.isEmpty ? 6 : 24))
            if !nummer.isEmpty { Raster.beschrift(nummer, x: bounds.maxX - 12, mitteY: bounds.midY, ausrichtung: 1, groesse: 9, farbe: mono) }
            return
        }
        let nb = Raster.beschrift(nummer, x: 14, mitteY: 18, farbe: mono)
        if aufnahme { Stil.err.setFill(); NSRect(x: (14 + nb + 6).rounded(), y: 15, width: 6, height: 6).fill() }
        let f = aufnahme ? NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular) : Raster.schrift(13)
        Raster.zeile(titel, f, ink, x: 14, mitteY: bounds.maxY - 19, breite: bounds.width - 28)
    }
}

/// ein Segment einer Auswahl (gewählt = invertiert); rechts eine Haarlinie, außer beim letzten
private final class RasterSegment: KlickSteuer {
    let titel: String
    var letztes = false
    var gewaehlt = false { didSet { if gewaehlt != oldValue { Bewegung.ueberblende(self) }; needsDisplay = true } }
    init(_ titel: String) {
        self.titel = titel
        super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = true
        setAccessibilityRole(.button); setAccessibilityLabel(titel)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func druckWirkung(_ unten: Bool) {}
    override func zeichne() {
        let hell = gewaehlt != gedrueckt
        if hell { (schwebt && !gedrueckt ? Raster.gewaehltSchwebt : Raster.text).setFill(); bounds.fill() }
        else if schwebt { Raster.schwebeFlaeche.setFill(); bounds.fill() }
        if !letztes && !hell { Raster.rand.setFill(); NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill() }
        Raster.zeile(titel, Raster.schrift(12), hell ? .black : Raster.text, x: 4, mitteY: bounds.midY, breite: bounds.width - 8, ausrichtung: .center)
    }
}

/// Ton-Balken (Klicken und Ziehen) auf der Pixel-Spur (PixelRegler, bausteine.swift): Zellen füllen sich, Klick = Welle,
/// Ziehen = Zellen kippen einzeln mit Pop + Funken hinter dem Griff
private final class TonBalken: PixelRegler {
    var wert: CGFloat = 0.8 { didSet { if wert != oldValue { anteil = max(0, min(1, wert)) } } }   // 0…1
    var gesetzt: ((CGFloat) -> Void)?
    override init(frame: NSRect) { super.init(frame: frame); anteil = wert }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with e: NSEvent) { zieht = false; setze(e) }
    override func mouseDragged(with e: NSEvent) { zieht = true; setze(e) }
    override func mouseUp(with e: NSEvent) { zieht = false }
    private func setze(_ e: NSEvent) {
        guard an else { return }
        let v = anteil(bei: punkt(e).x)
        wert = v; gesetzt?(v)
    }
}

/// Haarlinien an den Kanten des Tab-Menü-Panels und Fadenkreuze an seinen Ecken (29.11., „das Menü muss unter den weißen
/// Strichen liegen, damit man die Kreuze an den Ecken sieht“): eigene Ebene ÜBER dem Panel. Die Linien laufen nur außerhalb
/// des Panels (auf seinem Rand liegt sein eigener), die Fadenkreuze ganz obenauf.
final class MenueLinien: Flipped {
    var panel = NSRect.zero { didSet { if panel != oldValue { needsDisplay = true } } }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; setAccessibilityElement(false) }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func draw(_ r: NSRect) {
        let p = panel
        guard p.width > 0 else { return }
        // jeder Bildpunkt einmal (30.11.): die Linien setzen unter den Armen der Fadenkreuze aus, die Kreuze decken ihre Mitte einmal
        let ecken = [NSPoint(x: p.minX, y: p.minY), NSPoint(x: p.maxX - 1, y: p.minY), NSPoint(x: p.minX, y: p.maxY - 1), NSPoint(x: p.maxX - 1, y: p.maxY - 1)]
            .map { NSPoint(x: $0.x.rounded(), y: $0.y.rounded()) }
        let g = Raster.gitter(xs: [p.minX.rounded(), (p.maxX - 1).rounded()], ys: [(p.minY.rounded(), false), ((p.maxY - 1).rounded(), true)],
                              kreuze: ecken, luecken: ecken, breite: bounds.width, hoehe: bounds.height)
        NSGraphicsContext.saveGraphicsState()
        let aussen = NSBezierPath(rect: bounds); aussen.append(NSBezierPath(rect: p)); aussen.windingRule = .evenOdd; aussen.addClip()
        Raster.linie.setFill(); for r in g.linien { r.fill() }
        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.setStrokeColor(Raster.linieGestrichelt.cgColor); ctx.setLineWidth(1); ctx.setLineDash(phase: 0, lengths: [4, 4])
            for z in g.gestrichelt { ctx.addPath(Raster.strichelPfad(z.y, z.stuecke)); ctx.strokePath() }
        }
        NSGraphicsContext.restoreGraphicsState()
        Raster.kreuz.setFill(); for r in g.kreuze { r.fill() }
    }
}

final class SpielMenue: Flipped {
    static let breite: CGFloat = 360
    var werte: SpielMenueWerte { didSet { if werte != oldValue { abgleichen() } } }
    var setzeGefuehl: ((Int) -> Void)?
    var setzeBild: ((Int) -> Void)?
    var setzeTon: ((Float) -> Void)?
    var foto: (() -> Void)?
    var vollbild: (() -> Void)?
    var anzeige: (() -> Void)?
    var aufnahme: (() -> Void)?
    var clip: (() -> Void)?
    var mikrofon: (() -> Void)?
    var ablage: (() -> Void)?
    var alleEinstellungen: (() -> Void)?
    var schliessen: (() -> Void)?

    private let panel = RasterPanel(frame: NSRect(x: 0, y: 0, width: 360, height: 480))
    /// Linien + Fadenkreuze über dem Panel, Beschriftungen darüber (zerfallen in Pixel)
    private let linien = MenueLinien(frame: .zero)
    private let texteGrund: RasterGrund = {
        let r = RasterGrund(frame: .zero)
        r.teile = .zusatz; r.haufen = false; r.fuellen = false; r.zellenGanz = true
        r.wantsLayer = true
        return r
    }()
    /// Messlauf: die Linien-Ebene (muss über dem Panel liegen)
    var linienAnsicht: NSView { linien }
    /// für die Öffnen-/Schließen-Bewegung (overlay.swift)
    var karteAnsicht: NSView { panel }
    private var gefuehl: [RasterSegment] = []
    private var bilder: [RasterSegment] = []
    private let ton = TonBalken(frame: .zero)
    private let fotoK = AktionsZelle("01 · P", "Photo")
    private let clipK = AktionsZelle("02 · ⇧R", "Clip 30 s")
    private let aufnahmeK = AktionsZelle("03 · R", "Record")
    private let vollK = AktionsZelle("04 · F", "Full screen")
    private let anzeigeK = AktionsZelle("I", "Stats", klein: true)
    private let mikroK = AktionsZelle("", "Mic", klein: true)
    private let ablageK = AktionsZelle("", "Recordings", klein: true)
    private let mehrK = AktionsZelle("E", "More", klein: true)
    private var hoehe: CGFloat = 480
    // Lage der gezeichneten Teile (logisch)
    private var yGefuehl: CGFloat = 0, yBild: CGFloat = 0, yTon: CGFloat = 0, yFuss: CGFloat = 0
    private var trennlinien: [CGFloat] = []

    init(werte: SpielMenueWerte) {
        self.werte = werte
        super.init(frame: NSRect(x: 0, y: 0, width: 1200, height: 750))
        wantsLayer = true   // feste Ebene: Panels hängen von Anfang an darunter (Bewegung.verwandle, Sprung-Fehler 27.11.)
        addSubview(texteGrund)
        baue()
        panel.wantsLayer = true
        addSubview(linien, positioned: .above, relativeTo: panel)
        passeAn(); abgleichen()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func baue() {
        addSubview(panel)
        let k = panel.inhalt, w = SpielMenue.breite, p: CGFloat = 14
        var y: CGFloat = 44
        trennlinien.append(y)
        // Aktionen 2×2 (Haarlinien zwischen den Zellen zeichnet das Panel)
        let halb = (w / 2).rounded()
        for (n, z) in [fotoK, clipK, aufnahmeK, vollK].enumerated() {
            z.frame = NSRect(x: n % 2 == 0 ? 1 : halb + 1, y: y + 1 + CGFloat(n / 2) * 65, width: n % 2 == 0 ? halb - 1 : w - halb - 2, height: 64)
            k.addSubview(z)
        }
        y += 1 + 64 + 1 + 64
        trennlinien.append(y)
        // zweite Reihe: Anzeige, Mikrofon (Remote Play), Aufnahmen-Ordner, alle Einstellungen
        let vw = (w - 3) / 4
        for (n, z) in [anzeigeK, mikroK, ablageK, mehrK].enumerated() {
            let x0 = max(1, (CGFloat(n) * (vw + 1)).rounded())
            z.frame = NSRect(x: x0, y: y + 1, width: n == 3 ? w - 1 - x0 : (CGFloat(n) * (vw + 1)).rounded() + vw.rounded() - x0, height: 40)
            k.addSubview(z)
        }
        y += 1 + 40
        trennlinien.append(y)
        fotoK.toolTip = "Screenshot (P)"; vollK.toolTip = "Full screen (F)"
        anzeigeK.toolTip = "On-screen stats (I)"; mehrK.toolTip = "All settings (E)"
        aufnahmeK.toolTip = "Start/stop recording (R)"; clipK.toolTip = "Save the last 30 seconds (⇧R)"
        mikroK.toolTip = "Microphone to console (Remote Play only)"; ablageK.toolTip = "Show recordings in Finder"
        fotoK.wirkung = .blitz; clipK.wirkung = .umlauf; aufnahmeK.wirkung = .puls; vollK.wirkung = .ecken
        fotoK.klick = { [unowned self] in self.foto?() }
        vollK.klick = { [unowned self] in self.vollbild?() }
        anzeigeK.klick = { [unowned self] in self.anzeige?() }
        mehrK.klick = { [unowned self] in self.alleEinstellungen?() }
        aufnahmeK.klick = { [unowned self] in self.aufnahme?() }
        clipK.klick = { [unowned self] in self.clip?() }
        mikroK.klick = { [unowned self] in self.mikrofon?() }
        ablageK.klick = { [unowned self] in self.ablage?() }
        // Gefühl
        let sb = w - 2 * p
        yGefuehl = y + 16
        let gw = ((sb - 2) / 3).rounded(.down)
        for (n, name) in ["Fast", "Balanced", "Smooth"].enumerated() {
            let s = RasterSegment(name)
            s.frame = NSRect(x: p + 1 + CGFloat(n) * gw, y: yGefuehl + 26 + 1, width: n == 2 ? sb - 2 - 2 * gw : gw, height: 34)
            s.letztes = n == 2
            s.klick = { [unowned self] in self.setzeGefuehl?(n) }
            gefuehl.append(s); k.addSubview(s)
        }
        y = yGefuehl + 26 + 36
        // Bild
        yBild = y + 16
        let bw = ((sb - 2) / 4).rounded(.down)
        for (n, name) in Bildstil.kurz.enumerated() {
            let s = RasterSegment(name)
            s.frame = NSRect(x: p + 1 + CGFloat(n) * bw, y: yBild + 26 + 1, width: n == 3 ? sb - 2 - 3 * bw : bw, height: 34)
            s.letztes = n == 3
            s.klick = { [unowned self] in self.setzeBild?(n) }
            bilder.append(s); k.addSubview(s)
        }
        y = yBild + 26 + 36
        // Ton
        yTon = y + 20
        ton.translatesAutoresizingMaskIntoConstraints = true
        ton.frame = NSRect(x: p, y: yTon + 18, width: sb, height: 22)
        ton.gesetzt = { [unowned self] v in self.setzeTon?(Float(v)) }
        k.addSubview(ton)
        y = yTon + 18 + 22 + 10
        trennlinien.append(y)
        yFuss = y + 1
        hoehe = yFuss + 40
        panel.zeichne = { [unowned self] r in self.zeichnePanel(r) }
        passeAn()
    }

    /// Statuszeile, Haarlinien, Überschriften, Ton-Wert und Fußzeile (logisches Maß)
    private func zeichnePanel(_ r: NSRect) {
        let w = r.width, p: CGFloat = 14
        // Statuszeile: Live-Punkt, Quelle, Werte in Mono
        let live = werte.bilderS > 0
        (live ? Raster.gruen : Raster.mono).setFill(); NSRect(x: p, y: 19, width: 6, height: 6).fill()
        let qb = Zeichnen.groesse(werte.quelle, Raster.schrift(13)).width
        Zeichnen.text(werte.quelle, Raster.schrift(13), Raster.text, x: p + 16, mitteY: 22)
        let ms = werte.verzoegerungMs > 0 ? "\(Int(werte.verzoegerungMs.rounded())) ms" : "– ms"
        let platz = w - p - (p + 16 + qb + 14)
        var teile = werte.zeile.isEmpty ? ["no picture"] : werte.zeile.components(separatedBy: " · ")
        teile.append(ms)
        var rechts = (teile + [werte.bilderS > 0 ? "\(werte.bilderS) fps" : "– fps"]).joined(separator: " · ")
        if Raster.beschriftBreite(rechts) > platz { rechts = teile.joined(separator: " · ") }
        while Raster.beschriftBreite(rechts) > platz && teile.count > 1 { teile.removeFirst(); rechts = teile.joined(separator: " · ") }
        Raster.beschrift(rechts, x: w - p, mitteY: 22, ausrichtung: 1)
        // Haarlinien
        Raster.rand.setFill()
        for t in trennlinien { NSRect(x: 0, y: t, width: w, height: 1).fill() }
        let halb = (w / 2).rounded()
        NSRect(x: halb, y: trennlinien[0] + 1, width: 1, height: 129).fill()
        NSRect(x: 0, y: trennlinien[0] + 65, width: w, height: 1).fill()
        let vw = (w - 3) / 4
        for n in 1...3 { NSRect(x: (CGFloat(n) * (vw + 1)).rounded() - 1, y: trennlinien[1] + 1, width: 1, height: 40).fill() }
        // Gefühl
        Zeichnen.text("Feel", Raster.schrift(13), Raster.text, x: p, mitteY: yGefuehl + 8)
        Raster.flaeche(NSRect(x: p, y: yGefuehl + 26, width: w - 2 * p, height: 36), nil)
        // Bild
        Zeichnen.text("Picture", Raster.schrift(13), Raster.text, x: p, mitteY: yBild + 8)
        if werte.bild < 0 { Raster.beschrift("Custom", x: w - p, mitteY: yBild + 8, ausrichtung: 1) }
        Raster.flaeche(NSRect(x: p, y: yBild + 26, width: w - 2 * p, height: 36), nil)
        // Ton
        Zeichnen.text("Sound", Raster.schrift(13), Raster.text, x: p, mitteY: yTon + 8)
        let pz = werte.tonDa ? "\(Int((werte.ton * 100).rounded()))%" : "no sound"
        Zeichnen.text(pz, NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), werte.tonDa ? Raster.text : Raster.grau, x: w - p, mitteY: yTon + 8, ausrichtung: 1)
        // Fußzeile: [Tab] schließen · Spiel läuft weiter
        let m = yFuss + 20
        let tb = Raster.beschriftBreite("Tab / Esc")
        Raster.flaeche(NSRect(x: p, y: m - 9, width: tb + 12, height: 18), nil, rand: NSColor.white.withAlphaComponent(0.22))
        Raster.beschrift("Tab / Esc", x: p + 6, mitteY: m, farbe: Raster.text)
        Zeichnen.text("close", Raster.schrift(12), Raster.grau, x: p + tb + 12 + 8, mitteY: m)
    }

    private func abgleichen() {
        panel.needsDisplay = true
        beschriftungen()
        for (n, s) in gefuehl.enumerated() { s.gewaehlt = n == werte.gefuehl; s.an = n == 0 || werte.gefuehlMoeglich }
        for (n, s) in bilder.enumerated() { s.gewaehlt = n == werte.bild; s.an = werte.bildMoeglich }
        ton.wert = CGFloat(min(1, max(0, werte.ton))); ton.an = werte.tonDa
        vollK.titel = werte.vollbild ? "Window" : "Full screen"
        anzeigeK.aktiv = werte.anzeige > 0
        aufnahmeK.aufnahme = werte.aufnahme
        aufnahmeK.zeit = String(format: "%d:%02d", werte.aufnahmeSek / 60, werte.aufnahmeSek % 60)
        aufnahmeK.titel = werte.aufnahme ? aufnahmeK.zeit : "Record"
        clipK.an = werte.clips
        mikroK.an = werte.mikrofonMoeglich
        mikroK.aktiv = werte.mikrofon && werte.mikrofonMoeglich
        mikroK.titel = mikroK.aktiv ? "Mic on" : "Mic"
    }

    /// Panel oben links wie im Entwurf (80 / 64 von 1200 × 750); passt es nicht in die Höhe, wird es gleichmäßig verkleinert
    private var panelRahmen: NSRect = .zero
    func passeAn() {
        let obenMin: CGFloat = window?.styleMask.contains(.fullScreen) == true ? 36 : 34   // im Fenster unter den Fensterknöpfen
        let oben = max(obenMin, (bounds.height * 64 / 750).rounded())
        let links = max(20, (bounds.width * 80 / 1200).rounded())
        let f = max(0.6, min(1, (bounds.height - oben - 20) / hoehe))
        let w = SpielMenue.breite
        panelRahmen = NSRect(x: links, y: oben, width: (w * f).rounded(), height: (hoehe * f).rounded())
        panel.frame = panelRahmen
        panel.inhalt.bounds = NSRect(x: 0, y: 0, width: w, height: hoehe)
        linien.frame = bounds; linien.panel = panelRahmen
        texteGrund.frame = bounds
        if bounds.width > 0 && bounds.height > 0 { texteGrund.logisch = bounds.size }
        beschriftungen()
    }
    /// über dem Panel links/rechts (links oben sitzt während einer Aufnahme die REC-Anzeige); immer zwei Einträge, leer = nichts
    private func beschriftungen() {
        let p = panelRahmen
        let da = p.width > 0 && p.minY >= 36
        let y = (p.minY / 2).rounded() - 6
        texteGrund.beschriftungen = [.init(text: da && !werte.aufnahme ? "In game" : "", x: p.minX + 16, y: y),
                                     .init(text: da ? "Menu (Tab)" : "", x: p.maxX - 16, y: y, ausrichtung: 1)]
    }
    override func resizeSubviews(withOldSize s: NSSize) { super.resizeSubviews(withOldSize: s); passeAn() }
    override func mouseDown(with e: NSEvent) {
        if !panel.frame.contains(convert(e.locationInWindow, from: nil)) { schliessen?() }
    }
}

// Bewegung (glas.swift): Panel + Linien blenden, die Beschriftungen zerfallen in Pixel
extension SpielMenue: TeilSchirm {
    var blendTeile: [NSView] { [panel, linien] }
    func texte(rein: Bool, beginn: Double, sofort: Bool) {
        texteGrund.jetztAnlegen()
        for p in texteGrund.schildPaare() where !p.text.isEmpty { Bewegung.pixel(p.schild, zelle: p.zelle, rein: rein, beginn: beginn, sofort: sofort) }
    }
}

// Controller (controllermenue.swift): links/rechts ändern die Lautstärke
extension TonBalken: ControllerBedienbar {
    func controllerA() {}
    func controllerSeite(_ r: Int) -> Bool {
        guard an else { return false }
        zieht = false; wert = min(1, max(0, wert + CGFloat(r) * 0.05)); gesetzt?(wert); return true
    }
}
