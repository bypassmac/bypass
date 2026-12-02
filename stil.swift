// stil.swift – EIN Design-System für alle Overlays von Bypass (Leiste, Seitenfeld, Menüs, Statistik im Bild,
// Hinweise, „Warte auf Bild …“). Dunkel, flach, ruhige Flächen, grüner Akzent, Zahlen in Mono-Schrift.
// Alles, was ins Metal-Bild gezeichnet wird (Statistik, Hinweise), entsteht hier als CGImage per CoreGraphics –
// so bleibt im Vollbild die direkte Ausgabe erhalten (keine Ansicht über dem Bild).
import AppKit

enum Stil {
    static func farbe(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
    }
    /// Weiß mit Deckkraft – für Spuren, Hover, Gründe
    static func ink(_ a: CGFloat) -> NSColor { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: a) }

    // MARK: Flächen
    static let karte = farbe(0x131317)
    static let karte2 = farbe(0x19191E)
    static let karte3 = farbe(0x24242A)
    static let popover = farbe(0x1B1B20)
    static let dialog = farbe(0x141418)
    static let leiste = farbe(0x16161A, 0.86)
    static let kapsel = farbe(0x000000, 0.94)
    static let kapselHover = farbe(0x1A1A1F)
    static let abzeichen = farbe(0x0A0D0A, 0.82)
    static let tafel = farbe(0x131317, 0.84)

    // MARK: Ränder (immer 1 px, innen)
    static let strich = ink(0.07)
    static let strich2 = ink(0.13)
    static let glasRand = ink(0.10)

    // MARK: Text
    static let t1 = farbe(0xF3F3F5)
    static let tLabel = farbe(0xF3F3F5, 0.88)
    static let t2 = farbe(0xF3F3F5, 0.62)
    static let t3 = farbe(0xF3F3F5, 0.48)

    // MARK: Akzent
    static let akzent = farbe(0x89F52A)
    static let akzentInk = farbe(0x0D1A04)
    static let akzentSoft = farbe(0x89F52A, 0.14)
    static let akzentGlow = farbe(0x89F52A, 0.35)

    // MARK: Zustände
    static let ok = farbe(0x3DDC84)
    static let warn = farbe(0xF5C84B)
    static let gelb = farbe(0xF2B941)
    static let err = farbe(0xFF5D5D)
    static let rot = farbe(0xFF6B5B)
    static let exp = farbe(0xB79BFF)

    // MARK: Hinweise
    static let gutGrund = farbe(0x132218, 0.96), gutRand = farbe(0x3DDC84, 0.35), gutText = farbe(0xBDF3D2)
    static let fehlerGrund = farbe(0x2A1414, 0.96), fehlerRand = farbe(0xFF5D5D, 0.40), fehlerText = farbe(0xFFC9C9)
    static let notizGrund = farbe(0xF5C84B, 0.06)
    static let fehlerNotiz = farbe(0xFF5D5D, 0.08)

    // MARK: Farbwerkzeuge
    static let radRand = farbe(0x17191E)
    static let radPunkt = farbe(0xF7F7FA)
    static let verlaufTemperatur = [farbe(0x4F8BFF), farbe(0xDDDDDD), farbe(0xFFB547)]
    static let verlaufToenung = [farbe(0x4CD964), farbe(0xDDDDDD), farbe(0xFF5AC8)]
    static let verlaufDynamik = [farbe(0x777777), farbe(0xFF9A3D)]
    static let verlaufSaettigung = [farbe(0x777777), farbe(0xFF5A5A)]

    // MARK: Radien (Raster-Look: keine Ecken)
    static let rKarte: CGFloat = 0      // Seitenfeld, Popover, Statistik-Karte
    static let rGruppe: CGFloat = 0     // Gruppe, Kachel, Akkordeon
    static let rSteuer: CGFloat = 0     // Knopf, Segment, Auswahl
    static let rKlein: CGFloat = 0       // Hinweis, Abzeichen, Notiz, Eingabe, Symbol-Kachel
    static let rAnzeiger: CGFloat = 0    // Segment-Anzeiger
    static let rTag: CGFloat = 0

    // MARK: Maße
    static let hoehe: CGFloat = 30       // Knopf, Segment, Auswahl, Eingabe
    static let zeileMin: CGFloat = 40
    static let gruppeInnen: CGFloat = 14

    // MARK: Schrift
    static func schrift(_ g: CGFloat, _ w: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: g, weight: w) }
    /// Zahlen in Leiste und Anzeigen: normale Systemschrift mit gleich breiten Ziffern (keine Schreibmaschinenschrift)
    static func mono(_ g: CGFloat, _ w: NSFont.Weight = .regular) -> NSFont { .monospacedDigitSystemFont(ofSize: g, weight: w) }

    static let dunkel = NSAppearance(named: .darkAqua)
    /// „Bewegung reduzieren“ (Reiter Anzeige): Federn springen sofort ans Ziel
    static var ruhig: Bool { ud.bool(forKey: "bewegungReduzieren") }
}

/// Ampel für Ringe, Punkte und das Status-Licht
enum Ton {
    case ok, mittel, err, leer, akzent
    var farbe: NSColor {
        switch self {
        case .ok: return Stil.ok
        case .mittel: return Stil.gelb
        case .err: return Stil.err
        case .leer: return Stil.ink(0.25)
        case .akzent: return Stil.akzent
        }
    }
    /// Auslastung: weniger ist besser
    static func last(_ a: Double) -> Ton { a < 0.7 ? .ok : (a < 1 ? .mittel : .err) }
    /// Bildrate gegen Ziel: mehr ist besser
    static func rate(_ a: Double) -> Ton { a >= 0.97 ? .ok : (a >= 0.88 ? .mittel : .err) }
    /// Latenz in ms (wie das Latenz-Abzeichen)
    static func latenz(_ ms: Double) -> Ton { ms <= 0 ? .leer : (ms < 30 ? .ok : (ms < 60 ? .mittel : .err)) }
}

// MARK: - Zeichnen (für Ansichten UND Bild-Tafeln; erwartet einen gespiegelten Kontext, y nach unten)

