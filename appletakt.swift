import Foundation

/// Zeitplan für Apple (low latency), 29.11. – ersetzt für diesen Weg den CAMetalDisplayLink.
///
/// Warum: der Link ruft ~25 ms vor der Anzeige (fest, auch mit preferredFrameLatency 1, gemessen 29.11.) – das Apple-Mittelbild
/// musste also schon 25 ms vor seiner Anzeige fertig sein, obendrauf lagen Vorlauf (6 ms) und Puffer p95 + 4 ms: im Log
/// „Versatz 75 ms“. Im Vollbild lief der Link außerdem nach Störungen auf ~19 ms statt 16,7 ms (Raster aus, 43–58 Bilder/s).
///
/// Wie (wie FrameAmp): je Spielbild B zwei Schritte auf einem festen Bildschirmraster – Mittelbild(A,B), einen halben
/// Spieltakt später B selbst. Das Mittelbild wird gezeigt, sobald Apple fertig ist (gemessene Bereitzeit p95 + Rendern),
/// B genau einen halben Spieltakt danach. Die Warteschlange reicht über Paare hinweg (B des vorigen Paars steht noch an,
/// wenn das nächste Bild kommt), gerechnet wird ab Ankunft, gezeigt mit present(atTime:) auf dem Raster.
/// Reine Logik ohne Metal – der Prüfstand (pruefstand/takt_sim.swift) benutzt genau diesen Code.
struct AppleTakt {
    struct Schritt {
        var nr: Int          // Nummer des Spielbilds B des Paars (appleNr)
        var mitte: Bool      // true = Mittelbild (A,B), false = echtes B
        var pts: Double      // Inhaltszeit (für Karte→Bildschirm)
        var zeigen: Double   // Rasterpunkt, für den present(atTime:) gilt
        var zeit: Double     // ab wann gerechnet wird (zeigen − Vorlauf)
        var frist: Double    // spätester Rechenbeginn (zeigen − GPU-Bedarf); bis dahin wartet ein Mittelbild auf Apple
        /// Vorhersage (30.11.): B + halber Spieltakt aus Apples Fluss A→B (mitte = true: braucht Apples Ergebnis für nr);
        /// fehlt es bis zur Frist, wird B gehalten (nicht A)
        var vor = false
        /// Phase des Zwischenbilds zwischen A (0) und B (1): 0,5 bei 2×, 1/3 und 2/3 bei 3× (40 → 120); echtes B = 1
        var phase: Float = 1
    }
    enum Aktion { case warten(bis: Double?), zeigen(Schritt, zwischen: Bool), verwerfen(Schritt) }

    private(set) var schlange: [Schritt] = []
    /// Inhaltszeit → Anzeige (s) des letzten Mittelbilds (nur Anzeige)
    private(set) var versatz = 0.0
    /// Raster: Punkte phase + k·T (Phase einmal beim Start festgelegt, damit nichts wandert)
    private var phase = -1.0
    private var letzterIdx: Int?
    private var vorsprung = 0, sperreVor = 0
    /// Bereitzeit des Apple-Ergebnisses ab Ankunft (s), jüngste 240 (≈ 8 s)
    private var bereit: [Double] = []
    // Statistik
    private(set) var zwischen = 0, gehalten = 0, verworfen = 0, spaet = 0
    /// Schritte, die ungezeigt aus der Warteschlange fielen (überholt von einem neueren Paar) und Neu-Einrasten (30.11.:
    /// früher stumm – im Log „Plan 60 geplant, 0 gezeichnet“, bis der Zeitplan ausging)
    private(set) var ueberholt = 0, eingerastet = 0

    /// Annahme vor den ersten 20 Messungen (Low-Latency ~23 ms; Apple Flow ~28 ms → metalbild setzt 30 ms, sonst werden
    /// die ersten Paare zu früh geplant und A gehalten, bis der Plan einen Takt nach hinten rückt)
    var startBereit = 0.024
    /// p95 der Bereitzeit + 0,5 ms (vor 20 Messungen startBereit); 6–40 ms
    var bereitP: Double {
        guard bereit.count >= 20 else { return startBereit }
        let s = bereit.sorted()
        return min(0.040, max(0.006, s[Int(Double(s.count - 1) * 0.95)] + 0.0005))
    }
    mutating func merkeBereit(_ d: Double) {
        guard d > 0, d < 0.2 else { return }
        bereit.append(d); if bereit.count > 240 { bereit.removeFirst(bereit.count - 240) }
    }
    mutating func zuruecksetzen() {
        schlange.removeAll(); letzterIdx = nil; phase = -1; versatz = 0; vorsprung = 0; sperreVor = 0
    }
    mutating func statistikNull() { zwischen = 0; gehalten = 0; verworfen = 0; spaet = 0; ueberholt = 0; eingerastet = 0 }

