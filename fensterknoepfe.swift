// fensterknoepfe.swift – eckiges Hauptfenster (26.11.): randloses NSWindow ohne die runden macOS-Ecken und
// drei kleine eckige Fensterknöpfe im Raster-Look (×, −, ⤢) oben links statt der Ampel.
// Vollbild: wie SDL – für die Dauer des Vollbilds wird das Fenster kurz zu „titled + fullSizeContentView“
// (macOS' Vollbild-Spaces sind für randlose Fenster unzuverlässig), danach wieder randlos.
import AppKit

// MARK: - Fenster

final class BypassFenster: NSWindow {
    /// randlos, aber zieh-, verkleiner- und schließbar
    static let randlos: NSWindow.StyleMask = [.borderless, .resizable, .miniaturizable, .closable]
    /// nur während des Vollbilds (und des Übergangs hinein/hinaus)
    static let mitTitel: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: BypassFenster.randlos, backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: self, queue: .main) { [weak self] _ in self?.titelFuerVollbild() }
        nc.addObserver(forName: NSWindow.didExitFullScreenNotification, object: self, queue: .main) { [weak self] _ in self?.wiederRandlos() }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// vor dem Vollbild: Titelleiste (unsichtbar, ohne Ampel) – der Inhalt bleibt dank fullSizeContentView gleich groß
    private func titelFuerVollbild() {
        guard !styleMask.contains(.titled) else { return }
        styleMask = BypassFenster.mitTitel
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { standardWindowButton(b)?.isHidden = true }
    }
    /// nach dem Vollbild (und wenn es nicht klappt: App.windowDidFailToEnterFullScreen) wieder randlos
    func wiederRandlos() {
        guard !styleMask.contains(.fullScreen), styleMask.contains(.titled) else { return }
        let r = frame
        styleMask = BypassFenster.randlos
        if frame != r { setFrame(r, display: true) }
    }
    override func toggleFullScreen(_ sender: Any?) {
        if !styleMask.contains(.fullScreen) { titelFuerVollbild() }
        super.toggleFullScreen(sender)
    }

    /// Esc (und ⌘.) verlassen das Vollbild nie – Bypass entscheidet selbst (App.taste); raus nur mit F, ⤢ oder ⌃⌘F
    override func cancelOperation(_ sender: Any?) {}

    // randlose Fenster ignorieren ⌘W / ⌘M sonst (sie haben keine Knöpfe dafür)
    override func performClose(_ sender: Any?) {
        if let d = delegate, d.responds(to: #selector(NSWindowDelegate.windowShouldClose(_:))), d.windowShouldClose?(self) == false { return }
        close()
    }
    override func performMiniaturize(_ sender: Any?) {
        guard !styleMask.contains(.fullScreen) else { NSSound.beep(); return }
        miniaturize(sender)
    }
    override func validateMenuItem(_ m: NSMenuItem) -> Bool {
        switch m.action {
        case #selector(performClose(_:)): return true
        case #selector(performMiniaturize(_:)): return !styleMask.contains(.fullScreen)
        default: return super.validateMenuItem(m)
        }
    }
}

// MARK: - Knöpfe