enum Zeichnen {
    static func flaeche(_ r: NSRect, _ radius: CGFloat, _ fuellung: NSColor?, rand: NSColor? = nil) {
        let rr = min(radius, min(r.width, r.height) / 2)
        let p = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: max(0, rr - 0.5), yRadius: max(0, rr - 0.5))
        if let fuellung { fuellung.setFill(); p.fill() }
        if let rand { rand.setStroke(); p.lineWidth = 1; p.stroke() }
    }

    /// Leuchten = farbiger Schein ohne Versatz (kein Schlagschatten). sk = Pixel je Punkt bei Bild-Tafeln.
    static func leuchten(_ farbe: NSColor, _ blur: CGFloat, sk: CGFloat = 1, _ f: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        let s = NSShadow(); s.shadowColor = farbe; s.shadowBlurRadius = blur * sk; s.shadowOffset = .zero; s.set()
        f()
        NSGraphicsContext.restoreGraphicsState()
    }

    static func attribute(_ font: NSFont, _ farbe: NSColor, kern: CGFloat = 0) -> [NSAttributedString.Key: Any] {
        var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: farbe]
        if kern != 0 { a[.kern] = kern }
        return a
    }
    static func groesse(_ s: String, _ font: NSFont, kern: CGFloat = 0) -> NSSize {
        let g = (s as NSString).size(withAttributes: attribute(font, .white, kern: kern))
        return NSSize(width: ceil(g.width), height: ceil(g.height))
    }
    /// Text mit linker oberer Ecke bei p
    static func text(_ s: String, _ font: NSFont, _ farbe: NSColor, _ p: NSPoint, kern: CGFloat = 0) {
        (s as NSString).draw(at: p, withAttributes: attribute(font, farbe, kern: kern))
    }
    /// Text senkrecht mittig auf y, waagerecht ab x (ausrichtung: 0 links, 0.5 Mitte, 1 rechts)
    @discardableResult
    static func text(_ s: String, _ font: NSFont, _ farbe: NSColor, x: CGFloat, mitteY: CGFloat, ausrichtung: CGFloat = 0, kern: CGFloat = 0) -> CGFloat {
        let g = groesse(s, font, kern: kern)
        text(s, font, farbe, NSPoint(x: (x - g.width * ausrichtung).rounded(), y: (mitteY - g.height / 2).rounded()), kern: kern)
        return g.width
    }

    static func symbolBild(_ name: String, _ pt: CGFloat, _ w: NSFont.Weight, _ farbe: NSColor) -> NSImage? {
        let k = NSImage.SymbolConfiguration(pointSize: pt, weight: w).applying(NSImage.SymbolConfiguration(paletteColors: [farbe]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(k)
    }
    static func symbol(_ name: String, _ pt: CGFloat, _ w: NSFont.Weight = .medium, _ farbe: NSColor, mitte: NSPoint) {
        guard let b = symbolBild(name, pt, w, farbe) else { return }
        let g = b.size
        b.draw(in: NSRect(x: (mitte.x - g.width / 2).rounded(), y: (mitte.y - g.height / 2).rounded(), width: g.width, height: g.height),
               from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// Bogen ab 12 Uhr im Uhrzeigersinn (Anteile 0…1), im gespiegelten Kontext
    static func bogen(_ c: NSPoint, _ r: CGFloat, _ a0: CGFloat, _ a1: CGFloat) -> NSBezierPath {
        let p = NSBezierPath()
        let n = max(2, Int(96 * (a1 - a0)) + 1)
        for i in 0...n {
            let w = (a0 + (a1 - a0) * CGFloat(i) / CGFloat(n)) * 2 * .pi
            let q = NSPoint(x: c.x + r * sin(w), y: c.y - r * cos(w))
            if i == 0 { p.move(to: q) } else { p.line(to: q) }
        }
        return p
    }

    /// Leistungs-Ring: Spur, farbiger Bogen mit Leuchten, Wert in der Mitte, Beschriftung darunter
    static func orb(mitte c: NSPoint, d: CGFloat, strich: CGFloat = 5, anteil: CGFloat?, ton: Ton, wert: String, beschriftung: String?, sk: CGFloat = 1) {
        let r = d / 2 - 4
        let spur = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        spur.lineWidth = strich; Stil.ink(0.08).setStroke(); spur.stroke()
        if let a = anteil, a > 0.004 {
            let b = bogen(c, r, 0, min(1, a))
            b.lineWidth = strich; b.lineCapStyle = .round; b.lineJoinStyle = .round
            leuchten(ton.farbe, 8, sk: sk) { ton.farbe.setStroke(); b.stroke() }
        }
        var g: CGFloat = d >= 46 ? 11 : 9
        var f = Stil.mono(g, .semibold)
        while groesse(wert, f).width > d - 12 && g > 7.5 { g -= 0.5; f = Stil.mono(g, .semibold) }
        text(wert, f, anteil != nil ? Stil.t1 : Stil.t3, x: c.x, mitteY: c.y, ausrichtung: 0.5)
        if let beschriftung {
            let bf = Stil.schrift(10)
            let bg = groesse(beschriftung, bf)
            text(beschriftung, bf, Stil.t3, NSPoint(x: (c.x - bg.width / 2).rounded(), y: c.y + d / 2 + 4))
        }
    }

    /// Status-Punkt 7 px, wahlweise mit 13-px-Ring in Leuchtfarbe
    static func punkt(_ c: NSPoint, _ farbe: NSColor, ring: Bool = true) {
        if ring { farbe.withAlphaComponent(0.16).setFill(); NSBezierPath(ovalIn: NSRect(x: c.x - 6.5, y: c.y - 6.5, width: 13, height: 13)).fill() }
        farbe.setFill(); NSBezierPath(ovalIn: NSRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7)).fill()
    }

    /// Status-Licht: 4 px hoher Streifen mit Leuchten
    static func statusLicht(_ r: NSRect, _ farbe: NSColor, aktiv: Bool = true, sk: CGFloat = 1) {
        let p = NSBezierPath(roundedRect: r, xRadius: eckig(2), yRadius: eckig(2))
        if aktiv { leuchten(farbe.withAlphaComponent(0.8), 6, sk: sk) { farbe.withAlphaComponent(0.9).setFill(); p.fill() } }
        else { farbe.withAlphaComponent(0.35).setFill(); p.fill() }
    }

    /// waagerechter Verlauf in einer abgerundeten Form
    static func verlauf(_ r: NSRect, _ radius: CGFloat, _ farben: [NSColor]) {
        guard let v = NSGradient(colors: farben) else { return }
        v.draw(in: NSBezierPath(roundedRect: r, xRadius: eckig(radius), yRadius: eckig(radius)), angle: 0)
    }
}

// MARK: - Zustand aus den Messwerten (für Leiste, Seitenfeld und Statistik im Bild)

func zockStatus(_ l: OverlayLive) -> (ton: Ton, text: String) {
    if l.wartet || l.kartenFPS == 0 { return (.err, l.fern ? "No picture" : "No picture from the card") }
    if let rp = l.rp, rp.ton != .ok { return (rp.ton, "Weak connection · " + (rp.grund ?? "")) }
    if l.signalHz > 0 && Double(l.kartenFPS) < Double(l.signalHz) * 0.9 { return (.mittel, "Card delivers \(l.kartenFPS) of \(l.signalHz) Hz") }
    if l.zwischenbilderAktiv && l.reparatur > 0.10 { return (.mittel, "Pacing repair \(Int((l.reparatur * 100).rounded()))%") }
    if l.metalWeg && l.ausgabeFPS > 0 && l.ausgabeZiel > 0 && Double(l.ausgabeFPS) < Double(l.ausgabeZiel) * 0.9 {
        return (.mittel, "Output below target · \(l.ausgabeFPS) of \(l.ausgabeZiel)")
    }
    return (.ok, "Running smoothly")
}

/// Die vier Ringe: Karte/Spiel, Ausgabe, Latenz, Last
func zockOrbs(_ l: OverlayLive) -> [(titel: String, wert: String, anteil: CGFloat?, ton: Ton)] {
    let sig = Double(max(1, l.signalHz))
    var r: [(String, String, CGFloat?, Ton)] = []
    if l.wartet || l.kartenFPS == 0 {
        r.append(("Card", "—", nil, .leer))
    } else if l.zwischenbilderAktiv && l.metalWeg && l.spielFPS > 0 {
        r.append(("Game", "\(l.spielFPS)", CGFloat(Double(l.spielFPS) / sig), .ok))
    } else {
        let a = Double(l.kartenFPS) / sig
        r.append(("Card", "\(l.kartenFPS)", CGFloat(a), Ton.rate(a)))
    }
    if l.metalWeg && l.ausgabeFPS > 0 && l.ausgabeZiel > 0 {
        let a = Double(l.ausgabeFPS) / Double(l.ausgabeZiel)
        r.append(("Output", "\(l.ausgabeFPS)", CGFloat(a), Ton.rate(a)))
    } else { r.append(("Output", "—", nil, .leer)) }
    let ms = l.latenzMs
    if ms > 0 && !l.wartet { r.append(("Latency", "\(Int(ms.rounded())) ms", CGFloat(min(1, ms / 60)), Ton.latenz(ms))) }
    else { r.append(("Latency", "—", nil, .leer)) }
    if l.metalWeg && l.gpuLast > 0 { r.append(("Load", "\(max(1, Int((l.gpuLast * 100).rounded())))%", CGFloat(l.gpuLast), Ton.last(l.gpuLast))) }
    else { r.append(("Load", "—", nil, .leer)) }
    return r
}

// MARK: - Bild-Tafeln (CoreGraphics → CGImage; die App lädt sie als Textur ins Metal-Bild)

enum HinweisArt {
    case auto, gut, fehler, laut(Float)
    /// Meldungen über Probleme in Rot, alles andere in Grün
    static func raten(_ t: String) -> HinweisArt {
        let k = t.lowercased()
        for w in ["not ", "n’t", "no ", "disconnected", "too few", "fail", "only ", "restarted", "stalled", "error", "denied", "expired"] where k.contains(w) { return .fehler }
        return .gut
    }
}

enum Tafeln {
    /// leeres Bild in Punkten (w × h) mit Skala sk; im Block ist ein gespiegelter AppKit-Kontext aktiv
    static func bild(_ w: CGFloat, _ h: CGFloat, _ sk: CGFloat, _ f: () -> Void) -> CGImage? {
        let pw = Int(ceil(w * sk)), ph = Int(ceil(h * sk))
        guard pw > 0, ph > 0, let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(ph)); ctx.scaleBy(x: sk, y: -sk)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        f()
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    // Raster-Look (Entwurf R02): Anzeige im Bild ohne Karte – nur Mono-Zahlen mit kleiner Versal-Beschriftung.
    // Kein Grund dahinter; damit die Zahlen auf hellen Stellen lesbar bleiben, bekommt jede Schrift eine feine
    // dunkle Kontur (kein Schatten, kein Versatz). Hinweise: flache Fläche #0E0E0E mit Haarlinie, ohne Ecken.
    private static func ziffern(_ g: CGFloat, _ w: NSFont.Weight = .regular) -> NSFont { .monospacedSystemFont(ofSize: g, weight: w) }
    private static let kontur = NSColor.black.withAlphaComponent(0.62)
    private static let hellText = Stil.farbe(0xF2F2F2)
    private static let grauText = NSColor.white.withAlphaComponent(0.62)
    /// Text mit feiner dunkler Kontur; gibt die Breite zurück
    @discardableResult
    private static func klar(_ s: String, _ f: NSFont, _ c: NSColor, x: CGFloat, mitteY: CGFloat, ausrichtung: CGFloat = 0, kern: CGFloat = 0) -> CGFloat {
        let g = Zeichnen.groesse(s, f, kern: kern)
        let p = NSPoint(x: (x - g.width * ausrichtung).rounded(), y: (mitteY - g.height / 2).rounded())
        var a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: c]
        if kern != 0 { a[.kern] = kern }
        var k = a; k[.strokeColor] = kontur; k[.strokeWidth] = 260 / f.pointSize   // ≈ 2,6 pt Strich → 1,3 pt Kontur
        (s as NSString).draw(at: p, withAttributes: k)
        (s as NSString).draw(at: p, withAttributes: a)
        return g.width
    }
    /// kleine Versal-Beschriftung in Mono mit Sperrung
    @discardableResult
    private static func etikett(_ s: String, x: CGFloat, mitteY: CGFloat, ausrichtung: CGFloat = 0, groesse: CGFloat = 9, farbe: NSColor = grauText) -> CGFloat {
        klar(s.uppercased(with: Locale(identifier: "de_DE")), ziffern(groesse), farbe, x: x, mitteY: mitteY, ausrichtung: ausrichtung, kern: groesse * 0.08)
    }
    private static func etikettBreite(_ s: String, groesse: CGFloat = 9) -> CGFloat {
        Zeichnen.groesse(s.uppercased(with: Locale(identifier: "de_DE")), ziffern(groesse), kern: groesse * 0.08).width
    }
    /// Haarlinie mit dunkler Begleitlinie (bleibt auf hellem Bild sichtbar)
    private static func strichH(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ c: NSColor = Stil.ink(0.22)) {
        kontur.withAlphaComponent(0.35).setFill(); NSRect(x: x, y: y + 1, width: w, height: 1).fill()
        c.setFill(); NSRect(x: x, y: y, width: w, height: 1).fill()
    }
    /// größte Schrift ab `start`, mit der `text` in `breite` passt
    private static func passend(_ text: String, _ breite: CGFloat, _ start: CGFloat, _ w: NSFont.Weight, min: CGFloat = 9.5) -> NSFont {
        var g = start, f = ziffern(g, w)
        while Zeichnen.groesse(text, f).width > breite && g > min { g -= 0.5; f = ziffern(g, w) }
        return f
    }
    private static func bildrateText(_ l: OverlayLive) -> (zahl: String, mitZw: Bool) {
        let mitZw = l.zwischenbilderAktiv && l.metalWeg && l.spielFPS > 0
        if l.wartet { return ("–", mitZw) }
        return (mitZw ? "\(l.ausgabeFPS)" : "\(l.kartenFPS)", mitZw)
    }
    private static func punktFarbe(_ l: OverlayLive) -> NSColor {
        let ms = l.latenzMs
        guard ms > 0 && !l.wartet else { return Stil.ink(0.42) }
        return ms < 30 ? Stil.akzent : (ms < 60 ? Stil.warn : Stil.rot)
    }
    /// quadratischer Punkt mit dunklem Rand
    private static func punkt(_ c: NSColor, x: CGFloat, mitteY: CGFloat) {
        let r = NSRect(x: x.rounded(), y: (mitteY - 3).rounded(), width: 6, height: 6)
        kontur.setFill(); r.insetBy(dx: -1, dy: -1).fill()
        c.setFill(); r.fill()
    }

    /// Platz der Anzeige im Bild (Ebenen-Koordinaten, y nach oben; g = Bildgröße in Punkten, b = Fläche).
    /// 1.12. (Nutzer): das Punktsignal links sitzt genau senkrecht UNTER dem roten Schließen-Knopf – Platte (12 pt wie ein
    /// Knopf) auf derselben x-Kante, Abstand nach unten wie zwischen den Knöpfen; gilt im Fenster und im Vollbild.
    /// Volle Tafel und rechte Ecke wie bisher 16 pt vom Rand.
    /// 1.12. abends: `punkt` sagt der Aufrufer (nicht mehr aus der Bildhöhe erraten – im Metal-Weg war die Größe von der
    /// Ebenen-Skala abhängig und der Punkt fiel allein auf die 16-pt-Ecke). Die Lage hängt NIE davon ab, ob die Knöpfe
    /// gerade zu sehen sind: Platte immer x = rand, Oberkante = rand + Knopf + Abstand (Fenster und Vollbild gleich).
    static let punktPlatteOben: CGFloat = FensterKnopfLeiste.rand + FensterKnopf.mass + FensterKnopfLeiste.abstand
    static func statistikUrsprung(_ g: CGSize, _ b: CGRect, rechts: Bool, punkt: Bool? = nil) -> CGPoint {
        if !rechts && (punkt ?? (g.height <= 18.5)) {
            // Platte (12 pt) senkrecht mittig im Bild: (Bildhöhe − 12) / 2 über der Platte
            let ueber = max(0, (g.height - FensterKnopf.mass) / 2)
            return CGPoint(x: FensterKnopfLeiste.rand, y: (b.height - punktPlatteOben - FensterKnopf.mass - ueber).rounded())
        }
        // 1.12. (Nutzer): volle Tafel links an derselben Stelle wie der Punkt (Ecke der Platte: x = rand, Oberkante wie die
        // Platte) – Auf- und Zuklappen wächst dann aus dem Punkt, statt woanders aufzutauchen
        if !rechts { return CGPoint(x: FensterKnopfLeiste.rand, y: (b.height - punktPlatteOben - g.height).rounded()) }
        return CGPoint(x: b.width - 16 - g.width, y: b.height - 16 - g.height)
    }

    /// Statistik im Bild als Standbild: stufe 1 = Punktsignal mit offenen Zahlen, 2 = volle Tafel (Board H02)
    static func statistik(_ l: OverlayLive, stufe: Int, skala sk: CGFloat, rechts: Bool = false) -> CGImage? {
        stufe <= 1 ? punktsignal(l, skala: sk, rechts: rechts, muster: nil, zahlen: 1) : vollTafel(l, skala: sk, muster: nil, zerfall: 0)
    }

    // Board H01 C „Punktsignal“ + H02 „Anzeige voll“ (28.11.): Mono-Versalien, flache Fläche #0E0E0E ohne Rahmen,
    // 1-Bit-Pixelspuren, Pixel-Zerfall statt Blende. Kein Schatten; über hellen Stellen trägt die dunkle Platte.
    private static let gruen = Stil.farbe(0x89F52A)
    private static func versal(_ s: String) -> String { s.uppercased(with: Locale(identifier: "de_DE")) }
    private static func mono8(_ g: CGFloat = 8) -> NSFont { .monospacedSystemFont(ofSize: g, weight: .regular) }
    private static func licht(_ g: CGFloat) -> NSFont { .monospacedDigitSystemFont(ofSize: g, weight: .light) }
    /// Versal-Mono mit Sperrung 0,14 em; gibt die Breite zurück
    @discardableResult
    private static func vm(_ s: String, _ g: CGFloat, _ a: CGFloat, x: CGFloat, mitteY: CGFloat, ausrichtung: CGFloat = 0, farbe: NSColor? = nil) -> CGFloat {
        let t = versal(s), f = mono8(g)
        let gr = Zeichnen.groesse(t, f, kern: g * 0.14)
        Zeichnen.text(t, f, farbe ?? Stil.ink(a), NSPoint(x: (x - gr.width * ausrichtung).rounded(), y: (mitteY - gr.height / 2).rounded()), kern: g * 0.14)
        return gr.width
    }
    private static func vmBreite(_ s: String, _ g: CGFloat) -> CGFloat { Zeichnen.groesse(versal(s), mono8(g), kern: g * 0.14).width }

    /// Zahl in leichter Schrift + kleine Versal-Einheit; oben = Oberkante der Zeile
    @discardableResult
    private static func wert(_ zahl: String, _ einheit: String, _ g: CGFloat, x: CGFloat, oben: CGFloat, maxBreite: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
        var gg = g, f = licht(gg)
        while Zeichnen.groesse(zahl, f).width > maxBreite && gg > 9 { gg -= 0.5; f = licht(gg) }
        let zg = Zeichnen.groesse(zahl, f)
        Zeichnen.text(zahl, f, Stil.farbe(0xF2F2F2), NSPoint(x: x.rounded(), y: (oben + g / 2 - zg.height / 2).rounded()))
        var b = zg.width
        if !einheit.isEmpty { b += 4 + vm(einheit, 8, 0.5, x: x + zg.width + 4, mitteY: oben + g * 0.62) }
        return b
    }

    /// Live-Punkt 6 × 6; muster = 3 × 3 Zellen à 2 pt (Ruckler: Pixelrauschen), nil = voll
    private static func livePunkt(_ x: CGFloat, _ y: CGFloat, _ farbe: NSColor, _ muster: [Bool]?) {
        farbe.setFill()
        guard let m = muster, m.count == 9 else { NSRect(x: x, y: y, width: 6, height: 6).fill(); return }
        for i in 0..<9 where m[i] { NSRect(x: x + CGFloat(i % 3) * 2, y: y + CGFloat(i / 3) * 2, width: 2, height: 2).fill() }
    }
    private static func punktFarbeNeu(_ l: OverlayLive) -> NSColor {
        if l.wartet || l.kartenFPS == 0 { return Stil.ink(0.42) }
        return gruen
    }

    private static let bayer: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { $0 / 16 }
    /// Pixel-Zerfall: p = 0 alles da, 1 alles weg. lage(nx, ny) 0…1: wer zuerst zerfällt (klein = früh).
    /// Zellen kurz vor der Kante leuchten als Rauschen auf.
    private static func zerfallMaske(_ r: NSRect, zelle: CGFloat, p: Double, lage: (CGFloat, CGFloat) -> Double) {
        guard p > 0, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let nx = Int(ceil(r.width / zelle)), ny = Int(ceil(r.height / zelle))
        var weg: [CGRect] = [], funken: [CGRect] = []
        for cy in 0..<ny { for cx in 0..<nx {
            let schwelle = 0.72 * lage((CGFloat(cx) + 0.5) / CGFloat(nx), (CGFloat(cy) + 0.5) / CGFloat(ny)) + 0.27 * bayer[(cy % 4) * 4 + cx % 4]
            let z = CGRect(x: r.minX + CGFloat(cx) * zelle, y: r.minY + CGFloat(cy) * zelle, width: zelle, height: zelle)
            if schwelle < p { weg.append(z) } else if schwelle < p + 0.07 && (cx + cy) % 2 == 0 { funken.append(z) }
        } }
        ctx.saveGState()
        ctx.setBlendMode(.clear); ctx.fill(weg)
        ctx.setBlendMode(.copy); ctx.setFillColor(NSColor(white: 1, alpha: 0.38).cgColor); ctx.fill(funken)
        ctx.restoreGState()
    }

    /// Zahl-Etikett neben dem Punkt: „GAME 41 FPS · SIGNAL 60 HZ · 9 MS“
    static func zahlenText(_ l: OverlayLive) -> String {
        if l.wartet || l.kartenFPS == 0 { return l.fern ? "No picture" : "No picture from the card" }
        let ms = l.latenzMs > 0 ? " · \(Int(l.latenzMs.rounded())) ms" : ""
        if let rp = l.rp {
            // Remote Play (1.12.): Strom, Ping (sonst Datenrate) und Verlust statt Signal und Karte → Bildschirm
            var t = ["Stream \(rp.bildFPS > 0 ? rp.bildFPS : l.spielRate) fps"]
            if let p = rp.pingMs { t.append("Ping \(FernWerte.ms(p)) ms") } else if rp.mbit > 0 { t.append("\(komma(rp.mbit)) Mbit/s") }
            t.append("Loss \(FernWerte.prozent(rp.verlust))%")
            return t.joined(separator: " · ")
        }
        if l.fern { return "Game \(l.spielRate) fps · Stream" + ms }
        let sig = l.signalHz > 0 ? " · Signal \(l.signalHz) Hz" : ""
        return "Game \(l.spielRate) fps" + sig + ms
    }

    /// Kompakt = Punktsignal (Board H01 C): nur der Live-Punkt auf 12-pt-Platte. zahlen 0…1 klappt das Etikett auf
    /// (zum Punkt hin, Pixel-Zerfall beim Zuklappen). Rechte Ecke: Etikett links vom Punkt, linke Ecke: rechts davon.
    static func punktsignal(_ l: OverlayLive, skala sk: CGFloat, rechts: Bool, muster: [Bool]?, zahlen: Double, farbe vorgabe: NSColor? = nil) -> CGImage? {
        let h: CGFloat = 18, platte: CGFloat = 12
        let text = zahlenText(l)
        let tg: CGFloat = 9
        let tagB = (6 + Zeichnen.groesse("I", mono8(tg)).width + 6 + 6 + vmBreite(text, tg) + 6).rounded(.up)
        let mitTag = zahlen > 0.001
        let w = mitTag ? platte + 6 + tagB : platte
        let farbe = vorgabe ?? punktFarbeNeu(l)
        return bild(w, h, sk) {
            let px = rechts ? w - platte : 0, py = (h - platte) / 2
            NSColor.black.withAlphaComponent(0.6).setFill(); NSRect(x: px, y: py, width: platte, height: platte).fill()
            livePunkt(px + 3, py + 3, farbe, muster)
            guard mitTag else { return }
            let tx = rechts ? 0 : platte + 6
            let r = NSRect(x: tx, y: 0, width: tagB, height: h)
            Stil.farbe(0x0E0E0E, 0.86).setFill(); r.fill()
            // Tasten-Kappe „I“ (weiß, schwarze Schrift), dann die Zahlen
            let kf = mono8(tg), kg = Zeichnen.groesse("I", kf)
            let kr = NSRect(x: tx + 6, y: ((h - kg.height) / 2 - 1).rounded(), width: kg.width + 6, height: kg.height + 2)
            Stil.farbe(0xFFFFFF).setFill(); kr.fill()
            Zeichnen.text("I", kf, .black, NSPoint(x: kr.minX + 3, y: kr.minY + 1))
            vm(text, tg, 0.85, x: kr.maxX + 6, mitteY: h / 2)
            // auf-/zuklappen: was weit weg vom Punkt liegt, zerfällt zuerst
            zerfallMaske(r, zelle: 2, p: 1 - zahlen) { nx, _ in Double(rechts ? nx : 1 - nx) }
        }
    }

    /// 1-Bit-Pixelspur (Board H02): 2-pt-Säulen alle 3 pt aus 2-pt-Punkten mit 1 pt Lücke, neueste rechts.
    /// hervor(i): Säule hell (Einbruch/Spitze), sonst 70 %
    private static func pixelSpur(_ werte: [Double], x: CGFloat, oben: CGFloat, breite: CGFloat, hoehe: CGFloat, ref: Double, hervor: (Double) -> Bool) {
        let n = Int(breite / 3)
        let teil = werte.suffix(n)
        let start = x + CGFloat(n - teil.count) * 3
        for (i, v) in teil.enumerated() {
            let hh = max(2, (hoehe * CGFloat(min(1, max(0, v / max(0.001, ref))))).rounded())
            let punkte = Int((hh + 1) / 3)
            Stil.ink(hervor(v) ? 1 : 0.7).setFill()
            for k in 0..<max(1, punkte) { NSRect(x: start + CGFloat(i) * 3, y: oben + hoehe - 2 - CGFloat(k) * 3, width: 2, height: 2).fill() }
        }
        if teil.isEmpty { Stil.ink(0.15).setFill(); for i in 0..<n { NSRect(x: x + CGFloat(i) * 3, y: oben + hoehe - 2, width: 2, height: 2).fill() } }
    }
    private static func haar(_ y: CGFloat, _ w: CGFloat) { Stil.ink(0.08).setFill(); NSRect(x: 0, y: y, width: w, height: 1).fill() }

    /// Voll (Board H02): Spiel-Bilder/s mit Signal und Tief 1 %, Verzögerung mit Spitze, je eine Pixelspur,
    /// Raster GPU-Last · Takt · Weg · Auflösung (+ HDR), GPU-Last als Zellenbalken, bei Remote Play die Netz-Werte.
    /// zerfall 0…1: Pixel-Zerfall von unten (1 = ganz weg) für Ein-/Ausklappen.
    static func vollTafel(_ l: OverlayLive, skala sk: CGFloat, muster: [Bool]?, zerfall: Double, farbe vorgabe: NSColor? = nil) -> CGImage? {
        let W: CGFloat = 296, P: CGFloat = 14
        let ohne = l.wartet || l.kartenFPS == 0
        let mitZw = l.zwischenbilderAktiv && l.metalWeg && l.spielFPS > 0
        // Rasterzellen
        var zellen: [(titel: String, zahl: String, einheit: String)] = []
        // Remote Play (1.12.): Verbindung statt Karte – Ping, Jitter, Verlust, Datenrate, Strom, Codec, Dekodieren, Netz
        if let rp = l.rp {
            func z(_ t: String, _ v: Double?, _ e: String, _ f: (Double?) -> String = FernWerte.ms) -> (String, String, String) {
                v == nil ? (t, "—", "") : (t, f(v), e)
            }
            zellen.append(z("Ping", rp.pingMs, "ms"))
            zellen.append(z("Jitter", rp.jitterMs, "ms"))
            zellen.append(z("Packet loss", rp.verlust, "%", FernWerte.prozent))
            zellen.append(rp.mbit > 0 ? ("Bitrate", komma(rp.mbit), "Mbit/s") : ("Bitrate", "—", ""))
            zellen.append(("Stream", rp.aufloesung.isEmpty ? "—" : rp.aufloesung, rp.bildFPS > 0 && !ohne ? "\(rp.bildFPS) fps" : ""))
            zellen.append(("Codec", rp.codec.isEmpty ? "—" : rp.codec, l.hdr ? "HDR" : "SDR"))
            zellen.append(z("Decode", rp.dekodierMs, "ms"))
            zellen.append(("Network", rp.netzArt.isEmpty ? "—" : rp.netzArt, ""))
            zellen.append(("GPU load", l.metalWeg && l.gpuLast > 0 ? "\(max(1, Int((l.gpuLast * 100).rounded())))" : "—", l.metalWeg && l.gpuLast > 0 ? "%" : ""))
        } else {
        zellen.append(("GPU load", l.metalWeg && l.gpuLast > 0 ? "\(max(1, Int((l.gpuLast * 100).rounded())))" : "—", l.metalWeg && l.gpuLast > 0 ? "%" : ""))
        let takt = l.metalWeg && l.ausgabeFPS > 0 ? l.ausgabeFPS : l.signalHz
        zellen.append(("Refresh", takt > 0 && !ohne ? "\(takt)" : "—", takt > 0 && !ohne ? "Hz" : ""))
        zellen.append(("Path", l.weg == "macOS" ? "macOS" : "Direct", l.weg == "VRR" ? "VRR" : ""))
        zellen.append(("Resolution", l.aufloesung.isEmpty ? "—" : l.aufloesung, l.hdr ? "HDR" : "SDR"))
        // GPU-Lastregler (29.11.): Stufe 0 … 4 (0 = alles an), Einheit = was gerade gespart wird
        if l.metalWeg {
            let r = MetalBild.reglerLive
            let kurz = ["full", "MetalFX ≤ window", "MetalFX off", "lighter FG", "smaller flow"]
            zellen.append(("GPU governor", "\(r.stufe)", kurz[max(0, min(kurz.count - 1, r.stufe))]))
            zellen.append(("GPU / frame", r.msJeBild > 0 ? komma(r.msJeBild) : "—", r.msJeBild > 0 ? "ms" : ""))
        }
        }
        if mitZw {
            // Apple (29.11.): Verfahren als Einheit, Rechenzeit je Paar Ø / p95 (wie FrameAmp)
            if let ap = AppleBild.live {
                zellen.append(("Frame gen", "\(l.spielFPS) → \(l.ausgabeFPS)", ap.name.contains("Low-Latency") ? "Apple LL" : "Apple Q"))
                zellen.append(("Interp. Ø/p95", "\(komma(ap.avg))/\(komma(ap.p95))", "ms"))
            } else {
                zellen.append(("Frame gen", "\(l.spielFPS) → \(l.ausgabeFPS)", ""))
                zellen.append(("Motion", l.bewegungMs > 0 ? komma(l.bewegungMs) : "—", l.bewegungMs > 0 ? "ms" : ""))
            }
        }
        // Netz (Remote Play): Mbit/s, Verloren, Ping (sonst der dritte Wert)
        var netz: [(titel: String, zahl: String, einheit: String)] = []
        if l.fern && !l.netz.isEmpty && l.rp == nil {
            var wahl = Array(l.netz.prefix(2))
            if let ping = l.netz.first(where: { $0.titel == "Ping" }) { wahl.append(ping) } else if l.netz.count > 2 { wahl.append(l.netz[2]) }
            netz = wahl.map { z in
                let t = z.wert.split(separator: " ")
                return t.count == 2 ? (z.titel, String(t[0]), String(t[1])) : (z.titel, z.wert, "")
            }
        }
        let reihen = (zellen.count + 1) / 2
        // (10-bit HDR läuft seit 29.11. mit Apple Flow – der Hinweis „HDR · using Apple quality“ ist weg)
        var H: CGFloat = 30 + 1 + 55 + 34 + 49 + 36 + 1 + CGFloat(reihen) * 38 + 6 + 20 + 1
        if !netz.isEmpty { H += 22 + 42 + 1 }
        H += 32
        let farbe = vorgabe ?? punktFarbeNeu(l)
        return bild(W, H, sk) {
            Stil.farbe(0x0E0E0E, 0.9).setFill(); NSRect(x: 0, y: 0, width: W, height: H).fill()
            var y: CGFloat = 12
            // Kopf: Punkt + „ANZEIGE · VOLL“, rechts die Quelle
            livePunkt(P, y + 1, farbe, muster)
            vm("Stats · full", 8, 0.75, x: P + 13, mitteY: y + 4)
            vm(l.quelleName.isEmpty ? (l.fern ? "Remote Play" : "Capture Card") : l.quelleName, 8, 0.45, x: W - P, mitteY: y + 4, ausrichtung: 1)
            y += 18; haar(y, W); y += 1
            // Spiel-Bilder/s (echte Bilder des Spiels), rechts Signal der Karte und Tief 1 %
            y += 12
            vm(l.fern ? "Game · stream" : "Game · fps", 8, 0.45, x: P, mitteY: y + 4)
            var rx = W - P
            let tief = ohne || l.spielTief <= 0 ? "—" : "\(l.spielTief)"
            let b1 = max(vmBreite("1% low", 8), vmBreite(tief, 10))
            vm("1% low", 8, 0.35, x: rx, mitteY: y + 4, ausrichtung: 1)
            vm(tief, 10, 0.8, x: rx, mitteY: y + 13 + 6, ausrichtung: 1)
            rx -= b1 + 16
            if !l.fern {
                let sig = l.signalHz > 0 ? (l.kartenFPS > 0 && l.kartenFPS < l.signalHz * 9 / 10 ? "\(l.kartenFPS)/\(l.signalHz) Hz" : "\(l.signalHz) Hz") : "—"
                vm("Signal", 8, 0.35, x: rx, mitteY: y + 4, ausrichtung: 1)
                vm(sig, 10, 0.8, x: rx, mitteY: y + 13 + 6, ausrichtung: 1)
            }
            y += 13
            wert(ohne ? "–" : "\(l.spielRate)", ohne ? "" : "fps", 26, x: P - 1, oben: y)
            y += 30
            // Spur Spiel-Bilder/s (eine Säule je Sekunde): Einbrüche hell
            y += 2
            let sv = l.spielVerlauf.map(Double.init)
            let sref = max(1, sv.max() ?? 1)
            pixelSpur(sv, x: P, oben: y, breite: 180, hoehe: 22, ref: sref) { $0 < sref * 0.9 }
            y += 22 + 10
            // Verzögerung, rechts Spitze der letzten Minute
            y += 6
            vm(l.rp != nil ? "Latency · net + decode + screen" : "Latency", 8, 0.45, x: P, mitteY: y + 4)
            let spitze = l.latenzVerlauf.max() ?? 0
            vm("Peak", 8, 0.35, x: W - P, mitteY: y + 4, ausrichtung: 1)
            vm(spitze > 0 ? "\(Int(spitze.rounded())) ms" : "—", 10, 0.8, x: W - P, mitteY: y + 13 + 6, ausrichtung: 1)
            y += 13
            let ms = l.rp.map { $0.gesamt(anzeigeMs: l.latenzMs) ?? 0 } ?? l.latenzMs
            wert(ms > 0 && !ohne ? (l.rp != nil ? "≈\(Int(ms.rounded()))" : "\(Int(ms.rounded()))") : "–", ms > 0 && !ohne ? "ms" : "", 26, x: P - 1, oben: y)
            y += 30
            y += 2
            let lv = l.latenzVerlauf
            let median = lv.isEmpty ? 0 : lv.sorted()[lv.count / 2]
            pixelSpur(lv, x: P, oben: y, breite: 180, hoehe: 22, ref: max(30, spitze)) { median > 0 && $0 > median * 1.5 && $0 > median + 5 }
            y += 22 + 12
            haar(y, W); y += 1
            // Raster (zwei Spalten)
            let spalte = (W - 2 * P - 14) / 2
            for (i, z) in zellen.enumerated() {
                let x = P + CGFloat(i % 2) * (spalte + 14), oy = y + CGFloat(i / 2) * 38
                vm(z.titel, 8, 0.45, x: x, mitteY: oy + 10 + 4)
                wert(z.zahl, z.einheit, 15, x: x, oben: oy + 10 + 13, maxBreite: spalte - 30)
            }
            y += CGFloat(reihen) * 38 + 6
            // GPU-Last als Zellenbalken (36 Zellen à 4 pt)
            y += 4
            let an = Int((min(1, max(0, l.gpuLast)) * 36).rounded())
            for i in 0..<36 {
                (i < an && l.metalWeg ? (l.gpuLast > 0.9 ? Stil.warn : Stil.ink(0.85)) : Stil.ink(0.15)).setFill()
                NSRect(x: P + CGFloat(i) * 5, y: y, width: 4, height: 4).fill()
            }
            y += 4 + 12
            if !netz.isEmpty {
                haar(y, W); y += 1
                y += 10
                vm("Network · Remote Play", 8, 0.65, x: P, mitteY: y + 4)
                vm(l.route.replacingOccurrences(of: " · VRR", with: ""), 8, 0.35, x: W - P, mitteY: y + 4, ausrichtung: 1)
                y += 12 + 6
                let sp = (W - 2 * P - 20) / 3
                for (i, z) in netz.enumerated() {
                    let x = P + CGFloat(i) * (sp + 10)
                    vm(z.titel, 8, 0.45, x: x, mitteY: y + 4)
                    wert(z.zahl, z.einheit, 15, x: x, oben: y + 13, maxBreite: sp - 24)
                }
                y += 28 + 8
            }
            // Fuß: Taste I
            haar(y, W); y += 1
            y += 10
            let kf = mono8(8), kg = Zeichnen.groesse("I", kf)
            let kr = NSRect(x: P, y: (y + 6 - kg.height / 2 - 1).rounded(), width: kg.width + 6, height: kg.height + 2)
            Stil.farbe(0xFFFFFF).setFill(); kr.fill()
            Zeichnen.text("I", kf, .black, NSPoint(x: kr.minX + 3, y: kr.minY + 1))
            vm("Collapse", 8, 0.45, x: kr.maxX + 7, mitteY: y + 6)
            // Ein-/Ausklappen: Pixel-Zerfall von unten
            zerfallMaske(NSRect(x: 0, y: 0, width: W, height: H), zelle: 4, p: zerfall) { _, ny in Double(1 - ny) }
        }
    }

    /// Hinweis-Toast (Lautstärke, Wächter, Bildschirmfoto …): flache Fläche, Haarlinie, kleiner quadratischer Punkt
    static func hinweis(_ text: String, art roh: HinweisArt = .auto, skala sk: CGFloat) -> CGImage? {
        var art = roh
        if case .auto = roh { art = HinweisArt.raten(text) }
        let f = Stil.schrift(13)
        var punktF = Stil.farbe(0xF2F2F2)
        var balken: Float?
        switch art {
        case .fehler: punktF = Stil.err
        case .laut(let v): balken = v
        default: break
        }
        let tg = Zeichnen.groesse(text, f)
        let tw = min(tg.width, 720)
        let w = (14 + 6 + 10 + tw + (balken != nil ? 16 + 96 : 0) + 16).rounded(.up), h: CGFloat = 40
        return bild(w, h, sk) {
            Stil.farbe(0x0E0E0E, 0.96).setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
            Stil.ink(0.14).setStroke(); let rp = NSBezierPath(rect: NSRect(x: 0.5, y: 0.5, width: w - 1, height: h - 1)); rp.lineWidth = 1; rp.stroke()
            punktF.setFill(); NSRect(x: 14, y: h / 2 - 3, width: 6, height: 6).fill()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: 30, y: 0, width: tw, height: h)).addClip()
            Zeichnen.text(text, f, Stil.farbe(0xF2F2F2), x: 30, mitteY: h / 2)
            NSGraphicsContext.restoreGraphicsState()
            if let v = balken {
                // Pixel-Spur wie die Regler (PixelSpur, bausteine.swift); über 100 % ist die Spur voll und der Teil über
                // 100 % (Anteil 1 − 1/v) zeigt Schachbrett-Dither in Warnfarbe
                let x = (30 + tw + 16).rounded(), m = (h / 2).rounded()
                let ms = PixelSpur.mass(breite: 96, links: x, mitteY: m, einheit: 1 / sk)
                let a = CGFloat(min(1, max(0, v)))
                let boost: CGFloat? = v > 1 ? 1 / CGFloat(v) : nil
                let arten = PixelSpur.arten(n: ms.n, f: a, a: 0, boost: boost)
                let weiss = Stil.farbe(0xF2F2F2)
                PixelSpur.zeichne(ms, arten, griff: PixelSpur.griffZelle(n: ms.n, f: a, a: 0),
                                  farbe: { arten[$0] == .boost ? Stil.warn : weiss }, aus: 0.16, haar: 1 / sk)
            }
        }
    }
}