    /// Neues Spielbild B (Nummer nr, Kartenzeit bp, Abstand zum vorigen ea) ist umgerechnet und an Apple übergeben (jetzt).
    /// vorlauf = Zeit vom Rechenbeginn bis GPU fertig + Reserve; gpu = reiner GPU-Bedarf (Frist für das Warten auf Apple).
    /// mitZwischen = false: kein Paar (erstes Bild, nach Pause/Menü) → nur B, so früh wie möglich.
    /// T = Bildschirmtakt, rasterNull = gemessene Phase der Bildschirmtakte (0 = unbekannt).
    /// vorhersage = true (30.11.): statt Mittelbild(A,B) vor B wird B sofort gezeigt und einen halben Spieltakt danach die
    /// Vorhersage B + ½ aus Apples Fluss A→B – kein Warten auf das Zwischenbild vor B (Prüfstand fg4k: ~45 statt ~92 ms im Fenster).
    /// n (Dez. 2026): Bilder je Spielbild – 2 (30 → 60, 60 → 120) oder 3 (40 → 120): n − 1 Zwischenbilder (Phasen k/n) aus
    /// EINEM Fluss A→B, dann B. Vorhersage nur bei n = 2.
    mutating func neuesBild(nr: Int, bp: Double, ea: Double, jetzt: Double, vorlauf: Double, gpu: Double, mitZwischen: Bool,
                            T: Double, rasterNull: Double, vorhersage vorWunsch: Bool = false, n nWunsch: Int = 2,
                            schritte: [Float]? = nil, schrittAbstand: Double = 1.0 / 60) {
        if phase < 0 { phase = rasterNull > 0 ? rasterNull - 0.001 : 0 }
        // 40 → 60 (Dez. 2026): feste Schrittliste je Spielbild ([⅓, B] oder [⅔]), ein Ausgabetakt (16,7 ms) je Schritt
        let liste = schritte.flatMap { $0.isEmpty ? nil : $0 }
        let n = liste.map { max(1, $0.count) } ?? max(2, min(3, nWunsch))
        let vorhersage = vorWunsch && n == 2 && liste == nil
        // Takte je Teilschritt (30 → 60 auf 120 Hz: 2; 60 → 120 und 40 → 120: 1; 40 → 60: 16,7 ms)
        let halbe = liste != nil ? max(1, Int((schrittAbstand / T).rounded())) : max(1, Int((ea / Double(n) / T).rounded()))
        // veraltete Schritte weg (Dez. 2026: bei 60 → 120 liegt B bis zu 3 Spielbilder hinter seiner Ankunft – fünf Paare zurück
        // immer, sonst nur vorbeigegangene; vorher drei Paare zurück → 60 → 120 verlor fast jedes B): früher drei Paare zurück immer, zwei Paare zurück nur, wenn ihr Rasterpunkt schon vorbei ist.
        // (30.11.: vorher fiel B des vorletzten Paars immer heraus – braucht Apple länger als ~30 ms, liegt B mehr als 66 ms
        // nach seiner Ankunft, also hinter dem übernächsten Bild → Prüfstand 4K-HDR-Vollbild bis 146 fehlende B in 15 s, Takt 33 ms)
        let vorher = schlange.count
        schlange.removeAll { $0.nr < nr - 4 || ($0.nr < nr - 1 && $0.zeigen < jetzt - T) }
        ueberholt += vorher - schlange.count
        func idx(_ t: Double) -> Int { Int(((t - phase) / T).rounded(.up)) }
        func punkt(_ i: Int) -> Double { phase + Double(i) * T }
        let frueh = jetzt + vorlauf                      // früher kann gar nichts erscheinen
        if !mitZwischen {
            // Sprung (Menü, Pause): B sofort, Raster neu
            schlange.removeAll()
            var i = idx(frueh)
            if let l = letzterIdx, i <= l { i = l + 1 }
            letzterIdx = i; vorsprung = 0
            schlange.append(Schritt(nr: nr, mitte: false, pts: bp, zeigen: punkt(i), zeit: punkt(i) - vorlauf, frist: punkt(i) - gpu))
            versatz = punkt(i) - bp
            return
        }
        // frühester sicherer Punkt fürs erste Zwischenbild: Apple fertig (p95 ab Ankunft) + GPU; davor wartet der Schritt höchstens
        // bis zur Frist auf Apple (der Rechen-Faden weckt), danach wird A gehalten.
        // Vorhersage: der erste Schritt ist B, die Vorhersage (braucht Apple) folgt `halbe` Takte später → B so viel früher
        let sicher = vorhersage ? max(jetzt + bereitP + gpu + 0.0005 - Double(halbe) * T, frueh) : max(jetzt + bereitP + gpu + 0.0005, frueh)
        // Schritte des Paars ab dem ersten: (n − 1) Zwischenbilder + B, je `halbe` Takte auseinander
        let spanne = (n - 1) * halbe
        var i: Int
        if let l = letzterIdx {
            // fester Rhythmus: ein Teilschritt je Bild. Nur verschieben, wenn es sein muss (später: Apple würde es
            // nicht schaffen) oder wenn ein Takt früher 60 Paare in Folge sicher gereicht hätte (früher: weniger Verzögerung).
            // Sonst bliebe ein schwankendes p95 nicht folgenlos: jede Verschiebung ist ein 25- oder 8-ms-Abstand.
            i = l + halbe
            // Nach einem Verschieben nach hinten 10 s lang nicht wieder vor (sonst pendelt es an der Takt-Grenze: 8/33 ms)
            if sperreVor > 0 { sperreVor -= 1 }
            if punkt(i) < sicher - 0.25 * T {
                while punkt(i) < sicher - 0.25 * T { i += 1 }
                vorsprung = 0; sperreVor = 300
            } else if sperreVor == 0 && punkt(i - 1) >= sicher + 0.0005 && (i - 1 > l || (halbe == 1 && i - 1 == l && punkt(l) > jetzt + vorlauf)) {
                // (Dez. 2026: auch auf den Platz des noch ausstehenden B davor – bei 1 Takt je Schritt (60 → 120, 40 → 120) kam der
                // Plan sonst nie wieder nach vorn: Prüfstand 60 → 120 blieb bei 70 ms statt ~45 ms; kostet einmal ein ausgelassenes B)
                vorsprung += 1
                if vorsprung >= 60 { i -= 1; vorsprung = 0 }
            } else { vorsprung = 0 }
            // Neu einrasten (30.11.): liegt der feste Rhythmus mehr als einen Teilschritt + 1 Takt hinter dem sicheren Punkt (nach
            // einem Ausreißer im GPU-Bedarf, Sprung der Bereitzeit), nicht dort bleiben – sonst wächst die Verzögerung
            // dauerhaft oder die Schritte fallen ungezeigt aus der Warteschlange („0 gezeichnet“)
            if punkt(i) > sicher + Double(halbe + 1) * T + 0.0005 {
                i = max(idx(sicher), halbe == 1 && punkt(l) > jetzt + vorlauf ? l : l + 1); vorsprung = 0; eingerastet += 1
            }
        } else {
            i = idx(sicher)
        }
        if let l = letzterIdx, i < l || (i == l && (halbe > 1 || punkt(l) <= jetzt + vorlauf)) { i = l + 1 }
        // noch anstehende Schritte ab diesem Punkt (B des vorigen Paars kollidiert) → das neuere Bild gewinnt
        let vorKollision = schlange.count
        schlange.removeAll { idx($0.zeigen - 0.25 * T) >= i }
        ueberholt += vorKollision - schlange.count
        if vorhersage {
            // B sofort (sobald es ins Raster passt), die Vorhersage B + ½ einen halben Spieltakt später
            let i2 = i + halbe
            versatz = punkt(i) - bp
            schlange.append(Schritt(nr: nr, mitte: false, pts: bp, zeigen: punkt(i), zeit: punkt(i) - vorlauf, frist: punkt(i) - gpu))
            schlange.append(Schritt(nr: nr, mitte: true, pts: bp + ea / 2, zeigen: punkt(i2), zeit: punkt(i2) - vorlauf, frist: punkt(i2) - gpu, vor: true, phase: 1.5))
            letzterIdx = i2
            return
        }
        if let liste {
            // ea = Inhaltsabstand der Spielbilder (25 ms); Phase 1 = echtes B
            for (k, ph) in liste.enumerated() {
                let ik = i + k * halbe, pts = bp - ea * Double(1 - ph)
                if k == 0 { versatz = punkt(ik) - pts }
                schlange.append(Schritt(nr: nr, mitte: ph < 0.999, pts: pts, zeigen: punkt(ik), zeit: punkt(ik) - vorlauf, frist: punkt(ik) - gpu + (ph < 0.999 ? 0.25 * T : 0),
                                        phase: ph < 0.999 ? ph : 1))
            }
            letzterIdx = i + spanne
            return
        }
        versatz = punkt(i + spanne) - bp
        // Zwischenbilder dürfen bis ¼ Takt über die Frist hinaus auf ihre Rechnung warten (FG-Latenz 29.11.): der Plan darf ¼ Takt
        // vor dem sicheren Punkt liegen (siehe oben), mit der kleineren Anzeige-Reserve wurde sonst A gehalten (Prüfstand
        // Built-in 1080p 40 → 60: 6 % gehalten); ¼ Takt der Reserve kostet weniger als ein gehaltenes Bild
        let warteMitte = 0.25 * T
        for k in 1..<n {
            let ik = i + (k - 1) * halbe, ph = Double(k) / Double(n)
            schlange.append(Schritt(nr: nr, mitte: true, pts: bp - ea * (1 - ph), zeigen: punkt(ik), zeit: punkt(ik) - vorlauf, frist: punkt(ik) - gpu + warteMitte,
                                    phase: Float(ph)))
        }
        let iB = i + spanne
        schlange.append(Schritt(nr: nr, mitte: false, pts: bp, zeigen: punkt(iB), zeit: punkt(iB) - vorlauf, frist: punkt(iB) - gpu))
        letzterIdx = iB
    }

    /// Was jetzt zu tun ist. bereit(nr) = liegt Apples Mittelbild für das Paar nr vor?
    mutating func naechster(jetzt: Double, bereit: (Int) -> Bool) -> Aktion { naechster(jetzt: jetzt, bereitSchritt: { bereit($0.nr) }) }
    /// wie oben, „bereit“ je Schritt (Built-in, Dez. 2026: jede Phase eines Paars wird einzeln fertig)
    mutating func naechster(jetzt: Double, bereitSchritt bereit: (Schritt) -> Bool) -> Aktion {
        guard let s = schlange.first else { return .warten(bis: nil) }
        if jetzt < s.zeit { return .warten(bis: s.zeit) }
        // zu spät für seinen Rasterpunkt und schon der nächste dran: verwerfen (nie zwei Bilder in einen Takt)
        if schlange.count > 1, jetzt > schlange[1].frist {
            schlange.removeFirst(); verworfen += 1
            return .verwerfen(s)
        }
        if s.mitte {
            if bereit(s) { schlange.removeFirst(); zwischen += 1; if jetzt > s.frist { spaet += 1 }; return .zeigen(s, zwischen: true) }
            // Apple noch nicht fertig: bis zur Frist warten (der Rechen-Faden weckt), dann A halten (Vorhersage: B halten)
            if jetzt < s.frist { return .warten(bis: s.frist) }
            schlange.removeFirst(); gehalten += 1
            return .zeigen(s, zwischen: false)
        }
        schlange.removeFirst()
        if jetzt > s.frist { spaet += 1 }
        return .zeigen(s, zwischen: false)
    }
    var naechsteZeit: Double? { schlange.first?.zeit }
}