/// ein Knopf: schwarz, Haarlinie, keine Ecken; Ruhe = zurückhaltend, Schweben = klarer, Drücken = invertiert
final class FensterKnopf: KlickSteuer {
    enum Art { case schliessen, ablegen, vollbild }
    let art: Art
    /// Maus über der ganzen Gruppe → alle drei etwas klarer
    var gruppeSchwebt = false { didSet { if gruppeSchwebt != oldValue { needsDisplay = true } } }
    static let mass: CGFloat = 12   // wie die macOS-Ampel
    init(_ art: Art, _ tipp: String) {
        self.art = art
        super.init(frame: NSRect(x: 0, y: 0, width: FensterKnopf.mass, height: FensterKnopf.mass))
        translatesAutoresizingMaskIntoConstraints = true
        toolTip = tipp
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel(tipp)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }
    /// Farben wie die macOS-Ampel, aber quadratisch (28.11.); Zeichen nur, wenn die Maus über der Gruppe ist
    private var grundFarbe: NSColor {
        switch art {
        case .schliessen: return NSColor(srgbRed: 1.0, green: 0.373, blue: 0.341, alpha: 1)   // #FF5F57
        case .ablegen: return NSColor(srgbRed: 0.996, green: 0.737, blue: 0.180, alpha: 1)    // #FEBC2E
        case .vollbild: return NSColor(srgbRed: 0.157, green: 0.784, blue: 0.251, alpha: 1)   // #28C840
        }
    }
    override func zeichne() {
        let b = bounds
        let gedrueckt = self.gedrueckt && schwebt
        var f = grundFarbe
        if gedrueckt { f = f.blended(withFraction: 0.25, of: .black) ?? f }
        f.setFill(); b.fill()
        guard gruppeSchwebt || schwebt else { return }
        NSColor.black.withAlphaComponent(0.55).setStroke()
        // Zeichen als Haarlinien (Ansicht ist gespiegelt: y wächst nach unten)
        let p = NSBezierPath(); p.lineWidth = 1; p.lineCapStyle = .square
        let m = b.midX, n = b.midY, d: CGFloat = 2.5
        switch art {
        case .schliessen:
            p.move(to: NSPoint(x: m - d, y: n - d)); p.line(to: NSPoint(x: m + d, y: n + d))
            p.move(to: NSPoint(x: m + d, y: n - d)); p.line(to: NSPoint(x: m - d, y: n + d))
        case .ablegen:
            p.lineCapStyle = .butt
            p.move(to: NSPoint(x: m - 3, y: n + 0.5)); p.line(to: NSPoint(x: m + 3, y: n + 0.5))
        case .vollbild:
            p.lineCapStyle = .butt
            p.move(to: NSPoint(x: m - d, y: n + d)); p.line(to: NSPoint(x: m + d, y: n - d))
            p.move(to: NSPoint(x: m + 0.5, y: n - 3)); p.line(to: NSPoint(x: m + 3, y: n - 3)); p.line(to: NSPoint(x: m + 3, y: n - 0.5))
            p.move(to: NSPoint(x: m - 3, y: n + 0.5)); p.line(to: NSPoint(x: m - 3, y: n + 3)); p.line(to: NSPoint(x: m - 0.5, y: n + 3))
        }
        p.stroke()
    }
}