private extension NSBezierPath {
    func fill(with c: NSColor) { c.setFill(); fill() }
}

func komma(_ v: Double, _ stellen: Int = 1) -> String {
    String(format: "%.\(stellen)f", v)
}

// MARK: - Anzeige im Bild: Ablauf (Punktsignal, Zahlen-Etikett, Ein-/Ausklappen der vollen Tafel)

/// Steuert, welches Bild die Anzeige gerade zeigt, und spielt die kurzen Pixel-Abläufe (Board H01 C, H02):
/// Ruckler → Punkt zerfällt 0,6 s in flackerndes 3 × 3-Rauschen; Zahlen-Etikett klappt mit I auf (3 s oder solange
/// I gehalten ist) und zerfällt beim Zuklappen; volle Tafel klappt in 240 ms von unten zu bzw. von oben auf.
/// Ein Takt (30 Hz) läuft NUR während eines Ablaufs; sonst wird einmal je Messung (1 s) neu gezeichnet.
/// Bewegung reduziert: kein Flackern (ruhiges Schachbrett-Muster), Klappen sofort.
final class AnzeigeAblauf {
    /// Bild ausgeben (nil = nichts im Bild)
    var ausgeben: (CGImage?) -> Void = { _ in }
    var werte: () -> OverlayLive = { OverlayLive() }
    var skala: () -> CGFloat = { 2 }
    var rechts: () -> Bool = { false }

