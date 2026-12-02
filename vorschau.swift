// vorschau.swift – rendert alle Fenster und Reiter als PNG, ohne Fenster, Kamera oder Karte:
// Bypass.app/Contents/MacOS/Bypass --vorschau <Ordner>
import AppKit
import CoreImage

/// Attrappen-Daten mit typischen Werten (Capture Card, 4K60 HDR, Direktweg)
final class VorschauDaten: OverlayDaten {
    var metalDa = true
    var quelle = "Capture card · Direct · 3840×2160 · 60 Hz · NV12 · HDR"
    var geraete: [(id: String, name: String)] = [(id: "direkt", name: "Capture card (direct)")]
    var geraetID: String? = "direkt"
    func setzeGeraet(_ id: String) {}
    func neuVerbinden() {}
    var karteStartetNeu = false
    func karteNeuStarten(_ fertig: @escaping (Bool, String) -> Void) {}
    var modusListe: [OverlayModus] = [
        OverlayModus(schluessel: "1920x1080@120/NV12", aufloesung: "1920×1080", fps: 120, format: "NV12 (4:2:0)"),
        OverlayModus(schluessel: "1920x1080@60/NV12", aufloesung: "1920×1080", fps: 60, format: "NV12 (4:2:0)"),
        OverlayModus(schluessel: "2560x1440@120/NV12", aufloesung: "2560×1440", fps: 120, format: "NV12 (4:2:0)"),
        OverlayModus(schluessel: "3840x2160@60/NV12", aufloesung: "3840×2160", fps: 60, format: "NV12 (4:2:0)"),
        OverlayModus(schluessel: "3840x2160@30/P010", aufloesung: "3840×2160", fps: 30, format: "P010 (10-bit)"),
    ]
    var modusSchluessel: String? = "3840x2160@60/NV12"
    func setzeModus(_ schluessel: String) {}
    var kartentest = KartentestAnzeige()
    func kartentestStarten() {}
    func kartentestAbbrechen() {}
    var direktMoeglich = true
    var direktVersuch = false
    var direktZustand: String? = nil
    var darstellung = "metal-auto"
    var bildkurve = "2.2"
    var farbbereich = "auto"
    var erkannterBereich = "begrenzt"
    var debanding = true
    var farbraum = "srgb"
    var hdr10 = true
    var hdrWeiss: Float = 203
    var direkt = true
    var hochskalierung = "normal"
    var hochZiel = "auto"
    var quellHoehe = 2160
    var skalierung = "aspect"
    var kurvenKorrektur = true
    var bildAnpassung = SIMD4<Float>(0, 1, 1, 1)
    var farbe = Farbkorrektur.lade()
    var vergleich = false
    var zwischenbilder = true
    var zielHz = 60.0
    var qualitaet = 1
    var schmierSchutz = 0
    var fgDetail = 0
    var tonVerzoegerung: Float = 0
    var hudSchutz = true
    var minikarteArt = 0
    var lsfg = false
    var lsfgLeistungArt = 2
    var lsfgStill = true
    var lsfgPuffer = 0
    var lsfgFluss = 0
    var lsfgStatus = "not available"
    var apple = false
    var appleHoch = false
    var passthruWellig = false
    var appleStatus = "not available"
    var fernspiel: PSFernspiel? { nil }
    var xboxspiel: XboxFernspiel? { nil }
    var vierKGesperrt = false
    var chipName = "Apple M4 Max"
    var spielBildrate = 0
    /// fest vorgegebene Messwerte (Remote Play), sonst die Karten-Attrappe
    var liveVorgabe: OverlayLive?
    var live: OverlayLive {
        if let v = liveVorgabe { return v }
        var l = OverlayLive()
        l.kartenFPS = 60; l.spielFPS = 30; l.ausgabeFPS = 60; l.signalHz = 60; l.ausgabeZiel = 60
        l.bildMs = 9; l.echtMs = 9.4; l.gpuLast = 0.32; l.zwischenbilderAktiv = false
        l.verlauf = [60, 60, 60, 59, 60, 60, 60, 60, 52, 58, 60, 60, 60, 60, 60, 60, 60, 60, 60, 60, 57, 60, 60, 60, 60, 60, 60, 60, 60, 60]
        l.aufloesung = "4K"; l.hdr = true; l.route = "Direct"
        // Spiel-Bildrate (Bildvergleich): Spiel 41 B/S im 60-Hz-Signal, mit zwei Einbrüchen
        l.spielBilder = 41; l.spielTief = 33; l.quelleName = "Capture Card"
        l.spielVerlauf = (0..<60).map { [37, 38, 52].contains($0) ? 29 : ($0 == 39 ? 34 : 41 + ($0 % 3 == 0 ? 1 : 0)) }
        l.latenzVerlauf = (0..<60).map { [37, 38].contains($0) ? 38 : 9 + Double($0 % 4) * 0.4 }
        return l
    }
    var eingaenge: [(id: String, name: String)] = [(id: "karte", name: "Capture card audio")]
    var tonEingang: String? = "karte"
    func setzeTonEingang(_ id: String?) {}
    var ausgaenge: [(id: String, name: String)] = [(id: "lautsprecher", name: "MacBook Pro Speakers")]
    var tonAusgabe: String? = "lautsprecher"
    var lautstaerke: Float = 0.8
    var tonStufe = 0
    var tonGleicheRate = true
    var tonPegel: (links: Float, rechts: Float) { (0.25, 0.17) }
    var introZeigen = true
    var ladeschutz = true
    var statistikStufe = 2
    var statistikRechts = false
    var syphon = false
    var vollbildStart = false
    var vordergrund = false
    var autoVerbinden = true
    var istVollbild = false
    var erkannt: DirektErkannt? {
        var e = DirektErkannt()
        e.karte = "Capture card (0000:0000) · UVC 1.10 · USB 10 Gbit/s · AT commands"; e.erprobt = true
        e.eingang = "3840×2160"; e.modus = "3840×2160 @ 60 Hz · NV12"; e.automatisch = true
        e.warum = "Matches the HDMI input at the highest rate up to 60 Hz"
        e.farbe = "BT.709 · limited range"; e.zehnBit = "4K30 · 1440p60 · 1080p120"; e.hdrMoeglich = true; e.at = true; e.geliefertHz = 59.9
        return e
    }
    var farbErkannt: FarbInfo? { var f = FarbInfo(); f.bereichQuelle = "content"; return f }
    var tonEQVorschau = TonEQEinstellung.schritte
    var tonEQ: TonEQEinstellung { get { tonEQVorschau } set { tonEQVorschau = newValue } }
    func tonSpektrum() -> [Float] { [-38, -30, -26, -31, -35, -40, -44, -50, -58, -70] }
    func vollbildUmschalten() {}
    func bildschirmfoto() {}
    func hinweis(_ text: String) {}
    func geaendert() {}
}

/// Remote-Play-Attrappe (1.12.): PS (Chiaki: kein Ping) oder Xbox (WebRTC: alles), schlecht = Verlust/Ping über der Warnschwelle
func vorschauFernLive(ps: Bool, schlecht: Bool = false) -> OverlayLive {
    var l = VorschauDaten().live
    l.fern = true; l.aufloesung = "1080p"; l.hdr = ps; l.route = ps ? "Home network" : "Remote Play"; l.bildMs = 11; l.signalHz = 60
    l.zwischenbilderAktiv = false; l.kartenFPS = 60; l.spielBilder = 60; l.spielTief = schlecht ? 41 : 57
    l.quelleName = ps ? "Remote Play · PS5" : "Remote Play · Xbox"
    var r = FernWerte()
    r.bildFPS = 60; r.aufloesung = "1080p"
    r.mbit = ps ? 28.6 : 11.9
    r.verlust = schlecht ? 3.4 : (ps ? 0.2 : 0.1)
    r.jitterMs = schlecht ? 24 : (ps ? 2.1 : 4.6)
    r.dekodierMs = ps ? 3.1 : 5.4
    r.codec = ps ? "HEVC" : "H.264"
    r.netzArt = schlecht ? "Wi-Fi" : (ps ? "Ethernet" : "Wi-Fi")
    r.pingMs = ps ? nil : (schlecht ? 58 : 18)
    l.rp = r
    l.latenzVerlauf = (0..<60).map { i in (r.gesamt(anzeigeMs: 11) ?? 20) + ([37, 38].contains(i) ? 14 : Double(i % 4) * 0.6) }
    l.spielVerlauf = (0..<60).map { [37, 38].contains($0) ? 48 : 60 }
    return l
}

/// gezeichnete Abendlandschaft als Spielbild-Platzhalter
private final class VorschauSzene: NSView {
    var dunkel = false
    override func draw(_ r: NSRect) {
        if dunkel { NSColor.black.setFill(); bounds.fill(); return }
        let H = bounds.height
        NSGradient(colors: [Stil.farbe(0xF3B56A), Stil.farbe(0xD46A4C), Stil.farbe(0x5B3A6B), Stil.farbe(0x1B1838)], atLocations: [0, 0.28, 0.55, 1], colorSpace: .sRGB)?.draw(in: bounds, angle: 90)
        Stil.farbe(0xFFE9BE).setFill(); NSBezierPath(ovalIn: NSRect(x: 384, y: H - 516, width: 92, height: 92)).fill()
        func poly(_ p: [(CGFloat, CGFloat)], _ f: UInt32) {
            let b = NSBezierPath(); b.move(to: NSPoint(x: p[0].0, y: H - p[0].1))
            for q in p.dropFirst() { b.line(to: NSPoint(x: q.0, y: H - q.1)) }
            b.close(); Stil.farbe(f).setFill(); b.fill()
        }
        poly([(0,520),(130,430),(260,480),(400,380),(560,470),(700,400),(860,470),(1020,410),(1200,480),(1200,750),(0,750)], 0x3A2340)
        poly([(0,600),(180,520),(360,580),(540,510),(740,590),(920,530),(1200,600),(1200,750),(0,750)], 0x22152A)
        poly([(0,660),(1200,660),(1200,750),(0,750)], 0x140C1A)
        poly([(640,660),(660,540),(680,660)], 0x0C0710)
    }
}

private func vorschauBild(_ v: NSView) -> NSBitmapImageRep {
    let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
    v.cacheDisplay(in: v.bounds, to: rep)
    return rep
}

private func vorschauSuche(_ v: NSView, _ passt: (Any) -> Bool) -> NSView? {
    if passt(v) { return v }
    for u in v.subviews { if let t = vorschauSuche(u, passt) { return t } }
    return nil
}

/// Kartenname für die Vorschau (2.12.): VORSCHAU_KARTE="Live Gamer Ultra 2.1" – so, wie startKarteGefunden() ihn liefern würde
func vorschauKartenname(_ standard: String) -> String {
    guard let roh = ProcessInfo.processInfo.environment["VORSCHAU_KARTE"], !roh.isEmpty else { return standard }
    return Kartenwissen.anzeigeName(roh)
}