/// die drei Knöpfe nebeneinander
final class FensterKnopfLeiste: Flipped {
    static let abstand: CGFloat = 6, rand: CGFloat = 10
    let schliessen = FensterKnopf(.schliessen, "Close (⌘W)")
    let ablegen = FensterKnopf(.ablegen, "Minimize (⌘M)")
    let vollbild = FensterKnopf(.vollbild, "Full screen (F)")
    var knoepfe: [FensterKnopf] { [schliessen, ablegen, vollbild] }
    private var spur: NSTrackingArea?
    init() {
        let s = FensterKnopf.mass, a = FensterKnopfLeiste.abstand
        super.init(frame: NSRect(x: 0, y: 0, width: 3 * s + 2 * a, height: s))
        wantsLayer = true
        for (i, k) in knoepfe.enumerated() { k.frame.origin = NSPoint(x: CGFloat(i) * (s + a), y: 0); addSubview(k) }
        // etwas großzügiger als die Knöpfe, damit die Gruppe schon beim Annähern klarer wird
        let t = NSTrackingArea(rect: bounds.insetBy(dx: -6, dy: -6), options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(t); spur = t
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseEntered(with e: NSEvent) { knoepfe.forEach { $0.gruppeSchwebt = true } }
    override func mouseExited(with e: NSEvent) { knoepfe.forEach { $0.gruppeSchwebt = false } }
    /// Lücken zwischen den Knöpfen gehören nicht zum Ziehbereich
    override func hitTest(_ p: NSPoint) -> NSView? {
        let h = super.hitTest(p)
        return h === self ? nil : h
    }
}

// MARK: - Ein- und Ausblenden

/// zeigt die Knöpfe im Fenster-Modus, sobald sich die Maus im Fenster bewegt (auch wenn Bypass nicht vorne ist),
/// blendet sie nach 2,5 s Ruhe oder beim Verlassen aus und nimmt sie dann aus dem Fenster (keine Ansicht über dem Bild).
/// Im Vollbild gibt es sie nicht.
final class FensterKnopfSteuerung: NSResponder {
    let leiste = FensterKnopfLeiste()
    private weak var wirt: NSView?
    private var ruhe: Timer?
    private var gen = 0
    private(set) var sichtbar = false
    /// Vollbild-Knopf (App.schalteVollbild)
    var vollbild: (() -> Void)?
    /// true = Leiste gerade nicht zeigen (1.12., Nutzer: auf dem ersten Bildschirm – Einrichtung – störte sie, ging nicht weg)
    var gesperrt: (() -> Bool)?

    init(wirt: NSView) {
        self.wirt = wirt
        super.init()
        wirt.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        leiste.schliessen.klick = { [weak self] in self?.wirt?.window?.performClose(nil) }
        leiste.ablegen.klick = { [weak self] in self?.wirt?.window?.performMiniaturize(nil) }
        leiste.vollbild.klick = { [weak self] in
            self?.verberge(animiert: false)
            if let v = self?.vollbild { v() } else { self?.wirt?.window?.toggleFullScreen(nil) }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    private var imVollbild: Bool { wirt?.window?.styleMask.contains(.fullScreen) ?? true }

    override func mouseMoved(with e: NSEvent) { zeige() }
    override func mouseEntered(with e: NSEvent) { zeige() }
    override func mouseExited(with e: NSEvent) {
        ruhe?.invalidate()
        ruhe = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in self?.pruefe() }
    }

    func zeige() {
        guard let w = wirt, !imVollbild, gesperrt?() != true else { if sichtbar { verberge(animiert: false) }; return }
        ruhe?.invalidate()
        ruhe = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in self?.pruefe() }
        let neu = leiste.superview !== w
        if neu || w.subviews.last !== leiste {
            leiste.autoresizingMask = [.maxXMargin, .minYMargin]
            w.addSubview(leiste, positioned: .above, relativeTo: nil)
        }
        leiste.frame.origin = NSPoint(x: FensterKnopfLeiste.rand, y: w.bounds.height - FensterKnopfLeiste.rand - leiste.frame.height)
        guard !sichtbar else { return }
        sichtbar = true; gen += 1
        if neu { leiste.alphaValue = 0 }
        if Stil.ruhig { leiste.alphaValue = 1; return }
        NSAnimationContext.runAnimationGroup { c in c.duration = 0.18; c.timingFunction = CAMediaTimingFunction(name: .easeOut); leiste.animator().alphaValue = 1 }
    }
    /// nach Ruhe/Verlassen: bleibt, solange die Maus über den Knöpfen steht oder einer gedrückt ist
    private func pruefe() {
        guard sichtbar else { return }
        if let w = wirt, let f = w.window, !imVollbild {
            let p = w.convert(f.mouseLocationOutsideOfEventStream, from: nil)
            if leiste.frame.insetBy(dx: -8, dy: -8).contains(p) || leiste.knoepfe.contains(where: { $0.gedrueckt }) {
                ruhe?.invalidate()
                ruhe = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in self?.pruefe() }
                return
            }
        }
        verberge()
    }
    func verberge(animiert: Bool = true) {
        ruhe?.invalidate(); ruhe = nil
        guard sichtbar else { return }
        sichtbar = false; gen += 1
        let g = gen
        guard animiert && !Stil.ruhig else { leiste.removeFromSuperview(); return }
        NSAnimationContext.runAnimationGroup({ c in c.duration = 0.35; c.timingFunction = CAMediaTimingFunction(name: .easeIn); leiste.animator().alphaValue = 0 },
                                             completionHandler: { [weak self] in guard let self, self.gen == g else { return }; self.leiste.removeFromSuperview() })
    }
}