    private(set) var stufe = 0
    /// das zuletzt ausgegebene Bild ist das Punktsignal (nicht die volle Tafel) – für den Platz unter dem roten Knopf
    private(set) var zeigtPunkt = false
    /// sichtbarer Anteil der vollen Tafel (0 … 1) und Ziel
    private var tafel = 0.0
    /// Anteil des Zahlen-Etiketts (0 … 1)
    private var zahlen = 0.0
    private var zahlenBis = 0.0
    var gehalten = false { didSet { if gehalten != oldValue { if !gehalten { zahlenBis = max(zahlenBis, CACurrentMediaTime() + 0.4) }; starte() } } }
    private var rucklerAb = 0.0, rucklerBis = 0.0
    private var takt: Timer?
    private var letzterTick = 0.0

    private var ruhig: Bool { Bewegung.ruhig }

    // Punktsignal nur bei Problemen (29.11., Nutzerwunsch): das grüne Quadrat blieb sonst dauernd im Bild.
    // Jetzt: im Punkt-Modus unsichtbar, solange alles gut läuft. Gelb/rot erscheint es bei verlorenen Bildern (Karte unter
    // der Signalrate, gehäufte Ruckler), Signalverlust und hoher Verzögerung – und verschwindet 3 s nachdem es wieder passt.
    // Im offenen Tab-Menü, in der vollen Tafel und mit gehaltenem I ist es immer da (dort grün, wenn alles gut ist).
    /// Tab-Menü offen (overlay.swift setzt es)
    /// 1.12. (Nutzer): im offenen Tab-Menü geht nur die volle Tafel kurz weg und kommt beim Schließen wieder
    static var menueOffen = false { didSet { if menueOffen != oldValue { aktiv?.menueGewechselt() } } }
    func menueGewechselt() { if ruhig { tafel = tafelZiel }; starte(); zeichne() }
    private var tafelZiel: Double { stufe == 2 && !AnzeigeAblauf.menueOffen ? 1 : 0 }
    private static weak var aktiv: AnzeigeAblauf?
    init() { AnzeigeAblauf.aktiv = self }
    private var rucklerZeiten: [Double] = []
    private var problemSeit = 0.0, gutSeit = 0.0, hatteBild = 0.0
    private var problem: Ton = .ok
    /// bewerten (einmal je Messung bzw. je Zeichnen): .ok / .mittel (gelb) / .err (rot)
    private func bewerte(_ l: OverlayLive, _ t: Double) -> Ton {
        let ohne = l.wartet || l.kartenFPS == 0
        if !ohne { hatteBild = t }
        if ohne { return hatteBild > 0 && t - hatteBild < 20 ? .err : .ok }   // Signal weg (danach übernimmt der Status-Bildschirm)
        var ton = Ton.ok
        // Bilder verloren: Karte liefert deutlich weniger als ihr Signal
        if l.signalHz > 0 && !l.fern {
            let anteil = Double(l.kartenFPS) / Double(l.signalHz)
            if anteil < 0.75 { return .err }
            if anteil < 0.92 { ton = .mittel }
        }
        // Remote Play (1.12.): Verbindung zählt – Verlust > 2 % oder Ping > 40 ms gelb, > 5 % / > 80 ms rot
        if let rp = l.rp {
            if rp.ton == .err { return .err }
            if rp.ton == .mittel { ton = .mittel }
        }
        // Verzögerung: mit Zwischenbildern liegt sie naturgemäß höher
        let ms = l.latenzMs, mitZw = l.zwischenbilderAktiv && l.metalWeg
        if ms > 0 {
            if ms >= (mitZw ? 130 : 70) { return .err }
            if ms >= (mitZw ? 90 : 40) { ton = .mittel }
        }
        // Ruckler gehäuft: mindestens 2 in 4 s
        rucklerZeiten.removeAll { t - $0 > 4 }
        if rucklerZeiten.count >= 3 { return .err }
        if rucklerZeiten.count >= 2 { ton = .mittel }
        return ton
    }
    /// Problem mit etwas Geduld: erst nach 1 s Dauer zeigen (rot sofort), 3 s nach dem letzten Problem wieder verbergen
    private func problemJetzt(_ l: OverlayLive) -> Ton {
        let t = CACurrentMediaTime()
        let ton = bewerte(l, t)
        if ton == .ok {
            if gutSeit == 0 { gutSeit = t }
            problemSeit = 0
            if t - gutSeit >= 3 { problem = .ok }
        } else {
            gutSeit = 0
            if problemSeit == 0 { problemSeit = t }
            // rot sofort, gelb nach 1 s; ein rotes Problem bleibt rot, bis es 3 s gut war
            if ton == .err { problem = .err }
            else if problem == .ok && t - problemSeit >= 1 { problem = .mittel }
        }
        return problem
    }
    private func farbe(_ p: Ton) -> NSColor? { p == .err ? Stil.rot : (p == .mittel ? Stil.warn : nil) }