/// GPU-Bedarf für den Apple-Zeitplan (30.11.): Zeit von „Zeichen-Faden beginnt“ bis „GPU fertig“, als p95 der jüngsten 60
/// Bilder, Ausreißer über 30 ms verworfen, höchstens 12 ms. Vorher: Maximum mit langsamem Abbau – ein einziger Ausreißer
/// (blockierendes nextDrawable, erstes Weichzeichnen, neuer MetalFX-Skalierer; Prüfstand bis 144 ms) schob den Plan über zwei
/// Paare in die Zukunft, die Schritte fielen ungezeigt heraus, und weil nichts mehr gezeichnet wurde, sank der Wert nie wieder.
///
/// FG-Latenz (29.11. 22:37): gemessen wird ab „Drawable da“ (metalbild), nicht mehr ab Faden-Start – das Warten auf ein freies
/// Drawable (Log „Drawable 7,5–8,1 ms“) entsteht erst, WEIL der Vorlauf groß ist (2 Drawables, das vorige wartet noch auf seinen
/// Rasterpunkt); im Bedarf mitgezählt schob es Vorlauf und Bedarf gegenseitig hoch (Log „GPU-Bedarf p95 10,2 / 12,0 ms“).
struct GpuBedarf {
    private var werte: [Double] = []
    /// Anzahl der jüngsten Werte (Standard 60 ≈ 0,5 s bei 120 Bildern/s; der 120-Deckel nimmt ~4 s, Fortnite-120)
    var kapazitaet = 60
    var anzahl: Int { werte.count }
    mutating func merke(_ d: Double) {
        guard d > 0, d < 0.030 else { return }
        werte.append(d); if werte.count > kapazitaet { werte.removeFirst(werte.count - kapazitaet) }
    }
    mutating func zuruecksetzen() { werte.removeAll() }
    /// p95 (s), vor 10 Messungen `start`
    func p95(start: Double = 0.006) -> Double {
        guard werte.count >= 10 else { return start }
        let s = werte.sorted()
        return min(0.012, max(0.0015, s[Int(Double(s.count - 1) * 0.95)]))
    }
    /// Vorlauf (Rechenbeginn vor dem Rasterpunkt) und GPU-Frist für AppleTakt.neuesBild. Im Fenster zeigt WindowServer ein
    /// Bild frühestens ~16 ms nach GPU-Ende; unter ~7 ms Reserve vor dem Ziel kommt es 18 statt 9 ms später, wechselnd =
    /// Takt 25/8,5 ms (Log 29.11., Prüfstand fg4k: mit 7 ms Fenster-Reserve 96–99 % gleichmäßig statt 52–66 %).
    /// reserve = Fenster-Reserve (Fenster) bzw. kleine Vollbild-Reserve gegen die 5 % über dem p95
    static func zeitplan(gpu: Double, reserve: Double) -> (vorlauf: Double, gpu: Double) {
        (min(0.014, 0.002 + gpu) + reserve, max(0.0015, gpu) + reserve)
    }
}