func vorschauLaufen(ordner: String) {
    let groesse = NSRect(x: 0, y: 0, width: 1200, height: 750)
    try? FileManager.default.createDirectory(atPath: ordner, withIntermediateDirectories: true)
    // unscharfes Hintergrundbild für die Glas-Karten
    let grund = VorschauSzene(frame: groesse)
    if let cg = vorschauBild(grund).cgImage {
        let scharf = CIImage(cgImage: cg)
        let weich = scharf.clampedToExtent().applyingGaussianBlur(sigma: 34).cropped(to: scharf.extent)
        GlasKarte.vorschau = CIContext().createCGImage(weich, from: scharf.extent)
    }
    var n = 0
    func speichere(_ name: String, dunkel: Bool = false, _ baue: (NSView) -> Void) {
        let b = VorschauSzene(frame: groesse); b.dunkel = dunkel
        baue(b)
        b.layoutSubtreeIfNeeded()
        n += 1
        let datei = String(format: "%@/%02d-%@.png", ordner, n, name)
        try? vorschauBild(b).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: datei))
    }
    // Intro (Mitte des Ablaufs = Schnitt mit Blitz, Ende = fertiges Bild)
    for (name, t) in [("intro-mitte", 0.9), ("intro-ende", 1.9)] {
        n += 1
        let i = IntroAnsicht(frame: groesse, start: nil, ruhig: false, video: true)
        if let bild = i.bild(t: t) {
            let datei = String(format: "%@/%02d-%@.png", ordner, n, name)
            try? NSBitmapImageRep(cgImage: bild).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: datei))
        }
    }
    // Start: erstes Mal (nichts angeschlossen) und mit Karte, Konsole und Verlauf
    let abend = Calendar.current.date(bySettingHour: 21, minute: 47, second: 0, of: Date()) ?? Date()
    speichere("start-erstes-mal") { b in
        var z = StartZustand()
        z.quellen = [QuellenStatus(punkt: .aus, zeile: "Not connected", unter: "Plug in the card via USB-C"),
                     QuellenStatus(punkt: .aus, zeile: "Not paired yet", unter: "Pairing takes a minute"),
                     QuellenStatus(punkt: .aus, zeile: "Not signed in", unter: "Takes a minute")]
        z.tipps = [StartTipp(symbol: "arrow.up.left.and.arrow.down.right", titel: "Play in full screen", text: "Latency is lowest in full screen – in a window, macOS adds its own processing.", knopf: "Full screen on start", haupt: false, aktion: .vollbildStart),
                   StartTipp(symbol: "waveform.path", titel: "Feel: “Balanced”", text: "For games running at 30 fps: feels like 60.", knopf: "Apply", haupt: false, aktion: .gefuehl(1)),
                   StartTipp(symbol: "cable.connector", titel: "Plug in a capture card", text: "A cable gives the lowest latency. Bypass detects the card on its own.", knopf: "Choose capture card", haupt: false, aktion: .quelle("karte"))]
        let s = StartKarte(letzte: nil, bildLaeuft: false, zustand: z); s.jetzt = { abend }
        s.frame = b.bounds; b.addSubview(s); s.halt()
        s.resizeSubviews(withOldSize: b.bounds.size)
    }
    speichere("start-quelle-waehlen") { b in
        var z = StartZustand()
        z.quellen = [QuellenStatus(punkt: .bereit, zeile: "\(vorschauKartenname("Capture card")) ready", unter: "4K · 60 Hz · HDR · 9 ms"),
                     QuellenStatus(punkt: .bereit, zeile: "PS5 paired", unter: "Wakes up on start · “Living Room”"),
                     QuellenStatus(punkt: .aus, zeile: "Not signed in", unter: "Takes a minute")]
        z.tipps = [StartTipp(symbol: "sparkles.tv", titel: "Your card handles 4K at 120 Hz", text: "Set your console to 120 Hz – Bypass shows every frame.", knopf: "Picture settings", haupt: false, aktion: .reiter("Bild")),
                   StartTipp(symbol: "arrow.up.left.and.arrow.down.right", titel: "Play in full screen", text: "Latency is lowest in full screen – in a window, macOS adds its own processing.", knopf: "Full screen on start", haupt: false, aktion: .vollbildStart),
                   StartTipp(symbol: "waveform.path", titel: "Feel: “Balanced”", text: "For games running at 30 fps: feels like 60.", knopf: "Apply", haupt: false, aktion: .gefuehl(1))]
        let tag: (Int) -> Date = { Calendar.current.date(byAdding: .day, value: -$0, to: abend) ?? abend }
        z.verlauf = ProcessInfo.processInfo.environment["VORSCHAU_KARTE"] != nil
            ? [VerlaufEintrag(quelle: "karte", name: vorschauKartenname("Capture Card"), datum: abend), VerlaufEintrag(quelle: "ps", name: "PlayStation", datum: tag(1)),
               VerlaufEintrag(quelle: "xbox", name: "Xbox", datum: tag(3))]
            : [VerlaufEintrag(quelle: "karte", name: "Astro Bot", datum: tag(1)), VerlaufEintrag(quelle: "ps", name: "GTA", datum: tag(3)),
               VerlaufEintrag(quelle: "karte", name: "EA FC", datum: tag(4))]
        let s = StartKarte(letzte: "karte", bildLaeuft: true, zustand: z, kartenGbit: 10); s.jetzt = { abend }
        s.frame = b.bounds; b.addSubview(s); s.halt()
        s.resizeSubviews(withOldSize: b.bounds.size)
    }
    // Start nach dem Klick: Capture Card verbindet (Stufe 2 von 4), Fortschritt in der Zeile
    speichere("start-verbindet") { b in
        var z = StartZustand()
        z.quellen = [QuellenStatus(punkt: .bereit, zeile: "Capture card ready", unter: "4K · 60 Hz · HDR · 9 ms"),
                     QuellenStatus(punkt: .bereit, zeile: "PS5 paired", unter: "Wakes up on start · “Living Room”"),
                     QuellenStatus(punkt: .aus, zeile: "Not signed in", unter: "Takes a minute")]
        z.verlauf = [VerlaufEintrag(quelle: "karte", name: "Astro Bot", datum: abend)]
        let s = StartKarte(letzte: "karte", bildLaeuft: false, zustand: z, kartenGbit: 10); s.jetzt = { abend }
        s.frame = b.bounds; b.addSubview(s); s.halt()
        s.zeigeLadenVorschau(Ladestand(text: "Taking over capture card …", stufen: ["Find", "Take over", "Negotiate", "First frame"], stufe: 1, seit: CACurrentMediaTime() - 2.4))
        s.resizeSubviews(withOldSize: b.bounds.size)
    }
    // Boot-Intro beim allerersten Start (erststart.swift): einige Bilder des Ablaufs
    erststartStandbilder(ordner: ordner, nummer: &n)
    // Setup beim ersten Start (einrichtung.swift): fünf Kapitel über den ganzen Bildschirm, dazu Varianten der Zustände
    do {
        var z = SetupZustand()
        z.kamera = .ja; z.karte = vorschauKartenname("Capture card"); z.karteUnter = "Detected via USB"
        var verweigert = SetupZustand()
        verweigert.kamera = .nein; verweigert.mikro = .nein
        var remote = SetupZustand()
        remote.netz = .sucht; remote.xboxCode = "K7QP-M3XD"
        var remoteFertig = SetupZustand()
        remoteFertig.netz = .gefunden(["PS5 “Living Room”"]); remoteFertig.psn = true; remoteFertig.xbox = true
        var aufnahme = SetupZustand(); aufnahme.clips = true
        var steuerung = SetupZustand(); steuerung.ladeschutz = false
        let faelle: [(String, Int, SetupZustand)] = [("setup-01-willkommen", 0, SetupZustand()), ("setup-02-karte", 1, z), ("setup-02-karte-verweigert", 1, verweigert),
                                                     ("setup-03-remote-sucht", 2, remote), ("setup-03-remote-fertig", 2, remoteFertig),
                                                     ("setup-04-aufnahmen", 3, aufnahme), ("setup-05-steuerung", 4, steuerung)]
        for (name, schritt, zustand) in faelle {
            speichere(name) { b in
                let s = SetupAnsicht(zustand: zustand, schritt: schritt)
                s.frame = b.bounds; b.addSubview(s)
                s.resizeSubviews(withOldSize: b.bounds.size)
                if schritt == 4 { s.layoutSubtreeIfNeeded(); ControllerMenue.vorschauRing(um: s.hauptKnopf, in: b) }
            }
        }
        // dieselben Kapitel in anderen Fenstergrößen (1.12.: nichts darf sich überlappen – klein 1280 × 720, MacBook 1512 × 982, groß 2560 × 1440)
        for (g, w, h) in [("1280x720", 1280.0, 720.0), ("1512x982", 1512.0, 982.0), ("2560x1440", 2560.0, 1440.0)] {
            for (name, schritt, zustand) in faelle where [0, 1, 3, 5, 6].contains(faelle.firstIndex { $0.0 == name } ?? -1) {
                let r = NSRect(x: 0, y: 0, width: w, height: h)
                let b = VorschauSzene(frame: r)
                let s = SetupAnsicht(zustand: zustand, schritt: schritt)
                s.frame = b.bounds; b.addSubview(s)
                s.resizeSubviews(withOldSize: b.bounds.size)
                b.layoutSubtreeIfNeeded()
                try? vorschauBild(b).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(ordner)/groesse-\(g)-\(name).png"))
            }
        }
    }
    // eckige Fensterknöpfe oben links (fensterknoepfe.swift) über dem Start: Ruhe, Gruppe schwebt, × schwebt, ⤢ gedrückt
    for (name, zustand) in [("fensterknoepfe-ruhe", 0), ("fensterknoepfe-schweben", 1), ("fensterknoepfe-gedrueckt", 2)] {
        speichere(name) { b in
            let s = StartKarte(letzte: "karte", bildLaeuft: true, zustand: StartZustand()); s.jetzt = { abend }
            s.frame = b.bounds; b.addSubview(s); s.halt()
            s.resizeSubviews(withOldSize: b.bounds.size)
            let l = FensterKnopfLeiste()
            l.frame.origin = NSPoint(x: FensterKnopfLeiste.rand, y: b.bounds.height - FensterKnopfLeiste.rand - l.frame.height)
            b.addSubview(l)
            if zustand >= 1 { l.knoepfe.forEach { $0.gruppeSchwebt = true }; l.schliessen.schwebt = true }
            if zustand == 2 { l.vollbild.schwebt = true; l.vollbild.gedrueckt = true }
        }
    }
    // Punktsignal unter dem roten Knopf (1.12.): Punkt allein (gelb) und mit Zahlen-Etikett, Platz wie im Spielbild
    speichere("fensterknoepfe-punktsignal") { b in
        let l = FensterKnopfLeiste()
        l.frame.origin = NSPoint(x: FensterKnopfLeiste.rand, y: b.bounds.height - FensterKnopfLeiste.rand - l.frame.height)
        b.addSubview(l)
        for (i, zahlen) in [0.0, 1.0].enumerated() {
            guard let t = Tafeln.punktsignal(VorschauDaten().live, skala: 2, rechts: false, muster: nil, zahlen: zahlen, farbe: Stil.warn) else { continue }
            let g = CGSize(width: CGFloat(t.width) / 2, height: CGFloat(t.height) / 2)
            // zweite Variante 200 pt weiter rechts (nur zum Vergleich mit Etikett)
            var o = Tafeln.statistikUrsprung(g, b.bounds, rechts: false); o.x += CGFloat(i) * 200
            let v = NSImageView(image: NSImage(cgImage: t, size: g)); v.imageScaling = .scaleAxesIndependently
            v.frame = NSRect(origin: o, size: g); b.addSubview(v)
            if i == 1 {
                let l2 = FensterKnopfLeiste()
                l2.frame.origin = NSPoint(x: FensterKnopfLeiste.rand + 200, y: b.bounds.height - FensterKnopfLeiste.rand - l2.frame.height)
                b.addSubview(l2)
            }
        }
    }
    // 1.12. abends: Punkt IMMER unter dem roten Knopf – allein und mit Knöpfen, Fenster und Vollbild, beide Zeichenwege.
    // Platz kommt aus dem echten Weg: MetalBild.setzeStatistik (Metal-Ebene, Ebenen-Skala absichtlich 1 wie eine nicht
    // nachgeführte Unterebene) und Tafeln.statistikUrsprung (macOS-Weg). Prüft zusätzlich die Zahlen und meldet Abweichungen.
    do {
        let mb = MetalBild()
        var fehler: [String] = []
        for (name, w, h) in [("fenster", 1200.0, 750.0), ("vollbild", 1512.0, 982.0)] {
            for mitKnoepfen in [false, true] {
                let r = NSRect(x: 0, y: 0, width: w, height: h)
                let b = VorschauSzene(frame: r)
                if mitKnoepfen {
                    let l = FensterKnopfLeiste()
                    l.frame.origin = NSPoint(x: FensterKnopfLeiste.rand, y: r.height - FensterKnopfLeiste.rand - l.frame.height)
                    b.addSubview(l)
                }
                guard let t = Tafeln.punktsignal(VorschauDaten().live, skala: 2, rechts: false, muster: nil, zahlen: 0, farbe: Stil.warn) else { continue }
                // Metal-Weg (echter Code), Ebene mit Skala 1
                var metalRahmen = CGRect.zero
                if let mb {
                    mb.schicht.contentsScale = 1
                    mb.schicht.frame = r
                    mb.setzeStatistik(t, rechts: false, punkt: true, skala: 2)
                    metalRahmen = mb.schicht.sublayers?.first { $0.name == "bypass.statistik" }?.frame ?? .zero
                }
                // macOS-Weg
                let g = CGSize(width: CGFloat(t.width) / 2, height: CGFloat(t.height) / 2)
                let sysRahmen = CGRect(origin: Tafeln.statistikUrsprung(g, r, rechts: false, punkt: true), size: g)
                // Soll: Platte (12 pt, mittig im Bild) genau unter dem roten Knopf
                let knopfMitteX = FensterKnopfLeiste.rand + FensterKnopf.mass / 2
                let knopfUnten = r.height - FensterKnopfLeiste.rand - FensterKnopf.mass
                for (weg, f) in [("Metal", metalRahmen), ("macOS", sysRahmen)] {
                    let platteX = f.minX + FensterKnopf.mass / 2, platteOben = f.maxY - (f.height - FensterKnopf.mass) / 2
                    let ok = abs(platteX - knopfMitteX) < 0.01 && abs(knopfUnten - platteOben - FensterKnopfLeiste.abstand) < 0.01 && abs(f.width - FensterKnopf.mass) < 0.01
                    print("Punkt \(name) \(mitKnoepfen ? "mit Knöpfen" : "allein") \(weg): Rahmen \(f) – \(ok ? "unter dem roten Knopf" : "FALSCH")")
                    if !ok { fehler.append("\(name)/\(weg)") }
                }
                let v = NSImageView(image: NSImage(cgImage: t, size: g)); v.imageScaling = .scaleAxesIndependently
                v.frame = metalRahmen == .zero ? sysRahmen : metalRahmen; b.addSubview(v)
                n += 1
                let datei = String(format: "%@/%02d-punkt-%@-%@.png", ordner, n, name, mitKnoepfen ? "mit-knoepfen" : "allein")
                try? vorschauBild(b).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: datei))
            }
        }
        print(fehler.isEmpty ? "Punkt-Prüfung: ALLE unter dem roten Knopf" : "Punkt-Prüfung: FEHLER \(fehler)")
    }
    // Menü im Spiel (Tab)
    speichere("menue-im-spiel-tab") { b in
        let d = VorschauDaten()
        let o = Overlay(daten: d, wirt: b)
        var w = o.menueWerte(); w.zeile = "4K · 60 Hz · HDR"
        let m = SpielMenue(werte: w); m.frame = b.bounds; b.addSubview(m); m.passeAn()
    }
    // Menü mit laufender Aufnahme, Mikrofon an, Controller-Fokus; dazu Aufnahme-Pille und Foto-Hinweis
    speichere("menue-im-spiel-aufnahme") { b in
        let o = Overlay(daten: VorschauDaten(), wirt: b)
        var w = o.menueWerte(); w.zeile = "1080p · 60 Hz"; w.quelle = "PlayStation"
        w.aufnahme = true; w.aufnahmeSek = 83; w.mikrofonMoeglich = true; w.mikrofon = true
        let m = SpielMenue(werte: w); m.frame = b.bounds; b.addSubview(m); m.passeAn()
        if let ziel = vorschauSuche(m, { ($0 as? NSView)?.accessibilityLabel() == "Clip 30 s" }) { ControllerMenue.vorschauRing(um: ziel, in: m) }
        let a = AufnahmeAnzeige(frame: NSRect(x: 16, y: b.bounds.height - 40, width: 96, height: 26)); a.sekunden = 83
        b.addSubview(a)
        let h = AblageHinweis(titel: "Screenshot saved", unter: "Copied to clipboard · Pictures/Bypass", url: URL(fileURLWithPath: "/tmp"))
        h.frame.origin = NSPoint(x: ((b.bounds.width - h.frame.width) / 2).rounded(), y: 48)
        b.addSubview(h)
    }
    // Leiste oben
    speichere("leiste-oben") { b in
        let o = Overlay(daten: VorschauDaten(), wirt: b)
        o.zeigeLeiste(animiert: false)
    }
    // Einstellungen: jede Seite (einstellungen.swift)
    func dateiName(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "ü", with: "ue").replacingOccurrences(of: " & ", with: "-").replacingOccurrences(of: " ", with: "-")
    }
    for seite in EinstellungsFenster.seiten {
        speichere("einstellungen-\(dateiName(seite))") { b in
            let o = Overlay(daten: VorschauDaten(), wirt: b)
            o.oeffneFeld(seite, animiert: false)
        }
    }
    // Ton und Mac (29.11.): bis ganz unten gerollt – Equalizer bzw. „Permissions“
    for (name, seite) in [("einstellungen-ton-equalizer", "Ton"), ("einstellungen-mac-rechte", "Mac & Controller"), ("einstellungen-fluessiger-fein", "Flüssiger")] {
        speichere(name) { b in
            let o = Overlay(daten: VorschauDaten(), wirt: b)
            o.oeffneFeld(seite, animiert: false)
            b.layoutSubtreeIfNeeded()
            if let sv = vorschauSuche(o.einstellungsFenster, { $0 is NSScrollView }) as? NSScrollView, let doc = sv.documentView {
                sv.contentView.scroll(to: NSPoint(x: 0, y: max(0, doc.frame.height - sv.contentSize.height)))
                sv.reflectScrolledClipView(sv.contentView)
            }
        }
    }
    // Bild mit MetalFX: Zielauflösung nur über der Quelle (1080p → 1440p…8K, 4K → 5K/6K/8K)
    var menueFenster: NSWindow?
    for (name, h, ziel) in [("einstellungen-bild-metalfx-1080p", 1080, "4k"), ("einstellungen-bild-metalfx-4k", 2160, "6k")] {
        // Seite bis „Größe und Weg“ rollen und die Auswahl „Zielauflösung“ aufklappen
        speichere(name) { b in
            let d = VorschauDaten(); d.hochskalierung = "metalfxScharf"; d.quellHoehe = h; d.hochZiel = ziel
            // Aufklappmenüs brauchen ein Fenster (unsichtbar, nur als Wirt)
            let w = NSWindow(contentRect: b.bounds, styleMask: .borderless, backing: .buffered, defer: true)
            w.isReleasedWhenClosed = false; w.contentView = b; menueFenster = w
            let o = Overlay(daten: d, wirt: b)
            o.oeffneFeld("Bild", animiert: false)
            b.layoutSubtreeIfNeeded()
            if let v = vorschauSuche(o.einstellungsFenster, { ($0 as? NSView)?.accessibilityLabel() == "Target resolution" }),
               let sv = vorschauSuche(o.einstellungsFenster, { $0 is NSScrollView }) as? NSScrollView, let doc = sv.documentView {
                let r = v.convert(v.bounds, to: doc)
                let y = max(0, min(r.midY - sv.contentSize.height * 0.3, doc.frame.height - sv.contentSize.height))
                sv.contentView.scroll(to: NSPoint(x: 0, y: y)); sv.reflectScrolledClipView(sv.contentView)
                (v as? KlickSteuer)?.ausloesen()
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            }
        }
        Menue.offen?.removeFromSuperview(); menueFenster?.contentView = nil; menueFenster = nil
    }
    // Quelle während Remote Play: Verbindungsseite (PlayStation und Xbox, Attrappen)
    for (name, ps) in [("einstellungen-remote-playstation", true), ("einstellungen-remote-xbox", false)] {
        var f = FernSeite()
        f.ps = ps
        f.konsoleName = ps ? "PS5 Living Room" : "Xbox Series X"
        f.konsoleZeile = ps ? "paired · on, home network" : "on · remote features on"
        f.status = ps ? "Connected to PS5 Living Room" : "Connected to Xbox Series X"
        f.verbunden = true; f.angemeldet = true; f.gekoppelt = true
        f.konsolen = [ps ? "PS5 Living Room · paired" : "Xbox Series X · on"]; f.konsoleIndex = 0
        f.weg = 2; f.aufloesung = 1; f.hdr = true; f.bitrate = 30; f.gemessenMbit = 14.8
        EinstellungsFenster.vorschauFern = f
        speichere(name) { b in
            let o = Overlay(daten: VorschauDaten(), wirt: b)
            o.oeffneFeld("Quelle", animiert: false)
        }
        EinstellungsFenster.vorschauFern = nil
    }
    // Zustands-Bildschirme (statusbilder.swift, Boards W8, W14, W11, W12)
    let zustaende: [(String, StatusBildInhalt)] = [
        ("status-warten-auf-bild", StatusBilder.warten(karte: "Capture card", karteDa: true, ton: true)),
        ("status-karte-verbindet", { var i = StatusBilder.warten(karte: "Capture card", karteDa: false, ton: false)
            i.lade = Ladestand(text: "Negotiating video format …", stufen: ["Find", "Take over", "Negotiate", "First frame"], stufe: 2, seit: CACurrentMediaTime() - 3.2)
            return i }()),
        ("status-karte-getrennt", StatusBilder.karteFehlt(karte: "Capture card", abgesteckt: true, sekunden: 12)),
        ("status-karte-nicht-gefunden", StatusBilder.karteFehlt(karte: "Capture card", abgesteckt: false, sekunden: 4)),
        ("status-ps-wecken", { var i = StatusBilder.fern(ps: true, geraet: "PS5", phase: .vorbereiten, internet: false, sekunden: 3, weckenNoetig: true,
                                                         angaben: ["1080p · 60 Hz · HDR", "15 Mbit/s", "Controller connected"])
            i.lade = Ladestand(text: "Waking your PS5 …", stufen: ["Wake", "Connect", "Picture"], stufe: 0, seit: CACurrentMediaTime() - 3.4); return i }()),
        ("status-ps-verbinden", { var i = StatusBilder.fern(ps: true, geraet: "PS5", phase: .verbinden, internet: true, sekunden: 8, weckenNoetig: true,
                                                            angaben: ["1080p · 60 Hz · HDR", "15 Mbit/s", "Controller connected"])
            i.lade = Ladestand(text: "Connecting to your PS5 …", stufen: ["Wake", "Connect", "Picture"], stufe: 1, seit: CACurrentMediaTime() - 8.4); return i }()),
        ("status-ps-fehler", StatusBilder.fern(ps: true, geraet: "PS5", phase: .fehler("Connection not possible (timeout) – is the PS5 on and on the same network?", schritt: 1),
                                               internet: false, sekunden: 21, weckenNoetig: false, angaben: ["1080p · 60 Hz · HDR", "15 Mbit/s", "No controller on Mac"])),
        ("status-xbox-verbinden", { var i = StatusBilder.fern(ps: false, geraet: "Xbox", phase: .verbinden, internet: true, sekunden: 8, weckenNoetig: false,
                                                              angaben: ["1080p · 60 Hz", "Xbox Series X", "Controller connected"])
            i.lade = Ladestand(text: "Connecting to your Xbox …", stufen: ["Session", "Connect", "Picture"], stufe: 1, seit: CACurrentMediaTime() - 8.4); return i }()),
        ("status-xbox-bereit", StatusBilder.fern(ps: false, geraet: "Xbox", phase: .bereit("Disconnected"), internet: true, sekunden: 0, weckenNoetig: false,
                                                 angaben: ["1080p · 60 Hz", "Xbox Series X", "No controller on Mac"])),
    ]
    for (name, inhalt) in zustaende {
        speichere(name, dunkel: true) { b in
            let o = Overlay(daten: VorschauDaten(), wirt: b)
            o.setzeStatus(inhalt)
        }
    }
    // kleines Fenster: alles verkleinert sich mit
    do {
        let klein = NSRect(x: 0, y: 0, width: 800, height: 450)
        let b = VorschauSzene(frame: klein); b.dunkel = true
        let o = Overlay(daten: VorschauDaten(), wirt: b)
        o.setzeStatus(StatusBilder.warten(karte: "Capture card", karteDa: true, ton: true))
        b.layoutSubtreeIfNeeded()
        n += 1
        try? vorschauBild(b).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: String(format: "%@/%02d-%@.png", ordner, n, "status-warten-klein")))
    }
    // Anzeige im Bild und Hinweise (werden ins Spielbild gezeichnet)
    speichere("anzeige-im-bild-und-hinweis") { b in
        let d = VorschauDaten()
        let sk: CGFloat = 1
        if let kompakt = Tafeln.statistik(d.live, stufe: 1, skala: sk) {
            let v = NSImageView(image: NSImage(cgImage: kompakt, size: NSSize(width: kompakt.width, height: kompakt.height)))
            v.frame = NSRect(x: 16, y: b.bounds.height - 16 - CGFloat(kompakt.height), width: CGFloat(kompakt.width), height: CGFloat(kompakt.height)); b.addSubview(v)
        }
        if let voll = Tafeln.statistik(d.live, stufe: 2, skala: sk) {
            let v = NSImageView(image: NSImage(cgImage: voll, size: NSSize(width: voll.width, height: voll.height)))
            v.frame = NSRect(x: b.bounds.width - 16 - CGFloat(voll.width), y: b.bounds.height - 16 - CGFloat(voll.height), width: CGFloat(voll.width), height: CGFloat(voll.height)); b.addSubview(v)
        }
        for (i, (text, art)) in [("Taking over the capture card …", HinweisArt.auto), ("Volume 80%", HinweisArt.laut(0.8)), ("Capture card reconnected", HinweisArt.auto)].enumerated() {
            if let h = Tafeln.hinweis(text, art: art, skala: sk) {
                let v = NSImageView(image: NSImage(cgImage: h, size: NSSize(width: h.width, height: h.height)))
                v.frame = NSRect(x: (b.bounds.width - CGFloat(h.width)) / 2, y: 60 + CGFloat(i) * 50, width: CGFloat(h.width), height: CGFloat(h.height)); b.addSubview(v)
            }
        }
    }
    // Ladeanzeige im Spiel oben am Rand: Neustart der Karte (bestimmt) und HDR-Wechsel (unbestimmt)
    speichere("lade-im-spiel") { b in
        for (i, st) in [Ladestand(art: .neustart, text: "Restarting capture card …", stufen: ["Stop", "Take over", "Negotiate", "First frame"], stufe: 1, seit: CACurrentMediaTime() - 1.2),
                        Ladestand(art: .wechsel, text: "Switching to 2560×1440 @ 120 Hz …", stufen: ["Negotiate", "First frame"], stufe: 1, seit: CACurrentMediaTime() - 0.4),
                        Ladestand(art: .wechsel, text: "Turning HDR on …", seit: CACurrentMediaTime())].enumerated() {
            let h = LadeHinweis(frame: .zero)
            h.stand = st
            let w = h.breite
            h.frame = NSRect(x: ((b.bounds.width - w) / 2).rounded(), y: b.bounds.height - 20 - LadeHinweis.hoehe - CGFloat(i) * 56, width: w, height: LadeHinweis.hoehe)
            b.addSubview(h)
        }
    }
    // Anzeige im Bild (Board H01 C + H02): Punktsignal ruhig / Ruckler / mit Zahlen / Etikett im Zerfall,
    // volle Tafel und volle Tafel beim Zuklappen (Pixel-Zerfall von unten)
    speichere("anzeige-punktsignal-und-voll") { b in
        let l = VorschauDaten().live
        func setze(_ t: CGImage?, x: CGFloat, oben: CGFloat, rechtsBuendig: Bool = false) {
            guard let t else { return }
            let g = NSSize(width: CGFloat(t.width) / 2, height: CGFloat(t.height) / 2)
            let v = NSImageView(image: NSImage(cgImage: t, size: g)); v.imageScaling = .scaleAxesIndependently
            v.frame = NSRect(x: rechtsBuendig ? x - g.width : x, y: b.bounds.height - oben - g.height, width: g.width, height: g.height); b.addSubview(v)
        }
        let rauschen = [true, false, true, false, false, true, true, false, false]
        let R = b.bounds.width - 24
        setze(Tafeln.punktsignal(l, skala: 2, rechts: true, muster: nil, zahlen: 0), x: R, oben: 24, rechtsBuendig: true)
        setze(Tafeln.punktsignal(l, skala: 2, rechts: true, muster: rauschen, zahlen: 0), x: R, oben: 64, rechtsBuendig: true)
        setze(Tafeln.punktsignal(l, skala: 2, rechts: true, muster: nil, zahlen: 1), x: R, oben: 104, rechtsBuendig: true)
        setze(Tafeln.punktsignal(l, skala: 2, rechts: true, muster: rauschen, zahlen: 0.45), x: R, oben: 144, rechtsBuendig: true)
        setze(Tafeln.punktsignal(l, skala: 2, rechts: false, muster: nil, zahlen: 1), x: 24, oben: 24)
        setze(Tafeln.vollTafel(l, skala: 2, muster: nil, zerfall: 0), x: 24, oben: 64)
        setze(Tafeln.vollTafel(l, skala: 2, muster: rauschen, zerfall: 0.5), x: 344, oben: 64)
    }
    // Anzeige im Bild bei Remote Play (1.12.): Verbindungswerte statt Kartenwerte – PS (oben), Xbox (unten links),
    // Xbox mit schlechter Verbindung (unten rechts, Punkt gelb)
    speichere("anzeige-im-bild-remote") { b in
        let ps = vorschauFernLive(ps: true), xb = vorschauFernLive(ps: false), schlecht = vorschauFernLive(ps: false, schlecht: true)
        func setze(_ t: CGImage?, x: CGFloat, oben: CGFloat, rechtsBuendig: Bool = false) {
            guard let t else { return }
            let g = NSSize(width: CGFloat(t.width) / 2, height: CGFloat(t.height) / 2)
            let v = NSImageView(image: NSImage(cgImage: t, size: g)); v.imageScaling = .scaleAxesIndependently
            v.frame = NSRect(x: rechtsBuendig ? x - g.width : x, y: b.bounds.height - oben - g.height, width: g.width, height: g.height); b.addSubview(v)
        }
        let R = b.bounds.width - 24
        setze(Tafeln.punktsignal(ps, skala: 2, rechts: true, muster: nil, zahlen: 1), x: R, oben: 24, rechtsBuendig: true)
        setze(Tafeln.punktsignal(xb, skala: 2, rechts: true, muster: nil, zahlen: 1), x: R, oben: 54, rechtsBuendig: true)
        setze(Tafeln.punktsignal(schlecht, skala: 2, rechts: true, muster: nil, zahlen: 1, farbe: Stil.warn), x: R, oben: 84, rechtsBuendig: true)
        setze(Tafeln.vollTafel(ps, skala: 2, muster: nil, zerfall: 0), x: 24, oben: 24)
        setze(Tafeln.vollTafel(xb, skala: 2, muster: nil, zerfall: 0), x: 344, oben: 24)
        setze(Tafeln.vollTafel(schlecht, skala: 2, muster: nil, zerfall: 0, farbe: Stil.warn), x: 664, oben: 124)
    }
    // Einstellungen bei Remote Play (1.12.): Quelle (Verbindung jetzt), Smoothness (Messzeile) und Signal-Zelle mit Netz-Werten
    for (name, ps, seite, schlecht) in [("rp-quelle-playstation", true, "Quelle", false), ("rp-quelle-xbox", false, "Quelle", false),
                                        ("rp-quelle-xbox-schwach", false, "Quelle", true), ("rp-smoothness-playstation", true, "Flüssiger", false),
                                        ("rp-smoothness-xbox", false, "Flüssiger", false)] {
        var f = FernSeite()
        f.ps = ps
        f.konsoleName = ps ? "PS5 Living Room" : "Xbox Series X"
        f.konsoleZeile = ps ? "paired · on, home network" : "on · remote features on"
        f.status = ps ? "Connected to PS5 Living Room" : "Connected to Xbox Series X"
        f.verbunden = true; f.angemeldet = true; f.gekoppelt = true
        f.konsolen = [ps ? "PS5 Living Room · paired" : "Xbox Series X · on"]; f.konsoleIndex = 0
        f.weg = 0; f.aufloesung = 1; f.hdr = true; f.bitrate = 30; f.gemessenMbit = ps ? 28.6 : 11.9
        EinstellungsFenster.vorschauFern = f
        for unten in seite == "Quelle" ? [false, true] : [false] {
            speichere(name + (unten ? "-verbindung" : "")) { b in
                let d = VorschauDaten(); d.liveVorgabe = vorschauFernLive(ps: ps, schlecht: schlecht)
                let o = Overlay(daten: d, wirt: b)
                o.oeffneFeld(seite, animiert: false)
                guard unten else { return }
                // bis „Connection now“ rollen (Kacheln mit Ping, Verlust, Jitter)
                b.layoutSubtreeIfNeeded()
                if let sv = vorschauSuche(o.einstellungsFenster, { $0 is NSScrollView }) as? NSScrollView, let doc = sv.documentView {
                    sv.contentView.scroll(to: NSPoint(x: 0, y: max(0, doc.frame.height - sv.contentSize.height)))
                    sv.reflectScrolledClipView(sv.contentView)
                }
            }
        }
        EinstellungsFenster.vorschauFern = nil
    }
}