    func setzeStufe(_ neu: Int) {
        let alt = stufe
        stufe = max(0, min(2, neu))
        if ruhig { tafel = tafelZiel }
        if stufe == 1 && alt != 1 { zeigeZahlen() }   // beim Wechsel auf Punkt kurz die Zahlen zeigen
        if stufe != 1 { zahlen = stufe == 2 ? 0 : zahlen; if stufe == 2 { zahlenBis = 0 } }
        starte()
        zeichne()
    }
    /// Zahlen-Etikett kurz aufklappen (Punkt-Modus)
    func zeigeZahlen(_ sekunden: Double = 3) {
        zahlenBis = CACurrentMediaTime() + sekunden
        starte()
    }
    /// Ruckler erkannt (Bildzeit-Spitze, verlorene Bilder, Sprung der Verzögerung)
    func ruckler() {
        guard stufe > 0 else { return }
        let t = CACurrentMediaTime()
        rucklerZeiten.append(t); if rucklerZeiten.count > 20 { rucklerZeiten.removeFirst() }
        if t > rucklerBis { rucklerAb = t }
        rucklerBis = t + 0.6
        starte()
    }
    /// neue Werte (einmal je Messung)
    func aktualisiere() { if takt == nil { zeichne() } }

    private var laeuftAblauf: Bool {
        let t = CACurrentMediaTime()
        let zahlenZiel = stufe == 1 && (gehalten || t < zahlenBis) ? 1.0 : 0.0
        return abs(tafel - tafelZiel) > 0.001 || abs(zahlen - zahlenZiel) > 0.001 || t < rucklerBis || (stufe == 1 && t < zahlenBis)
    }
    private func starte() {
        guard takt == nil, laeuftAblauf else { return }
        letzterTick = CACurrentMediaTime()
        let tm = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(tm, forMode: .common)
        takt = tm
    }
    private func tick() {
        let t = CACurrentMediaTime(), dt = min(0.1, t - letzterTick); letzterTick = t
        let zahlenZiel = stufe == 1 && (gehalten || t < zahlenBis) ? 1.0 : 0.0
        if ruhig { tafel = tafelZiel; zahlen = zahlenZiel }
        else {
            tafel = tafel < tafelZiel ? min(tafelZiel, tafel + dt / 0.24) : max(tafelZiel, tafel - dt / 0.24)
            // Etikett: auf in 120 ms, zu (Zerfall) in 240 ms
            zahlen = zahlen < zahlenZiel ? min(zahlenZiel, zahlen + dt / 0.12) : max(zahlenZiel, zahlen - dt / 0.24)
        }
        zeichne()
        if !laeuftAblauf { takt?.invalidate(); takt = nil; zeichne() }
    }