/// Anzeige-Reserve nachregeln (Prüfung 29.11.): echtes Log im Vollbild (ProMotion/VRR, „metal-vrr Vollbild“) zeigt, dass macOS
/// dort NICHT direkt nach GPU-Ende zeigt: mit 2–4 ms GPU-Reserve vor dem Ziel kamen die Bilder 3–10 ms zu spät, oft abwechselnd
/// (Abweichung „3:24 10:17“ → Takt 24/9,5 ms bzw. 21,5/12 ms), mit 9–10 ms Reserve pünktlich (Abweichung „0:60“, Takt 16,5×60).
///
/// Neu (FG-Latenz, Log 29.11. 22:37): der alte Regler zählte JEDES späte Bild – auch solche, die mit 16–20 ms GPU-Reserve
/// trotzdem 4–14 ms später erschienen („Abweichung 14:55 | GPU-Reserve 20:53“, „4:59 | 20:53“). Gegen diese Verspätung hilft
/// mehr Reserve nicht, der Regler fuhr aber bis +12 ms hoch und blieb dort (Senken erst nach 60 s Sperre + 5 ruhigen
/// Auswertungen, die nie kamen) – jede ms Reserve verschiebt den ganzen Plan um eine ms nach hinten (Karte→Bildschirm 106–141 ms).
/// Jetzt:
///   – „knapp“ zählt nur ein spätes Bild, dessen GPU-Reserve unter `knappUnter` lag (Vollbild 10 ms, Fenster 1 Takt + 4 ms);
///     nur knappe Verspätung erhöht die Reserve (+2 ms ab 5 %, +3 ms ab 40 %).
///   – Obergrenze 10 ms statt 12 (Vollbild 2 + 10 = 12 ms, gemessen pünktlich ab 9–10 ms; Fenster 7 + 10 = 17 ms).
///   – Senken (Hysterese): unter 1 % knapp in 2 Auswertungen in Folge → −1 ms, nie unter den „Boden“ (letzte zu knappe Stufe
///     + 1 ms, sinkt nach ~2 min Ruhe um 1 ms – kein Pendeln 6↔8 ms); kommen Bilder spät, obwohl die Reserve reichte
///     (Verspätung nicht durch Reserve heilbar), → −2 ms. Sperre nach dem Erhöhen nur 6 Auswertungen (≈ 12 s bei 60 Bildern/s).
struct AnzeigeNachregler {
    private(set) var extra = 0.0
    private var spaet = 0, knapp = 0, gesamt = 0, sperre = 0, ruhig = 0
    /// Queue-Prüfung 30.11.: späte Bilder MIT reichlich Reserve (≥ knappUnter + 3 ms) – kommen in derselben Auswertung ebenso
    /// viele späte Bilder mit viel wie mit wenig Reserve, liegt die Ursache nicht an der Reserve (Log 03:26: Abweichung 12 ms
    /// bei Reserve 11–13 ms UND bei 5–9 ms, Regler trotzdem +3 → +10) → nicht erhöhen
    private var spaetReichlich = 0, reichlich = 0
    /// Boden (Hysterese gegen Pendeln): tiefer als hier wird nicht gesenkt – die Reserve darunter war nachweislich zu knapp.
    /// Sinkt um 1 ms nach je 60 Auswertungen ohne knappe Verspätung (≈ 2 min bei 60 Bilder/s), damit er nicht ewig oben bleibt.
    private var boden = 0.0, bodenRuhig = 0
    /// Sperrklinke (Log 1.12. 12:10–12:13, 4K 30 → 60 im Fenster, OBS nahm auf): Auswertungen wechselten zwischen „knapp → +2 ms“
    /// (Boden auf alt + 1) und „spät trotz Reserve → −2 ms“ (nur bis zum Boden) – je Runde +1 ms, in 2 min von +1 auf +8 ms,
    /// Inhalt→Anzeige 73 → 102 ms, jede Änderung ein 25/33-ms-Ruckler. Jetzt: zeigt die Auswertung kurz nach einem Erhöhen
    /// „spät trotz Reserve“, war das Erhöhen falsch → Reserve UND Boden zurück auf den Stand davor; jede solche Rücknahme
    /// verlangt fürs nächste Erhöhen 10 % mehr knappe Bilder (baut sich nach ~2 min Ruhe wieder ab).
    private var vorErhoehung: (extra: Double, boden: Double)?
    private var seitErhoehung = 0
    private(set) var fehlErhoehungen = 0
    private var fehlRuhig = 0
    static let hoechst = 0.010
    /// Auswertungen in Folge mit „alle gleich spät“ (fürs Protokoll: nur die erste melden)
    private(set) var phasenFolge = 0
    /// spätes Bild mit weniger GPU-Reserve als dies = Reserve war zu knapp (s)
    static func knappUnter(vollbild: Bool, T: Double) -> Double { vollbild ? 0.010 : T + 0.004 }
    /// reserve = Rasterpunkt − GPU-Ende dieses Bilds (s; nil = unbekannt → zählt als knapp)
    /// Abweichungen der späten Bilder dieser Auswertung (s) – für die Erkennung „alle gleich spät“
    private var spaetWerte: [Double] = []
    /// Fortnite-120 (Log 1.12. 14:30–14:42, 1910 Meldungen): Frame Gen 60 → 120 an einer 119,87-Hz-Quelle, alle 120 Bilder
    /// ~20 ms zu spät („Abweichung 20:120“) bei 2–5 ms GPU-Reserve → der Regler zählte alles als „knapp“ und erhöhte jede
    /// Sekunde (+3 ms), ohne Wirkung. Fast alle Bilder um fast denselben Betrag zu spät (Streuung p10–p90 < 2 ms, Mitte > 5 ms) ist
    /// ein Phasen-/Warteschlangenfehler, kein Reserve-Mangel → nicht erhöhen.
    /// Prüfung 1.12. (Gegenprüfung): „alle genau einen Bildschirmtakt zu spät“ (Log: 116× „8:120“ bei 120 Hz) ist der typische
    /// echte Reserve-Mangel – jedes Bild verpasst seinen Takt knapp, +2–3 ms Reserve helfen. Als Phasenfehler gilt es erst, wenn
    /// die Mitte mehr als einen ganzen Takt (+3 ms) hinter dem Plan liegt (Fortnite: 20 ms bei 8,3 ms Takt) – das holt die
    /// Reserve (höchstens 10 ms, je Schritt 2–3 ms) nie ein. `schwelle` = Mindest-Mitte (s).
    static func gleichSpaet(_ werte: [Double], gesamt: Int, schwelle: Double = 0.005) -> Bool {
        guard gesamt >= 60, Double(werte.count) >= 0.9 * Double(gesamt) else { return false }
        let s = werte.sorted()
        let p10 = s[Int(Double(s.count - 1) * 0.1)], p50 = s[s.count / 2], p90 = s[Int(Double(s.count - 1) * 0.9)]
        return p50 > max(0.005, schwelle) && p90 - p10 < 0.002
    }
    /// Mindest-Mitte für gleichSpaet aus dem letzten Bild: ein ganzer Takt (+3 ms) über dem, was noch als pünktlich gilt
    private var phasenSchwelle = 0.0
    mutating func merke(abweichung ab: Double, reserve: Double? = nil, vollbild: Bool, T: Double) {
        gesamt += 1
        phasenSchwelle = (vollbild ? T : 2 * T) + 0.003
        let viel = (reserve ?? 0) >= AnzeigeNachregler.knappUnter(vollbild: vollbild, T: T) + 0.003
        if viel { reichlich += 1 }
        if ab > (vollbild ? 0.0015 : T + 0.0015) {
            spaet += 1
            if spaetWerte.count < 400 { spaetWerte.append(ab) }
            if viel { spaetReichlich += 1 }
            if (reserve ?? 0) < AnzeigeNachregler.knappUnter(vollbild: vollbild, T: T) { knapp += 1 }
        }
    }
    /// Obergrenze von außen (Vollbild: Vorlauf < 1 Ausgabeschritt), nie unter 0
    mutating func kappen(_ grenze: Double) { let g = max(0, min(AnzeigeNachregler.hoechst, grenze)); self.grenze = g; if extra > g { extra = g }; if boden > g { boden = g } }
    /// zuletzt gesetzte Obergrenze (kappen). Log 1.12. 14:20–14:22 (4K30 → 60, Vollbild): der Vorlauf war schon ohne Zusatz-Reserve
    /// gekappt (GPU p95 10,8 ms + 2 + 2 > Kappe 13,7 ms) → kappen(0) nach jeder Auswertung; der Regler „erhöhte“ trotzdem alle 2 s
    /// auf +2/+3 ms und meldete es, ohne dass sich etwas änderte (Pendeln im Protokoll, Boden/Sperre liefen ins Leere).
    /// Jetzt: ohne Luft unter der Grenze wird nicht erhöht; gemeldet wird das höchstens alle 15 Auswertungen (≈ 30 s).
    private(set) var grenze = AnzeigeNachregler.hoechst
    private var amAnschlag = 0
    mutating func zaehlerNull() { spaet = 0; knapp = 0; gesamt = 0; spaetReichlich = 0; reichlich = 0; spaetWerte.removeAll(keepingCapacity: true) }
    mutating func zuruecksetzen() { extra = 0; spaet = 0; knapp = 0; gesamt = 0; sperre = 0; ruhig = 0; boden = 0; bodenRuhig = 0; spaetReichlich = 0; reichlich = 0; spaetWerte.removeAll(); phasenFolge = 0
        vorErhoehung = nil; seitErhoehung = 0; fehlErhoehungen = 0; fehlRuhig = 0; grenze = AnzeigeNachregler.hoechst; amAnschlag = 0 }
    /// alle 120 gezeigten Bilder auswerten; Rückgabe: Text, wenn sich die Reserve geändert hat
    mutating func auswerten() -> String? {
        guard gesamt >= 120 else { return nil }
        var anteil = Double(knapp) / Double(gesamt)
        let anteilSpaet = Double(spaet) / Double(gesamt)
        // Bilder mit reichlich Reserve kommen genauso oft zu spät (≥ 50 % von ihnen, mindestens 10): mehr Reserve hilft nicht
        let trotzReserve = reichlich >= 10 && Double(spaetReichlich) >= 0.5 * Double(reichlich)
        let phasenfehler = AnzeigeNachregler.gleichSpaet(spaetWerte, gesamt: gesamt, schwelle: phasenSchwelle)
        if trotzReserve || phasenfehler { anteil = 0 }
        if phasenfehler { phasenFolge += 1 } else { phasenFolge = 0 }
        spaet = 0; knapp = 0; gesamt = 0; spaetReichlich = 0; reichlich = 0; spaetWerte.removeAll(keepingCapacity: true)
        // Prüfung 1.12.: die Grenze gilt nur für diese Auswertung – kappen() kommt nur im Built-in-Vollbild (je Bild). Wechselt
        // das Verfahren im Vollbild (Built-in → Apple), bliebe sonst eine alte Grenze 0 stehen und der Regler erhöhte nie mehr.
        let grenzeJetzt = grenze; grenze = AnzeigeNachregler.hoechst
        if sperre > 0 { sperre -= 1 }
        seitErhoehung += 1
        if anteil > 0.01 { bodenRuhig = 0 } else if boden > 1e-6 { bodenRuhig += 1; if bodenRuhig >= 60 { bodenRuhig = 0; boden = max(0, boden - 0.001) } }
        // Erhöhen half nicht (spät trotz Reserve bald danach): ganz zurück, Boden eingeschlossen
        if anteil < 0.01, anteilSpaet > 0.05, seitErhoehung <= 4, let v = vorErhoehung {
            vorErhoehung = nil; ruhig = 0; fehlRuhig = 0
            fehlErhoehungen = min(4, fehlErhoehungen + 1)
            boden = v.boden; extra = max(v.boden, v.extra)
            return String(format: "%.0f %% später als geplant, aber nicht wegen der Reserve → Erhöhung zurückgenommen, Reserve +%.0f ms", anteilSpaet * 100, extra * 1000)
        }
        if fehlErhoehungen > 0 { fehlRuhig += 1; if fehlRuhig >= 60 { fehlRuhig = 0; fehlErhoehungen -= 1 } }
        if anteil > 0.05 + 0.1 * Double(fehlErhoehungen) {
            ruhig = 0
            // keine Luft mehr unter der Obergrenze (Vorlauf schon gekappt): Erhöhen bewirkt nichts → nicht erhöhen, selten melden
            let oben = min(AnzeigeNachregler.hoechst, grenzeJetzt)
            if oben - extra < 0.0005 {
                amAnschlag += 1
                guard amAnschlag % 15 == 1 else { return nil }
                return String(format: "%.0f %% der Bilder später als geplant bei knapper GPU-Reserve – Reserve am Anschlag (+%.0f ms, Vorlauf gekappt), mehr geht nicht: GPU-Bedarf zu hoch für diesen Takt", anteil * 100, extra * 1000)
            }
            amAnschlag = 0
            let davor = (extra: extra, boden: boden)
            boden = min(oben, max(boden, extra + 0.001))
            guard extra < oben - 1e-6 else { return nil }
            vorErhoehung = davor; seitErhoehung = 0
            extra = min(oben, extra + (anteil > 0.4 ? 0.003 : 0.002)); sperre = 6
            return String(format: "%.0f %% der Bilder später als geplant bei knapper GPU-Reserve → Reserve +%.0f ms", anteil * 100, extra * 1000)
        }
        if anteil < 0.01 {
            ruhig += 1
            // spät trotz genug Reserve: mehr Reserve hilft nicht → schneller zurück
            let unheilbar = anteilSpaet > 0.05
            if extra > boden + 1e-6 && (unheilbar ? ruhig >= 1 : (ruhig >= 2 && sperre == 0)) {
                ruhig = 0; extra = max(boden, extra - (unheilbar ? 0.002 : 0.001))
                return unheilbar ? String(format: "%.0f %% später als geplant, aber nicht wegen der Reserve → Reserve wieder +%.0f ms", anteilSpaet * 100, extra * 1000)
                                 : String(format: "pünktlich → Reserve wieder +%.0f ms", extra * 1000)
            }
        } else { ruhig = 0 }
        return nil
    }
}