/// Vorschau-Video des Intros samt Übergabe und Aufbau des Startbildschirms: PNG-Bilder mit 60 fps in 1920 × 1200
/// (unsichtbares Fenster, Ebenen per render(in:) – die Punkte des „b“ zeichnet das Intro selbst, ohne Masken):
/// Bypass.app/Contents/MacOS/Bypass --intro-video <Ordner>
func introVideoLaufen(ordner: String) {
    let groesse = NSRect(x: 0, y: 0, width: 1920, height: 1200)
    try? FileManager.default.createDirectory(atPath: ordner, withIntermediateDirectories: true)
    let fenster = NSWindow(contentRect: groesse, styleMask: [.borderless], backing: .buffered, defer: false)
    let buehne = NSView(frame: groesse)
    buehne.wantsLayer = true
    buehne.layer?.backgroundColor = NSColor.black.cgColor
    fenster.contentView = buehne
    let abend = Calendar.current.date(bySettingHour: 21, minute: 47, second: 0, of: Date()) ?? Date()
    var z = StartZustand()
    z.quellen = [QuellenStatus(punkt: .bereit, zeile: "Capture card ready", unter: "4K · 60 Hz · HDR · 9 ms"),
                 QuellenStatus(punkt: .bereit, zeile: "PS5 paired", unter: "Wakes up on start · “Living Room”"),
                 QuellenStatus(punkt: .aus, zeile: "Not signed in", unter: "Takes a minute")]
    z.tipps = [StartTipp(symbol: "arrow.up.left.and.arrow.down.right", titel: "Play in full screen", text: "Latency is lowest in full screen – in a window, macOS adds its own processing.", knopf: "Full screen on start", haupt: false, aktion: .vollbildStart),
               StartTipp(symbol: "waveform.path", titel: "Feel: “Balanced”", text: "For games running at 30 fps: feels like 60.", knopf: "Apply", haupt: false, aktion: .gefuehl(1))]
    let tag: (Int) -> Date = { Calendar.current.date(byAdding: .day, value: -$0, to: abend) ?? abend }
    z.verlauf = [VerlaufEintrag(quelle: "karte", name: "Astro Bot", datum: tag(1)), VerlaufEintrag(quelle: "ps", name: "GTA", datum: tag(3))]
    let s = StartKarte(letzte: "karte", bildLaeuft: false, zustand: z, kartenGbit: 10); s.jetzt = { abend }
    s.frame = buehne.bounds; buehne.addSubview(s); s.halt()
    s.resizeSubviews(withOldSize: buehne.bounds.size)
    s.aufbauVorbereiten()
    let intro = IntroAnsicht(frame: buehne.bounds, start: s, ruhig: false, video: true)
    buehne.addSubview(intro)
    let bildBeiUebergabe = IntroAnsicht.endBild
    let anzahl = Int(((IntroAnsicht.uebergabe + 1.5) * 60).rounded())
    func alleZeichnen(_ l: CALayer) { l.displayIfNeeded(); l.sublayers?.forEach(alleZeichnen) }
    // Prüfung der Übergabe: Intro genau bei der Übergabe gegen Startbildschirm 0 s danach (müssen gleich sein)
    func aufnahme() -> CGImage? {
        buehne.layoutSubtreeIfNeeded(); buehne.displayIfNeeded(); CATransaction.flush()
        guard let wurzel = buehne.layer else { return nil }
        alleZeichnen(wurzel)
        guard let ctx = CGContext(data: nil, width: 1920, height: 1200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        ctx.setFillColor(NSColor.black.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 1920, height: 1200))
        wurzel.render(in: ctx)
        return ctx.makeImage()
    }
    if ProcessInfo.processInfo.environment["INTRO_PRUEF"] != nil {
        for (name, introZeigen) in [("pruef-intro", true), ("pruef-start", false)] {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            if introZeigen { intro.isHidden = false; intro.zeige(t: IntroAnsicht.uebergabe) } else { intro.isHidden = true; s.zeigeAufbauVorschau(0, bild: bildBeiUebergabe) }
            CATransaction.commit()
            if let b = aufnahme() { try? NSBitmapImageRep(cgImage: b).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(ordner)/../\(name).png")) }
        }
        s.aufbauVorbereiten()
    }
    for k in 0..<anzahl {
        let t = Double(k) / 60
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if t < IntroAnsicht.uebergabe { intro.isHidden = false; intro.zeige(t: t) }
        else { intro.isHidden = true; s.zeigeAufbauVorschau(t - IntroAnsicht.uebergabe, bild: bildBeiUebergabe) }
        CATransaction.commit()
        buehne.layoutSubtreeIfNeeded()
        buehne.displayIfNeeded()
        CATransaction.flush()   // baut den Ebenenbaum im unsichtbaren Fenster auf
        guard let wurzel = buehne.layer else { break }
        alleZeichnen(wurzel)
        guard let ctx = CGContext(data: nil, width: 1920, height: 1200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { break }
        ctx.interpolationQuality = .none
        ctx.setFillColor(NSColor.black.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 1920, height: 1200))
        wurzel.render(in: ctx)
        if let b = ctx.makeImage() {
            try? NSBitmapImageRep(cgImage: b).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: String(format: "%@/%04d.png", ordner, k)))
        }
    }
    _ = fenster
}