    /// 3 × 3-Muster des Punkts: nil = voll. Ruckler: zufälliges Rauschen, das sich in 0,6 s wieder schließt
    private func muster() -> [Bool]? {
        let t = CACurrentMediaTime()
        guard t < rucklerBis else { return nil }
        if ruhig { return [true, false, true, false, true, false, true, false, true] }
        let f = max(0, min(1, (t - rucklerAb) / max(0.001, rucklerBis - rucklerAb)))
        let dichte = 0.3 + 0.7 * f * f
        var m = (0..<9).map { _ in Double.random(in: 0..<1) < dichte }
        if !m.contains(true) { m[4] = true }
        return m
    }

    private func zeichne() {
        let l = werte(), sk = skala()
        let p = stufe > 0 ? problemJetzt(l) : .ok
        zeigtPunkt = !(tafel > 0.001) && stufe == 1
        if tafel > 0.001 {
            ausgeben(Tafeln.vollTafel(l, skala: sk, muster: muster(), zerfall: 1 - tafel, farbe: farbe(p)))
        } else if stufe == 1 {
            // nur bei Problemen, im offenen Tab-Menü oder mit aufgeklappten Zahlen (I) – sonst nichts im Bild
            let offen = zahlen > 0.001 || gehalten || AnzeigeAblauf.menueOffen
            guard offen || p != .ok else { ausgeben(nil); return }
            ausgeben(Tafeln.punktsignal(l, skala: sk, rechts: rechts(), muster: muster(), zahlen: zahlen, farbe: farbe(p)))
        } else if stufe == 2 {
            // Tafel kommt gerade erst (Anteil 0): noch nichts zeigen
            ausgeben(nil)
        } else {
            ausgeben(nil)
        }
    }
}