// MARK: - Ankunfts-Glättung ohne Zwischenbilder (29.11.)
// Anlass (Protokoll 29.11. 06:35, 4K30 HDR, metal-vrr Vollbild, ohne Zwischenbilder): „Takt 38,0 ms×9, 33,5 ms×3, 28,5 ms×2“ –
// die Karte liefert ihre 30 Bilder/s mit Schwankung in der Ankunft, und VRR zeigt jedes Bild sofort, also genau so ungleichmäßig.
// Abhilfe: Bildperiode der Karte aus den Ankunftsabständen schätzen (Mittel der gültigen Abstände = genaue Periode, die Schwankung
// mittelt sich heraus), ein festes Raster darauf einrasten (Phase folgt langsam, PLL) und jedes Bild auf seinen Rasterplatz +
// kleinen Puffer legen. Der Puffer wächst mit der gemessenen Streuung (p95 der Verspätung gegenüber dem Raster), 0 … 5 ms.
// Ist die Streuung klein (< 1 ms), bleibt der Puffer 0 und das Bild geht wie bisher sofort raus (geringste Verzögerung).
// Reine Rechnung ohne Metal/AppKit (auch im Prüfstand nutzbar).
struct AnkunftsGlaetter {
    /// Ankunftsabstände (s), die letzten 90
    private var abstaende: [Double] = []
    /// Ankunft − Rasterplatz (s), die letzten 120
    private var fehler: [Double] = []
    private var letzteAnkunft = 0.0
    /// Zeit des zuletzt belegten Rasterplatzes (Ankunfts-Zeitbasis)
    private var raster = 0.0
    /// geschätzte Bildperiode der Karte (s), 0 = noch unbekannt
    private(set) var periode = 0.0
    /// aktueller Puffer (s)
    private(set) var puffer = 0.0
    /// Streuung der Ankunft p5…p95 (s)
    private(set) var streuung = 0.0
    // Statistik seit statistikNull()
    private(set) var gehalten = 0, sofort = 0, spaet = 0, eingerastet = 0
    private(set) var haltSumme = 0.0
    static let pufferHoechst = 0.005
    /// unter dieser Streuung keine Glättung (geringste Verzögerung)
    static let ruhigUnter = 0.001

    mutating func zuruecksetzen() {
        abstaende.removeAll(); fehler.removeAll(); letzteAnkunft = 0; raster = 0; periode = 0; puffer = 0; streuung = 0
    }
    mutating func statistikNull() { gehalten = 0; sofort = 0; spaet = 0; eingerastet = 0; haltSumme = 0 }

    /// Neues Kartenbild ist um `a` angekommen (CACurrentMediaTime). Rückgabe: um wie viel später als „sofort“ es gezeigt
    /// werden soll (s, ≥ 0; 0 = sofort). Der Aufrufer zeigt es dann um (jetzt + Rückgabe) bzw. Ankunft + Bereitzeit + Rückgabe.
    mutating func halten(ankunft a: Double) -> Double {
        if letzteAnkunft > 0 {
            let d = a - letzteAnkunft
            if d > 0.003 && d < 0.25 { abstaende.append(d); if abstaende.count > 90 { abstaende.removeFirst(abstaende.count - 90) } }
            if d >= 0.25 || d <= 0 { abstaende.removeAll(); fehler.removeAll(); raster = 0; periode = 0 }
        }
        letzteAnkunft = a
        guard abstaende.count >= 12 else { raster = a; sofort += 1; return 0 }
        // Periode: Mittel der Abstände um den Median (verlorene oder doppelt kurze Bilder zählen nicht)
        let med = abstaende.sorted()[abstaende.count / 2]
        let gut = abstaende.filter { $0 > med * 0.6 && $0 < med * 1.5 }
        guard gut.count >= 8 else { raster = a; sofort += 1; return 0 }
        periode = gut.reduce(0, +) / Double(gut.count)
        let P = periode
        // Rasterplatz: nächster Platz nach dem letzten; Lücke (verlorenes Bild) = mehrere Plätze weiter
        if raster <= 0 || a < raster - P || a - raster > 3.5 * P { raster = a; eingerastet += 1; sofort += 1; return 0 }
        let k = max(1, Int(((a - raster) / P).rounded()))
        let platz = raster + Double(k) * P
        let e = a - platz
        fehler.append(e); if fehler.count > 120 { fehler.removeFirst(fehler.count - 120) }
        // Phase langsam nachführen (Raster folgt der mittleren Ankunft, nicht jedem einzelnen Ausreißer)
        raster = platz + 0.06 * e
        guard fehler.count >= 20 else { sofort += 1; return 0 }
        let s = fehler.sorted()
        let p5 = s[Int(Double(s.count - 1) * 0.05)], p50 = s[s.count / 2], p95 = s[Int(Double(s.count - 1) * 0.95)]
        streuung = p95 - p5
        // Puffer = wie weit die späten Bilder (p95) hinter der Mitte liegen, gedeckelt; kleine Streuung → 0
        let ziel = streuung < AnkunftsGlaetter.ruhigUnter ? 0 : min(AnkunftsGlaetter.pufferHoechst, max(0, p95 - p50) + 0.0003)
        // Puffer schnell größer, langsam kleiner
        puffer = ziel > puffer ? ziel : puffer * 0.97 + ziel * 0.03
        if puffer < 0.0003 { sofort += 1; return 0 }
        // Sollzeit (Ankunfts-Zeitbasis) = Rasterplatz + mittlere Lage + Puffer (≈ p95 der Ankunft); spätere Ankunft = sofort
        let soll = platz + p50 + puffer
        let h = soll - a
        if h <= 0.0002 { spaet += 1; return 0 }
        gehalten += 1; haltSumme += h
        return min(h, AnkunftsGlaetter.pufferHoechst + 0.003)
    }

    /// eine Zeile fürs Protokoll (nil = nichts passiert)
    func bericht() -> String? {
        let n = gehalten + sofort + spaet
        guard n > 0, periode > 0 else { return nil }
        return String(format: "Periode %.2f ms, Streuung p5–p95 %.1f ms, Puffer %.1f ms, gehalten %d (Ø %.1f ms), sofort %d, zu spät %d, neu eingerastet %d",
                      periode * 1000, streuung * 1000, puffer * 1000, gehalten, gehalten > 0 ? haltSumme / Double(gehalten) * 1000 : 0, sofort, spaet, eingerastet)
    }
}

