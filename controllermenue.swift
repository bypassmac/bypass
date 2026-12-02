// controllermenue.swift – Bypass-Menüs mit dem Controller bedienen (Startbildschirm, Tab-Menü, Einstellungen).
// Steuerkreuz/linker Stick bewegen den Fokus (nächstes Bedienteil in der Richtung), A/Kreuz wählt, B/Kreis geht zurück,
// Options/Menü öffnet und schließt das Tab-Menü. Nur solange ein Bypass-Menü offen ist; dann bekommt die Konsole bei
// Remote Play einen ruhenden Controller (FernController fragt `ControllerMenue.menueOffen`). Ohne offenes Menü geht bei
// Remote Play alles wie bisher an die Konsole – das Tab-Menü öffnet dort Options + Share zusammen (Menü + Ansicht);
// diese beiden Drücke schluckt FernController, das Spiel sieht sie nie.
// Fokus im Raster-Look (28.11.): 1 pt weiße Linie 2 pt innen am Bedienteil, in Differenz-Mischung (auf invertierten Teilen
// schwarz); erst sichtbar, wenn der Controller benutzt wird, und weg, sobald sich die Maus bewegt.
import AppKit
import CoreImage
import GameController
import Synchronization

/// Bedienteil, das mehr kann als „A = klicken“ (Segmente, Regler, Auswahllisten)
protocol ControllerBedienbar: AnyObject {
    func controllerA()
    /// links (−1) / rechts (+1); true = verbraucht (sonst wandert der Fokus weiter)
    func controllerSeite(_ richtung: Int) -> Bool
}

/// Menü mit Ebenen (Einstellungen): was B/Kreis zuerst tut
enum ControllerZurueckSchritt { case erledigt, fokus(NSView), schliessen }
protocol ControllerZurueck: AnyObject {
    func controllerZurueck(fokus: NSView?) -> ControllerZurueckSchritt
}

/// Fokus über dem gewählten Bedienteil (fängt keine Maus): 1 pt Linie, 2 pt innen
private final class FokusRing: Flipped {
    var radius: CGFloat = 0
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.compositingFilter = CIFilter(name: "CIDifferenceBlendMode")   // Weiß auf Weiß wird Schwarz
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func draw(_ r: NSRect) {
        Raster.mitHaar(self) { Raster.rahmen(bounds.insetBy(dx: 2, dy: 2), .white) }
    }
}

final class ControllerMenue {
    /// 1 = ein Bypass-Menü ist offen (wird vom Controller-Faden des Remote Play gelesen)
    static let offen = Atomic<Int>(0)
    static var menueOffen: Bool { offen.load(ordering: .relaxed) == 1 }
    static var geteilt: ControllerMenue?

    /// aktuelles Bypass-Menü oder nil
    private let wurzel: () -> NSView?
    private let zurueck: () -> Void
    private let menueTaste: () -> Void
    private let fernLaeuft: () -> Bool

    private weak var aktWurzel: NSView?
    private weak var fokus: NSView?
    private var fokusPunkt: NSPoint?
    private let ring = FokusRing(frame: .zero)
    private var sichtbar = false
    private var takt: Timer?
    private var wiederholung: Timer?
    private var gehalten: (Int, Int)?
    private var steuerkreuz: (Int, Int) = (0, 0)
    private var stick: (Int, Int) = (0, 0)
    private var optionsNr = 0
    private var beobachter: [NSObjectProtocol] = []