// MARK: - Prüfbilder der Wechsel-Bewegung (27.11.): Tab ↔ E ↔ Q
/// Jeder Wechsel einmal ausgelöst; statt die Animationen laufen zu lassen, sammelt Bewegung sie als Spuren, die hier an
/// festen Stellen (0 … 1) ausgewertet und per render(in:) gezeichnet werden – zeigt, ob etwas springt.
/// Bypass.app/Contents/MacOS/Bypass --wechsel-bilder <Ordner>
func wechselBilderLaufen(ordner: String) {
    let groesse = NSRect(x: 0, y: 0, width: 1200, height: 750)
    try? FileManager.default.createDirectory(atPath: ordner, withIntermediateDirectories: true)
    Bewegung.ruhigAus = true
    let abend = Calendar.current.date(bySettingHour: 21, minute: 47, second: 0, of: Date()) ?? Date()
    func startKarte(_ laeuft: Bool) -> StartKarte {
        var z = StartZustand()
        z.quellen = [QuellenStatus(punkt: .bereit, zeile: "Capture card ready", unter: "4K · 60 Hz · HDR · 9 ms"),
                     QuellenStatus(punkt: .bereit, zeile: "PS5 paired", unter: "Wakes up on start"),
                     QuellenStatus(punkt: .aus, zeile: "Not signed in", unter: "Takes a minute")]
        let s = StartKarte(letzte: "karte", bildLaeuft: laeuft, zustand: z); s.jetzt = { abend }
        return s
    }
    func mische(_ a: Any, _ b: Any, _ t: CGFloat) -> Any {
        if let x = a as? NSNumber, let y = b as? NSNumber { return NSNumber(value: Float(CGFloat(x.floatValue) + (CGFloat(y.floatValue) - CGFloat(x.floatValue)) * t)) }
        guard let x = a as? NSValue, let y = b as? NSValue else { return b }
        let typ = String(cString: x.objCType)
        func m(_ p: CGFloat, _ q: CGFloat) -> CGFloat { p + (q - p) * t }
        if typ.contains("CATransform3D") {
            let p = x.caTransform3DValue, q = y.caTransform3DValue
            var r = q
            r.m11 = m(p.m11, q.m11); r.m22 = m(p.m22, q.m22); r.m33 = m(p.m33, q.m33)
            r.m41 = m(p.m41, q.m41); r.m42 = m(p.m42, q.m42); r.m43 = m(p.m43, q.m43)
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
    /// Wert der Spur zur Zeit t (s) nach dem Auslösen (Verzögerung `beginn` eingerechnet)
    func werte(_ sp: Bewegung.Spur, zeit t: Double) -> Any {
        let p = min(1, max(0, (t - sp.beginn) / max(1e-6, sp.dauer)))
        var c: [Float] = [0, 0, 0, 0]
        var cp = [Float](repeating: 0, count: 2)
        sp.kurve.getControlPoint(at: 1, values: &cp); c[0] = cp[0]; c[1] = cp[1]
        sp.kurve.getControlPoint(at: 2, values: &cp); c[2] = cp[0]; c[3] = cp[1]
        let e = AufbauKurve.bezier(Double(c[0]), Double(c[1]), Double(c[2]), Double(c[3]), p)
        let z = sp.zeiten
        if e <= z[0] { return sp.werte[0] }
        for i in 1..<z.count where e <= z[i] {
            let t = (e - z[i - 1]) / max(1e-6, z[i] - z[i - 1])
            return mische(sp.werte[i - 1], sp.werte[i], CGFloat(t))
        }
        return sp.werte.last!
    }
    func alleZeichnen(_ l: CALayer) { l.displayIfNeeded(); l.sublayers?.forEach(alleZeichnen) }
    let stellen: [Double] = [0, 0.08, 0.18, 0.3, 0.45, 0.6, 0.8, 1]
    func lauf(_ name: String, vorher: (Overlay, NSView) -> Void, wechsel: (Overlay, NSView) -> Void) {
        let fenster = NSWindow(contentRect: groesse, styleMask: [.borderless], backing: .buffered, defer: false)
        let b = NSView(frame: groesse); b.wantsLayer = true
        b.layer?.backgroundColor = NSColor.black.cgColor
        fenster.contentView = b
        let spiel = VorschauSzene(frame: groesse); spiel.wantsLayer = true
        b.addSubview(spiel)
        let o = Overlay(daten: VorschauDaten(), wirt: b)
        Bewegung.spuren = nil
        vorher(o, b)
        b.layoutSubtreeIfNeeded(); b.displayIfNeeded(); CATransaction.flush()
        func ohneAnimation(_ l: CALayer) { l.removeAllAnimations(); l.sublayers?.forEach(ohneAnimation) }
        if let l = b.layer { ohneAnimation(l) }
        CATransaction.flush()   // Darstellungsebenen auf den Ruhestand bringen
        Bewegung.spuren = []
        Bewegung.abschluesse = []
        wechsel(o, b)
        b.layoutSubtreeIfNeeded(); b.displayIfNeeded(); CATransaction.flush()
        guard let wurzel = b.layer else { return }
        alleZeichnen(wurzel)
        let spuren = Bewegung.spuren ?? []
        Bewegung.spuren = nil
        let abschluesse = Bewegung.abschluesse ?? []
        Bewegung.abschluesse = nil
        var letztes: CGImage?
        let bewegung = spuren.filter { !$0.name.hasPrefix("grund") && !$0.name.hasPrefix("zelle") && !$0.name.hasPrefix("huellenMaske") }
        let zellSpuren = spuren.filter { $0.name == "zelleT" }.count
        print("\(name): \(spuren.count) Spuren (\(spuren.filter { $0.name.hasPrefix("grund") }.count) Grund/Linien, \(zellSpuren) gleitende Zellen) – " + bewegung.map { sp in "\(sp.pfad)@" + ((sp.ebene.delegate as? NSView).map { String(describing: type(of: $0)) } ?? "?") }.joined(separator: ", "))
        // gemeinsame Uhr: p = 1 ist das Ende der spätesten Spur (Hintergrund läuft gestaffelt bis etwas nach der Panel-Bewegung)
        let gesamt = max(0.01, spuren.map { $0.beginn + $0.dauer }.max() ?? 1)
        print(String(format: "  Dauer gesamt %.2f s", gesamt))
        let bw = 1200, bh = 750, sp = 4, zl = 2
        let sk: CGFloat = 0.5
        let blatt = CGContext(data: nil, width: Int(CGFloat(bw * sp) * sk), height: Int(CGFloat(bh * zl) * sk), bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (k, p) in stellen.enumerated() {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for s in spuren { s.ebene.setValue(werte(s, zeit: p * gesamt), forKeyPath: s.pfad) }
            CATransaction.commit()
            if let l = b.layer { ohneAnimation(l) }
            guard let ctx = CGContext(data: nil, width: bw, height: bh, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            ctx.setFillColor(NSColor.black.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: bw, height: bh))
            wurzel.render(in: ctx)
            // Panel-Lagen (sichtbar, Wirt-Koordinaten) zum Nachrechnen
            let lagen = bewegung.filter { $0.pfad == "transform" || $0.pfad == "bounds" }.map { s -> String in
                let r = wurzel.convert(s.ebene.bounds, from: s.ebene)
                return String(format: "%@[%.0f,%.0f %.0f×%.0f]", s.pfad == "bounds" ? "H" : "P", r.minX, r.minY, r.width, r.height)
            }
            // gemeinsame Linien (GrundDimmer.linien): Lage und Deckkraft je Bild – dürfen sich nur mit dem Grund ändern
            var linienText = "Linien –"
            if let d = b.subviews.first(where: { $0 is GrundDimmer }) as? GrundDimmer, let ll = d.linien.layer {
                linienText = String(format: "Linien %@ %.2f [%.0f,%.0f %.0f×%.0f] Grund %.2f", d.linien.isHidden ? "aus" : "an", ll.opacity,
                                    ll.frame.minX, ll.frame.minY, ll.frame.width, ll.frame.height, d.layer?.opacity ?? -1)
            }
            print(String(format: "  p=%.2f ", p) + linienText + " " + lagen.joined(separator: " "))
            if let bild = ctx.makeImage() {
                letztes = bild
                let x = CGFloat(k % sp) * CGFloat(bw) * sk, y = CGFloat(zl - 1 - k / sp) * CGFloat(bh) * sk
                blatt.draw(bild, in: CGRect(x: x, y: y, width: CGFloat(bw) * sk, height: CGFloat(bh) * sk))
            }
        }
        if let bild = blatt.makeImage() {
            try? NSBitmapImageRep(cgImage: bild).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(ordner)/\(name).png"))
        }
        // Ruhe: was nach dem Ende der Bewegung bleibt (Hülle weg, Panels zeichnen ihren Rahmen selbst) – muss p = 1 gleichen
        if !abschluesse.isEmpty, let ende = letztes {
            for a in abschluesse { a() }
            b.layoutSubtreeIfNeeded(); b.displayIfNeeded(); CATransaction.flush()
            alleZeichnen(wurzel)
            if let ctx = CGContext(data: nil, width: bw, height: bh, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.setFillColor(NSColor.black.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: bw, height: bh))
                wurzel.render(in: ctx)
                if let ruhe = ctx.makeImage() {
                    try? NSBitmapImageRep(cgImage: ruhe).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(ordner)/\(name)-ruhe.png"))
                    func pixel(_ i: CGImage) -> [UInt8] {
                        var d = [UInt8](repeating: 0, count: bw * bh * 4)
                        let c = CGContext(data: &d, width: bw, height: bh, bitsPerComponent: 8, bytesPerRow: bw * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                        c.draw(i, in: CGRect(x: 0, y: 0, width: bw, height: bh)); return d
                    }
                    try? NSBitmapImageRep(cgImage: ende).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(ordner)/\(name)-ende.png"))
                    let a = pixel(ende), r = pixel(ruhe)
                    var groesste = 0, anders = 0
                    for i in stride(from: 0, to: a.count, by: 4) {
                        let m = max(abs(Int(a[i]) - Int(r[i])), abs(Int(a[i + 1]) - Int(r[i + 1])), abs(Int(a[i + 2]) - Int(r[i + 2])))
                        if m > 0 { anders += 1 }; groesste = max(groesste, m)
                    }
                    print("  Ende (p=1) gegen Ruhe: \(anders) Pixel anders, größte Abweichung \(groesste)")
                }
            }
        }
        _ = fenster
    }
    func startRahmen(_ s: StartKarte, _ b: NSView) -> CGRect? { Bewegung.rahmen(s.karteAnsicht, in: b) }
    // aus dem Nichts (über laufendem Spiel): E bzw. Q geht auf, der Hintergrund baut sich auf; und wieder zu
    lauf("0a-nichts-zu-e", vorher: { _, _ in }, wechsel: { o, _ in o.oeffneFeld() })
    lauf("0b-nichts-zu-q", vorher: { _, _ in }, wechsel: { o, b in
        let k = startKarte(true); k.frame = b.bounds; k.alphaValue = 0; b.addSubview(k); k.halt(); k.resizeSubviews(withOldSize: b.bounds.size); k.layoutSubtreeIfNeeded()
        o.startGrund = { k.deckkraft }; o.grundAbgleichen()   // wie zeigeStartwahl
        Bewegung.oeffne(k)
    })
    lauf("0c-e-zu-nichts", vorher: { o, _ in o.oeffneFeld(animiert: false) }, wechsel: { o, _ in o.schliesse() })
    var s: StartKarte!
    /// Startbildschirm wie in der App: am gemeinsamen Grund angemeldet (Overlay.startGrund)
    func startDa(_ o: Overlay, _ b: NSView, laeuft: Bool) {
        s = startKarte(laeuft); s.frame = b.bounds; b.addSubview(s); s.halt(); s.resizeSubviews(withOldSize: b.bounds.size)
        let k = s!; o.startGrund = { k.deckkraft }; o.grundAbgleichen(sofort: true)
    }
    lauf("0d-q-zu-nichts", vorher: { o, b in startDa(o, b, laeuft: true) }, wechsel: { o, _ in
        o.startGrund = nil; o.grundAbgleichen()   // wie startwahlWeg
        let k = s!; Bewegung.schliesse(k) { k.removeFromSuperview() }
    })
    lauf("1-tab-zu-e", vorher: { o, _ in o.zeigeMenue() }, wechsel: { o, _ in o.oeffneFeld() })
    lauf("2-e-zu-tab", vorher: { o, _ in o.oeffneFeld(animiert: false) }, wechsel: { o, _ in o.zeigeNurMenue() })
    lauf("3-q-zu-tab", vorher: { o, b in startDa(o, b, laeuft: true) },
         wechsel: { o, b in
        o.zeigeNurMenue(von: Bewegung.rahmen(s.karteAnsicht, in: b, sichtbar: true))
        o.startGrund = nil; o.grundAbgleichen()
        let k = s!; Bewegung.verwandle(k, skaliert: k.karteAnsicht, mit: k.karteBegleiter, nach: o.menueRahmen()!, wirt: b) {}
    })
    for (name, mitFeld) in [("4-tab-zu-q", false), ("5-e-zu-q", true)] {
        lauf(name, vorher: { o, _ in if mitFeld { o.oeffneFeld(animiert: false) } else { o.zeigeMenue() } }, wechsel: { o, b in
            let aus = o.offenerRahmen()
            let k = startKarte(true); k.frame = b.bounds; k.alphaValue = 0; b.addSubview(k); k.halt(); k.resizeSubviews(withOldSize: b.bounds.size); k.layoutSubtreeIfNeeded()
            o.startGrund = { k.deckkraft }; o.grundAbgleichen()   // wie zeigeStartwahl
            o.startRahmen = { startRahmen(k, b) }
            o.schliesse()
            o.startRahmen = nil
            if mitFeld { Bewegung.gleiteRein(k, inhalt: k.gleitInhalt, rahmenAus: { k.gleitRahmen($0) }, von: aus!, wirt: b) }
            else { Bewegung.entfalte(k, skaliert: k.karteAnsicht, mit: k.karteBegleiter, von: aus!, wirt: b) }
        })
    }
    lauf("6-q-zu-e", vorher: { o, b in startDa(o, b, laeuft: true) },
         wechsel: { o, b in
        let aus = Bewegung.rahmen(s.karteAnsicht, in: b, sichtbar: true)
        o.oeffneFeld(von: aus)
        o.startGrund = nil; o.grundAbgleichen()   // wie startwahlWeg
        let k = s!; Bewegung.gleiteRaus(k, inhalt: k.gleitInhalt, rahmenAus: { k.gleitRahmen($0) }, nach: o.feldRahmen()!, wirt: b) {}
    })
    lauf("7-e-ueber-start-zu-q", vorher: { o, b in
        startDa(o, b, laeuft: false)
        o.oeffneFeld(animiert: false)
        s.alphaValue = 0.45   // wie in der App unter den Einstellungen gedämpft
        s.inhalt(rein: false, beginn: 0, sofort: true)   // App: startPanelGeht hat seinen Seiteninhalt hinausgleiten lassen
    }, wechsel: { o, b in
        o.startRahmen = { startRahmen(s, b) }
        let k = s!
        k.alphaValue = 1   // App: Bewegung.blende (feldWechsel) holt ihn gleichzeitig auf 1
        o.startPanelKommt = { von in Bewegung.gleiteRein(k, inhalt: k.gleitInhalt, rahmenAus: { k.gleitRahmen($0) }, von: von, wirt: b, eigeneDeckkraft: true) }
        o.schliesseFeld()
    })
    lauf("8-q-zu-e-ueber-start", vorher: { o, b in
        startDa(o, b, laeuft: false)
    }, wechsel: { o, b in
        let aus = Bewegung.rahmen(s.karteAnsicht, in: b, sichtbar: true)
        o.oeffneFeld(von: aus)
        let k = s!; Bewegung.gleiteRaus(k, inhalt: k.gleitInhalt, rahmenAus: { k.gleitRahmen($0) }, nach: o.feldRahmen()!, wirt: b, eigeneDeckkraft: true) {}
    })
    // Pixel-Zerfall der Texte (29.11.): Ausschnitte (×3, ohne Glättung) um die Fußzeile und die Ecken-Beschriftungen, alle 25 ms
    func pixelBlatt(_ name: String, vorher: (Overlay, NSView) -> Void, wechsel: (Overlay, NSView) -> Void) {
        let fenster = NSWindow(contentRect: groesse, styleMask: [.borderless], backing: .buffered, defer: false)
        let b = NSView(frame: groesse); b.wantsLayer = true
        b.layer?.backgroundColor = NSColor.black.cgColor
        fenster.contentView = b
        let spiel = VorschauSzene(frame: groesse); spiel.wantsLayer = true
        b.addSubview(spiel)
        let o = Overlay(daten: VorschauDaten(), wirt: b)
        Bewegung.spuren = nil
        vorher(o, b)
        b.layoutSubtreeIfNeeded(); b.displayIfNeeded(); CATransaction.flush()
        func ohneAnimation(_ l: CALayer) { l.removeAllAnimations(); l.sublayers?.forEach(ohneAnimation) }
        if let l = b.layer { ohneAnimation(l) }
        CATransaction.flush()
        Bewegung.spuren = []; Bewegung.abschluesse = []
        wechsel(o, b)
        b.layoutSubtreeIfNeeded(); b.displayIfNeeded(); CATransaction.flush()
        guard let wurzel = b.layer else { return }
        alleZeichnen(wurzel)
        let spuren = Bewegung.spuren ?? []
        Bewegung.spuren = nil; Bewegung.abschluesse = nil
        print("\(name): \(spuren.filter { $0.name == "pixelC" }.count) Text-Ebenen zerfallen/setzen sich zusammen")
        // (x, y von oben, Breite, Höhe) im 1200 × 750-Bild
        let ausschnitte: [CGRect] = [CGRect(x: 60, y: 8, width: 380, height: 34), CGRect(x: 410, y: 694, width: 380, height: 34), CGRect(x: 60, y: 694, width: 380, height: 34), CGRect(x: 800, y: 694, width: 380, height: 34)]
        let zeiten = stride(from: 0.0, through: 0.5, by: 0.025).map { $0 }
        let v = 3, rand = 6
        let bw = ausschnitte.map { Int($0.width) * v + rand }.reduce(0, +), zh = Int(ausschnitte.map { $0.height }.max()!) * v + rand
        let blatt = CGContext(data: nil, width: bw, height: zh * zeiten.count, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        blatt.setFillColor(NSColor(white: 0.25, alpha: 1).cgColor); blatt.fill(CGRect(x: 0, y: 0, width: bw, height: zh * zeiten.count))
        blatt.interpolationQuality = .none
        for (k, t) in zeiten.enumerated() {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for sp in spuren { sp.ebene.setValue(werte(sp, zeit: t), forKeyPath: sp.pfad) }
            CATransaction.commit()
            if let l = b.layer { ohneAnimation(l) }
            guard let ctx = CGContext(data: nil, width: 1200, height: 750, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            ctx.setFillColor(NSColor.black.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 750))
            wurzel.render(in: ctx)
            guard let bild = ctx.makeImage() else { continue }
            var x = 0
            let y = zh * (zeiten.count - 1 - k)
            for a in ausschnitte {
                if let teil = bild.cropping(to: a) { blatt.draw(teil, in: CGRect(x: x, y: y, width: Int(a.width) * v, height: Int(a.height) * v)) }
                x += Int(a.width) * v + rand
            }
        }
        if let bild = blatt.makeImage() {
            try? NSBitmapImageRep(cgImage: bild).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(ordner)/\(name).png"))
        }
        _ = fenster
    }
    pixelBlatt("9a-pixel-e-zu-q", vorher: { o, _ in o.oeffneFeld(animiert: false) }, wechsel: { o, b in
        let aus = o.offenerRahmen()
        let k = startKarte(true); k.frame = b.bounds; k.alphaValue = 0; b.addSubview(k); k.halt(); k.resizeSubviews(withOldSize: b.bounds.size); k.layoutSubtreeIfNeeded()
        o.startGrund = { k.deckkraft }; o.startFuss = { "Q / Esc to close" }; o.grundAbgleichen()
        o.startRahmen = { startRahmen(k, b) }
        o.schliesse()
        o.startRahmen = nil
        Bewegung.gleiteRein(k, inhalt: k.gleitInhalt, rahmenAus: { k.gleitRahmen($0) }, von: aus!, wirt: b)
    })
    pixelBlatt("9b-pixel-nichts-zu-e", vorher: { _, _ in }, wechsel: { o, _ in o.oeffneFeld() })
}

// MARK: - Echt-Lauf der Wechsel E ↔ Q (28.11.): wie in der App, aber mit laufenden Ebenen-Animationen (kein Spuren-Modus)
// MARK: - Echt-Lauf der Wechsel (28.11.): wie in der App, aber mit laufenden Ebenen-Animationen (kein Spuren-Modus)
/// Bypass --wechsel-echt: unsichtbares Fenster, echte CA-Animationen. Misst (28.11. abends) JEDES Bild (8 ms) die
/// sichtbare Lage aller Beteiligten (presentation): Hülle, Panels (Deckkraft, ob sie selbst Fläche/Rand zeichnen), Grund,
/// Linien, gemeinsame Beschriftung, Seiteninhalt-Zellen. Gesucht: Ein-Bild-Zustände (Sprung hin und zurück), Lücken
/// (Panel-Inhalt sichtbar, aber weder Panel-Fläche noch Hülle darunter), Seiteninhalt über Hülle/Panel, falsche Reihenfolge.
private final class PruefApp {
    let b: NSView, o: Overlay, laeuft: Bool
    var s: StartKarte?
    var kommtNeu = false
    init(b: NSView, laeuft: Bool) {
        self.b = b; self.laeuft = laeuft
        o = Overlay(daten: VorschauDaten(), wirt: b)
        o.startGrund = { [unowned self] in self.setup != nil ? 1 : (self.s ?? self.abgang)?.deckkraft }
        o.startRahmen = { [unowned self] in self.startRahmen() }
        o.startFuss = { [unowned self] in self.ueberSpiel ? "Q / Esc to close" : nil }
        o.startPanelKommt = { [unowned self] von in
            guard !self.kommtNeu, let k = self.s else { return }
            Bewegung.gleiteRein(k, inhalt: k.gleitInhalt, rahmenAus: { k.gleitRahmen($0) }, von: von, wirt: self.b, eigeneDeckkraft: true)
        }
        o.feldWechsel = { [unowned self] offen in if !self.kommtNeu, let k = self.s { Bewegung.blende(k, auf: offen ? 0.45 : 1) } }
    }
    var ueberSpiel: Bool { s?.zurueck != nil }
    func neueKarte() -> StartKarte {
        var z = StartZustand()
        z.quellen = [QuellenStatus(punkt: .bereit, zeile: "Karte", unter: "4K"), QuellenStatus(punkt: .bereit, zeile: "PS5", unter: ""), QuellenStatus(punkt: .aus, zeile: "Xbox", unter: "")]
        let k = StartKarte(letzte: "karte", bildLaeuft: laeuft, zustand: z)
        k.frame = b.bounds; k.autoresizingMask = [.width, .height]; k.resizeSubviews(withOldSize: k.bounds.size)
        if laeuft { k.zurueck = { [unowned self] in self.startwahlWeg() } }
        return k
    }
    func startRahmen(sichtbar: Bool = false) -> CGRect? { s.flatMap { Bewegung.rahmen($0.karteAnsicht, in: b, sichtbar: sichtbar) } }
    // wie main.swift
    func zeigeStartwahl() {
        guard s == nil else { return }
        let k = neueKarte()
        let aus = o.offenerRahmen()
        let ausStatus = aus == nil && o.statusSichtbar ? o.statusRahmen(sichtbar: true) : nil
        k.alphaValue = 0; b.addSubview(k); k.layoutSubtreeIfNeeded(); s = k
        o.grundAbgleichen()
        let ausFeld = o.feldOffen
        kommtNeu = true; if o.istOffen { o.schliesse() }; kommtNeu = false
        if let ausStatus, let nach = startRahmen() {
            Bewegung.gleiteRein(k, inhalt: k.gleitInhalt, rahmenAus: { k.gleitRahmen($0) }, von: ausStatus, wirt: b)
            o.statusWeg(nach: nach)
        }
        else if let aus, ausFeld { Bewegung.gleiteRein(k, inhalt: k.gleitInhalt, rahmenAus: { k.gleitRahmen($0) }, von: aus, wirt: b) }
        else if let aus { Bewegung.entfalte(k, skaliert: k.karteAnsicht, mit: k.karteBegleiter, von: aus, wirt: b) }
        else { Bewegung.oeffne(k) }
    }
    func startPanelGeht() {
        guard let k = s, o.feldOffen, let ziel = o.feldRahmen() else { return }
        Bewegung.gleiteRaus(k, inhalt: k.gleitInhalt, rahmenAus: { k.gleitRahmen($0) }, nach: ziel, wirt: b, eigeneDeckkraft: true) {}
    }
    func startwahlWeg(nach: CGRect? = nil, gleitend: Bool = false) {
        guard let k = s else { return }
        k.halt(); s = nil
        o.grundAbgleichen()
        let weg = { [unowned self] in if self.s !== k { k.removeFromSuperview() } }
        if let nach, gleitend { Bewegung.gleiteRaus(k, inhalt: k.gleitInhalt, rahmenAus: { k.gleitRahmen($0) }, nach: nach, wirt: b, fertig: weg) }
        else if let nach { Bewegung.verwandle(k, skaliert: k.karteAnsicht, mit: k.karteBegleiter, nach: nach, wirt: b, fertig: weg) }
        else { Bewegung.schliesse(k, fertig: weg) }
    }
    func tasteE() {
        if o.feldOffen { o.schliesseFeld(); return }
        let ausStart = s != nil && !o.menueOffen ? startRahmen(sichtbar: true) : nil
        o.oeffneFeld("Quelle", von: ausStart)
        if ueberSpiel { startwahlWeg(nach: ausStart != nil ? o.feldRahmen() : nil, gleitend: true) }
        else if ausStart != nil { startPanelGeht() }
    }
    func tasteQ() {
        if o.feldOffen && s != nil { o.schliesseFeld(); return }
        if s != nil && !o.istOffen { if ueberSpiel { startwahlWeg() }; return }
        zeigeStartwahl()
    }
    func tasteTab() {
        if o.menueOffen { o.schliesse(); return }
        if s != nil && !o.feldOffen { guard ueberSpiel else { return }; o.zeigeNurMenue(von: startRahmen(sichtbar: true)); startwahlWeg(nach: o.menueRahmen()); return }
        if o.feldOffen && s != nil { guard ueberSpiel else { return }; o.zeigeNurMenue(); startwahlWeg(); return }
        o.zeigeNurMenue()
    }
    func tasteEsc() {
        if o.escape() { return }
        if let k = s, let z = k.zurueck { k.halt(); z() }
    }
    // wie main.swift (startwahlFertig → startZuStatus / startUebergabe), 28.11. spät
    func quelleGewaehlt() {
        guard let k = s else { return }
        k.halt(); s = nil
        k.zeigeLadenVorschauLaufend(Ladestand(text: "Taking over capture card …", stufen: ["Find", "Take over", "Negotiate", "First frame"], stufe: 1, seit: CACurrentMediaTime()))
        abgang = k
        o.statusZurueckhalten()
        o.setzeStatus(StatusBildInhalt(titel: "Connecting to the capture card", unter: ""))
    }
    var abgang: StartKarte?
    func startZuStatus() {
        guard let k = abgang else { return }
        abgang = nil
        let von = Bewegung.rahmen(k.karteAnsicht, in: b, sichtbar: true)
        guard o.statusFreigeben(von: von), let nach = o.statusRahmen() else { Bewegung.schliesse(k) { k.removeFromSuperview() }; return }
        Bewegung.gleiteRaus(k, inhalt: k.gleitInhalt, rahmenAus: { k.gleitRahmen($0) }, nach: nach, wirt: b) { k.removeFromSuperview() }
        o.grundAbgleichen()
    }
    // wie einrichtung.swift / main.swift (Setup ↔ Start, 28.11.): EINE Hülle, die Panel-Inhalte gleiten
    var setup: SetupAnsicht?
    func neuesSetup() -> SetupAnsicht {
        let w = SetupAnsicht(zustand: SetupZustand())
        w.frame = b.bounds; w.autoresizingMask = [.width, .height]; w.resizeSubviews(withOldSize: w.bounds.size)
        return w
    }
    // 29.11. (Kapitel über den ganzen Bildschirm): Start schließt, Kapitel 01 wischt herein; „Start playing“: das Kapitel
    // wischt hinaus, der Startbildschirm geht danach auf
    func startZuSetup() {
        guard let k = s else { return }
        let w = neuesSetup()
        b.addSubview(w); w.layoutSubtreeIfNeeded(); setup = w
        o.grundAbgleichen()
        k.halt(); s = nil
        Bewegung.schliesse(k) { k.removeFromSuperview() }
        w.kommt(beginn: 0.14)
        o.grundAbgleichen()
    }
    func setupZuStart() {
        guard let w = setup else { return }
        let k = neueKarte()
        setup = nil
        k.alphaValue = 0; b.addSubview(k); k.layoutSubtreeIfNeeded(); s = k
        o.grundAbgleichen()
        w.weg { w.removeFromSuperview() }
        DispatchQueue.main.asyncAfter(deadline: .now() + SetupAnsicht.startNachWeg) { [unowned self] in if self.s === k { Bewegung.oeffne(k) } }
    }
    func startUebergabe() {
        guard let k = abgang else { return }
        abgang = nil
        k.uebergabe(voll: 0.12, dauer: 0.22) { k.removeFromSuperview() }
        o.grundAbgleichen(dauer: 0.22, beginn: 0.12)
        o.statusFreigeben(von: nil, zeigen: false)
    }
}

private struct PruefProbe {
    var t = 0.0
    var huelle: CGRect?
    var panels: [String: (o: CGFloat, ohneRahmen: Bool, r: CGRect)] = [:]
    var grund: CGFloat = 0, linien: CGFloat = 0, fuss: CGFloat = 0
    var fussText = ""
    var ueberdeckung: CGFloat = 0
    var ueberdeckungWo = ""
    var reihenfolge = ""
    var verdeckt: Set<String> = []
    /// seitliche Lage (Bildschirm-Punkte) des Inhalts jeder sichtbaren Zelle – für „Seiteninhalt steht, solange die Hülle ihre Größe ändert“
    var zellX: [String: CGFloat] = [:]
    var zellMitte: [String: CGFloat] = [:]
    /// Tab-Menü (29.11.): Deckkraft und Rahmen seines Panels, Deckkraft seiner Linien, liegen die Linien über dem Panel?
    var tab: (o: CGFloat, r: CGRect)?
    var tabLinien: CGFloat = 0
    var tabLinienOben = true
    /// gemeinsame Pixel-Haufen (GrundDimmer.haufen, 30.11.): wirksame Deckkraft und Lage (Zellen + Bild, Wirt-Koordinaten)
    var haufen: CGFloat = 0
    var haufenLage = ""
}

// MARK: Fadenkreuz-Messung (30.11., „die Plusse werden immer noch heller“): rendert den sichtbaren Ebenenbaum
// (presentation, also mitten in den Bewegungen) in ein Bitmap und misst an jedem Fadenkreuz und an den Linien-Kreuzungen
// die wirksame Deckkraft des Weiß: a = (Wert − Umgebung) / (255 − Umgebung). Soll: Fadenkreuz 0,20 überall (Mitte und
// Arme gleich), Kreuzung zweier Linien so hell wie die Linie daneben (nur einmal gezeichnet).
struct KreuzMessung {
    var armMax: CGFloat = 0, armMin: CGFloat = 9, mitteMax: CGFloat = 0, kreuzungMax: CGFloat = 0
    var wo = ""
    var bilder = 0
    mutating func dazu(_ m: KreuzMessung) {
        if m.armMax > armMax { armMax = m.armMax; wo = m.wo }
        armMin = min(armMin, m.armMin); mitteMax = max(mitteMax, m.mitteMax); kreuzungMax = max(kreuzungMax, m.kreuzungMax); bilder += m.bilder
    }
    var text: String { bilder == 0 ? "–" : String(format: "Arm max %.3f (min %.3f), Mitte max %.3f, Kreuzung/Linie max %.2f×", armMax, armMin == 9 ? 0 : armMin, mitteMax, kreuzungMax) + (wo.isEmpty ? "" : " [\(wo)]") }
}
nonisolated(unsafe) var kreuzBildNr = 0
func kreuzMessen(_ b: NSView, zeit t: Double) -> KreuzMessung {
    var m = KreuzMessung()
    guard let wl = b.layer else { return m }
    b.window?.displayIfNeeded()
    let W = Int(b.bounds.width), H = Int(b.bounds.height)
    guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let d = ctx.data else { return m }
    guard let ctx0 = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let d0 = ctx0.data else { return m }
    for c in [ctx, ctx0] { c.setFillColor(NSColor.black.cgColor); c.fill(CGRect(x: 0, y: 0, width: W, height: H)) }
    (wl.presentation() ?? wl).render(in: ctx)
    // Tab-Menü-Linien sind EINE gezeichnete Ansichts-Ebene (ihr sichtbarer Stand ist schreibgeschützt, verstecken ginge nur über
    // einen Abschluss – dann liefe die Zeit zwischen den Bildern weiter): ihr Anteil wird aus ihrer Zeichnung (je Bildpunkt
    // einmal, in Ruhe nachgeprüft) × ihrer sichtbaren Deckkraft gerechnet, an ihrer sichtbaren Lage
    var menueDeck: [(m: CGFloat, dx: CGFloat, dy: CGFloat, bedeckt: [Int: CGFloat])] = []
    for sm in b.subviews.compactMap({ $0 as? SpielMenue }) {
        guard let ml = sm.linienAnsicht.layer else { continue }
        var op: CGFloat = 1; var x: CALayer? = ml
        while let y = x, y !== wl { let p = y.presentation() ?? y; if y.isHidden { op = 0; break }; op *= CGFloat(p.opacity); x = y.superlayer }
        guard op > 0.001 else { continue }
        let ruhe = wl.convert(ml.bounds, from: ml)
        var sichtbar = ruhe
        if let pl = ml.presentation(), let pwl = wl.presentation() { sichtbar = pwl.convert(pl.bounds, from: pl) }
        let r = sm.convert(sm.karteAnsicht.frame, to: b)
        let p = NSRect(x: r.minX, y: b.bounds.height - r.maxY, width: r.width, height: r.height)
        let ecken = [NSPoint(x: p.minX, y: p.minY), NSPoint(x: p.maxX - 1, y: p.minY), NSPoint(x: p.minX, y: p.maxY - 1), NSPoint(x: p.maxX - 1, y: p.maxY - 1)].map { NSPoint(x: $0.x.rounded(), y: $0.y.rounded()) }
        let g = Raster.gitter(xs: [p.minX.rounded(), (p.maxX - 1).rounded()], ys: [(p.minY.rounded(), false), ((p.maxY - 1).rounded(), true)], kreuze: ecken, luecken: ecken, breite: b.bounds.width, hoehe: b.bounds.height)
        var bedeckt: [Int: CGFloat] = [:]
        func setze(_ q: NSRect, _ a: CGFloat, aussen: Bool) {
            for yy in Int(q.minY)..<Int(q.maxY) { for xx in Int(q.minX)..<Int(q.maxX) {
                if aussen && p.contains(NSPoint(x: CGFloat(xx) + 0.5, y: CGFloat(yy) + 0.5)) { continue }
                let k = yy * W + xx; bedeckt[k] = 1 - (1 - (bedeckt[k] ?? 0)) * (1 - a)
            } }
        }
        for q in g.linien { setze(q, 0.08, aussen: true) }   // (gestrichelte Zeile ausgelassen: kreuzt kein Fadenkreuz)
        for q in g.kreuze { setze(q, 0.2, aussen: false) }
        menueDeck.append((op, sichtbar.minX - ruhe.minX, -(sichtbar.maxY - ruhe.maxY), bedeckt))
    }
    let pw = wl.presentation() ?? wl
    // zweites Bild ohne alle Linien und Fadenkreuze (gleicher Stand): die Umgebung jedes Bildpunkts genau
    let farben = [Raster.kreuz.cgColor, Raster.linie.cgColor, Raster.linieGestrichelt.cgColor]
    // (die Kopien des sichtbaren Stands bleiben zwischen den Bildern stehen, solange sich nichts ändert: danach zurücksetzen)
    var versteckt: [CALayer] = []
    func ohneLinien(_ x: CALayer) {
        var weg = false
        if let c = x.backgroundColor, farben.contains(where: { $0 == c }) { weg = true }
        if let sh = x as? CAShapeLayer, sh.strokeColor.map({ c in farben.contains { $0 == c } }) == true || sh.fillColor.map({ c in farben.contains { $0 == c } }) == true { weg = true }
        if weg { if !x.isHidden { x.isHidden = true; versteckt.append(x) } ; return }
        for s in x.sublayers ?? [] { ohneLinien(s) }
    }
    ohneLinien(pw)
    pw.render(in: ctx0)
    for x in versteckt { x.isHidden = false }
    if t < 0, let ordner = ProcessInfo.processInfo.environment["KREUZ_BILD"], let bild = ctx.makeImage() {
        kreuzBildNr += 1
        let u = URL(fileURLWithPath: ordner).appendingPathComponent(String(format: "vorher-%02d.png", kreuzBildNr))
        if let z = CGImageDestinationCreateWithURL(u as CFURL, "public.png" as CFString, 1, nil) { CGImageDestinationAddImage(z, bild, nil); CGImageDestinationFinalize(z) }
    }
    let px = d.assumingMemoryBound(to: UInt8.self), px0 = d0.assumingMemoryBound(to: UInt8.self)
    // (x, y) in gespiegelten Punkten (y nach unten) = Zeile y im Speicher
    func wert(_ q: UnsafeMutablePointer<UInt8>, _ x: CGFloat, _ y: CGFloat) -> CGFloat {
        let ix = Int(x), iy = Int(y); guard ix >= 0, iy >= 0, ix < W, iy < H else { return 0 }
        let i = (iy * W + ix) * 4; return (CGFloat(q[i]) + CGFloat(q[i + 1]) + CGFloat(q[i + 2])) / 3
    }
    func v(_ x: CGFloat, _ y: CGFloat) -> CGFloat { wert(px, x, y) }
    /// wirksame Deckkraft des Weiß über genau der Umgebung dieses Bildpunkts (Bild ohne Linien)
    func a(_ x: CGFloat, _ y: CGFloat, ref _: CGFloat = 0) -> CGFloat {
        let r = wert(px0, x, y)
        var rest = 1 - (wert(px, x, y) - r) / max(1, 255 - r)
        for d in menueDeck { rest *= 1 - d.m * (d.bedeckt[Int(y - d.dy) * W + Int(x - d.dx)] ?? 0) }
        return 1 - rest
    }
    let f = max(0.5, min(b.bounds.width / 1200, b.bounds.height / 750))
    let o = NSPoint(x: ((b.bounds.width - 1200 * f) / 2).rounded(), y: ((b.bounds.height - 750 * f) / 2).rounded())
    func lage(_ p: NSPoint) -> NSPoint { NSPoint(x: (o.x + p.x * f).rounded(), y: (o.y + p.y * f).rounded()) }
    var punkte: [(String, NSPoint)] = StartKarte.kreuzPunkte.map { ("Raster \(Int($0.x))/\(Int($0.y))", lage($0)) }
    if let sm = b.subviews.last(where: { $0 is SpielMenue }) as? SpielMenue {
        let r = sm.convert(sm.karteAnsicht.frame, to: b)
        let r2 = NSRect(x: r.minX, y: b.bounds.height - r.maxY, width: r.width, height: r.height)   // in gespiegelt
        for (n, p) in [("Tab lo", NSPoint(x: r2.minX, y: r2.minY)), ("Tab ro", NSPoint(x: r2.maxX - 1, y: r2.minY)), ("Tab lu", NSPoint(x: r2.minX, y: r2.maxY - 1)), ("Tab ru", NSPoint(x: r2.maxX - 1, y: r2.maxY - 1))] {
            punkte.append((n, NSPoint(x: p.x.rounded(), y: p.y.rounded())))
        }
    }
    // sind Raster-Fadenkreuze zu sehen (gemeinsame Kreuz-Ebene oder ein Zustands-Bildschirm mit eigenem Raster)?
    func wirkung(_ l: CALayer?) -> CGFloat {
        guard let l else { return 0 }
        var a: CGFloat = 1; var x: CALayer? = l
        while let y = x, y !== wl { let p = y.presentation() ?? y; if y.isHidden { return 0 }; a *= CGFloat(p.opacity); x = y.superlayer }
        return x === wl ? a : 0
    }
    let rasterDa: CGFloat = b.subviews.compactMap { ($0 as? GrundDimmer)?.kreuze.layer }.map { wirkung($0) }.max() ?? 0   // (Zustands-Bildschirm: seit 28.11. spät ohne eigenes Raster)
    for (n, p) in punkte {
        let ref = (v(p.x - 3, p.y - 3) + v(p.x + 3, p.y - 3) + v(p.x - 3, p.y + 3) + v(p.x + 3, p.y + 3)) / 4
        let richtungen: [(Int, Int)] = (1...5).flatMap { (k: Int) -> [(Int, Int)] in [(-k, 0), (k, 0), (0, -k), (0, k)] }
        let arme: [CGFloat] = richtungen.map { (d: (Int, Int)) -> CGFloat in a(p.x + CGFloat(d.0), p.y + CGFloat(d.1), ref: ref) }
        let mx = arme.max() ?? 0, mn = arme.min() ?? 0
        let c = a(p.x, p.y, ref: ref)
        if mx < 0.03 && c < 0.03 { continue }   // nicht zu sehen
        if n.hasPrefix("Tab") && (menueDeck.first?.m ?? 0) < 0.02 { continue }   // Tab-Menü nicht zu sehen: dort liegt nur eine gemeinsame Linie
        if n.hasPrefix("Raster") && rasterDa < 0.02 { continue }   // keine Raster-Kreuze zu sehen: dort kreuzt höchstens eine Tab-Linie
        if ProcessInfo.processInfo.environment["KREUZ_GENAU"] != nil, n.hasPrefix("Tab"), mx > 0.21 || mn < 0.19 {
            print("      " + n + " a: " + arme.map { String(format: "%.2f", $0) }.joined(separator: " ") + String(format: " m %.2f", menueDeck.first?.m ?? -1))
            let liste = (1...5).flatMap { k in [(-k, 0), (k, 0), (0, -k), (0, k)] }.map { o -> String in
                let x = p.x + CGFloat(o.0), y = p.y + CGFloat(o.1); return String(format: "(%d,%d) %.0f/%.0f", o.0, o.1, wert(px, x, y), wert(px0, x, y)) }
            print(String(format: "      %.0f ms %@ @%.0f,%.0f Mitte %.0f/%.0f: ", t * 1000, n, p.x, p.y, wert(px, p.x, p.y), wert(px0, p.x, p.y)) + liste.joined(separator: " "))
        }
        m.bilder = 1
        if mx > m.armMax { m.armMax = mx; m.wo = String(format: "%@ bei %.0f ms", n, t * 1000) }
        m.armMin = min(m.armMin, mn); m.mitteMax = max(m.mitteMax, c)
    }
    // Kreuzungen der gemeinsamen Linien ohne Fadenkreuz: so hell wie die senkrechte Linie 3 pt daneben?
    for x in [360, 840] as [CGFloat] {
        for y in [64, 686] as [CGFloat] {
            let p = lage(NSPoint(x: x, y: y))
            let ref = (v(p.x - 3, p.y - 3) + v(p.x + 3, p.y + 3)) / 2
            // Bezug: die hellere der beiden Linien daneben (3 pt) – die Kreuzung darf nicht heller sein als ihre Linien
            let linie = max(a(p.x, p.y + 3, ref: ref), a(p.x + 3, p.y, ref: ref), a(p.x - 3, p.y, ref: ref)), k = a(p.x, p.y, ref: ref)
            if linie > 0.02 { m.kreuzungMax = max(m.kreuzungMax, k / linie) }
        }
    }
    return m
}
/// alle Ebenen im Baum, und davon die sichtbaren Fadenkreuz-Balken (Farbe Raster.kreuz)
func ebenenZaehlen(_ l: CALayer) -> (alle: Int, kreuzBalken: Int, linienBalken: Int) {
    var n = 1, k = 0, li = 0
    let kf = Raster.kreuz.cgColor, lf = Raster.linie.cgColor
    func sichtbar(_ x: CALayer) -> Bool { var y: CALayer? = x; while let z = y { if z.isHidden || z.opacity < 0.01 { return false }; y = z.superlayer }; return true }
    if let c = l.backgroundColor, sichtbar(l) { if c == kf { k += 1 } else if c == lf { li += 1 } }
    for s in l.sublayers ?? [] { let r = ebenenZaehlen(s); n += r.alle; k += r.kreuzBalken; li += r.linienBalken }
    return (n, k, li)
}

func wechselEchtLaufen() {
    var groesse = NSRect(x: 0, y: 0, width: 1512, height: 850)
    // andere Fenstergröße zum Prüfen (z. B. 16:10 – dort liegen die Ecken des Tab-Menüs genau auf den Raster-Fadenkreuzen)
    if let g = ProcessInfo.processInfo.environment["PRUEF_GROESSE"]?.split(separator: "x").compactMap({ Double($0) }), g.count == 2 { groesse.size = NSSize(width: g[0], height: g[1]) }
    Bewegung.ruhigAus = true
    // feste Ausgangsseite (29.11.): sonst hing das Ergebnis an der zuletzt in der Test-Suite gemerkten Seite (Bild/Farbe →
    // Live-Ansicht); PRUEF_SEITE=Bild prüft gezielt die Live-Ansicht
    if let s = ProcessInfo.processInfo.environment["PRUEF_SEITE"] { ud.set(s, forKey: "einstellungenSeite") } else { ud.removeObject(forKey: "einstellungenSeite") }
    var fehlerGesamt = 0
    enum Lage { case nichts, e, q, eUeberQ, tab, status, statusE, qLaedt, setup }
    let kreuzLauf = CommandLine.arguments.contains("--kreuze")
    var kreuzGesamt = KreuzMessung()
    func lauf(_ name: String, laeuft: Bool, lage: Lage, taste: (PruefApp) -> Void) {
        let fenster = NSWindow(contentRect: groesse, styleMask: [.borderless], backing: .buffered, defer: false)
        let b = NSView(frame: groesse)   // wie main.swift: Bühne ohne eigenes wantsLayer
        fenster.contentView = b
        let spiel = VorschauSzene(frame: groesse); spiel.wantsLayer = true; b.addSubview(spiel)
        let app = PruefApp(b: b, laeuft: laeuft)
        let o = app.o
        // Ausgangslage (ohne Bewegung)
        switch lage {
        case .nichts: break
        case .e: o.oeffneFeld(animiert: false)
        case .q: let k = app.neueKarte(); b.addSubview(k); app.s = k; o.grundAbgleichen(sofort: true)
        case .eUeberQ:
            let k = app.neueKarte(); b.addSubview(k); app.s = k; o.grundAbgleichen(sofort: true)
            o.oeffneFeld(animiert: false)
            k.alphaValue = 0.45; k.inhalt(rein: false, beginn: 0, sofort: true); for t in k.panelTeile { t.alphaValue = 0 }
        case .tab: o.zeigeMenue()
        case .status: o.setzeStatus(StatusBildInhalt(titel: "Waiting for picture", unter: ""))
        case .statusE: o.setzeStatus(StatusBildInhalt(titel: "Waiting for picture", unter: "")); o.oeffneFeld(animiert: false)
        case .qLaedt:
            // Startbildschirm nach dem Klick: Zeile mit Ladebalken, Zustand wartet dahinter
            let k = app.neueKarte(); b.addSubview(k); app.s = k; o.grundAbgleichen(sofort: true)
            app.quelleGewaehlt()
        case .setup: let w = app.neuesSetup(); b.addSubview(w); app.setup = w; o.grundAbgleichen(sofort: true)
        }
        if kreuzLauf { spiel.dunkel = true; spiel.needsDisplay = true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        var kreuz = KreuzMessung(), kreuzVorher = KreuzMessung(), kreuzNachher = KreuzMessung()
        if kreuzLauf { kreuzVorher = kreuzMessen(b, zeit: -1) }
        guard let wl = b.layer else { print("\(name): Bühne ohne Ebene"); return }
        var t0 = CACurrentMediaTime()
        var proben: [PruefProbe] = []
        var flushProben: [PruefProbe] = []
        var namen: [ObjectIdentifier: String] = [:]
        if let k = app.s { namen[ObjectIdentifier(k)] = "Q1" }
        func wirkung(_ l: CALayer) -> CGFloat {
            var a: CGFloat = 1; var x: CALayer? = l
            while let y = x, y !== wl { let p = y.presentation() ?? y; if y.isHidden { return 0 }; a *= CGFloat(p.opacity); x = y.superlayer }
            return x === wl ? a : 0
        }
        let wp = { wl.presentation() ?? wl }
        func probe() -> PruefProbe {
        var p = PruefProbe(); p.t = CACurrentMediaTime() - t0
        let w = wp()
        if let h = b.subviews.first(where: { $0 is MorphHuelle }), let hl = h.layer, !h.isHidden {
            let pl = hl.presentation() ?? hl; p.huelle = w.convert(pl.bounds, from: pl)
        }
        var schirme: [(String, NSView & GrundBildschirm, NSView)] = []
        if o.einstellungsFenster.superview === b { schirme.append(("E", o.einstellungsFenster, o.einstellungsFenster.karteAnsicht)) }
        if o.statusAnsicht.superview === b { schirme.append(("S", o.statusAnsicht, o.statusAnsicht.karteAnsicht)) }
        for w in b.subviews.compactMap({ $0 as? SetupAnsicht }) { schirme.append(("W", w, w.karteAnsicht)) }
        for k in b.subviews.compactMap({ $0 as? StartKarte }) {
            let id = ObjectIdentifier(k)
            if namen[id] == nil { namen[id] = "Q\(namen.count + 1)" }
            schirme.append((namen[id]!, k, k.karteAnsicht))
        }
        for (n, v, c) in schirme {
            guard let cl = c.layer else { continue }
            let pl = cl.presentation() ?? cl
            var r = w.convert(pl.bounds, from: pl)
            if let m = pl.mask { let pm = m.presentation() ?? m; r = r.intersection(w.convert(pm.frame, from: pl)) }
            p.panels[n] = (wirkung(cl), v.panelOhneRahmen, r)
        }
        // ganz verdeckt: ein darüberliegender Bildschirm hat sein Panel voll deckend (eigene Fläche) über diesem
        for (n, v, _) in schirme {
            guard let q = p.panels[n] else { continue }
            let iv = b.subviews.firstIndex(of: v) ?? 0
            for (m, v2, _) in schirme where m != n && (b.subviews.firstIndex(of: v2) ?? 0) > iv {
                if let d = p.panels[m], d.o > 0.98, !d.ohneRahmen, d.r.insetBy(dx: -1, dy: -1).contains(q.r) { p.verdeckt.insert(n) }
            }
        }
        if let d = b.subviews.first(where: { $0 is GrundDimmer }) as? GrundDimmer, let dl = d.layer, let ll = d.linien.layer, let fl = d.fuss.layer {
            p.grund = wirkung(dl); p.linien = wirkung(ll); p.fuss = wirkung(fl) * d.fuss.textSichtbar(); p.fussText = d.fussText ?? "–"
            let hb = d.haufen.haufenLesen()
            p.haufen = hb.map { wirkung($0.bild) }.max() ?? 0
            p.haufenLage = hb.map { e -> String in
                let pz = e.zelle.presentation() ?? e.zelle, pb = e.bild.presentation() ?? e.bild
                return NSStringFromRect(w.convert(pz.bounds, from: pz)) + ">" + NSStringFromRect(w.convert(pb.bounds, from: pb))
            }.joined(separator: " ")
            // Reihenfolge im Wirt: Grund < Linien < (Hülle) < Bildschirme
            let i = { (v: NSView?) in v.flatMap { b.subviews.firstIndex(of: $0) } ?? -1 }
            let ih = i(b.subviews.first { $0 is MorphHuelle })
            let isch = schirme.map { i($0.1) }.min() ?? Int.max
            var ok = i(d) < i(d.linien)
            if ih >= 0 { ok = ok && i(d.linien) < ih && ih < isch }
            p.reihenfolge = ok ? "" : "Reihenfolge falsch (Grund \(i(d)), Linien \(i(d.linien)), Hülle \(ih), Bildschirm \(isch))"
        }
        if let m = b.subviews.last(where: { $0 is SpielMenue }) as? SpielMenue, let ml = m.karteAnsicht.layer {
            let pl = ml.presentation() ?? ml
            p.tab = (wirkung(ml), w.convert(pl.bounds, from: pl))
            if let ll = m.linienAnsicht.layer { p.tabLinien = wirkung(ll) }
            p.tabLinienOben = (m.subviews.firstIndex(of: m.linienAnsicht) ?? -1) > (m.subviews.firstIndex(of: m.karteAnsicht) ?? 0)
        }
        // Seiteninhalt über Hülle oder über einem anderen sichtbaren Panel
        var deck: [(String, CGRect)] = []
        if let h = p.huelle { deck.append(("Hülle", h)) }
        for (n, q) in p.panels where q.o > 0.05 { deck.append((n, q.r)) }
        for (n, v, _) in schirme {
            for z in v.pruefZellen() {
                let a = wirkung(z); guard a > 0.02 else { continue }
                let pz = z.presentation() ?? z
                let tx = pz.sublayerTransform.m41, ty = pz.sublayerTransform.m42
                do {
                    let a0 = w.convert(CGPoint.zero, from: pz), a1 = w.convert(CGPoint(x: tx, y: ty), from: pz)
                    p.zellX["\(n)/\(UInt(bitPattern: ObjectIdentifier(z).hashValue))"] = a1.x - a0.x
                    p.zellMitte["\(n)/\(UInt(bitPattern: ObjectIdentifier(z).hashValue))"] = w.convert(pz.bounds, from: pz).midX
                }
                var inhalt = CGRect.null
                for s in z.sublayers ?? [] where !s.isHidden { inhalt = inhalt.union(s.frame) }
                guard !inhalt.isNull else { continue }
                let r = inhalt.offsetBy(dx: tx, dy: ty).intersection(pz.bounds)
                guard !r.isNull, r.width > 0.5, r.height > 0.5 else { continue }
                // Maske: ein Rechteck oder (Hülle) vier Streifen – sichtbar ist nur, was in ihr liegt
                var stuecke = [r]
                if let m = pz.mask {
                    let pm = m.presentation() ?? m
                    // (die Maske hängt nicht im Baum: ihre Koordinaten sind die der Zelle, verschoben um ihren Rahmen)
                    let ver = { (f: CGRect) in f.offsetBy(dx: pm.frame.minX - pm.bounds.minX, dy: pm.frame.minY - pm.bounds.minY) }
                    if let bs = pm.sublayers, !bs.isEmpty { stuecke = bs.map { r.intersection(ver(($0.presentation() ?? $0).frame)) } }
                    else { stuecke = [r.intersection(pm.frame)] }
                }
                for (dn, dr) in deck where dn != n {
                    var flaeche: CGFloat = 0, groesste = CGRect.null
                    for st in stuecke where !st.isNull && st.width > 0.5 && st.height > 0.5 {
                        let x = w.convert(st, from: pz).intersection(dr)
                        if !x.isNull, x.width > 1, x.height > 1 { flaeche += x.width * x.height; groesste = groesste.union(x) }
                    }
                    if flaeche > 1, CommandLine.arguments.contains("--zellen") {
                        let bs = stuecke.map { w.convert($0, from: pz) }
                        print(String(format: "      %3.0f ms %@ Zelle %@ Inhalt %@ über %@ %@ – Streifen %@", p.t * 1000, n, NSStringFromRect(w.convert(pz.bounds, from: pz)), NSStringFromRect(w.convert(r, from: pz)), dn, NSStringFromRect(dr), bs.map { NSStringFromRect($0) }.joined(separator: " ")))
                    }
                    if flaeche > p.ueberdeckung {
                        p.ueberdeckung = flaeche; p.ueberdeckungWo = "Zelle von \(n) über \(dn) (\(Int(groesste.width))×\(Int(groesste.height)) pt)"
                    }
                }
            }
        }
        return p
        }
        // erzwungene Abschlüsse mitten im Tastendruck: dieser Stand ginge so auf den Bildschirm (ein Bild lang)
        Bewegung.flushBeobachter = { flushProben.append(probe()) }
        t0 = CACurrentMediaTime()
        taste(app)
        Bewegung.flushBeobachter = nil
        while CACurrentMediaTime() - t0 < (name.contains("zurück") ? 1.4 : 1.0) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.008))
            proben.append(probe())
            if kreuzLauf { kreuz.dazu(kreuzMessen(b, zeit: CACurrentMediaTime() - t0)) }
        }
        if kreuzLauf { kreuzNachher = kreuzMessen(b, zeit: CACurrentMediaTime() - t0) }
        fenster.close()
        // Auswertung
        var fehler: [String] = []
        func zeit(_ i: Int) -> String { String(format: "%.0f ms", proben[i].t * 1000) }
        for (i, p) in proben.enumerated() {
            for (n, q) in p.panels where q.o > 0.05 && q.ohneRahmen && p.huelle == nil { fehler.append("\(zeit(i)): Lücke – Panel \(n) sichtbar (\(String(format: "%.2f", q.o))) ohne Fläche/Rand und ohne Hülle") }
            if p.ueberdeckung > 1 { fehler.append("\(zeit(i)): \(p.ueberdeckungWo)") }
            if !p.reihenfolge.isEmpty { fehler.append("\(zeit(i)): \(p.reihenfolge)") }
        }
        // Abfolge (28.11. spät): solange die Hülle ihre Größe/Lage ändert, steht der Seiteninhalt (linke/rechte Spalte) still
        // (Toleranz 1 pt je Bild für die erlaubte Überlappung der Phasen von ≤ 40 ms)
        // Geprüft für E ↔ Q, und nur Zellen an einer Kante der Hülle, die sich gerade bewegt (rechts bleibt die Kante bei
        // E ↔ Q stehen: die Capture Card darf dort während der Hülle in den Kasten zurück)
        var seitGemeldet = 0
        let abfolgePruefen = name.contains("E→Q") || name.contains("Q→E") || name.contains("Hülle")
        for i in 1..<proben.count where abfolgePruefen {
            guard let h0 = proben[i - 1].huelle, let h1 = proben[i].huelle else { continue }
            let dh = abs(h1.minX - h0.minX) + abs(h1.width - h0.width) + abs(h1.minY - h0.minY) + abs(h1.height - h0.height)
            guard dh > 0.5 else { continue }
            let linksBewegt = abs(h1.minX - h0.minX) > 0.3, rechtsBewegt = abs(h1.maxX - h0.maxX) > 0.3
            for (k, x1) in proben[i].zellX {
                guard let x0 = proben[i - 1].zellX[k], abs(x1 - x0) > 1, let mz = proben[i].zellMitte[k] else { continue }
                let links = mz < min(h0.midX, h1.midX)
                guard links ? linksBewegt : rechtsBewegt else { continue }
                seitGemeldet += 1
                if seitGemeldet <= 3 { fehler.append("\(zeit(i)): Seiteninhalt \(k.split(separator: "/").first ?? "") bewegt sich (\(String(format: "%.1f", x1 - x0)) pt), während die Hülle ihre Größe ändert (\(String(format: "%.1f", dh)) pt)") }
            }
        }
        // Tab-Menü (29.11.): liegen seine Linien/Fadenkreuze über dem Panel? Kommt es aus E/Q, ist nichts von ihm zu sehen,
        // bevor die Hülle auf seinem Rahmen steht; geht es nach E/Q, bleibt es ganz da, bis die Hülle losläuft, und
        // verschwindet nie, ohne dass Hülle oder neues Panel übernehmen. Halb sichtbar nie ohne Hülle (Spielbild schiene durch).
        if proben.contains(where: { $0.tab != nil && !$0.tabLinienOben }) { fehler.append("Tab-Menü: Linien liegen unter dem Panel") }
        let nachTab = name.contains("→Tab"), ausTab = name.contains("Tab→")
        var tabGemeldet = 0
        func tabFehler(_ t: String) { tabGemeldet += 1; if tabGemeldet <= 3 { fehler.append(t) } }
        if nachTab || ausTab {
            let hStart = proben.firstIndex { $0.huelle != nil }
            let hBewegt = hStart.flatMap { i0 in proben.indices.first { $0 > i0 && proben[$0].huelle.map { h in abs(h.minX - proben[i0].huelle!.minX) + abs(h.width - proben[i0].huelle!.width) > 0.5 } == true } }
            for (i, p) in proben.enumerated() {
                guard let t = p.tab else { continue }
                if t.o > 0.05 && t.o < 0.97 && p.huelle == nil && !p.panels.values.contains(where: { $0.o > 0.97 && !$0.ohneRahmen }) {
                    tabFehler("\(zeit(i)): Tab-Panel halb sichtbar (\(String(format: "%.2f", t.o))) ohne Hülle")
                }
                if nachTab {
                    let da = max(t.o, p.tabLinien)
                    if da > 0.02, let h = p.huelle, abs(h.minX - t.r.minX) + abs(h.minY - t.r.minY) + abs(h.width - t.r.width) + abs(h.height - t.r.height) > 2 {
                        tabFehler("\(zeit(i)): Tab-Menü sichtbar (\(String(format: "%.2f", da))), bevor die Hülle auf seinem Rahmen steht")
                    }
                    if da > 0.02 && hStart == nil { tabFehler("\(zeit(i)): Tab-Menü ohne Hülle aus E/Q") }
                }
                if ausTab {
                    if let hb = hBewegt, i < hb, t.o < 0.95 { tabFehler("\(zeit(i)): Tab-Panel blendet (\(String(format: "%.2f", t.o))), bevor die Hülle losläuft") }
                    if hStart == nil || i < hStart!, t.o < 0.95 { tabFehler("\(zeit(i)): Tab-Panel geht (\(String(format: "%.2f", t.o))) vor der Hülle") }
                    if t.o < 0.5 && p.huelle == nil && !p.panels.values.contains(where: { $0.o > 0.5 }) { tabFehler("\(zeit(i)): Tab-Panel weg, ohne dass Hülle oder neues Panel übernehmen") }
                }
            }
            if ausTab && hBewegt == nil { fehler.append("Tab-Menü: Hülle läuft nicht") }
            if tabGemeldet > 3 { fehler.append("… Tab-Abfolge in \(tabGemeldet) Bildern falsch") }
        }
        // Zeitfenster für die Ausgabe: wann bewegt sich die Hülle, wann der Seiteninhalt je Bildschirm
        var zeitfenster: [String: (CGFloat, CGFloat)] = [:]
        func merke(_ k: String, _ t: Double) { let t = CGFloat(t * 1000); let f = zeitfenster[k] ?? (t, t); zeitfenster[k] = (min(f.0, t), max(f.1, t)) }
        for i in 1..<proben.count {
            if let h0 = proben[i - 1].huelle, let h1 = proben[i].huelle, abs(h1.minX - h0.minX) + abs(h1.width - h0.width) > 0.5 { merke("Hülle", proben[i].t) }
            if let t = proben[i].tab, t.o > 0.02, t.o < 0.98 { merke("Tab-Panel blendet", proben[i].t) }
            if proben[i].fuss > 0.02 && proben[i].fuss < 0.98 { merke("Fuß-Pixel", proben[i].t) }
            for (k, x1) in proben[i].zellX { if let x0 = proben[i - 1].zellX[k], abs(x1 - x0) > 0.5 { merke("Seite " + String(k.split(separator: "/").first ?? ""), proben[i].t) } }
        }
        let zeitplan = zeitfenster.sorted { $0.value.0 < $1.value.0 }.map { String(format: "%@ %.0f–%.0f", $0.key, $0.value.0, $0.value.1) }.joined(separator: ", ")
        if seitGemeldet > 3 { fehler.append("… Seiteninhalt bewegt sich in \(seitGemeldet) Bildern während der Hülle") }
        // Zwischenstand bei einem erzwungenen Abschluss: weicht er stark vom ersten echten Bild ab, blitzt er ein Bild lang auf
        if let erst = proben.first {
            for (k, f) in flushProben.enumerated() {
                for (n, q) in f.panels {
                    let e = erst.panels[n]?.o ?? 0
                    if abs(q.o - e) > 0.2 { fehler.append("Abschluss \(k + 1) im Tastendruck: Panel \(n) stünde kurz auf \(String(format: "%.2f", q.o)) (erstes Bild \(String(format: "%.2f", e)))") }
                }
                if abs(f.grund - erst.grund) > 0.2 { fehler.append("Abschluss \(k + 1): Grund stünde kurz auf \(String(format: "%.2f", f.grund))") }
                if abs(f.fuss - erst.fuss) > 0.5 { fehler.append("Abschluss \(k + 1): Beschriftung stünde kurz auf \(String(format: "%.2f", f.fuss))") }
                if f.ueberdeckung > 1 { fehler.append("Abschluss \(k + 1): \(f.ueberdeckungWo)") }
                if (f.huelle == nil) != (erst.huelle == nil) && erst.huelle != nil && f.panels.values.contains(where: { $0.o > 0.05 && $0.ohneRahmen }) { fehler.append("Abschluss \(k + 1): Panel ohne Rahmen und ohne Hülle") }
            }
        }
        // Sprünge: Wert springt in einem Bild hin und gleich zurück, oder sehr großer Sprung in einem Bild
        func reihe(_ n: String, _ v: [CGFloat?], schwelle: CGFloat, gross: CGFloat) {
            for i in 1..<v.count {
                guard let a = v[i - 1], let c = v[i] else { continue }
                let d1 = c - a
                if abs(d1) > gross { fehler.append("\(zeit(i)): \(n) springt in einem Bild um \(String(format: "%.2f", d1))") }
                if i + 1 < v.count, let e = v[i + 1] {
                    let d2 = e - c
                    if abs(d1) > schwelle && abs(d2) > schwelle && d1 * d2 < 0 { fehler.append("\(zeit(i)): \(n) Ein-Bild-Zustand (\(String(format: "%.2f → %.2f → %.2f", a, c, e)))") }
                }
            }
        }
        reihe("Grund", proben.map { $0.grund }, schwelle: 0.08, gross: 0.3)
        reihe("Linien", proben.map { $0.linien }, schwelle: 0.08, gross: 0.5)
        reihe("Beschriftung", proben.map { $0.fuss }, schwelle: 0.08, gross: 0.5)
        // Pixel-Haufen (30.11., „die laden auch neu, obwohl die bleiben könnten“): EINE feste Ebene – Lage nie anders,
        // Deckkraft immer 0,26 × Linien (kommen/gehen nur mit ihnen); stehen die Linien durchgehend, steht auch sie still
        do {
            var hf: [String] = []
            let lagen = Set(proben.filter { $0.haufen > 0.001 }.map { $0.haufenLage })
            if lagen.count > 1 { hf.append("Pixel-Haufen ändern ihre Lage (\(lagen.count) verschiedene)") }
            if lagen.contains("") { hf.append("Pixel-Haufen sichtbar ohne Zellen") }
            for (i, p) in proben.enumerated() where abs(p.haufen - RasterGrund.haufenDeckkraft * p.linien) > 0.01 {
                hf.append("\(zeit(i)): Pixel-Haufen \(String(format: "%.3f", p.haufen)) statt 0,26 × Linien \(String(format: "%.2f", p.linien))"); break
            }
            if let a = proben.first, let z = proben.last, a.linien > 0.99, z.linien > 0.99 {
                let hs = proben.map { $0.haufen }
                if (hs.max() ?? 0) - (hs.min() ?? 0) > 0.002 { hf.append(String(format: "Pixel-Haufen blinken (%.3f … %.3f), obwohl die Linien stehen", hs.min() ?? 0, hs.max() ?? 0)) }
                if proben.contains(where: { $0.haufen < 0.001 }) { hf.append("Pixel-Haufen kurz weg, obwohl die Linien stehen") }
            }
            let hs = proben.map { $0.haufen }
            print(String(format: "  Pixel-Haufen: %.3f … %.3f, %d Lage(n)", hs.min() ?? 0, hs.max() ?? 0, lagen.count))
            fehler += hf
        }
        reihe("Hülle x", proben.map { $0.huelle?.minX }, schwelle: 6, gross: 90)
        reihe("Hülle Breite", proben.map { $0.huelle?.width }, schwelle: 6, gross: 140)
        for n in ["E", "Q1", "Q2", "S", "W"] {
            // verdeckte Bilder zählen nicht (dort ist der Sprung nicht zu sehen)
            reihe("Panel \(n) Deckkraft", proben.map { $0.verdeckt.contains(n) ? nil : $0.panels[n]?.o }, schwelle: 0.08, gross: 0.35)
            reihe("Panel \(n) x", proben.map { $0.verdeckt.contains(n) ? nil : $0.panels[n]?.r.minX }, schwelle: 6, gross: 90)
        }
        // Hülle: höchstens einmal da und wieder weg; Panels verschwinden nicht und kommen zurück
        let hv = proben.map { $0.huelle != nil }
        let wechselH = zip(hv, hv.dropFirst()).filter { $0 != $1 }.count
        // (Umlenk-Läufe: zwei Wechsel nacheinander – endet der erste vor dem zweiten Tastendruck, darf die Hülle dazwischen weg sein;
        // das Panel zeichnet dann selbst, die Lücken-Prüfung oben deckt das ab)
        if wechselH > (name.contains("zurück") ? 4 : 2) { fehler.append("Hülle blinkt (\(wechselH) Wechsel)") }
        let texte = proben.map { $0.fussText }.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }
        let hEnde = hv.lastIndex(of: true).map { zeit($0) } ?? "–"
        print("\(name): \(proben.count) Bilder, \(flushProben.count) Abschlüsse im Tastendruck, Hülle bis \(hEnde), Beschriftung \(texte.joined(separator: " → ")), Grund \(String(format: "%.2f → %.2f", proben.first?.grund ?? 0, proben.last?.grund ?? 0))")
        if !zeitplan.isEmpty { print("  Ablauf (ms): " + zeitplan) }
        if kreuzLauf {
            print("  Fadenkreuze vorher: \(kreuzVorher.text)")
            print("  Fadenkreuze im Wechsel (\(kreuz.bilder) Bilder): \(kreuz.text)")
            print("  Fadenkreuze danach: \(kreuzNachher.text)")
            kreuzGesamt.dazu(kreuz); kreuzGesamt.dazu(kreuzVorher); kreuzGesamt.dazu(kreuzNachher)
        }
        if fehler.isEmpty { print("  sauber") } else { for f in fehler.prefix(12) { print("  ✗ " + f) }; if fehler.count > 12 { print("  … \(fehler.count - 12) weitere") } }
        fehlerGesamt += fehler.count
        if CommandLine.arguments.contains("--genau") {
            for p in proben where p.t < 0.1 || p.t > 0.3 {
                let pn = p.panels.sorted { $0.key < $1.key }.map { String(format: "%@ o%.2f%@ x%.0f w%.0f", $0.key, $0.value.o, $0.value.ohneRahmen ? " ohne" : "", $0.value.r.minX, $0.value.r.width) }.joined(separator: " | ")
                print(String(format: "    %3.0f ms Hülle %@ | %@ | Grund %.2f Linien %.2f Text %.2f", p.t * 1000, p.huelle.map { String(format: "x%.0f w%.0f", $0.minX, $0.width) } ?? "–", pn, p.grund, p.linien, p.fuss))
            }
        }
    }
    lauf("01 E→Q (Spiel läuft)", laeuft: true, lage: .e) { $0.tasteQ() }
    lauf("02 Q→E (Spiel läuft)", laeuft: true, lage: .q) { $0.tasteE() }
    lauf("03 E→Q (ohne Spiel, E über Q)", laeuft: false, lage: .eUeberQ) { $0.tasteQ() }
    lauf("04 Q→E (ohne Spiel)", laeuft: false, lage: .q) { $0.tasteE() }
    lauf("05 nichts→E", laeuft: true, lage: .nichts) { $0.tasteE() }
    lauf("06 E→nichts", laeuft: true, lage: .e) { $0.tasteE() }
    lauf("07 E→nichts (Esc)", laeuft: true, lage: .e) { $0.tasteEsc() }
    lauf("08 nichts→Q", laeuft: true, lage: .nichts) { $0.tasteQ() }
    lauf("09 Q→nichts", laeuft: true, lage: .q) { $0.tasteQ() }
    lauf("10 Q→nichts (Esc)", laeuft: true, lage: .q) { $0.tasteEsc() }
    lauf("11 Tab→E", laeuft: true, lage: .tab) { $0.tasteE() }
    lauf("12 E→Tab", laeuft: true, lage: .e) { $0.tasteTab() }
    lauf("13 Tab→Q", laeuft: true, lage: .tab) { $0.tasteQ() }
    lauf("14 Q→Tab", laeuft: true, lage: .q) { $0.tasteTab() }
    lauf("15 E→Q (ohne Spiel, Esc)", laeuft: false, lage: .eUeberQ) { $0.tasteEsc() }
    // Umlenken mitten in der Abfolge (28.11. spät): vom gerade sichtbaren Stand weiter, ohne Sprung
    lauf("16 Q→E, nach 120 ms zurück", laeuft: false, lage: .q) { a in a.tasteE(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { a.tasteQ() } }
    lauf("17 Q→E, nach 380 ms zurück", laeuft: false, lage: .q) { a in a.tasteE(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) { a.tasteQ() } }
    lauf("18 E→Q, nach 360 ms zurück", laeuft: false, lage: .eUeberQ) { a in a.tasteQ(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) { a.tasteE() } }
    lauf("19 E→Q, nach 150 ms zurück", laeuft: true, lage: .e) { a in a.tasteQ(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { a.tasteE() } }
    lauf("20 Status→E", laeuft: false, lage: .status) { $0.tasteE() }
    lauf("21 E über Status→nichts", laeuft: false, lage: .statusE) { $0.tasteE() }
    lauf("22 Tab zu", laeuft: true, lage: .tab) { $0.tasteTab() }
    // 28.11. spät: Start ↔ „Verbinde …“ wie E ↔ Q (EINE Hülle), Übergabe Start → Spiel, Zustand → Spiel
    lauf("23 Start→Status (Verbinde, Hülle)", laeuft: false, lage: .qLaedt) { $0.startZuStatus() }
    lauf("24 Status→Start (Q, Hülle)", laeuft: false, lage: .status) { $0.tasteQ() }
    lauf("25 Start→Spiel (Übergabe, erstes Bild)", laeuft: false, lage: .qLaedt) { $0.startUebergabe() }
    lauf("26 Status→Spiel (Bild kommt)", laeuft: false, lage: .status) { $0.o.setzeStatus(nil) }
    // Setup beim ersten Start (einrichtung.swift): Start → Setup nach dem Intro, Setup → Start mit „Start playing“
    lauf("27 Start→Setup (Wischen)", laeuft: false, lage: .q) { $0.startZuSetup() }
    lauf("28 Setup→Start (Wischen)", laeuft: false, lage: .setup) { $0.setupZuStart() }
    lauf("29 Setup→Start (Spiel läuft)", laeuft: true, lage: .setup) { $0.setupZuStart() }
    if kreuzLauf {
        print("FADENKREUZE GESAMT: \(kreuzGesamt.text)")
        // Leck-Prüfung: 10 × E, E→Q, Q→Tab, Tab zu, Q, Q→E, E zu – danach Ebenen zählen
        let fenster = NSWindow(contentRect: groesse, styleMask: [.borderless], backing: .buffered, defer: false)
        let b = NSView(frame: groesse); fenster.contentView = b
        let spiel = VorschauSzene(frame: groesse); spiel.wantsLayer = true; spiel.dunkel = true; b.addSubview(spiel)
        let app = PruefApp(b: b, laeuft: true)
        func warte(_ s: Double = 0.75) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func zaehle(_ t: String) {
            guard let wl = b.layer else { return }
            let z = ebenenZaehlen(wl)
            let rg = { (v: NSView) -> Int in var n = 0; func g(_ x: NSView) { if x is RasterGrund || x is MenueLinien { n += 1 }; x.subviews.forEach(g) }; g(v); return n }(b)
            print("  \(t): \(z.alle) Ebenen, sichtbare Fadenkreuz-Balken \(z.kreuzBalken), sichtbare Linien-Stücke \(z.linienBalken), Raster-Ansichten \(rg), Ansichten im Wirt \(b.subviews.count) – \(kreuzMessen(b, zeit: 0).text)")
        }
        app.tasteE(); warte(); zaehle("nach 1. E")
        app.tasteE(); warte()
        for _ in 0..<10 {
            app.tasteE(); warte(); app.tasteQ(); warte(); app.tasteTab(); warte(); app.tasteTab(); warte()
            app.tasteQ(); warte(); app.tasteE(); warte(); app.tasteE(); warte(); app.tasteQ(); warte()
        }
        app.tasteE(); warte(); zaehle("nach 10 Runden, E offen")
        app.tasteQ(); warte(); zaehle("dann Q offen")
        app.tasteTab(); warte(); zaehle("dann Tab offen")
        app.tasteTab(); warte(); zaehle("dann alles zu")
        fenster.close()
    }
    print("gleiche Texte blieben stehen (statt zu zerfallen): \(Bewegung.gleicheTexte)")
    print(fehlerGesamt == 0 ? "ALLE SAUBER" : "FEHLER GESAMT: \(fehlerGesamt)")
}

// MARK: - Kontaktbogen der Zustände und Mikro-Bewegungen (28.11.)

/// Bypass.app/Contents/MacOS/Bypass --mikro <Ordner>: unsichtbares Fenster (1920 × 1200, Bühne ×1,6 – prüft auch die
/// Haarlinien), Bedienteile in Ruhe, schwebend, gewählt + schwebend, mit Fokus, das offene Aufklappmenü und je Bedienteil
/// einige Bilder seiner Bewegung (Mikro.aufnahme: Bahnen sammeln, dann zu festen Zeiten setzen und per render(in:) zeichnen).
/// Hinweis: render(in:) zeigt keine Differenz-Mischung – der invertierte Blitz erscheint dort als weiße Fläche.
/// Mikro-Bögen: Overlays bis zum Ende am Leben halten – EinstellungsFenster.overlay ist unowned, verspätete Neuaufbauten
/// (spaeterNeu) einer früheren Szene liefen sonst in ein freigegebenes Overlay (Absturz nach Bogen 5)
private var mikroGehalten: [AnyObject] = []
private func mikroHalte<T: AnyObject>(_ o: T) -> T { mikroGehalten.append(o); return o }
func mikroBogenLaufen(ordner: String) {
    try? FileManager.default.createDirectory(atPath: ordner, withIntermediateDirectories: true)
    Bewegung.ruhigAus = true
    let groesse = NSRect(x: 0, y: 0, width: 1920, height: 1200)
    func alleZeichnen(_ l: CALayer) { l.displayIfNeeded(); l.sublayers?.forEach(alleZeichnen) }
    func ohneAnimation(_ l: CALayer) { l.removeAllAnimations(); l.sublayers?.forEach(ohneAnimation) }
    func szene(_ baue: (NSView) -> Void) -> (NSWindow, NSView) {
        let fenster = NSWindow(contentRect: groesse, styleMask: [.borderless], backing: .buffered, defer: false)
        let b = NSView(frame: groesse); b.wantsLayer = true
        b.layer?.backgroundColor = NSColor.black.cgColor
        fenster.contentView = b
        let spiel = VorschauSzene(frame: groesse); spiel.dunkel = true; spiel.wantsLayer = true
        b.addSubview(spiel)
        baue(b)
        b.layoutSubtreeIfNeeded(); b.displayIfNeeded(); CATransaction.flush()
        return (fenster, b)
    }
    /// Ausschnitt `r` (Koordinaten von b, y nach oben) in 2× als Bild
    func bild(_ b: NSView, _ r: NSRect) -> CGImage? {
        b.layoutSubtreeIfNeeded(); b.displayIfNeeded()
        guard let wurzel = b.layer else { return nil }
        ohneAnimation(wurzel)
        alleZeichnen(wurzel)
        let sk: CGFloat = 2, w = Int(groesse.width * sk), h = Int(groesse.height * sk)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(NSColor.black.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: sk, y: sk)
        wurzel.render(in: ctx)
        let ganz = ctx.makeImage()
        let c = CGRect(x: r.minX * sk, y: (groesse.height - r.maxY) * sk, width: r.width * sk, height: r.height * sk).integral
        return ganz?.cropping(to: c)
    }
    /// Bogen: Zeilen aus (Titel, Bilder); schreibt PNG
    func bogen(_ name: String, _ zeilen: [(String, [(String, CGImage?)])]) {
        let bilder = zeilen.flatMap { $0.1.compactMap { $0.1 } }
        guard let maxW = bilder.map({ $0.width }).max(), let maxH = bilder.map({ $0.height }).max() else { return }
        let spalten = zeilen.map { $0.1.count }.max() ?? 1
        let rand = 24, kopf = 44, unter = 34
        let W = rand + spalten * (maxW + rand), H = rand + zeilen.count * (kopf + maxH + unter + rand)
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.setFillColor(CGColor(gray: 0.13, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        for (zi, (titel, reihe)) in zeilen.enumerated() {
            let y0 = H - rand - zi * (kopf + maxH + unter + rand)
            (titel as NSString).draw(at: NSPoint(x: rand, y: y0 - 32), withAttributes: [.font: NSFont.systemFont(ofSize: 22, weight: .semibold), .foregroundColor: NSColor.white])
            for (si, (b, i)) in reihe.enumerated() {
                let x = rand + si * (maxW + rand)
                if let i { ctx.draw(i, in: CGRect(x: x, y: y0 - kopf - i.height, width: i.width, height: i.height)) }
                (b as NSString).draw(at: NSPoint(x: x, y: y0 - kopf - maxH - 28), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 17, weight: .regular), .foregroundColor: NSColor(white: 0.75, alpha: 1)])
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        if let i = ctx.makeImage() { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(ordner)/\(name).png")) }
    }
    /// Bewegung aufnehmen und zu den Zeiten zeigen
    func bewegung(_ b: NSView, _ r: () -> NSRect, zeiten: [Double], _ los: () -> Void) -> [(String, CGImage?)] {
        Mikro.aufnahme = []; Mikro.aufnahmeEnde = []
        los()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))   // verzögerte Starts (Quellen-Zeile)
        var aus: [(String, CGImage?)] = []
        for t in zeiten { Mikro.probe(t); aus.append((String(format: "%.0f ms", t * 1000), bild(b, r()))) }
        Mikro.aufnahme = nil
        for f in Mikro.aufnahmeEnde { f() }; Mikro.aufnahmeEnde = []
        return aus
    }
    func finde(_ v: NSView, _ passt: (NSView) -> Bool) -> NSView? {
        if passt(v) { return v }
        for u in v.subviews { if let t = finde(u, passt) { return t } }
        return nil
    }
    func rahmen(_ v: NSView, in b: NSView, rand: CGFloat = 14) -> NSRect { v.convert(v.bounds, to: b).insetBy(dx: -rand, dy: -rand) }
    let zeiten = [0, 0.05, 0.1, 0.16, 0.25]

    // 1) Einstellungen: Haarlinien bei ×1,6, Zustände, Aufklappmenü
    do {
        var o: Overlay!
        let (f, b) = szene { b in o = mikroHalte(Overlay(daten: VorschauDaten(), wirt: b)); o.oeffneFeld("Quelle", animiert: false) }
        _ = f
        let e = o.einstellungsFenster
        e.layoutSubtreeIfNeeded()
        let ganz = bild(b, groesse)
        if let ganz { try? NSBitmapImageRep(cgImage: ganz).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(ordner)/einstellungen-1920.png")) }
        let geraet = finde(e) { $0.accessibilityRole() == .popUpButton }!
        let segment = finde(e) { $0.accessibilityRole() == .radioGroup }!
        let pruefen = finde(e) { $0.accessibilityLabel() == "Test" }!
        let bildEintrag = finde(e) { $0.accessibilityLabel() == "Picture" && $0 is KlickSteuer }!
        let quelleEintrag = finde(e) { $0.accessibilityLabel() == "Source" && $0 is KlickSteuer }!
        let schalter = finde(e) { $0.accessibilityRole() == .checkBox }
        var zust: [(String, [(String, CGImage?)])] = []
        func zustand(_ name: String, _ v: NSView, _ setzen: [(String, () -> Void, () -> Void)]) {
            var r: [(String, CGImage?)] = [("ruhe", bild(b, rahmen(v, in: b)))]
            for (n, an, aus) in setzen { an(); v.needsDisplay = true; r.append((n, bild(b, rahmen(v, in: b)))); aus(); v.needsDisplay = true }
            zust.append((name, r))
        }
        let st = { (v: NSView) in v as! Steuer }
        zustand("Index: Bild / Quelle (gewählt)", bildEintrag, [
            ("schwebt", { st(bildEintrag).schwebt = true }, { st(bildEintrag).schwebt = false }),
            ("gedrückt", { st(bildEintrag).gedrueckt = true }, { st(bildEintrag).gedrueckt = false }),
            ("gewählt+schwebt", { st(quelleEintrag).schwebt = true }, { st(quelleEintrag).schwebt = false }),
            ("Fokus", { ControllerMenue.vorschauRing(um: bildEintrag, in: e) }, { e.subviews.last?.removeFromSuperview() })])
        let fs = segment as! FeldSchweben
        zustand("Segment 60 Hz | 30 Hz (Schweben je Feld)", segment, [
            ("Feld 1 schwebt", { fs.schwebeFeld(0) }, { fs.schwebeFeld(nil) }),
            ("Feld 2 schwebt", { fs.schwebeFeld(1) }, { fs.schwebeFeld(nil) }),
            ("Fokus", { ControllerMenue.vorschauRing(um: segment, in: e) }, { e.subviews.last?.removeFromSuperview() })])
        zustand("Knopf Prüfen", pruefen, [
            ("schwebt", { st(pruefen).schwebt = true }, { st(pruefen).schwebt = false }),
            ("gedrückt", { st(pruefen).gedrueckt = true }, { st(pruefen).gedrueckt = false }),
            ("Fokus", { ControllerMenue.vorschauRing(um: pruefen, in: e) }, { e.subviews.last?.removeFromSuperview() })])
        zustand("Auswahl (Auslöser)", geraet, [
            ("schwebt", { st(geraet).schwebt = true }, { st(geraet).schwebt = false }),
            ("Fokus", { ControllerMenue.vorschauRing(um: geraet, in: e) }, { e.subviews.last?.removeFromSuperview() })])
        if let schalter {
            zustand("Schalter", schalter, [("schwebt", { st(schalter).schwebt = true }, { st(schalter).schwebt = false })])
        }
        bogen("mikro-1-zustaende", zust)

        // Aufklappmenü: aufklappen, offen, Schweben, Tastatur, zuklappen
        var dd: [(String, [(String, CGImage?)])] = []
        let unterhalb = { () -> NSRect in let r = geraet.convert(geraet.bounds, to: b); return NSRect(x: r.minX - 40, y: r.minY - 240, width: r.width + 80, height: r.height + 270) }
        dd.append(("Aufklappen (wächst aus dem Auslöser, Zeilen nacheinander)", bewegung(b, unterhalb, zeiten: [0, 0.04, 0.08, 0.12, 0.18, 0.3]) { (geraet as! KlickSteuer).ausloesen() }))
        if let m = Menue.offen {
            var z: [(String, CGImage?)] = [("offen", bild(b, unterhalb()))]
            m.bewege(1); z.append(("Tastatur ↓", bild(b, unterhalb())))
            m.bewege(1); z.append(("Tastatur ↓↓", bild(b, unterhalb())))
            Steuer.schwebenWeg()
            dd.append(("Offen · Fokus = Schweben · gewählt = invertiert", z))
            dd.append(("Zuklappen", bewegung(b, unterhalb, zeiten: [0, 0.04, 0.08, 0.12]) { m.schliesse() }))
            m.removeFromSuperview()
        }
        bogen("mikro-2-aufklappmenue", dd)

        // Bewegungen in den Einstellungen – je eine frische Szene (ein Klick baut die Seite später neu)
        var bw: [(String, [(String, CGImage?)])] = []
        func frisch(_ titel: String, _ passt: @escaping (NSView) -> Bool, _ los: @escaping (NSView) -> Void) {
            var o2: Overlay!
            let (f2, b2) = szene { b in o2 = mikroHalte(Overlay(daten: VorschauDaten(), wirt: b)); o2.oeffneFeld("Quelle", animiert: false) }
            _ = f2
            guard let v = finde(o2.einstellungsFenster, passt) else { return }
            bw.append((titel, bewegung(b2, { rahmen(v, in: b2) }, zeiten: zeiten) { los(v) }))
        }
        frisch("Knopf: 1 pt hinein + Blitz (Differenz – render zeigt ihn weiß), Haarlinie läuft", { $0.accessibilityLabel() == "Test" }) { ($0 as! KlickSteuer).ausloesen() }
        frisch("Schalter: Block gleitet hinüber und streckt sich", { $0.accessibilityRole() == .checkBox }) { ($0 as! KlickSteuer).ausloesen() }
        frisch("Segment: Block gleitet und streckt sich", { $0.accessibilityRole() == .radioGroup }) { _ = ($0 as! ControllerBedienbar).controllerSeite(1) }
        bogen("mikro-3-einstellungen", bw)
    }

    // 2) Tab-Menü: jede Zelle eine eigene Bewegung
    do {
        var m: SpielMenue!
        let (f, b) = szene { b in
            let o = mikroHalte(Overlay(daten: VorschauDaten(), wirt: b))
            var w = o.menueWerte(); w.zeile = "4K · 60 Hz · HDR"
            m = SpielMenue(werte: w); m.frame = b.bounds; b.addSubview(m); m.passeAn()
        }
        _ = f
        var tz: [(String, [(String, CGImage?)])] = []
        for (label, titel) in [("Photo", "Foto: Verschluss-Blitz"), ("Clip 30 s", "Clip: Haarlinie läuft im Uhrzeigersinn"), ("Record", "Aufnahme: rotes Quadrat pulsiert"), ("Full screen", "Vollbild: Eck-Klammern weiten sich")] {
            guard let z = finde(m, { $0.accessibilityLabel() == label && $0 is KlickSteuer }) else { continue }
            tz.append((titel, bewegung(b, { rahmen(z, in: b, rand: 18) }, zeiten: [0, 0.06, 0.12, 0.18, 0.26]) { (z as! KlickSteuer).ausloesen() }))
        }
        if let z = finde(m, { $0.accessibilityLabel() == "Balanced" }) {
            (z as! Steuer).schwebt = true
            let r = rahmen(z.superview!, in: b, rand: 0)
            tz.append(("Zustände", [("Ausgewogen schwebt", bild(b, NSRect(x: r.minX, y: z.convert(z.bounds, to: b).minY - 140, width: r.width, height: 220)))]))
            (z as! Steuer).schwebt = false
        }
        bogen("mikro-4-tab-menue", tz)
    }

    // 3) Startbildschirm: Quellen-Zeile wählen
    do {
        var s: StartKarte!
        let (f, b) = szene { b in
            var z = StartZustand()
            z.quellen = [QuellenStatus(punkt: .bereit, zeile: "Capture card ready", unter: "4K · 60 Hz · HDR · 9 ms"),
                         QuellenStatus(punkt: .bereit, zeile: "PS5 paired", unter: "Wakes up on start"),
                         QuellenStatus(punkt: .aus, zeile: "Not signed in", unter: "Takes a minute")]
            s = StartKarte(letzte: "karte", bildLaeuft: true, zustand: z)
            s.frame = b.bounds; b.addSubview(s); s.halt(); s.resizeSubviews(withOldSize: b.bounds.size)
        }
        _ = f
        var sz: [(String, [(String, CGImage?)])] = []
        var zeilen: [NSView] = []
        func sammle(_ v: NSView) { if v.accessibilityRole() == .radioButton && v is KlickSteuer { zeilen.append(v) }; v.subviews.forEach(sammle) }
        sammle(s)
        if let z = zeilen.dropFirst().first ?? zeilen.first {
            (z as! Steuer).schwebt = true
            sz.append(("Zeile schwebt", [("schwebt", bild(b, rahmen(z, in: b, rand: 6)))]))
            (z as! Steuer).schwebt = false
            sz.append(("Zeile gewählt: Pixelmuster wischt nach links", bewegung(b, { rahmen(z, in: b, rand: 6) }, zeiten: [0, 0.05, 0.1, 0.16, 0.25]) { (z as! KlickSteuer).ausloesen() }))
        }
        bogen("mikro-5-start", sz)
    }

    // 4) Regler auf der Pixel-Spur: Ziehen (Zellen kippen + Funken), Klick-Sprung (Welle), Verstärkung, Tab-Menü, Hinweis, ruhig
    do {
        var rz: [(String, [(String, CGImage?)])] = []
        func maus(_ v: NSView, _ typ: NSEvent.EventType, anteil a: CGFloat) -> NSEvent {
            let r = v as! PixelRegler
            let p = v.convert(NSPoint(x: r.x(anteil: a), y: v.bounds.midY), to: nil)
            return NSEvent.mouseEvent(with: typ, location: p, modifierFlags: [], timestamp: 0, windowNumber: v.window?.windowNumber ?? 0,
                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        /// Ziehen als Zeitachse: je Ereignis 16 ms, Bild 24 ms nach dem Ereignis (die Pops/Funken davor laufen weiter)
        func ziehen(_ b: NSView, _ v: NSView, rand: CGFloat, nach a1: CGFloat, schritte: Int, bilderBei: Set<Int>) -> [(String, CGImage?)] {
            let s = v as! Steuer
            let a0 = (v as! PixelRegler).anteil   // Griff greifen, wo er steht (kein Sprung vorab)
            Mikro.aufnahme = []; Mikro.aufnahmeEnde = []; Mikro.aufnahmeVersatz = 0
            s.mouseDown(with: maus(v, .leftMouseDown, anteil: a0))
            var aus: [(String, CGImage?)] = []
            for k in 1...schritte {
                Mikro.aufnahmeVersatz = Double(k) * 0.016
                s.mouseDragged(with: maus(v, .leftMouseDragged, anteil: a0 + (a1 - a0) * CGFloat(k) / CGFloat(schritte)))
                if bilderBei.contains(k) {
                    Mikro.probe(Mikro.aufnahmeVersatz + 0.024)
                    aus.append((String(format: "%.0f ms", (Mikro.aufnahmeVersatz + 0.024) * 1000), bild(b, rahmen(v, in: b, rand: rand))))
                }
            }
            Mikro.probe(Mikro.aufnahmeVersatz + 0.3)
            aus.append(("los + 300 ms", bild(b, rahmen(v, in: b, rand: rand))))
            s.mouseUp(with: maus(v, .leftMouseUp, anteil: a1))
            Mikro.aufnahme = nil; Mikro.aufnahmeVersatz = 0
            for f in Mikro.aufnahmeEnde { f() }; Mikro.aufnahmeEnde = []
            return aus
        }
        func tonSeite() -> (NSView, NSView, Overlay) {
            var o: Overlay!
            let (f, b) = szene { b in o = mikroHalte(Overlay(daten: VorschauDaten(), wirt: b)); o.oeffneFeld("Ton", animiert: false) }
            _ = f
            return (b, o.einstellungsFenster, o)
        }
        let zeitenSprung = [0, 0.03, 0.06, 0.1, 0.16, 0.25]
        // Lautstärke ziehen 80 % → 140 %
        do {
            let (b, e, o) = tonSeite(); defer { withExtendedLifetime(o) {} }
            if let v = finde(e, { $0.accessibilityLabel() == "Volume" && $0 is PixelRegler }) {
                rz.append(("Lautstärke ziehen 80 % → 140 % (Zellen kippen mit Pop, Funken hinter dem Griff, über 100 % Schachbrett)",
                           ziehen(b, v, rand: 10, nach: 0.7, schritte: 24, bilderBei: [2, 5, 9, 14, 20, 24])))
            }
        }
        // Lautstärke Klick-Sprung 40 % → 180 % (Welle) und zurück
        do {
            let (b, e, o) = tonSeite(); defer { withExtendedLifetime(o) {} }
            if let v = finde(e, { $0.accessibilityLabel() == "Volume" && $0 is PixelRegler }) {
                let s = v as! Steuer
                rz.append(("Klick-Sprung 40 % → 180 % (Welle, 8 ms je Zelle, ≤ 0,25 s)", bewegung(b, { rahmen(v, in: b, rand: 10) }, zeiten: zeitenSprung) {
                    s.mouseDown(with: maus(v, .leftMouseDown, anteil: 0.9)); s.mouseUp(with: maus(v, .leftMouseUp, anteil: 0.9))
                }))
                rz.append(("Klick-Sprung zurück 180 % → 20 %", bewegung(b, { rahmen(v, in: b, rand: 10) }, zeiten: zeitenSprung) {
                    s.mouseDown(with: maus(v, .leftMouseDown, anteil: 0.1)); s.mouseUp(with: maus(v, .leftMouseUp, anteil: 0.1))
                }))
                // Zustände: Verstärkung, Schweben, Pfeiltaste
                s.mouseDown(with: maus(v, .leftMouseDown, anteil: 0.8)); s.mouseUp(with: maus(v, .leftMouseUp, anteil: 0.8))
                var z: [(String, CGImage?)] = [("160 % Ruhe", bild(b, rahmen(v, in: b, rand: 10)))]
                s.schwebt = true; z.append(("schwebt (Zellen heller, Griff größer)", bild(b, rahmen(v, in: b, rand: 10)))); s.schwebt = false
                ControllerMenue.vorschauRing(um: v, in: e); z.append(("Fokus", bild(b, rahmen(v, in: b, rand: 10)))); e.subviews.last?.removeFromSuperview()
                rz.append(("Zustände", z))
                rz.append(("Controller/Pfeil → (ein Schritt, Pop)", bewegung(b, { rahmen(v, in: b, rand: 10) }, zeiten: [0, 0.02, 0.04, 0.08]) {
                    _ = (v as! ControllerBedienbar).controllerSeite(1)
                }))
            }
        }
        // Bild: Helligkeit (ab der Mitte) nach links ziehen
        do {
            var o: Overlay!
            let (f, b) = szene { b in o = mikroHalte(Overlay(daten: VorschauDaten(), wirt: b)); o.oeffneFeld("Bild", animiert: false) }
            _ = f
            defer { withExtendedLifetime(o) {} }
            if let v = finde(o.einstellungsFenster, { $0 is PixelRegler }) {
                rz.append(("Helligkeit (ab der Mitte) nach links ziehen", ziehen(b, v, rand: 10, nach: 0.12, schritte: 18, bilderBei: [3, 8, 13, 18])))
            }
        }
        // Farbe: Verlauf je Zelle
        do {
            var o: Overlay!
            let (f, b) = szene { b in o = mikroHalte(Overlay(daten: VorschauDaten(), wirt: b)); o.oeffneFeld("Bild", animiert: false) }   // Farbe gehört seit 29.11. zur Seite Picture
            _ = f
            defer { withExtendedLifetime(o) {} }
            var regler: [NSView] = []
            func sammle(_ v: NSView) { if let r = v as? PixelRegler, r.an { regler.append(v) }; v.subviews.forEach(sammle) }
            sammle(o.einstellungsFenster)
            if let v = regler.first {
                rz.append(("Farbe: erster aktiver Regler ziehen", ziehen(b, v, rand: 10, nach: 0.85, schritte: 12, bilderBei: [3, 7, 12])))
            }
        }
        // Tab-Menü: Ton-Balken
        do {
            var m: SpielMenue!
            let (f, b) = szene { b in
                let o = mikroHalte(Overlay(daten: VorschauDaten(), wirt: b))
                var w = o.menueWerte(); w.zeile = "4K · 60 Hz · HDR"
                m = SpielMenue(werte: w); m.frame = b.bounds; b.addSubview(m); m.passeAn()
            }
            _ = f
            if let v = finde(m, { $0 is PixelRegler }) {
                rz.append(("Tab-Menü: Ton ziehen", ziehen(b, v, rand: 10, nach: 0.3, schritte: 18, bilderBei: [3, 8, 13, 18])))
                let s = v as! Steuer
                rz.append(("Tab-Menü: Klick-Sprung → 100 %", bewegung(b, { rahmen(v, in: b, rand: 10) }, zeiten: zeitenSprung) {
                    s.mouseDown(with: maus(v, .leftMouseDown, anteil: 1)); s.mouseUp(with: maus(v, .leftMouseUp, anteil: 1))
                }))
            }
        }
        // Bewegung reduzieren: sofort der Endstand
        do {
            let (b, e, o) = tonSeite(); defer { withExtendedLifetime(o) {} }
            if let v = finde(e, { $0.accessibilityLabel() == "Volume" && $0 is PixelRegler }) {
                let s = v as! Steuer
                Bewegung.ruhigTest = true
                rz.append(("Bewegung reduzieren: Klick-Sprung → 150 % (sofort)", bewegung(b, { rahmen(v, in: b, rand: 10) }, zeiten: [0, 0.05]) {
                    s.mouseDown(with: maus(v, .leftMouseDown, anteil: 0.75)); s.mouseUp(with: maus(v, .leftMouseUp, anteil: 0.75))
                }))
                Bewegung.ruhigTest = false
            }
        }
        // Hinweis-Toast (gezeichnet)
        rz.append(("Hinweis-Toast", [("80 %", Tafeln.hinweis("Lautstärke 80 %", art: .laut(0.8), skala: 2)),
                                     ("160 % verstärkt", Tafeln.hinweis("Lautstärke 160 % (verstärkt)", art: .laut(1.6), skala: 2))]))
        bogen("mikro-6-regler", rz)
    }
}