// MARK: - GPU-Last (29.11.): echte GPU-Zeit aller Bypass-Arbeit als Vereinigung von Zeitspannen
// Jeder Befehlspuffer meldet [gpuStartTime, gpuEndTime], Apples VTOpticalFlow/Low-Latency seine Rechenzeit [Start, Ende].
// Überlappende Spannen (eigene Warteschlange + Apples Warteschlange gleichzeitig) zählen nur einmal.
// Last = belegte Zeit / Wanduhr im Fenster. Thread-sicher, nur Foundation.
final class GpuLast: @unchecked Sendable {
    static let gemeinsam = GpuLast()
    private let sperre = NSLock()
    private var spannen: [(Double, Double, Bool)] = []   // (Start, Ende, Apple)
    /// eine Spanne melden (Zeitbasis CACurrentMediaTime / mach absolute)
    func melde(_ start: Double, _ ende: Double, apple: Bool = false) {
        guard ende > start, ende - start < 0.5 else { return }
        sperre.lock(); spannen.append((start, ende, apple)); if spannen.count > 4000 { spannen.removeFirst(spannen.count - 4000) }; sperre.unlock()
    }
    /// Anteil (0 … 1+) der belegten Zeit in [von, bis]; dazu der Anteil nur der Bypass-Befehlspuffer und nur Apples
    func anteil(von: Double, bis: Double) -> (gesamt: Double, eigen: Double, apple: Double) {
        sperre.lock()
        spannen.removeAll { $0.1 < von - 1 }
        let liste = spannen.filter { $0.1 > von && $0.0 < bis }
        sperre.unlock()
        let dauer = max(0.001, bis - von)
        func belegt(_ l: [(Double, Double, Bool)]) -> Double {
            var summe = 0.0, ende = -Double.greatestFiniteMagnitude
            for s in l.sorted(by: { $0.0 < $1.0 }) {
                let a = max(von, s.0, ende), b = min(bis, s.1)
                if b > a { summe += b - a }
                ende = max(ende, min(bis, s.1))
            }
            return summe
        }
        return (belegt(liste) / dauer, belegt(liste.filter { !$0.2 }) / dauer, belegt(liste.filter { $0.2 }) / dauer)
    }
}

// MARK: - GPU-Lastregler (29.11.; 30.11. Nutzerwunsch „GPU-Load bis 98 % oder kein Limit“): Standard AUS (gpuRegler),
// eingeschaltet erst ab 98 % zwei Sekunden in Folge sparsamer, zurück unter 90 %. Alte Werte darunter: Ziel 80–90 %.
// Je Sekunde ausgewertet. Über 90 % (zwei Sekunden in Folge, über 98 % sofort) eine Stufe sparsamer, frühestens alle 2 s.
// Unter 75 % mehrere Sekunden lang (Wartezeit 6 s, verdoppelt sich bei Pendeln bis 96 s) eine Stufe zurück – aber nur, wenn
// die Ersparnis dieser Stufe (gemerkt beim Absteigen) die Last nicht wieder über 88 % brächte. Stufen, die gerade nichts
// bewirken (z. B. MetalFX ist aus), überspringt der Regler (`wirkt`).
struct GpuRegler {
    static let namen = ["alles an", "MetalFX-Ziel höchstens Fenstergröße", "MetalFX aus", "Zwischenbilder sparsamer", "Apple-Eingang kleiner"]
    static let hoechst = 4
    private(set) var stufe = 0
    private(set) var last = 0.0
    private var ueberFolge = 0, unterAb = 0.0, wechsel = -100.0, warte = 6.0, hochZuletzt = -100.0
    /// Last kurz vor dem Absteigen aus Stufe s (Index = neue Stufe) und kurz danach → Ersparnis
    private var vorher: [Int: Double] = [:], ersparnis: [Int: Double] = [:]
    private var messeNach = -1

    mutating func zuruecksetzen() { stufe = 0; ueberFolge = 0; unterAb = 0; warte = 6; vorher = [:]; ersparnis = [:]; messeNach = -1 }

    /// Last der letzten Sekunde eintragen; wirkt(s) = Stufe s ändert gerade etwas. Rückgabe: Text bei Stufenwechsel
    mutating func auswerten(last l: Double, jetzt: Double, wirkt: (Int) -> Bool) -> String? {
        last = l
        // Ersparnis erst nach 3 s messen: direkt nach dem Wechsel fehlt Arbeit nur vorübergehend (Stufe 4 baut Apples
        // Sitzungen neu auf, MetalFX-Texturen werden frei) – sonst wäre die Ersparnis zu groß und der Regler käme nie zurück
        if messeNach >= 0 && jetzt - wechsel >= 3 { ersparnis[messeNach] = max(0, (vorher[messeNach] ?? l) - l); messeNach = -1 }
        if jetzt - wechsel > 120 { warte = 6 }
        ueberFolge = l > 0.98 ? ueberFolge + 1 : 0
        if ueberFolge >= 2 && jetzt - wechsel >= 2 {
            var neu = stufe + 1
            while neu <= GpuRegler.hoechst && !wirkt(neu) { neu += 1 }
            guard neu <= GpuRegler.hoechst else { return nil }
            if jetzt - hochZuletzt < 20 { warte = min(96, warte * 2) }
            let alt = stufe
            if messeNach >= 0 { ersparnis[messeNach] = max(0, (vorher[messeNach] ?? l) - l) }   // noch offene Messung abschließen
            vorher[neu] = l; messeNach = neu
            stufe = neu; wechsel = jetzt; ueberFolge = 0; unterAb = 0
            return String(format: "Stufe %d → %d (%@) – Last %.0f %%, Schritt zurück frühestens nach %.0f s", alt, neu, GpuRegler.namen[neu], l * 100, warte)
        }
        if l < 0.90 {
            if unterAb == 0 { unterAb = jetzt }
            guard stufe > 0, jetzt - unterAb >= warte, jetzt - wechsel >= warte else { return nil }
            // Ersparnis der aktuellen Stufe: zurück nur, wenn danach voraussichtlich unter 88 %
            if let e = ersparnis[stufe], l + e > 0.97 { return nil }
            var neu = stufe - 1
            while neu > 0 && !wirkt(neu) { neu -= 1 }
            let alt = stufe
            stufe = neu; wechsel = jetzt; hochZuletzt = jetzt; unterAb = jetzt
            return String(format: "Stufe %d → %d (%@) – Last %.0f %%", alt, neu, GpuRegler.namen[neu], l * 100)
        }
        unterAb = 0
        return nil
    }
}