    init(wurzel: @escaping () -> NSView?, zurueck: @escaping () -> Void, menueTaste: @escaping () -> Void, fernLaeuft: @escaping () -> Bool) {
        self.wurzel = wurzel; self.zurueck = zurueck; self.menueTaste = menueTaste; self.fernLaeuft = fernLaeuft
        let nc = NotificationCenter.default
        beobachter.append(nc.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] n in
            if let c = n.object as? GCController { self?.verbinde(c) }
        })
        GCController.controllers().forEach { verbinde($0) }
        takt = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.pruefe() }
    }

    // MARK: Controller (Element-Handler: der Gesamt-Handler gehört dem Remote Play)

    private func verbinde(_ c: GCController) {
        guard let g = c.extendedGamepad else { return }
        g.buttonA.pressedChangedHandler = { [weak self] _, _, an in if an { DispatchQueue.main.async { self?.a() } } }
        g.buttonB.pressedChangedHandler = { [weak self] _, _, an in if an { DispatchQueue.main.async { self?.b() } } }
        g.buttonMenu.pressedChangedHandler = { [weak self] _, _, an in DispatchQueue.main.async { self?.options(an) } }
        g.dpad.valueChangedHandler = { [weak self] _, x, y in
            let r = (x > 0.5 ? 1 : (x < -0.5 ? -1 : 0), y > 0.5 ? -1 : (y < -0.5 ? 1 : 0))
            DispatchQueue.main.async { self?.steuerkreuz = r; self?.richtungNeu() }
        }
        g.leftThumbstick.valueChangedHandler = { [weak self] _, x, y in
            DispatchQueue.main.async {
                guard let self else { return }
                // Schwelle mit Abstand: rein ab 0,6, raus unter 0,35
                func achse(_ v: Float, _ alt: Int) -> Int { v > (alt == 1 ? 0.35 : 0.6) ? 1 : (v < (alt == -1 ? -0.35 : -0.6) ? -1 : 0) }
                var r = (achse(x, self.stick.0), -achse(y, -self.stick.1))
                if r.0 != 0 && r.1 != 0 { if abs(x) > abs(y) { r.1 = 0 } else { r.0 = 0 } }
                if r != self.stick { self.stick = r; self.richtungNeu() }
            }
        }
    }

    private func richtungNeu() {
        let r = steuerkreuz != (0, 0) ? steuerkreuz : stick
        guard r != (0, 0) else { gehalten = nil; wiederholung?.invalidate(); wiederholung = nil; return }
        if let g = gehalten, g == r { return }
        gehalten = r
        bewege(r)
        wiederholung?.invalidate()
        wiederholung = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { [weak self] _ in
            self?.wiederholung = Timer.scheduledTimer(withTimeInterval: 0.13, repeats: true) { [weak self] _ in
                guard let self, let g = self.gehalten else { return }
                self.bewege(g)
            }
        }
    }

    // MARK: Tasten

    private func a() {
        guard let w = aktuelleWurzel() else { return }
        // offenes Aufklappmenü: A wählt die markierte Zeile
        if let m = Menue.offen { m.waehleFokus(); return }
        guard sichtbar, let v = gueltigerFokus(w) else { zeigeStart(w); return }
        if let c = v as? ControllerBedienbar { c.controllerA() }
        else if let k = v as? KlickSteuer, k.an {
            k.gedrueckt = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { k.gedrueckt = false; k.ausloesen() }
        }
    }

    private func b() {
        guard let w = aktuelleWurzel() else { return }
        // Einstellungen: erst eine Ebene zurück (Liste zu, Eingabe beenden, Fokus in die Seitenleiste), erst oben schließen
        if let z = w as? ControllerZurueck {
            switch z.controllerZurueck(fokus: sichtbar ? gueltigerFokus(w) : nil) {
            case .erledigt: return
            case .fokus(let v): sichtbar = true; setzeFokus(v, w); return
            case .schliessen: break
            }
        }
        zurueck()
    }

    private func options(_ gedrueckt: Bool) {
        optionsNr += 1
        guard gedrueckt else { return }
        // gehört zur Kombination Options + Share (die öffnet/schließt schon selbst)
        if fernLaeuft() && (CACurrentMediaTime() - letzteKombi < 0.4 || (GCController.current?.extendedGamepad?.buttonOptions?.isPressed ?? false)) { return }
        if aktuelleWurzel() != nil || !fernLaeuft() { letzteOptions = CACurrentMediaTime(); menueTaste(); return }
        // Remote Play ohne offenes Menü: Options gehört dem Spiel – das Tab-Menü öffnet Options + Share (kombination())
    }

    private var letzteKombi = 0.0, letzteOptions = 0.0
    /// Options + Share zusammen gedrückt (FernController, auch Xbox-Remote): Tab-Menü öffnen/schließen
    func kombination() {
        letzteKombi = CACurrentMediaTime()
        // Options kam zuerst und hat das Menü eben schon umgeschaltet
        guard fernLaeuft(), CACurrentMediaTime() - letzteOptions > 0.4 else { return }
        menueTaste()
    }

    // MARK: Fokus

    private func aktuelleWurzel() -> NSView? {
        guard let w = wurzel(), w.window != nil, !w.isHiddenOrHasHiddenAncestor else { return nil }
        return w
    }

    /// alle Bedienteile im Menü, sichtbar und bedienbar
    private func kandidaten(_ w: NSView) -> [NSView] {
        var aus: [NSView] = []
        func gehe(_ v: NSView) {
            if v === ring || v.isHidden || v.alphaValue < 0.05 { return }
            if v is KlickSteuer || v is ControllerBedienbar {
                if (v as? Steuer)?.an ?? true, v.bounds.width > 2, v.bounds.height > 2 { aus.append(v) }
                return
            }
            v.subviews.forEach(gehe)
        }
        w.subviews.forEach(gehe)
        return aus
    }

    private func rahmen(_ v: NSView, in w: NSView) -> NSRect { v.convert(v.bounds, to: w) }

    private func gueltigerFokus(_ w: NSView) -> NSView? {
        if let f = fokus, f.window != nil, f.isDescendant(of: w), !f.isHiddenOrHasHiddenAncestor, (f as? Steuer)?.an ?? true { return f }
        // nach einem Neuaufbau (Einstellungen): das Bedienteil an derselben Stelle nehmen
        guard let p = fokusPunkt else { return nil }
        let alle = kandidaten(w)
        let n = alle.min { a, b in
            let ra = rahmen(a, in: w), rb = rahmen(b, in: w)
            return hypot(ra.midX - p.x, ra.midY - p.y) < hypot(rb.midX - p.x, rb.midY - p.y)
        }
        if let n { setzeFokus(n, w) }
        return n
    }

    private func zeigeStart(_ w: NSView) {
        sichtbar = true
        if let f = gueltigerFokus(w) { setzeFokus(f, w); return }
        let unten: CGFloat = w.isFlipped ? 1 : -1
        let alle = kandidaten(w)
        if let erst = alle.min(by: { a, b in
            let ra = rahmen(a, in: w), rb = rahmen(b, in: w)
            let ya = ra.midY * unten, yb = rb.midY * unten
            return abs(ya - yb) > 8 ? ya < yb : ra.midX < rb.midX
        }) { setzeFokus(erst, w) }
    }

    /// Maus bewegt: der Fokus verschwindet (Schweben übernimmt), bleibt aber gemerkt für den nächsten Controller-Druck
    func mausBewegt() {
        guard sichtbar else { return }
        sichtbar = false; ring.removeFromSuperview()
    }

    private func setzeFokus(_ v: NSView, _ w: NSView) {
        Steuer.schwebenWeg()   // Fokus und Schweben nie doppelt
        fokus = v
        if v.enclosingScrollView != nil { v.scrollToVisible(v.bounds.insetBy(dx: 0, dy: -18)) }
        let r = rahmen(v, in: w)
        fokusPunkt = NSPoint(x: r.midX, y: r.midY)
        zeigeRing(w)
    }

    private func bewege(_ r: (Int, Int)) {
        guard let w = aktuelleWurzel() else { return }
        if let m = Menue.offen { if r.1 != 0 { m.bewege(r.1) }; return }
        guard sichtbar, let f = gueltigerFokus(w) else { zeigeStart(w); return }
        // Segment, Regler, Auswahl: links/rechts ändern zuerst den Wert
        if r.1 == 0, let c = f as? ControllerBedienbar, c.controllerSeite(r.0) { return }
        let a = rahmen(f, in: w)
        let unten: CGFloat = w.isFlipped ? 1 : -1
        var best: (NSView, CGFloat)?
        for c in kandidaten(w) where c !== f {
            let b = rahmen(c, in: w)
            let haupt: CGFloat, neben: CGFloat
            if r.0 != 0 {
                haupt = (b.midX - a.midX) * CGFloat(r.0)
                neben = max(0, max(a.minY, b.minY) - min(a.maxY, b.maxY))   // Abstand der Höhenbereiche
            } else {
                haupt = (b.midY - a.midY) * CGFloat(r.1) * unten
                neben = max(0, max(a.minX, b.minX) - min(a.maxX, b.maxX))
            }
            guard haupt > 4 else { continue }
            let kosten = haupt + neben * 3 + (neben > 0 ? 24 : 0)
            if best == nil || kosten < best!.1 { best = (c, kosten) }
        }
        if let (n, _) = best { setzeFokus(n, w) }
    }

    private func zeigeRing(_ w: NSView) {
        guard sichtbar, let f = fokus, f.window != nil else { ring.removeFromSuperview(); return }
        var r = rahmen(f, in: w)
        // nicht über den sichtbaren Teil einer Scroll-Liste hinaus
        if let sv = f.enclosingScrollView { r = r.intersection(sv.convert(sv.bounds, to: w)) }
        if r.isEmpty { ring.removeFromSuperview(); return }
        ring.frame = r
        if ring.superview !== w || w.subviews.last !== ring { w.addSubview(ring, positioned: .above, relativeTo: nil) }
    }

    /// 10 × je Sekunde: Menü offen? Fokus/Ring nachführen
    private func pruefe() {
        let w = aktuelleWurzel()
        ControllerMenue.offen.store(w != nil ? 1 : 0, ordering: .relaxed)
        if w !== aktWurzel {
            aktWurzel = w; fokus = nil; fokusPunkt = nil; sichtbar = false
            ring.removeFromSuperview()
            return
        }
        guard let w, sichtbar else { return }
        _ = gueltigerFokus(w)
        zeigeRing(w)
    }
}

extension ControllerMenue {
    /// nur für Vorschau-Bilder: Fokusring um ein Bedienteil
    static func vorschauRing(um v: NSView, in w: NSView) {
        let r = v.convert(v.bounds, to: w)
        let ring = FokusRing(frame: r)
        w.addSubview(ring, positioned: .above, relativeTo: nil)
    }
}

extension App {
    /// einmal beim Start
    func controllerMenueEinrichten() {
        ControllerMenue.geteilt = ControllerMenue(
            wurzel: { [weak self] in
                guard let self, self.intro == nil, self.erststart?.grundDa ?? true else { return nil }
                if let s = self.setup { return s }
                if self.overlay.feldOffen { return self.overlay.einstellungsFenster }
                if let m = self.overlay.menue { return m }
                return self.startwahl
            },
            // B / ○ wie Esc: eine Ebene zurück; Options + Share wie Tab (zuletzt Gedrücktes gewinnt)
            zurueck: { [weak self] in self?.tasteEsc(von: "Controller B") },
            menueTaste: { [weak self] in self?.tasteTab(von: "Controller Menü") },
            fernLaeuft: { [weak self] in self?.fern != nil || self?.xbox != nil })
    }
}