// MARK: - Frame-Gen-Automatik (Dez. 2026, Nutzerwunsch „60 und 120 reichen“, „Bypass soll die Timings selbst prüfen und anpassen“)
// Misst laufend den Spieltakt (Abstände der neuen Spielbilder), die Signal- und Bildschirmrate und wie viele Zwischenbilder
// zu spät kamen, und stellt selbst ein:
//   – Ziel: nur 60 oder 120 Bilder/s – 30 → 60 (2×), 60 → 120 (2×), 40 → 120 (3×, jedes dritte Bild echt). Alles andere
//     (40 fps im 60-Hz-Signal = abwechselnd 1 und 2 Takte, schwankende Bildrate) → Frame Gen pausiert, echte Bilder.
//   – Fluss-Stufe (nur Rechenweg, das echte Bild bleibt unberührt): 0 = 960×540 (Apples Fluss 240×135, wie bisher aus 1080p),
//     1 = 640×360 (Fluss 160×90, ~30 % schneller), wenn zu viele Zwischenbilder zu spät kommen.
//   – kommt trotz Stufe 1 zu viel zu spät: Pause mit wachsender Wartezeit (3 → 6 → 12 s, seit 30.11.; vorher 10 → 80 s), dann neuer Versuch.
// Hysterese: jede Änderung muss 2 Auswertungen (≈ 2 s) in Folge gelten, nach einer Änderung 3 s Ruhe. Reine Logik (Prüfstand takt_sim).
struct FgAuto {
    /// 1 = aus (echte Bilder), 2 oder 3 = Bilder je Spielbild
    private(set) var n = 1
    private(set) var zielHz = 0
    private(set) var flussStufe = 0
    /// gemessene Spielrate (Bilder/s, 0 = unbekannt) und ob sie gleichmäßig ist
    private(set) var spielHz = 0.0
    private(set) var gleichmaessig = false
    private var abstaende: [Double] = []
    private var kandidat: (n: Int, ziel: Int, drittel: Bool) = (1, 0, false), kandidatFolge = 0
    private var ruheBis = 0.0, sperreBis = 0.0, sperreDauer = 3.0
    private var zuSpaetFolge = 0, gutFolge = 0
    private(set) var grund = ""
    /// 120-Deckel (Log 1.12. 12:14:06, 4K 58 → 120 mit OBS-Aufnahme): GPU-Bedarf p95 8,4 ms je Ausgabebild bei 8,33 ms Takt,
    /// „100 % der Bilder später als geplant“, überholt/neu eingerastet – die Zwischenbilder selbst kamen meist noch (FgAuto sah
    /// keine Überlast, also auch keine Abhilfe). Jetzt: liegt der Bedarf bei 120 zwei Auswertungen in Folge über 90 % des Takts
    /// (oder kommt die Überlast-Pause bei 120), bleibt die Automatik eine Weile bei höchstens 60 (58-fps-Spiel → echte 60 statt
    /// Stolpern), statt Pause → neuer Versuch → Pause. Deckel 5 min, bei Wiederholung länger (bis 30 min).
    private(set) var deckel60Bis = 0.0
    /// Fortnite-120 (Log 1.12. 14:32:37, 14:45:14, 14:46:29, 14:53:11): eine 2-s-Spitze (Spiel-Einbruch, HDR-/Fensterwechsel)
    /// sperrte 120 für 5–30 min, aufgehoben nur durch einen Auflösungswechsel. Jetzt: 4 Auswertungen in Folge (der Aufrufer
    /// verlangt zusätzlich wirklich verspätete Zwischenbilder), Deckel 60 s, bei Wiederholung höchstens 5 min, und aufgehoben
    /// auch bei Moduswechsel, Karten-Neustart und Frame-Gen-Schalter (deckelAufheben).
    static let deckelStart = 60.0, deckelHoechst = 300.0, teuerNoetig = 4
    private var deckelDauer = FgAuto.deckelStart, teuerFolge = 0
    /// Ruhe gegen Hin und Her (Log 1.12. 12:13:05–12:13:41: „pausiert (33 fps uneven)“ / „29 → 60“ fünfmal in 36 s, jedes Mal
    /// Zeitplan aus/an und neu eingerastet = Ruckler): nach einem Aus erst nach 2 + 3 je Aus der letzten 30 s gleichen
    /// Auswertungen wieder an (1 Aus: 5 s, 2: 8 s, höchstens 11 s)
    private var ausZeiten: [Double] = []
    private var ausZeit: Double { get { ausZeiten.last ?? -100 } set { ausZeiten.append(newValue); ausZeiten.removeAll { $0 < newValue - 30 } } }

    mutating func zuruecksetzen() { abstaende.removeAll(); kandidatFolge = 0 }
    /// andere Auflösung: der 120-Deckel galt für die alte
    mutating func deckelAufheben() { deckel60Bis = 0; deckelDauer = FgAuto.deckelStart; teuerFolge = 0 }

    /// 3060-Takt (30.11.): Anzeige gewechselt (Vollbild ↔ Fenster, verdeckt/sichtbar) – macOS zeigt dann kurz verspätet oder gar
    /// nicht (presentedTime 0), der Zeitplan rastet neu ein. Das ist keine Überlast: 3 s nicht werten (Log 02:51:28: Fenster-
    /// wechsel → „18 % zu spät → Frame Gen 10 s Pause“, danach 20/40/80 s).
    mutating func anzeigeWechsel(jetzt: Double) { ruheBis = max(ruheBis, jetzt + 3); zuSpaetFolge = 0 }

    /// Abstand (s, Kartenzeit) zum vorigen neuen Spielbild; Sprünge (Menü, Pause) nicht melden
    mutating func spielbild(abstand a: Double) {
        guard a > 0.004, a < 0.2 else { return }
        abstaende.append(a); if abstaende.count > 90 { abstaende.removeFirst(abstaende.count - 90) }
    }

    /// 40 fps im 60-Hz-Signal (Dez. 2026): Spielbilder kommen abwechselnd nach 1 und 2 Signaltakten → 40 → 60 (je zwei
    /// Spielbilder drei Ausgabebilder, jedes zweite echt). Phasen je Paar: siehe `drittelSchritte`.
    private(set) var drittel = false

    /// 40 → 60: Schritte (Phasen zwischen A und B) für ein neues Spielbild aus seinem Abstand zum vorigen (Kartenzeit).
    /// Spielbilder entstehen alle 25 ms, das Signal zeigt sie am nächsten 16,7-ms-Takt: das Bild nach einem KURZEN Abstand
    /// (1 Takt) kam pünktlich – Ausgabe Phase 1/3, dann B echt; das Bild nach einem LANGEN Abstand (2 Takte) kam spät,
    /// sein Inhalt liegt nur einen halben Ausgabetakt hinter dem nächsten Rasterpunkt – Ausgabe nur Phase 2/3 (B selbst nie).
    /// Inhalt der Ausgabe dann genau alle 16,7 ms: … A, A + ⅔, B + ⅓ (= zwischen B und C), C, …
    static func drittelSchritte(abstand: Double, signalT: Double) -> [Float] {
        abstand < 1.5 * signalT ? [1.0 / 3, 1] : [2.0 / 3]
    }

    /// Welche Einstellung passt zum Spieltakt? (ohne Hysterese)
    func passend(signalHz: Double, bildschirmHz: Double, obergrenze: Double) -> (n: Int, ziel: Int, grund: String) {
        passendGenau(signalHz: signalHz, bildschirmHz: bildschirmHz, obergrenze: obergrenze).wert
    }
    private func passendGenau(signalHz: Double, bildschirmHz: Double, obergrenze: Double) -> (wert: (n: Int, ziel: Int, grund: String), drittel: Bool) {
        guard abstaende.count >= 20 else { return ((1, 0, "measuring"), false) }
        let s = abstaende.sorted(), med = s[s.count / 2]
        let gut = abstaende.filter { abs($0 - med) < 0.2 * med }.count
        let hz = 1 / med
        let grenze = min(bildschirmHz, obergrenze >= 59 ? obergrenze : 60) + 1
        // 40 fps im 60-Hz-Signal: Abstände 1 und 2 Signaltakte, fast immer abwechselnd, im Mittel 25 ms → 40 → 60
        let sigT = 1 / (signalHz > 1 ? signalHz : 60)
        if signalHz < 100, grenze >= 60 {
            let kl = abstaende.map { abs($0 - sigT) < 0.25 * sigT ? 1 : (abs($0 - 2 * sigT) < 0.25 * sigT ? 2 : 0) }
            let eins = kl.filter { $0 == 1 }.count, zwei = kl.filter { $0 == 2 }.count
            var wechsel = 0
            for i in 1..<kl.count where kl[i] != 0 && kl[i - 1] != 0 && kl[i] != kl[i - 1] { wechsel += 1 }
            let mittelHz = Double(abstaende.count) / abstaende.reduce(0, +)
            if eins + zwei >= Int(0.9 * Double(kl.count)), min(eins, zwei) >= Int(0.35 * Double(kl.count)),
               wechsel >= Int(0.8 * Double(kl.count - 1)), abs(mittelHz - 40) < 2.5 {
                return ((2, 60, ""), true)
            }
        }
        // gleichmäßig: 85 % der Abstände nah am Median (sonst schwankende Bildrate → aus)
        guard Double(gut) >= 0.85 * Double(abstaende.count) else { return ((1, 0, String(format: "%.0f fps uneven", Double(abstaende.count) / abstaende.reduce(0, +))), false) }
        return (passendGleich(hz: hz, grenze: grenze, signalHz: signalHz), false)
    }
    private func passendGleich(hz: Double, grenze: Double, signalHz: Double) -> (n: Int, ziel: Int, grund: String) {
        func nah(_ x: Double, _ z: Double) -> Bool { abs(x - z) < 0.05 * z }
        if grenze >= 120, nah(hz * 2, 120) { return (2, 120, "") }
        if grenze >= 120, nah(hz * 3, 120), signalHz >= 100 || signalHz == 0 { return (3, 120, "") }
        if grenze >= 60, nah(hz * 2, 60) { return (2, 60, "") }
        return (1, 0, String(format: "%.0f fps", hz))
    }

    /// einmal je Sekunde: spaet = zu späte/gehaltene/verworfene Zwischenbilder, gesamt = geplante Zwischenbilder dieser Sekunde.
    /// Rückgabe: Text fürs Protokoll, wenn sich etwas geändert hat.
    /// teuer120 = GPU-Bedarf je Ausgabebild über 90 % des 120-Hz-Takts (nur bei Ziel 120 gemessen)
    mutating func auswerten(jetzt: Double, signalHz: Double, bildschirmHz: Double, obergrenze obergrenzeWunsch: Double, spaet: Int, gesamt: Int,
                            teuer120: Bool = false) -> String? {
        var meldung: String?
        // 120 zu teuer: auf 60 deckeln (Wechsel sofort, ohne Hysterese – Stolpern ist schlimmer als ein Wechsel)
        if n > 1 && zielHz == 120 && jetzt >= ruheBis { teuerFolge = teuer120 ? teuerFolge + 1 : 0 } else if zielHz != 120 { teuerFolge = 0 }
        if teuerFolge >= FgAuto.teuerNoetig {
            teuerFolge = 0
            deckel60Bis = jetzt + deckelDauer
            meldung = String(format: "Auto: 120 Bilder/s zu teuer für die GPU → höchstens 60 für %.0f s", deckelDauer)
            deckelDauer = min(FgAuto.deckelHoechst, deckelDauer * 2)
            kandidatFolge = 2; ruheBis = 0
        }
        let gedeckelt = jetzt < deckel60Bis
        let obergrenze = gedeckelt ? min(obergrenzeWunsch, 60) : obergrenzeWunsch
        let pg = passendGenau(signalHz: signalHz, bildschirmHz: bildschirmHz, obergrenze: obergrenze)
        let p = pg.wert
        if !abstaende.isEmpty {
            let s = abstaende.sorted(); spielHz = pg.drittel ? Double(abstaende.count) / abstaende.reduce(0, +) : 1 / s[s.count / 2]
            gleichmaessig = p.n > 1 || !p.grund.contains("uneven")
        }
        // Überlast: zu viele Zwischenbilder zu spät (über 8 % in 2 Sekunden in Folge)
        // nicht in den ersten 3 s nach einer Änderung (Apple startet neu, Bereitzeit noch geschätzt – Log 29.11.: „100 % zu spät“
        // 2 s nach dem Start von 40 → 60)
        if n > 1 && gesamt >= 10 && jetzt >= ruheBis {
            let anteil = Double(spaet) / Double(gesamt)
            // 30.11. (Nutzer: keine Drosseln „zur Schonung“): Sparstufe/Pause nur, wenn die Zwischenbilder DAUERHAFT ihre Frist
            // verpassen (3 s in Folge über 8 %, vorher 2 s), Pause kurz (3 → 6 → 12 s statt 10 → 80 s), Rückkehr schnell
            if anteil > 0.08 { zuSpaetFolge += 1; gutFolge = 0 } else { zuSpaetFolge = 0; gutFolge += 1 }
            if zuSpaetFolge >= 3 {
                zuSpaetFolge = 0
                if zielHz == 120 && !gedeckelt {
                    // bei 120: nicht erst sparen und pausieren, sondern auf 60 (gleich unten neu entschieden)
                    deckel60Bis = jetzt + deckelDauer; deckelDauer = min(1800, deckelDauer * 2)
                    let p60 = passendGenau(signalHz: signalHz, bildschirmHz: bildschirmHz, obergrenze: min(obergrenzeWunsch, 60))
                    n = p60.wert.n; zielHz = p60.wert.ziel; drittel = p60.drittel; grund = p60.wert.grund
                    kandidatFolge = 0; ruheBis = jetzt + 3; if n == 1 { ausZeit = jetzt }
                    return String(format: "Auto: %.0f %% Zwischenbilder zu spät bei 120 → höchstens 60 · ", anteil * 100)
                        + (n > 1 ? String(format: "Auto: Spiel %.0f fps → %d Bilder/s (%d×)", spielHz, zielHz, n)
                                 : "Auto: Frame Gen pausiert (\(grund.isEmpty ? "kein passendes Ziel" : grund))")
                }
                if flussStufe == 0 {
                    flussStufe = 1; ruheBis = jetzt + 3
                    meldung = String(format: "Auto: %.0f %% Zwischenbilder zu spät → sparsamer (Low latency 720p, Built-in Sparstufe 1)", anteil * 100)
                } else {
                    sperreBis = jetzt + sperreDauer
                    meldung = String(format: "Auto: %.0f %% Zwischenbilder zu spät → Frame Gen %.0f s Pause", anteil * 100, sperreDauer)
                    sperreDauer = min(12, sperreDauer * 2)
                    n = 1; zielHz = 0; drittel = false; grund = "too slow"; kandidatFolge = 0; ruheBis = jetzt + 3
                    return meldung
                }
            }
            // lange ruhig: Wartezeit der Pause wieder kurz; nach 60 s ohne Verspätung auch die Sparstufe wieder zurück
            // (3060-Takt 30.11.: blieb vorher bis zum Neustart auf 1)
            if gutFolge >= 30 { sperreDauer = 3 }
            if gutFolge >= 10 && flussStufe > 0 { flussStufe = 0; gutFolge = 0; meldung = "Auto: 10 s pünktlich → Sparstufe wieder aus" }
        }
        if jetzt < sperreBis { return meldung }
        let wunsch = (p.n, p.ziel, pg.drittel)
        if wunsch == (n, zielHz, drittel) { kandidatFolge = 0; if n == 1 { grund = p.grund }; return meldung }
        if wunsch == kandidat { kandidatFolge += 1 } else { kandidat = wunsch; kandidatFolge = 1 }
        // Wechsel weg von 120 wegen des Deckels: sofort; wieder an kurz nach einem Aus: 4 statt 2 Auswertungen
        let deckelWechsel = gedeckelt && zielHz == 120
        let auseVorher = ausZeiten.filter { $0 > jetzt - 30 }.count
        let noetig = deckelWechsel ? 1 : (n == 1 && p.n > 1 && auseVorher > 0 ? min(11, 2 + 3 * auseVorher) : 2)
        guard kandidatFolge >= noetig, deckelWechsel || jetzt >= ruheBis else { return meldung }
        let alt = n
        n = p.n; zielHz = p.ziel; drittel = pg.drittel; grund = p.grund; kandidatFolge = 0; ruheBis = jetzt + 3; zuSpaetFolge = 0
        if n == 1 && alt > 1 { ausZeit = jetzt }
        let text = drittel ? String(format: "Auto: Spiel %.0f fps (1/2 Signaltakte abwechselnd) → 60 Bilder/s (1,5×)", spielHz)
                 : n > 1 ? String(format: "Auto: Spiel %.0f fps → %d Bilder/s (%d×)", spielHz, zielHz, n)
                         : "Auto: Frame Gen pausiert (\(grund.isEmpty ? "kein passendes Ziel" : grund))"
        _ = alt
        return meldung.map { $0 + " · " + text } ?? text
    }

    /// kurze Zeile für die Oberfläche
    var zeile: String {
        n > 1 ? String(format: "Auto · %.0f→%d", spielHz, zielHz) : "Auto · off" + (grund.isEmpty || grund == "measuring" ? "" : " (\(grund))")
    }
    /// ganz kurz für die Messtafel („Now“): „40→60“ bzw. „Off · 40 fps“ / „Off“
    var kurz: String {
        if n > 1 { return String(format: "%.0f→%d", spielHz, zielHz) }
        return spielHz > 1 && grund != "measuring" && grund != "too slow" ? String(format: "Off · %.0f fps", spielHz) : "Off"
    }
}
