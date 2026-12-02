// Tonweg – Ton der Karte direkt über Core Audio, ohne AVCapture-Vorschau.
// Karte (48 kHz, 32-Bit Float) → Ringpuffer → AVAudioEngine → Ausgabegerät.
// Umgerechnet wird nur, wenn das Ausgabegerät eine andere Abtastrate hat – dann in bester Qualität.
import AppKit
import AVFoundation
import QuartzCore
import CoreAudio
import Synchronization
import Accelerate

func caDevice(uid: String) -> AudioDeviceID? {
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var cf = uid as CFString
    var id = AudioDeviceID(0)
    var s = UInt32(MemoryLayout<AudioDeviceID>.size)
    let st = withUnsafePointer(to: &cf) { p in
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, UInt32(MemoryLayout<CFString>.size), p, &s, &id)
    }
    return st == noErr && id != 0 ? id : nil
}

func caStandardAusgabe() -> AudioDeviceID {
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var id = AudioDeviceID(0); var s = UInt32(MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &s, &id)
    return id
}

func caRate(_ id: AudioDeviceID) -> Double {
    var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var r = 0.0; var s = UInt32(MemoryLayout<Double>.size)
    AudioObjectGetPropertyData(id, &a, 0, nil, &s, &r)
    return r
}

func caPuffer(_ id: AudioDeviceID, _ frames: UInt32) {
    var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyBufferFrameSize, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    // Bereich des Geräts beachten und nur setzen, wenn es sich ändert – jedes Setzen meldet
    // sonst eine „Änderung“, und manche Geräte (Studio Display) springen dann in eine Neustart-Schleife.
    var f = frames
    var ra = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyBufferFrameSizeRange, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var bereich = AudioValueRange(); var rs = UInt32(MemoryLayout<AudioValueRange>.size)
    if AudioObjectGetPropertyData(id, &ra, 0, nil, &rs, &bereich) == noErr, bereich.mMaximum > 0 {
        f = UInt32(min(max(Double(f), bereich.mMinimum), bereich.mMaximum))
    }
    var jetzt: UInt32 = 0; var js = UInt32(4)
    if AudioObjectGetPropertyData(id, &a, 0, nil, &js, &jetzt) == noErr, jetzt == f { return }
    AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &f)
}

func caTransport(_ id: AudioDeviceID) -> UInt32 {
    var ta = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var art: UInt32 = 0; var gr = UInt32(4)
    AudioObjectGetPropertyData(id, &ta, 0, nil, &gr, &art)
    return art
}

func caLebt(_ id: AudioDeviceID) -> Bool {
    var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var v: UInt32 = 0; var gr = UInt32(4)
    return AudioObjectGetPropertyData(id, &a, 0, nil, &gr, &v) == noErr && v != 0
}

/// Ereignisse aus einem Echtzeit-Faden an den Hauptfaden – ein Schreiber, ein Leser, feste Größe, ohne Sperren
/// und ohne Speicher anzulegen. Der Wächter (1 s) holt sie ab und schreibt je Ereignis eine „Ton-Protokoll“-Zeile.
final class TonEreignisse: @unchecked Sendable {
    static let kap = 64
    private let daten: UnsafeMutablePointer<Int>
    private let schreib = Atomic<Int>(0)
    private let lies = Atomic<Int>(0)
    let verloren = Atomic<Int>(0)
    init() { daten = .allocate(capacity: TonEreignisse.kap * 4); daten.initialize(repeating: 0, count: TonEreignisse.kap * 4) }
    deinit { daten.deallocate() }
    /// Echtzeit-sicher (nur Zahlen, keine Sperre)
    @inline(__always) func melde(_ art: Int, _ a: Int, _ b: Int = 0, _ c: Int = 0) {
        let w = schreib.load(ordering: .relaxed)
        if w - lies.load(ordering: .acquiring) >= TonEreignisse.kap { verloren.add(1, ordering: .relaxed); return }
        let j = (w % TonEreignisse.kap) * 4
        daten[j] = art; daten[j + 1] = a; daten[j + 2] = b; daten[j + 3] = c
        schreib.store(w + 1, ordering: .releasing)
    }
    /// nur Hauptfaden
    func hole(_ f: (Int, Int, Int, Int) -> Void) {
        let w = schreib.load(ordering: .acquiring)
        var r = lies.load(ordering: .relaxed)
        while r < w { let j = (r % TonEreignisse.kap) * 4; f(daten[j], daten[j + 1], daten[j + 2], daten[j + 3]); r += 1 }
        lies.store(r, ordering: .releasing)
    }
}

/// Zeitachse des Karten-Eingangs (gehört allein dem Karten-Faden, echtzeitsicher: nur Zahlen).
/// Trennt zwei Fälle, die früher beide als „Eingang sprang … (Uhr der Karte neu gesetzt)“ im Protokoll standen:
///  (a) ECHTE Lücke: die Aufrufe der Karte ruhten. Befund 29.11. (1080p120 im Direktweg): der Ton-Endpunkt der Karte
///      meldet einen USB-Übertragungsfehler (Systemprotokoll: AppleUSBXHCIIsochronousRequest … endpoint 0x83/0x86
///      transaction error), usbaudiod lässt coreaudiod den Eingang neu starten (StopIO → StartIO, 115–190 ms, dazu das
///      Einrasten des USB-Tons) – die Sample-Zeit beginnt danach von vorn. Der Ton fehlt dann wirklich (~250–350 ms);
///      die Ausgabe blendet weich aus und wieder ein. Mehr lässt sich da nicht retten.
///  (b) NUR die Zeit sprang: die Aufrufe kamen pünktlich weiter, nur die Sample-Zeit macht einen Satz. Dann fehlt nichts:
///      der Ring schreibt immer fortlaufend (er richtet sich nie nach der Sample-Zeit), es entsteht keine Stille und
///      kein Knacks (die Daten selbst sind lückenlos) – nur die Zeitachse wird hier neu angesetzt.
struct EingangsUhr {
    enum Fall: Int { case ok = 0, lueckeEcht = 1, lueckeNurZeit = 2, neustartEcht = 3, ruecksprungNurZeit = 4 }
    private(set) var naechsteZeit = -1.0
    private(set) var letzterAufruf = 0

    /// ein Aufruf der Karte: Sample-Zeit (nil = ungültig), Frames im Block, mach-Zeit jetzt, Ticks je Sekunde.
    /// Ergebnis: Fall, Sprung der Sample-Zeit (Frames, + vor / − zurück), wie lange die Aufrufe über das Übliche
    /// hinaus ruhten (Frames)
    @inline(__always)
    mutating func aufruf(sampleZeit: Double?, frames: Int, jetzt: Int, rate: Double, ticksJeSek: Double) -> (fall: Fall, sprung: Int, ruhe: Int) {
        // Ruhe = Abstand zum letzten Aufruf minus ein Block (der übliche Takt)
        var ruhe = 0
        if letzterAufruf != 0 {
            let abstand = Double(jetzt &- letzterAufruf) / ticksJeSek * rate
            ruhe = max(0, Int(abstand) - frames)
        }
        letzterAufruf = jetzt
        guard let t = sampleZeit else { return (.ok, 0, ruhe) }
        defer { naechsteZeit = t + Double(frames) }
        guard naechsteZeit >= 0, abs(t - naechsteZeit) > 1 else { return (.ok, 0, ruhe) }
        let sprung = Int(t - naechsteZeit)
        // „ruhten“ = deutlich länger als übliches Faden-Zittern (2 Blöcke, mindestens 8 ms)
        let echt = ruhe > max(2 * frames, Int(rate * 0.008))
        if sprung > 0 { return (echt ? .lueckeEcht : .lueckeNurZeit, sprung, ruhe) }
        return (echt ? .neustartEcht : .ruecksprungNurZeit, sprung, ruhe)
    }
}

/// Ein Schreiber (Karte), ein Leser (Ausgabe) – ohne Sperren. Alles, was die Echtzeit-Fäden lesen oder schreiben,
/// ist atomar oder gehört genau einem Faden.
final class Ring: @unchecked Sendable {
    let kap: Int
    let daten: UnsafeMutablePointer<Float>
    let geschrieben = Atomic<Int>(0)
    let gelesen = Atomic<Int>(0)
    // Messwerte (Ausgabe schreibt, Protokoll liest)
    /// echte Aussetzer (Ton riss ab, weil der Vorlauf leer war) und ihre Stille in Frames
    let unterlaeufe = Atomic<Int>(0)
    let stilleFrames = Atomic<Int>(0)
    let groessterAbruf = Atomic<Int>(0)
    let fuellung = Atomic<Int>(0)
    /// kleinster Vorlauf seit der letzten Statusmeldung (Int.max = keiner gemessen)
    let minFuellung = Atomic<Int>(Int.max)
    /// weiche Sprünge (Vorlauf viel zu groß → überblendet nach vorn)
    let spruenge = Atomic<Int>(0)
    /// aktuelle Gleichlauf-Abweichung der Ausgabe (Umrechnung, ppm) und Zusatzreserve (Frames, wächst nach Aussetzern)
    let gleichlaufPPM = Atomic<Int>(0)
    let reserveZusatz = Atomic<Int>(0)
    let einmal = Atomic<Int>(0)
    /// erster Kartenaufruf (für das Protokoll): Anzahl Puffer, Kanäle, Bytes – Zahlen statt Text im Echtzeit-Faden
    let ersteAnzahl = Atomic<Int>(-1)
    let ersteKanaele = Atomic<Int>(0)
    let ersteBytes = Atomic<Int>(0)
    let ungueltigeListen = Atomic<Int>(0)
    /// 1 = Ausgabe soll erst wieder auffüllen (nach Pause/geänderter Verzögerung) – blendet vorher aus
    let neuAuffuellen = Atomic<Int>(0)
    /// Verstärkung (1 = unverändert, bis 4 = +12 dB) als Bitmuster – der Hauptfaden schreibt, die Ausgabe liest
    private let verstaerkungBits = Atomic<UInt32>(Float(1).bitPattern)
    var verstaerkung: Float {
        get { Float(bitPattern: verstaerkungBits.load(ordering: .relaxed)) }
        set { verstaerkungBits.store(newValue.bitPattern, ordering: .relaxed) }
    }
    /// echte Lücken am Eingang (Aufrufe der Karte ruhten) und die wirklich fehlenden Frames
    let eingangsLuecken = Atomic<Int>(0)
    let eingangsLueckenFrames = Atomic<Int>(0)
    /// davon: macOS hat den Karten-Eingang neu gestartet (Sample-Zeit von vorn)
    let eingangsNeustarts = Atomic<Int>(0)
    /// nur die Sample-Zeit sprang, die Daten kamen lückenlos weiter (keine Stille, nur Zeitachse neu)
    let zeitSpruenge = Atomic<Int>(0)
    let ueberlastEin = Atomic<Int>(0)
    let ueberlastAus = Atomic<Int>(0)
    /// wie oben, aber nie geleert (der Wächter vergleicht damit)
    let ueberlastEinSumme = Atomic<Int>(0)
    let ueberlastAusSumme = Atomic<Int>(0)
    /// gehört allein dem Karten-Faden
    var uhr = EingangsUhr()
    let pegel: UnsafeMutablePointer<Int> = { let p = UnsafeMutablePointer<Int>.allocate(capacity: 4); p.initialize(repeating: 0, count: 4); return p }()
    /// Spitzenpegel links/rechts der Ausgabe (vor der Verstärkung, × 10000) – die Einstellungen (Ton) holen und leeren sie
    let spitzeL = Atomic<Int>(0)
    let spitzeR = Atomic<Int>(0)
    private let stromA = Atomic<Int>(0)
    var strom: Int { get { stromA.load(ordering: .relaxed) } set { stromA.store(newValue, ordering: .relaxed) } }
    let abrufe = Atomic<Int>(0)
    /// zusätzliche Verzögerung in Frames (Ton an das spätere Bild angleichen)
    private let extraA = Atomic<Int>(0)
    var extra: Int { get { extraA.load(ordering: .relaxed) } set { extraA.store(newValue, ordering: .relaxed) } }
    /// zählen nur hoch – der Wächter sieht so, ob Karte und Ausgabe noch laufen
    let lebenAus = Atomic<Int>(0)
    let lebenEin = Atomic<Int>(0)
    /// mach_absolute_time des letzten Eingangs-Aufrufs – die Ausgabe erkennt daran, ob ein Aussetzer am Eingang lag
    let eingangZuletzt = Atomic<Int>(0)
    /// Frames je Eingangs-Aufruf (Karte meist 128) – damit die Ausgabe den Füllstand ohne Blocksägezahn misst
    let eingangBlock = Atomic<Int>(0)
    /// Ereignisse der beiden Echtzeit-Fäden (je ein Schreiber)
    let ereignisseEin = TonEreignisse()
    let ereignisseAus = TonEreignisse()
    init(frames: Int) { kap = frames; daten = .allocate(capacity: frames * 2); daten.initialize(repeating: 0, count: frames * 2) }
    deinit { daten.deallocate(); pegel.deallocate() }
}

/// Stereo-Float (verschachtelt) fortlaufend in den Ring schreiben – ein Schreiber (USB-Ton-Warteschlange bzw. Prüfstand).
/// `zeit` = mach-Zeit des neuesten Frames (USB-Zeitstempel): die Ausgabe misst daran den Füllstand ohne Blocksägezahn.
func ringSchreibeStereo(_ r: Ring, _ p: UnsafePointer<Float>, _ n: Int, zeit: Int) {
    guard n > 0 else { return }
    r.lebenEin.add(1, ordering: .relaxed)
    r.eingangZuletzt.store(zeit, ordering: .relaxed)
    r.eingangBlock.store(n, ordering: .relaxed)
    var w = r.geschrieben.load(ordering: .relaxed)
    for i in 0..<n {
        let j = (w % r.kap) * 2
        r.daten[j] = p[2 * i]; r.daten[j + 1] = p[2 * i + 1]
        w += 1
    }
    r.geschrieben.store(w, ordering: .releasing)
}

/// Leser der Ausgabe (läuft im Echtzeit-Faden der Ausgabe, gehört allein ihm).
/// Der Vorlauf richtet sich nach dem größten Abruf + Reserve (Stufe) + Zusatzreserve (wächst nach Aussetzern,
/// sinkt nach 90 s Ruhe langsam wieder). Uhren-Drift Karte ↔ Ausgabe: feine Umrechnung (Hermite, höchstens ±0,5 %)
/// statt einzelne Frames wegzuwerfen oder zu doppeln (das knackt). Leerlauf: weich ausblenden, auffüllen, weich
/// einblenden. Viel zu viel Vorlauf: überblendet nach vorn springen. Echtzeitsicher: keine Sperre, kein Speicher,
/// kein Text, kein Objective-C – nur Zahlen und atomare Zähler im Ring.
final class AusgabeLeser: @unchecked Sendable {
    let r: Ring
    let kap: Int
    let daten: UnsafeMutablePointer<Float>
    let rate: Double
    let reserve: Int
    let blendLaenge: Int, zusatzSchritt: Int, zusatzMax: Int, sprungSchwelle: Int
    let maxRatio: Double, kp: Double, alphaBasis: Double
    let eingangFehltTicks: Int
    let sekJeTick: Double
    var laeuft = false, maxAbruf = 0
    var frac = 0.0, fuellMittel = -1.0
    var zusatz = 0, seitAussetzer = 0, zusatzVorher = 0
    var imAussetzer = false, stilleN = 0, stilleUrsache = 0
    var einblenden = 0
    var letztL: Float = 0, letztR: Float = 0

    /// roh = ohne Lautstärke und Begrenzer (das macht danach die TonKette mit dem EQ); Spitzenpegel misst dann die Kette
    let roh: Bool

    init(ring: Ring, rate: Double, reserve: Int, netz: Bool, eingangPuffer: Int, roh: Bool = false) {
        r = ring; kap = ring.kap; daten = ring.daten; self.rate = rate; self.reserve = reserve; self.roh = roh
        blendLaenge = max(16, Int(rate * 0.002))                 // 2 ms ein-/ausblenden
        zusatzSchritt = max(16, Int(rate * 0.0015))              // +1,5 ms Reserve je Aussetzer
        zusatzMax = Int(rate * 0.02)                             // höchstens +20 ms
        sprungSchwelle = Int(rate * (netz ? 0.06 : 0.025))       // ab 25 ms (Netz 60 ms) zu viel: springen statt ziehen
        maxRatio = netz ? 0.01 : 0.005
        kp = 1.0 / rate                                          // 0,1 % je 1 ms Abweichung vom Ziel
        alphaBasis = 1.0 / (rate * 0.25)                         // Füllstand über ~¼ s gemittelt
        eingangFehltTicks = Int((netz ? 0.03 : max(0.008, 3 * Double(eingangPuffer) / rate)) * 1e9 / machNsJeTick)
        sekJeTick = machNsJeTick / 1e9
    }

    @inline(__always) private func idx(_ x: Int) -> Int { ((x % kap) + kap) % kap * 2 }
    @inline(__always) private func aus(_ x: Float, _ g: Float) -> Float { roh ? x : sanft(x * g) }

    /// füllt n Frames links/rechts; true = Block ist ganz still
    /// `jetzt` = mach_absolute_time (nur für die Prüfung von außen vorgebbar)
    func fuelle(_ l: UnsafeMutablePointer<Float>, _ rr: UnsafeMutablePointer<Float>, _ n: Int, jetzt: Int = Int(truncatingIfNeeded: mach_absolute_time())) -> Bool {
        r.abrufe.add(1, ordering: .relaxed)
        r.lebenAus.add(1, ordering: .relaxed)
        if n > maxAbruf { maxAbruf = n; r.groessterAbruf.store(n, ordering: .relaxed) }
        let ziel = maxAbruf + reserve + zusatz + r.extra
        let w = r.geschrieben.load(ordering: .acquiring)
        var rd = r.gelesen.load(ordering: .relaxed)
        if rd > w { rd = w }
        if w - rd > kap / 2 { rd = w - ziel; frac = 0; fuellMittel = -1 }   // weit hinterher (z. B. nach Pause)
        var fuell = w - rd
        let g = r.verstaerkung

        // 1) gewollte Pause (Verzögerung geändert, Ausgabe neu): erst weich ausblenden, dann neu auffüllen
        if r.neuAuffuellen.exchange(0, ordering: .relaxed) == 1 && laeuft {
            laeuft = false; imAussetzer = false
            let m = (fuell - 1 >= 32 && fuell <= ziel + sprungSchwelle) ? min(n, fuell - 1) : 0
            for i in 0..<n {
                if i < m { let j = idx(rd + i), f = 1 - Float(i + 1) / Float(m); letztL = daten[j] * f; letztR = daten[j + 1] * f }
                else { letztL *= 0.97; letztR *= 0.97 }
                l[i] = aus(letztL, g); rr[i] = aus(letztR, g)
            }
            r.gelesen.store(rd + m, ordering: .relaxed)
            return false
        }
        // 2) wartet auf genug Vorlauf
        if !laeuft {
            if fuell >= ziel {
                if fuell > ziel + n { rd = w - ziel; fuell = ziel }    // alten Ton nicht verspätet nachspielen
                laeuft = true; frac = 0; fuellMittel = Double(fuell); einblenden = blendLaenge
                if imAussetzer {
                    imAussetzer = false
                    // Reserve wurde beim Aussetzer vorsorglich erhöht. Lange Lücke am Eingang (Karte lieferte nichts):
                    // da hilft mehr Reserve nicht → wieder zurücknehmen. Kurze Lücke/Unterlauf: Erhöhung bleibt.
                    if stilleUrsache == 1 && stilleN >= Int(rate * 0.03) { zusatz = zusatzVorher }
                    seitAussetzer = 0
                    r.stilleFrames.add(stilleN, ordering: .relaxed)
                    r.reserveZusatz.store(zusatz, ordering: .relaxed)
                    r.ereignisseAus.melde(1, stilleN, stilleUrsache, zusatz)
                }
            } else {
                for i in 0..<n { letztL *= 0.97; letztR *= 0.97; l[i] = aus(letztL, g); rr[i] = aus(letztR, g) }
                let leise = abs(letztL) < 1e-6 && abs(letztR) < 1e-6
                if leise { letztL = 0; letztR = 0 }
                if imAussetzer {
                    stilleN += n
                    // fehlt während der Stille der Eingang, lag es an der Karte (nicht an der Ausgabe)
                    if jetzt &- r.eingangZuletzt.load(ordering: .relaxed) > eingangFehltTicks { stilleUrsache = 1 }
                }
                r.gelesen.store(rd, ordering: .relaxed)
                r.fuellung.store(fuell, ordering: .relaxed)
                return leise
            }
        }
        // 3) läuft
        // Füllstand ohne Blocksägezahn: was seit dem letzten Eingangs-Aufruf schon „unterwegs“ ist, dazurechnen
        // (sonst springt der Mittelwert um einen halben Block, sobald Ein- und Ausgabe ihre Phase wechseln)
        let block = r.eingangBlock.load(ordering: .relaxed)
        let seitEin = Double(jetzt &- r.eingangZuletzt.load(ordering: .relaxed)) * sekJeTick * rate
        let fuellMess = Double(fuell) + min(Double(block), max(0, seitEin)) - Double(block) / 2
        fuellMittel = fuellMittel < 0 ? fuellMess : fuellMittel + (fuellMess - fuellMittel) * min(1, Double(n) * alphaBasis)
        if fuell < r.minFuellung.load(ordering: .relaxed) { r.minFuellung.store(fuell, ordering: .relaxed) }
        var sl: Float = 0, sr: Float = 0
        if (fuellMittel > Double(ziel + sprungSchwelle) || fuell > ziel + 4 * sprungSchwelle) && fuell >= ziel + n + 3 {
            // 3a) viel zu viel Vorlauf (z. B. Ausgabe startete träge) → über diesen Block überblendet nach vorn springen
            let nb = w - ziel
            for i in 0..<n {
                let ja = idx(rd + i), jb = idx(nb + i), t = Float(i + 1) / Float(n)
                let a0 = daten[ja] * (1 - t) + daten[jb] * t, a1 = daten[ja + 1] * (1 - t) + daten[jb + 1] * t
                letztL = a0; letztR = a1
                sl = max(sl, abs(a0)); sr = max(sr, abs(a1))
                l[i] = aus(a0, g); rr[i] = aus(a1, g)
            }
            r.spruenge.add(1, ordering: .relaxed)
            r.ereignisseAus.melde(2, nb - rd, fuell)
            rd = nb + n; frac = 0; fuellMittel = Double(ziel)
            fuell = ziel
        } else {
            let ratio = 1 + max(-maxRatio, min(maxRatio, (fuellMittel - Double(ziel)) * kp))
            if fuell < Int(frac + Double(n) * ratio) + 3 {
                // 3b) leergelaufen → Rest ausblenden (kein Knacks), auffüllen, Ursache merken
                let ursache = jetzt &- r.eingangZuletzt.load(ordering: .relaxed) > eingangFehltTicks ? 1 : 2
                r.unterlaeufe.add(1, ordering: .relaxed)
                zusatzVorher = zusatz
                zusatz = min(zusatzMax, zusatz + zusatzSchritt); r.reserveZusatz.store(zusatz, ordering: .relaxed)
                let m = fuell - 1 >= 32 ? min(n, fuell - 1) : 0
                for i in 0..<n {
                    if i < m { let j = idx(rd + i), f = 1 - Float(i + 1) / Float(m); letztL = daten[j] * f; letztR = daten[j + 1] * f }
                    else { letztL *= 0.97; letztR *= 0.97 }
                    l[i] = aus(letztL, g); rr[i] = aus(letztR, g)
                }
                rd += m
                laeuft = false; imAussetzer = true; stilleUrsache = ursache; stilleN = n - m; seitAussetzer = 0
                r.gelesen.store(rd, ordering: .relaxed)
                r.fuellung.store(fuell, ordering: .relaxed)
                return false
            }
            // 3c) normal: feine Umrechnung (bei Gleichlauf genau 1 → unverändert durchgereicht)
            for i in 0..<n {
                let t = Float(frac)
                let j0 = idx(rd)
                var a0: Float, a1: Float
                if t == 0 { a0 = daten[j0]; a1 = daten[j0 + 1] } else {
                    let jm = idx(rd - 1), j1 = idx(rd + 1), j2 = idx(rd + 2)
                    a0 = hermite(daten[jm], daten[j0], daten[j1], daten[j2], t)
                    a1 = hermite(daten[jm + 1], daten[j0 + 1], daten[j1 + 1], daten[j2 + 1], t)
                }
                if einblenden > 0 { let f = 1 - Float(einblenden) / Float(blendLaenge); a0 *= f; a1 *= f; einblenden -= 1 }
                letztL = a0; letztR = a1
                sl = max(sl, abs(a0)); sr = max(sr, abs(a1))
                l[i] = aus(a0, g); rr[i] = aus(a1, g)
                frac += ratio
                let s = Int(frac); rd += s; frac -= Double(s)
            }
            r.gleichlaufPPM.store(Int((ratio - 1) * 1e6), ordering: .relaxed)
            // Zusatzreserve langsam wieder abbauen: nach 90 s ohne Aussetzer alle 30 s um 0,5 ms
            seitAussetzer += n
            if zusatz > 0 && seitAussetzer > Int(rate * 90) {
                zusatz = max(0, zusatz - zusatzSchritt / 3); seitAussetzer = Int(rate * 60)
                r.reserveZusatz.store(zusatz, ordering: .relaxed)
                r.ereignisseAus.melde(3, zusatz)
            }
        }
        let pl = roh ? 0 : Int(min(sl, 1) * 10000), pr = roh ? 0 : Int(min(sr, 1) * 10000)
        if pl > r.spitzeL.load(ordering: .relaxed) { r.spitzeL.store(pl, ordering: .relaxed) }
        if pr > r.spitzeR.load(ordering: .relaxed) { r.spitzeR.store(pr, ordering: .relaxed) }
        r.gelesen.store(rd, ordering: .relaxed)
        r.fuellung.store(fuell, ordering: .relaxed)
        return false
    }
}

/// 4-Punkt-Hermite (3. Ordnung): Wert zwischen x0 und x1 an Stelle t (0…1) – für die feine Gleichlauf-Umrechnung
@inline(__always) func hermite(_ xm1: Float, _ x0: Float, _ x1: Float, _ x2: Float, _ t: Float) -> Float {
    let c = (x1 - xm1) * 0.5
    let v = x0 - x1
    let w = c + v
    let a = w + v + (x2 - x0) * 0.5
    let b = w + a
    return (((a * t) - b) * t + c) * t + x0
}

// MARK: - Equalizer (29.11.): 10 Bänder 31 Hz – 16 kHz (±12 dB), automatische Vorverstärkung, Nachtmodus (Kompressor)
// Sitzt im Ausgabe-Callback hinter dem Gleichlauf (AusgabeLeser roh) und vor Lautstärke + `sanft`:
// Ring → Gleichlauf → Vorverstärkung → 10 Biquads → Kompressor/Begrenzer → Pegel/Spektrum → Lautstärke → sanft → Mischer.
// Echtzeitsicher: keine Sperre, kein Speicher, kein Objective-C im Ausgabefaden; Parameter kommen über ein Seqlock.
// Keine zusätzliche Latenz (in-place, kein Vorlauf, kein Zusatzpuffer). Bei „Flat“ bzw. aus: bitgenau unverändert.
// Aufnahmen und Clips bleiben ohne EQ (mitschnittLesen liest roh aus dem Ring).

/// Einstellung des Equalizers – so gespeichert (UserDefaults „tonEQ“, JSON) und so von der Oberfläche gesetzt
struct TonEQEinstellung: Codable, Equatable {
    /// Bandmitten in Hz (31 = Low-Shelf, 16k = High-Shelf, dazwischen Peaking)
    static let frequenzen: [Double] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let bandNamen = ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    static let grenzeDB: Float = 12
    static let custom = "Custom"

    var an: Bool
    /// Anzeigename der Voreinstellung („Flat“, „Footsteps / FPS“, …, „Custom“)
    var voreinstellung: String
    /// 10 Werte in dB (±12)
    var baender: [Float]
    /// Nachtmodus: Kompressor 4:1 ab −30 dBFS, +8 dB, Begrenzer −1 dBFS
    var nacht: Bool
    /// leichter Kompressor (2:1 ab −24 dBFS) – Teil von „Footsteps / FPS“
    var leicht: Bool

    init(an: Bool, voreinstellung: String, baender: [Float], nacht: Bool = false, leicht: Bool = false) {
        self.an = an; self.voreinstellung = voreinstellung; self.nacht = nacht; self.leicht = leicht
        self.baender = TonEQEinstellung.saeubern(baender)
    }
    private enum CodingKeys: String, CodingKey { case an, voreinstellung, baender, nacht, leicht }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        an = (try? c.decodeIfPresent(Bool.self, forKey: .an)) ?? false
        voreinstellung = (try? c.decodeIfPresent(String.self, forKey: .voreinstellung)) ?? "Flat"
        baender = TonEQEinstellung.saeubern((try? c.decodeIfPresent([Float].self, forKey: .baender)) ?? [])
        nacht = (try? c.decodeIfPresent(Bool.self, forKey: .nacht)) ?? false
        leicht = (try? c.decodeIfPresent(Bool.self, forKey: .leicht)) ?? false
    }
    /// genau 10 Werte, ±12 dB, keine NaN
    static func saeubern(_ b: [Float]) -> [Float] {
        (0..<10).map { i in let v = i < b.count ? b[i] : 0; return v.isFinite ? max(-grenzeDB, min(grenzeDB, v)) : 0 }
    }

    static let flat = TonEQEinstellung(an: false, voreinstellung: "Flat", baender: Array(repeating: 0, count: 10))
    static let schritte = TonEQEinstellung(an: true, voreinstellung: "Footsteps / FPS", baender: [-4, -3, -2, -1, 0, 1, 3, 4, 2, 0], leicht: true)
    static let bass = TonEQEinstellung(an: true, voreinstellung: "Bass boost", baender: [6, 5, 3, 1, 0, 0, 0, 0, 0, 0])
    static let stimme = TonEQEinstellung(an: true, voreinstellung: "Voice / Dialog", baender: [-3, -2, -1, 0, 1, 2, 3, 2, 0, -1])
    static let nachtmodus = TonEQEinstellung(an: true, voreinstellung: "Night mode", baender: [-3, -2, -1, 0, 0, 0, 1, 1, 0, 0], nacht: true)
    static let kopfhoerer = TonEQEinstellung(an: true, voreinstellung: "Headphones", baender: [2, 2, 1, 0, 0, 0, -1, -2, -1, 0])
    /// in dieser Reihenfolge in der Auswahl (danach „Custom“)
    static let voreinstellungen: [TonEQEinstellung] = [.flat, .schritte, .bass, .stimme, .nachtmodus, .kopfhoerer]
    static var namen: [String] { voreinstellungen.map(\.voreinstellung) + [custom] }
    /// Voreinstellung nach Namen (an = true, außer Flat); „Custom“/unbekannt → nil
    static func voreinstellung(_ name: String) -> TonEQEinstellung? {
        guard var v = voreinstellungen.first(where: { $0.voreinstellung == name }) else { return nil }
        if name == "Flat" { v.an = true }
        return v
    }

    /// ein Band ziehen → wird „Custom“ (der Nachtmodus bleibt, wie er ist)
    mutating func setzeBand(_ i: Int, _ db: Float) {
        guard i >= 0 && i < 10 else { return }
        var b = baender; b[i] = db; baender = TonEQEinstellung.saeubern(b)
        voreinstellung = TonEQEinstellung.custom; an = true
    }
    /// wirkt der EQ gerade gar nicht? (dann ist der Ton bitgenau unverändert)
    var wirkungslos: Bool { !an || (baender.allSatisfy { $0 == 0 } && !nacht && !leicht) }
    /// automatische Vorverstärkung in dB (≤ 0) – für die Anzeige „Preamp −x dB“
    var vorverstaerkungDB: Float { an ? Float(TonEQRechner.vorverstaerkung(baender, rate: 48000)) : 0 }
    /// kurze Zeile fürs Protokoll
    var protokollText: String {
        guard an else { return "aus" }
        return "an (\(voreinstellung)), Preamp \(String(format: "%.1f", vorverstaerkungDB)) dB, Bänder " + baender.map { String(format: "%+.0f", $0) }.joined(separator: " ")
            + ", Nachtmodus \(nacht ? "an" : "aus")" + (leicht ? ", leichter Kompressor" : "")
    }

    static func laden() -> TonEQEinstellung {
        guard let d = ud.data(forKey: "tonEQ"), let e = try? JSONDecoder().decode(TonEQEinstellung.self, from: d) else { return .flat }
        return e
    }
    func speichern() { if let d = try? JSONEncoder().encode(self) { ud.set(d, forKey: "tonEQ") } }
}

/// Rechnungen abseits des Echtzeitfadens: Filterkoeffizienten (RBJ-Cookbook), Frequenzgang, Ausgleich der Band-Wechselwirkung,
/// Vorverstärkung. Alles in Double.
enum TonEQRechner {
    /// Güte der Peaking-Bänder; Knick der Shelves (31 Hz-Band: 40 Hz, 16k-Band: 11 kHz – staucht so nicht unter Nyquist)
    static let q = 1.2
    static func eckfrequenz(_ i: Int) -> Double { i == 0 ? 40 : (i == 9 ? 11000 : TonEQEinstellung.frequenzen[i]) }
    /// Parameter-Feld fürs Seqlock: 0…9 Filtergewinne (dB, nach Ausgleich), 10 Vorverstärkung (dB), 11 Kompressor (0/1/2)
    static let feld = 12

    /// Koeffizienten (b0, b1, b2, a1, a2), normiert auf a0 = 1
    static func koeffizienten(band i: Int, db: Double, rate: Double) -> (Double, Double, Double, Double, Double) {
        let w0 = 2 * Double.pi * min(eckfrequenz(i), rate * 0.45) / rate
        return koeffizienten(band: i, db: db, cw: cos(w0), sw: sin(w0))
    }
    @inline(__always) static func koeffizienten(band i: Int, db: Double, cw: Double, sw: Double) -> (Double, Double, Double, Double, Double) {
        let A = pow(10, db / 40)
        var b0, b1, b2, a0, a1, a2: Double
        if i == 0 || i == 9 {
            let al = sw / 2 * 2.0.squareRoot()          // S = 1
            let sa = 2 * A.squareRoot() * al
            if i == 0 {
                b0 = A * ((A + 1) - (A - 1) * cw + sa); b1 = 2 * A * ((A - 1) - (A + 1) * cw); b2 = A * ((A + 1) - (A - 1) * cw - sa)
                a0 = (A + 1) + (A - 1) * cw + sa; a1 = -2 * ((A - 1) + (A + 1) * cw); a2 = (A + 1) + (A - 1) * cw - sa
            } else {
                b0 = A * ((A + 1) + (A - 1) * cw + sa); b1 = -2 * A * ((A - 1) + (A + 1) * cw); b2 = A * ((A + 1) + (A - 1) * cw - sa)
                a0 = (A + 1) - (A - 1) * cw + sa; a1 = 2 * ((A - 1) - (A + 1) * cw); a2 = (A + 1) - (A - 1) * cw - sa
            }
        } else {
            let al = sw / (2 * q)
            b0 = 1 + al * A; b1 = -2 * cw; b2 = 1 - al * A
            a0 = 1 + al / A; a1 = -2 * cw; a2 = 1 - al / A
        }
        return (b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0)
    }

    /// Betrag eines Biquads bei f (dB)
    static func betragDB(_ k: (Double, Double, Double, Double, Double), f: Double, rate: Double) -> Double {
        let w = 2 * Double.pi * f / rate
        let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
        let nr = k.0 + k.1 * c1 + k.2 * c2, ni = -(k.1 * s1 + k.2 * s2)
        let dr = 1 + k.3 * c1 + k.4 * c2, di = -(k.3 * s1 + k.4 * s2)
        return 10 * log10(max(1e-30, (nr * nr + ni * ni) / max(1e-30, dr * dr + di * di)))
    }
    /// Gesamtgang (dB) der Kette mit diesen Filtergewinnen bei f
    static func gangDB(filter g: [Double], f: Double, rate: Double) -> Double {
        var s = 0.0
        for i in 0..<10 where g[i] != 0 { s += betragDB(koeffizienten(band: i, db: g[i], rate: rate), f: f, rate: rate) }
        return s
    }

    /// Ausgleich der Wechselwirkung: Filtergewinne so wählen, dass der Gesamtgang an den Bandmitten den Reglern entspricht
    /// (sonst ergeben zwei Nachbarn mit +6 dB dazwischen ~+8 dB). Lineares Gleichungssystem + 3 Nachbesserungen, ±18 dB.
    static func filterGewinne(_ ziel: [Float], rate: Double) -> [Double] {
        let t = TonEQEinstellung.saeubern(ziel).map(Double.init)
        guard t.contains(where: { $0 != 0 }) else { return Array(repeating: 0, count: 10) }
        let fz = TonEQEinstellung.frequenzen.map { min($0, rate * 0.45) }
        // Wechselwirkungsmatrix (bei 6 dB linearisiert)
        var m = [[Double]](repeating: [Double](repeating: 0, count: 10), count: 10)
        for j in 0..<10 {
            let k = koeffizienten(band: j, db: 6, rate: rate)
            for i in 0..<10 { m[i][j] = betragDB(k, f: fz[i], rate: rate) / 6 }
        }
        var g = loese(m, t)
        for _ in 0..<3 {
            g = g.map { max(-18, min(18, $0)) }
            let ist = fz.map { gangDB(filter: g, f: $0, rate: rate) }
            let d = loese(m, (0..<10).map { t[$0] - ist[$0] })
            g = (0..<10).map { g[$0] + d[$0] }
        }
        // Bänder, die der Nutzer auf 0 hat und die fast nichts beitragen, ganz weglassen (spart Rechnung)
        return g.map { let v = max(-18, min(18, $0)); return abs(v) < 0.01 ? 0 : v }
    }
    /// Gauß mit Spaltenpivot (10×10) + winzige Tikhonov-Dämpfung gegen springende Nachbarwerte
    private static func loese(_ a0: [[Double]], _ b0: [Double]) -> [Double] {
        let n = b0.count
        var a = a0, b = b0
        for i in 0..<n { a[i][i] += 0.02 }
        for c in 0..<n {
            var p = c
            for r in c + 1..<n where abs(a[r][c]) > abs(a[p][c]) { p = r }
            if p != c { a.swapAt(p, c); b.swapAt(p, c) }
            let d = a[c][c]
            guard abs(d) > 1e-12 else { continue }
            for r in c + 1..<n {
                let f = a[r][c] / d
                if f == 0 { continue }
                for k in c..<n { a[r][k] -= f * a[c][k] }
                b[r] -= f * b[c]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            var s = b[i]
            for k in i + 1..<n { s -= a[i][k] * x[k] }
            x[i] = abs(a[i][i]) > 1e-12 ? s / a[i][i] : 0
        }
        return x
    }
    /// automatische Vorverstärkung: −(größte Anhebung des Gesamtgangs) · 0,8 (dB, ≤ 0)
    static func vorverstaerkung(_ baender: [Float], rate: Double) -> Double {
        let g = filterGewinne(baender, rate: rate)
        guard g.contains(where: { $0 > 0 }) else { return 0 }
        var mx = 0.0
        for k in 0..<64 { let f = 20 * pow(1000, Double(k) / 63); if f < rate * 0.49 { mx = max(mx, gangDB(filter: g, f: f, rate: rate)) } }
        for f in TonEQEinstellung.frequenzen where f < rate * 0.49 { mx = max(mx, gangDB(filter: g, f: f, rate: rate)) }
        return -max(0, mx) * 0.8
    }
    /// Feld fürs Seqlock aus der Einstellung
    static func parameter(_ e: TonEQEinstellung, rate: Double) -> [Float] {
        var p = [Float](repeating: 0, count: feld)
        guard e.an else { return p }
        let g = filterGewinne(e.baender, rate: rate)
        for i in 0..<10 { p[i] = Float(g[i]) }
        p[10] = Float(vorverstaerkung(e.baender, rate: rate))
        p[11] = e.nacht ? 2 : (e.leicht ? 1 : 0)
        return p
    }
}

/// Parameter vom Ton-Steuerfaden zum Ausgabefaden – Seqlock: der Leser wartet nie, er behält bei einem halb
/// geschriebenen Stand einfach die alten Werte für diesen Block.
final class TonEQParameter: @unchecked Sendable {
    let werte: UnsafeMutablePointer<Float>
    let version = Atomic<Int>(0)
    init() { werte = .allocate(capacity: TonEQRechner.feld); werte.initialize(repeating: 0, count: TonEQRechner.feld) }
    deinit { werte.deallocate() }
    /// nur EIN Schreiber (tonSteuerQ bzw. der Prüfstand)
    func schreibe(_ w: [Float]) {
        let v = version.load(ordering: .relaxed)
        version.store(v + 1, ordering: .relaxed)
        atomicMemoryFence(ordering: .releasing)
        for i in 0..<min(w.count, TonEQRechner.feld) { werte[i] = w[i] }
        version.store(v + 2, ordering: .releasing)
    }
    /// Echtzeitfaden: kopiert, wenn sich etwas geändert hat und der Stand vollständig ist; gibt die gelesene Version zurück
    @inline(__always) func lies(_ ziel: UnsafeMutablePointer<Float>, bekannt: Int) -> Int {
        let v1 = version.load(ordering: .acquiring)
        guard v1 != bekannt, v1 & 1 == 0 else { return bekannt }
        for i in 0..<TonEQRechner.feld { ziel[i] = werte[i] }
        atomicMemoryFence(ordering: .acquiring)
        let v2 = version.load(ordering: .relaxed)
        return v1 == v2 ? v1 : bekannt
    }
}

/// Abgriff fürs Live-Spektrum (nach EQ, vor Lautstärke) und Pegelminderung des Kompressors.
/// Der Ausgabefaden schreibt (L+R)/2 in einen festen Ring – nur solange `an` (Ton-Seite offen). Die FFT rechnet der Leser.
final class TonAnalyse: @unchecked Sendable {
    static let kap = 4096
    static let fftN = 2048
    let daten: UnsafeMutablePointer<Float>
    let index = Atomic<Int>(0)
    let an = Atomic<Bool>(false)
    private let rateBits = Atomic<UInt64>(48000.0.bitPattern)
    var rate: Double { get { Double(bitPattern: rateBits.load(ordering: .relaxed)) } set { rateBits.store(newValue.bitPattern, ordering: .relaxed) } }
    /// Pegelminderung des Kompressors/Begrenzers (dB × 100), größter Wert seit dem letzten Abruf
    let minderung = Atomic<Int>(0)
    private let fftSperre = NSLock()
    private var fft: FFTSetup?
    init() { daten = .allocate(capacity: TonAnalyse.kap); daten.initialize(repeating: 0, count: TonAnalyse.kap) }
    deinit { daten.deallocate(); if let f = fft { vDSP_destroy_fftsetup(f) } }

    @inline(__always) func schreibe(_ l: UnsafePointer<Double>, _ r: UnsafePointer<Double>, _ n: Int) {
        var w = index.load(ordering: .relaxed)
        for i in 0..<n { daten[w & (TonAnalyse.kap - 1)] = Float((l[i] + r[i]) * 0.5); w &+= 1 }
        index.store(w, ordering: .releasing)
    }

    /// Terzbänder 25 Hz – 20 kHz (31 Werte) – für ein feineres Spektrum hinter den Reglern
    static let terzen: [Double] = (0..<31).map { 25 * pow(2, Double($0) / 3) }

    /// Pegel je Band in dBFS (0 = Vollaussteuerung mit Sinus), Untergrenze −100. `mitten` = Bandmitten (Standard: die 10
    /// EQ-Bänder, je eine Oktave breit; `TonAnalyse.terzen` = 31 Terzbänder). Nicht im Echtzeitfaden aufrufen.
    func spektrum(mitten: [Double] = TonEQEinstellung.frequenzen) -> [Float] {
        let n = TonAnalyse.fftN, log2n = vDSP_Length(11)
        fftSperre.lock(); defer { fftSperre.unlock() }
        if fft == nil { fft = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) }
        guard let setup = fft else { return mitten.map { _ in -100 } }
        let ende = index.load(ordering: .acquiring)
        var x = [Float](repeating: 0, count: n)
        for i in 0..<n { x[i] = daten[(ende &- n &+ i) & (TonAnalyse.kap - 1)] }
        var fenster = [Float](repeating: 0, count: n)
        vDSP_hann_window(&fenster, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        vDSP_vmul(x, 1, fenster, 1, &x, 1, vDSP_Length(n))
        var summeW2: Float = 0; vDSP_svesq(fenster, 1, &summeW2, vDSP_Length(n))
        var re = [Float](repeating: 0, count: n / 2), im = [Float](repeating: 0, count: n / 2)
        var leistung = [Float](repeating: 0, count: n / 2)
        re.withUnsafeMutableBufferPointer { rp in im.withUnsafeMutableBufferPointer { ip in
            var z = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
            x.withUnsafeBytes { xb in vDSP_ctoz(xb.bindMemory(to: DSPComplex.self).baseAddress!, 2, &z, 1, vDSP_Length(n / 2)) }
            vDSP_fft_zrip(setup, &z, 1, log2n, FFTDirection(FFT_FORWARD))
            vDSP_zvmags(&z, 1, &leistung, 1, vDSP_Length(n / 2))
        } }
        leistung[0] = 0                                   // Gleichanteil/Nyquist (gepackt) weglassen
        let rate = self.rate, bin = rate / Double(n)
        let norm = Double(n) * Double(summeW2)
        let breite = mitten.count > 12 ? pow(2, 1.0 / 6) : pow(2, 0.5)
        return mitten.map { f in
            let a = max(1, Int((f / breite / bin).rounded(.up))), b = min(n / 2 - 1, Int((f * breite / bin).rounded(.down)))
            var p = 0.0
            if b >= a { for k in a...b { p += Double(leistung[k]) } }
            else { p = Double(leistung[max(1, min(n / 2 - 1, Int((f / bin).rounded())))]) }   // Band schmaler als ein Bin
            return Float(max(-100, 10 * log10(max(1e-12, p / norm))))
        }
    }
}

/// Die eigentliche Rechnung im Ausgabefaden – gehört allein ihm (Prüfstand: allein dem Prüffaden).
/// Biquads in Transposed Direct Form II (Double), Glättung ~30 ms in Schritten von 16 Frames (kein Knacken beim Ziehen),
/// Bänder bei genau 0 dB werden übersprungen → „Flat“ ist bitgenau.
final class TonKette: @unchecked Sendable {
    static let schritt = 16
    let rate: Double
    let parameter: TonEQParameter
    let analyse: TonAnalyse?
    let ring: Ring?
    private var version = -1
    private let ziel: UnsafeMutablePointer<Float>
    private let akt: UnsafeMutablePointer<Double>          // aktueller Gewinn je Band (dB)
    private let k: UnsafeMutablePointer<Double>            // 5 Koeffizienten je Band
    private let z: UnsafeMutablePointer<Double>            // 4 Zustände je Band (z1L z2L z1R z2R)
    private let cw: UnsafeMutablePointer<Double>, sw: UnsafeMutablePointer<Double>
    private let dl: UnsafeMutablePointer<Double>, dr: UnsafeMutablePointer<Double>
    private var preDB = 0.0, pre = 1.0
    // Kompressor
    private var mix = 0.0, schwelle = -30.0, steigung = 0.75, aufhol = 8.0
    private var huelle = 0.0, begrenzer = 1.0
    private let attack: Double, release: Double, begrRelease: Double
    private let glatt: Double
    private static let grenze = pow(10, -1.0 / 20)        // −1 dBFS

    /// glaettung = false nur für den Prüfstand (Vergleich „ohne Glättung“)
    init(rate: Double, parameter: TonEQParameter, analyse: TonAnalyse? = nil, ring: Ring? = nil, glaettung: Bool = true) {
        self.rate = rate; self.parameter = parameter; self.analyse = analyse; self.ring = ring
        ziel = .allocate(capacity: TonEQRechner.feld); ziel.initialize(repeating: 0, count: TonEQRechner.feld)
        akt = .allocate(capacity: 10); akt.initialize(repeating: 0, count: 10)
        k = .allocate(capacity: 50); k.initialize(repeating: 0, count: 50)
        z = .allocate(capacity: 40); z.initialize(repeating: 0, count: 40)
        cw = .allocate(capacity: 10); sw = .allocate(capacity: 10)
        for i in 0..<10 { let w0 = 2 * Double.pi * min(TonEQRechner.eckfrequenz(i), rate * 0.45) / rate; cw[i] = cos(w0); sw[i] = sin(w0) }
        dl = .allocate(capacity: TonKette.schritt); dr = .allocate(capacity: TonKette.schritt)
        dl.initialize(repeating: 0, count: TonKette.schritt); dr.initialize(repeating: 0, count: TonKette.schritt)
        attack = exp(-1 / (0.005 * rate)); release = exp(-1 / (0.15 * rate)); begrRelease = 1 - exp(-1 / (0.05 * rate))
        glatt = glaettung ? min(1, Double(TonKette.schritt) / (rate * 0.03)) : 1
        analyse?.rate = rate
    }
    deinit { ziel.deallocate(); akt.deallocate(); k.deallocate(); z.deallocate(); cw.deallocate(); sw.deallocate(); dl.deallocate(); dr.deallocate() }

    /// wirkt gerade irgendetwas? (sonst bitgenau durchreichen)
    private var aktiv: Bool {
        if pre != 1 || mix != 0 { return true }
        for i in 0..<10 where akt[i] != 0 { return true }
        return false
    }

    /// einen Glättungsschritt (16 Frames) weiter; neue Koeffizienten nur bei Änderung > 0,005 dB
    @inline(__always) private func glaetten() {
        for i in 0..<10 {
            let zz = Double(ziel[i]), a = akt[i]
            if a == zz { continue }
            var neu = a + (zz - a) * glatt
            if abs(zz - neu) < 0.005 { neu = zz }
            if neu == 0 { akt[i] = 0; for j in 0..<4 { z[i * 4 + j] = 0 }; continue }
            akt[i] = neu
            let c = TonEQRechner.koeffizienten(band: i, db: neu, cw: cw[i], sw: sw[i])
            k[i * 5] = c.0; k[i * 5 + 1] = c.1; k[i * 5 + 2] = c.2; k[i * 5 + 3] = c.3; k[i * 5 + 4] = c.4
        }
        let pz = Double(ziel[10])
        if preDB != pz {
            preDB += (pz - preDB) * glatt
            if abs(pz - preDB) < 0.001 { preDB = pz }
            pre = preDB == 0 ? 1 : pow(10, preDB / 20)
        }
        let modus = Int(ziel[11])
        let mz: Double = modus > 0 ? 1 : 0
        if modus > 0 {
            let (s, st, m): (Double, Double, Double) = modus == 2 ? (-30, 0.75, 8) : (-24, 0.5, 4)
            schwelle += (s - schwelle) * glatt; steigung += (st - steigung) * glatt; aufhol += (m - aufhol) * glatt
        }
        if mix != mz {
            mix += (mz - mix) * glatt
            if abs(mz - mix) < 1e-4 { mix = mz }
            if mix == 0 { huelle = 0; begrenzer = 1 }
        }
    }

    /// n Frames in-place: EQ + Kompressor, dann Lautstärke g und `sanft` (wie bisher die letzte Stufe)
    func verarbeite(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int, verstaerkung g: Float) {
        version = parameter.lies(ziel, bekannt: version)
        var sl: Float = 0, sr: Float = 0
        var gr = 0.0
        let ana = (analyse?.an.load(ordering: .relaxed) ?? false) ? analyse : nil
        var ab = 0
        while ab < n {
            let m = min(TonKette.schritt, n - ab)
            glaetten()
            let pl = l + ab, pr = r + ab
            if !aktiv {
                // bitgenau wie früher: nur Lautstärke + Begrenzer
                for i in 0..<m {
                    let a = pl[i], b = pr[i]
                    sl = max(sl, abs(a)); sr = max(sr, abs(b))
                    if ana != nil { dl[i] = Double(a); dr[i] = Double(b) }
                    pl[i] = sanft(a * g); pr[i] = sanft(b * g)
                }
                ana?.schreibe(dl, dr, m)
                ab += m; continue
            }
            for i in 0..<m { dl[i] = Double(pl[i]) * pre; dr[i] = Double(pr[i]) * pre }
            for b in 0..<10 where akt[b] != 0 {
                let b0 = k[b * 5], b1 = k[b * 5 + 1], b2 = k[b * 5 + 2], a1 = k[b * 5 + 3], a2 = k[b * 5 + 4]
                var z1 = z[b * 4], z2 = z[b * 4 + 1], y1 = z[b * 4 + 2], y2 = z[b * 4 + 3]
                for i in 0..<m {
                    let x = dl[i], y = b0 * x + z1
                    z1 = b1 * x - a1 * y + z2; z2 = b2 * x - a2 * y; dl[i] = y
                    let xr = dr[i], yr = b0 * xr + y1
                    y1 = b1 * xr - a1 * yr + y2; y2 = b2 * xr - a2 * yr; dr[i] = yr
                }
                // Denormals (auf arm64 ist „flush to zero“ nicht garantiert)
                if abs(z1) < 1e-25 { z1 = 0 }; if abs(z2) < 1e-25 { z2 = 0 }; if abs(y1) < 1e-25 { y1 = 0 }; if abs(y2) < 1e-25 { y2 = 0 }
                z[b * 4] = z1; z[b * 4 + 1] = z2; z[b * 4 + 2] = y1; z[b * 4 + 3] = y2
            }
            if mix > 0 {
                // Vorwärts-Kompressor auf max(|L|,|R|) (Attack 5 ms, Release 150 ms), danach harter Begrenzer −1 dBFS ohne Vorlauf
                for i in 0..<m {
                    let x = max(abs(dl[i]), abs(dr[i]))
                    let pegel = x > 1e-9 ? 20 * log10(x) : -180
                    let ueber = pegel - schwelle
                    let soll = ueber > 0 ? ueber * steigung : 0
                    huelle = soll > huelle ? soll + (huelle - soll) * attack : soll + (huelle - soll) * release
                    var gk = pow(10, (aufhol - huelle) / 20)
                    let spitze = x * gk
                    if spitze * begrenzer > TonKette.grenze { begrenzer = TonKette.grenze / spitze }
                    else { begrenzer += (1 - begrenzer) * begrRelease; if spitze * begrenzer > TonKette.grenze { begrenzer = TonKette.grenze / spitze } }
                    gk *= begrenzer
                    let f = 1 + mix * (gk - 1)
                    dl[i] *= f; dr[i] *= f
                    gr = max(gr, huelle - aufhol - 20 * log10(begrenzer))
                }
                if abs(huelle) < 1e-12 { huelle = 0 }
            }
            for i in 0..<m {
                let a = Float(dl[i]), b = Float(dr[i])
                sl = max(sl, abs(a)); sr = max(sr, abs(b))
                pl[i] = sanft(a * g); pr[i] = sanft(b * g)
            }
            ana?.schreibe(dl, dr, m)
            ab += m
        }
        if let ring {
            let a = Int(min(sl, 1) * 10000), b = Int(min(sr, 1) * 10000)
            if a > ring.spitzeL.load(ordering: .relaxed) { ring.spitzeL.store(a, ordering: .relaxed) }
            if b > ring.spitzeR.load(ordering: .relaxed) { ring.spitzeR.store(b, ordering: .relaxed) }
        }
        if let analyse, mix > 0 {
            let v = Int(max(0, gr) * 100)
            if v > analyse.minderung.load(ordering: .relaxed) { analyse.minderung.store(v, ordering: .relaxed) }
        }
    }

    /// stiller Block (Leser wartet auf Vorlauf): Filterzustände leeren, Glättung läuft weiter, Ausgabe wie bisher
    func leeren(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int, verstaerkung g: Float) {
        version = parameter.lies(ziel, bekannt: version)
        for j in 0..<40 { z[j] = 0 }
        huelle = 0; begrenzer = 1
        var ab = 0
        while ab < n { glaetten(); ab += TonKette.schritt }
        for i in 0..<n { l[i] = sanft(l[i] * g); r[i] = sanft(r[i] * g) }
    }
}

/// Nanosekunden je mach_absolute_time-Tick
let machNsJeTick: Double = { var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb); return Double(tb.numer) / Double(max(1, tb.denom)) }()

// MARK: - Ton-Steuerung abseits des Hauptfadens (29.11., Hänger im Direktweg bei 120 Hz)
// Befund: Der Hauptfaden hing 20 s+ in -[AVCaptureHALDevice _removePropertyListeners] (aus AVFoundations eigenem
// „Gerät lebt“-Lauscher auf der Haupt-Warteschlange), als sich das Tongerät der Karte ab- und anmeldete. Core Audio ruft
// Block-Lauscher per dispatch_sync auf ihrer Warteschlange auf und hält dabei die Sperre des Geräts. Unser eigener
// „Gerät lebt“-Lauscher lag auf .main → Core Audio wartete auf den Hauptfaden, der Hauptfaden (AVFoundation) wartete auf
// die Sperre: Verklemmung, nachgestellt mit einem privaten Sammelgerät (Hauptfaden bleibt stehen; mit eigener
// Warteschlange läuft er weiter). Deshalb: kein Core-Audio-Lauscher mehr auf .main, und alles, was Core Audio fragt oder
// umschaltet (Geräte öffnen/schließen, IOProc starten/stoppen, Engine), läuft auf einer eigenen seriellen Warteschlange.
// Der Hauptfaden reicht nur noch Aufträge weiter (async) und wartet nie darauf.

/// alle Aufträge des Tonwegs (Core Audio, AVAudioEngine) – seriell, nie der Hauptfaden
let tonSteuerQ = DispatchQueue(label: "zockfenster.ton.steuerung", qos: .userInitiated)
/// hier ruft Core Audio unsere Lauscher auf (per dispatch_sync) – die Lauscher reichen nur weiter, blockieren nie
let tonLauscherQ = DispatchQueue(label: "zockfenster.ton.lauscher", qos: .userInitiated)

/// misst einen Auftrag der Ton-Steuerung; hing Core Audio dabei, steht es im Protokoll (die Oberfläche lief weiter)
func tonMessen(_ was: String, _ f: () -> Void) {
    let t0 = CACurrentMediaTime()
    f()
    let ms = (CACurrentMediaTime() - t0) * 1000
    if ms > 250 { protokoll("Ton-Protokoll: Ton-Steuerung brauchte \(Int(ms)) ms für „\(was)“ (Core Audio hing – Oberfläche lief weiter)") }
}

/// Core-Audio-Lauscher, der sofort auf die Ton-Steuerung weiterreicht (Core Audio wartet so nie auf uns)
func tonHop(_ was: String, _ f: @escaping () -> Void) -> AudioObjectPropertyListenerBlock {
    { _, _ in tonSteuerQ.async { tonMessen(was, f) } }
}

/// wiederholender Zeitgeber auf der Ton-Steuerung (statt Timer auf dem Hauptfaden)
final class TonTakt {
    private let quelle: DispatchSourceTimer
    init(_ sekunden: Double, _ was: String, _ f: @escaping () -> Void) {
        quelle = DispatchSource.makeTimerSource(queue: tonSteuerQ)
        quelle.schedule(deadline: .now() + sekunden, repeating: sekunden, leeway: .milliseconds(50))
        quelle.setEventHandler { tonMessen(was, f) }
        quelle.resume()
    }
    func invalidate() { quelle.cancel() }
    deinit { quelle.cancel() }
}

/// Tonweg für die Oberfläche: gleiche Schnittstelle wie früher, aber jeder Auftrag geht async an die Ton-Steuerung.
/// Einstellungen (Lautstärke, Stufe, …) liegen als Abbild auf dem Hauptfaden, damit Lesen nie wartet.
final class Tonweg {
    private let kern = TonwegKern()
    init() {
        // gespeicherten EQ gleich an die Ton-Steuerung geben (gilt ab dem ersten Aufbau der Ausgabe)
        let v = eq; auftrag("EQ laden") { $0.eq = v }
    }
    private func auftrag(_ was: String, _ f: @escaping (TonwegKern) -> Void) {
        let k = kern, ab = CACurrentMediaTime()
        tonSteuerQ.async {
            let warte = (CACurrentMediaTime() - ab) * 1000
            if warte > 500 { protokoll("Ton-Protokoll: Auftrag „\(was)“ wartete \(Int(warte)) ms auf die Ton-Steuerung (Core Audio war beschäftigt)") }
            tonMessen(was) { f(k) }
        }
    }
    /// Hinweis an die Oberfläche – der Kern ruft ihn nur auf dem Hauptfaden auf
    var meldung: ((String) -> Void)? { didSet { kern.meldung = meldung } }
    /// Lautstärke 0…4. Nie unbemerkt stumm starten: Der erste Wert (beim Start aus den Einstellungen) ist er 0, gilt die
    /// Lautstärke vor dem Stummschalten (TonStart.vorStumm). Jedes Stummschalten (> 0,1 → 0) merkt sich den Wert davor.
    var lautstaerke: Float = 1 {
        didSet {
            if ersteLautstaerke {
                ersteLautstaerke = false
                if lautstaerke <= 0 {
                    lautstaerke = TonStart.vorStumm
                    protokoll("Ton: war beim letzten Beenden stumm – starte mit \(Int((lautstaerke * 100).rounded())) % (M schaltet wieder stumm)")
                    ud.set(lautstaerke, forKey: "lautstaerke")
                }
            } else if lautstaerke <= 0 && oldValue > 0.1 { TonStart.vorStumm = oldValue }
            let v = lautstaerke; auftrag("Lautstärke") { $0.lautstaerke = v }
        }
    }
    private var ersteLautstaerke = true
    /// Equalizer (gespeichert unter „tonEQ“) – setzen wirkt sofort und weich (ohne Knacken), auf allen Quellen
    var eq: TonEQEinstellung = TonEQEinstellung.laden() {
        didSet {
            guard eq != oldValue else { return }
            eq.speichern()
            let v = eq; auftrag("EQ") { $0.eq = v }
        }
    }
    /// Live-Spektrum nach dem EQ (vor der Lautstärke) in dBFS je Band; nur solange `spektrumAn` gilt, sonst −100
    func spektrum(mitten: [Double] = TonEQEinstellung.frequenzen) -> [Float] { kern.analyse.spektrum(mitten: mitten) }
    /// Abgriff fürs Spektrum an/aus (nur, solange die Ton-Seite offen ist – kostet sonst nichts)
    var spektrumAn: Bool {
        get { kern.analyse.an.load(ordering: .relaxed) }
        set { kern.analyse.an.store(newValue, ordering: .relaxed) }
    }
    /// Pegelminderung des Nachtmodus (dB, ≥ 0) seit dem letzten Abruf – für eine „GR“-Zeile in der Pegelanzeige
    func holePegelminderung() -> Float { Float(kern.analyse.minderung.exchange(0, ordering: .relaxed)) / 100 }
    /// beim Beenden: von Bypass umgestellte Abtastraten der Ausgabe zurücksetzen (wartet höchstens `frist` s)
    func beenden(frist: Double = 0.5) {
        let fertig = DispatchSemaphore(value: 0)
        auftrag("Raten zurücksetzen") { $0.ratenZuruecksetzen(alle: true); fertig.signal() }
        _ = fertig.wait(timeout: .now() + frist)
    }
    var stufe: Int = ud.object(forKey: "tonStufe") as? Int ?? 0 { didSet { let v = stufe; auftrag("Stufe") { $0.stufe = v } } }
    var gleicheRate: Bool = ud.bool(forKey: "tonGleicheRate") { didSet { let v = gleicheRate; auftrag("gleiche Rate") { $0.gleicheRate = v } } }
    var verzoegerungMs: Double = ud.double(forKey: "tonVerzoegerung") { didSet { let v = verzoegerungMs; auftrag("Verzögerung") { $0.verzoegerungMs = v } } }

    func starte(eingabe: String?, ausgabe: String?) { auftrag("Tonweg starten") { $0.starte(eingabe: eingabe, ausgabe: ausgabe) } }
    /// läuft derselbe Eingang schon, bleibt er offen (sonst springt das Mikrofon-Symbol von macOS) – geprüft auf der Ton-Steuerung
    func starteWennNoetig(eingabe: String?, ausgabe: String?) {
        auftrag("Tonweg prüfen/starten") { k in if !k.laeuft(eingabe: eingabe, ausgabe: ausgabe) { k.starte(eingabe: eingabe, ausgabe: ausgabe) } }
    }
    /// anhalten; `fertig` kommt auf dem Hauptfaden, sobald die Karte geschlossen ist – spätestens nach `frist` s
    /// (hängt Core Audio, geht es trotzdem weiter: lieber ohne geschlossenen Ton weiter als die Oberfläche anhalten)
    func stoppe(frist: Double = 1.5, fertig: (() -> Void)? = nil) {
        guard let fertig else { auftrag("Tonweg anhalten") { $0.starte(eingabe: nil, ausgabe: $0.ausgabeUID) }; return }
        var gerufen = false
        let einmal = { if !gerufen { gerufen = true; fertig() } }
        auftrag("Tonweg anhalten") { $0.starte(eingabe: nil, ausgabe: $0.ausgabeUID); DispatchQueue.main.async(execute: einmal) }
        DispatchQueue.main.asyncAfter(deadline: .now() + frist) {
            if !gerufen { protokoll("Ton-Protokoll: Tonweg hielt nicht binnen \(frist) s an (Core Audio hängt) – mache trotzdem weiter") }
            einmal()
        }
    }
    func holePegel() -> (links: Float, rechts: Float) { kern.holePegel() }
    func mitschnittLesen(_ zeiger: inout (ring: ObjectIdentifier?, pos: Int)) -> (daten: [Float], rate: Double) { kern.mitschnittLesen(&zeiger) }
    func netzSchreiben(_ p: UnsafePointer<Int16>, frames: Int, kanaele: Int) { kern.netzSchreiben(p, frames: frames, kanaele: kanaele) }
    /// USB-Ton (usbton.swift): Stereo-Float, mach-Zeit des letzten USB-Pakets – kommt auf der USB-Ton-Warteschlange
    func usbSchreiben(_ p: UnsafePointer<Float>, frames: Int, zeit: UInt64) { kern.usbSchreiben(p, frames: frames, zeit: zeit) }
}

/// Der eigentliche Tonweg – alles hier läuft auf `tonSteuerQ` (außer holePegel/mitschnittLesen/netzSchreiben, die
/// nur unter ihren Sperren bzw. atomar lesen).
final class TonwegKern {
    private var engine: AVAudioEngine?
    private var eingabeID: AudioDeviceID = 0
    private var procID: AudioDeviceIOProcID?
    private var ring = Ring(frames: 48000)
    private var statusTimer: TonTakt?
    private var ueberlastLauscher: [(AudioDeviceID, AudioObjectPropertyListenerBlock)] = []
    private var standardLauscher: AudioObjectPropertyListenerBlock?
    private(set) var eingabeUID: String?
    private(set) var ausgabeUID: String?
    /// Hinweis an die Oberfläche (z. B. Bluetooth-Warnung)
    var meldung: ((String) -> Void)?
    private var engineLauscher: NSObjectProtocol?
    /// EQ: Parameter (Seqlock) und Analyse überleben jeden Neuaufbau der Ausgabe
    private let eqParameter = TonEQParameter()
    let analyse = TonAnalyse()
    var eq: TonEQEinstellung = .flat {
        didSet {
            eqParameter.schreibe(TonEQRechner.parameter(eq, rate: laufendeRate))
            if eq != oldValue { protokoll("Ton: EQ \(eq.protokollText)") }
        }
    }
    /// Abtastraten, die Bypass an Ausgabegeräten umgestellt hat: Gerät → (Rate davor, von uns gesetzte Rate)
    private var urRate: [AudioDeviceID: (vorher: Double, gesetzt: Double)] = [:]
    private var rateLauscher: (AudioDeviceID, AudioObjectPropertyListenerBlock)?
    private var gestartetUm = 0.0
    private var laufendeAusgabe: AudioDeviceID = 0
    private var geraeteLauscher: AudioObjectPropertyListenerBlock?
    private var eingangLauscher: AudioObjectPropertyListenerBlock?
    private var waechter: TonTakt?
    private var kleineAenderungen = 0
    private var neustartZeiten: [Double] = []
    // Fernspiel: Ton vom Netz (ein Schreiber: Chiakis Tonfaden)
    private var netzRing: Ring?
    private let netzSperre = NSLock()
    /// int16 verschachtelt (frames je Kanal) in den Ring schreiben
    /// Spitzenpegel links/rechts seit dem letzten Abruf (0…1, vor der Verstärkung); leert die Messung
    func holePegel() -> (links: Float, rechts: Float) {
        mitschnittSperre.lock(); let r = ring; mitschnittSperre.unlock()
        return (Float(r.spitzeL.exchange(0, ordering: .relaxed)) / 10000, Float(r.spitzeR.exchange(0, ordering: .relaxed)) / 10000)
    }
    // Mitschnitt (aufnahmevideo.swift): liest mit eigenem Zeiger aus demselben Ring – Ausgabe und Karte merken davon nichts
    private let mitschnittSperre = NSLock()
    private var mitschnittRate = 48000.0
    private var mitschnittAn = false
    /// Ton für Aufnahme/Clips: neue Frames (Stereo verschachtelt, vor der Lautstärke) seit dem letzten Aufruf.
    /// `zeiger` gehört dem Aufrufer (Ring-Kennung + Position). Leer, wenn kein Ton läuft.
    func mitschnittLesen(_ zeiger: inout (ring: ObjectIdentifier?, pos: Int)) -> (daten: [Float], rate: Double) {
        mitschnittSperre.lock(); let r = ring, rate = mitschnittRate, an = mitschnittAn; mitschnittSperre.unlock()
        guard an else { return ([], rate) }
        let w = r.geschrieben.load(ordering: .acquiring)
        if zeiger.ring != ObjectIdentifier(r) { zeiger = (ObjectIdentifier(r), w); return ([], rate) }
        var ab = zeiger.pos
        if w - ab > r.kap / 2 { ab = w - r.kap / 4 }          // zu weit hinten (Pause, Last): nur das Neueste
        guard w > ab else { return ([], rate) }
        var aus = [Float](repeating: 0, count: (w - ab) * 2)
        for i in 0..<(w - ab) { let j = ((ab + i) % r.kap) * 2; aus[i * 2] = r.daten[j]; aus[i * 2 + 1] = r.daten[j + 1] }
        zeiger.pos = w
        return (aus, rate)
    }
    func netzSchreiben(_ p: UnsafePointer<Int16>, frames: Int, kanaele: Int) {
        netzSperre.lock(); let r = netzRing; netzSperre.unlock()
        guard let r, kanaele > 0 else { return }
        r.lebenEin.add(1, ordering: .relaxed)
        r.eingangZuletzt.store(Int(truncatingIfNeeded: mach_absolute_time()), ordering: .relaxed)
        r.eingangBlock.store(frames, ordering: .relaxed)
        var w = r.geschrieben.load(ordering: .relaxed)
        let s: Float = 1 / 32768
        for i in 0..<frames {
            let j = (w % r.kap) * 2
            r.daten[j] = Float(p[i * kanaele]) * s
            r.daten[j + 1] = Float(p[i * kanaele + (kanaele > 1 ? 1 : 0)]) * s
            w += 1
        }
        r.geschrieben.store(w, ordering: .releasing)
    }

    /// USB-Ton im Direktweg („usb:48000“): nutzt den Netz-Ring (ein Schreiber: die USB-Ton-Warteschlange)
    func usbSchreiben(_ p: UnsafePointer<Float>, frames: Int, zeit: UInt64) {
        netzSperre.lock(); let r = netzRing; netzSperre.unlock()
        guard let r else { return }
        // Pegel des USB-Tons wie beim Core-Audio-Eingang messen (vorher blieb „Spitzenpegel je Strom“ bei USB immer 0.000)
        var spitze: Float = 0
        for k in 0..<(2 * max(0, frames)) { spitze = max(spitze, abs(p[k])) }
        let v = Int(spitze * 10000)
        if v > r.pegel[0] { r.pegel[0] = v }
        ringSchreibeStereo(r, p, frames, zeit: Int(truncatingIfNeeded: zeit))
    }

    /// Puffer-Stufe: 0 = schnell (64 Frames, 2,5 ms Reserve), 1 = normal (128, 4 ms), 2 = sicher (256, 8 ms)
    /// Die gewählte Stufe ist das Minimum: nach wiederholter Überlast der Ausgabe geht der Gerätepuffer von selbst eine Stufe höher.
    var stufe = ud.object(forKey: "tonStufe") as? Int ?? 0 { didSet { ausStufeZusatz = 0 } }
    /// selbst erhöhte Stufe der Ausgabe (0…2) nach Überlast – gilt bis zur nächsten Wahl in den Einstellungen
    private var ausStufeZusatz = 0
    private var ausUeberlastZeiten: [Double] = []
    private var eingangAliveLauscher: (AudioDeviceID, AudioObjectPropertyListenerBlock)?
    private var schlafBeobachter: [NSObjectProtocol] = []
    /// Ton verzögern (ms), damit er zum Bild passt – Zwischenbilder/4K machen das Bild später (wie PushFPS „Audio trim“)
    var verzoegerungMs: Double = ud.double(forKey: "tonVerzoegerung") {
        didSet {
            ring.extra = Int(Double(laufendeRate) * verzoegerungMs / 1000)
            ring.neuAuffuellen.store(1, ordering: .relaxed)   // kurz neu auffüllen statt hörbar zu ziehen
        }
    }
    private var laufendeRate = 48000.0
    /// Ausgabegerät auf die Rate der Karte stellen (keine Umrechnung)
    var gleicheRate = ud.bool(forKey: "tonGleicheRate")

    /// Lautstärke 0…4. Über 1 wird digital verstärkt (mit sanftem Begrenzer), damit die
    /// Kopfhörer leiser gestellt werden können – deren Grundrauschen sinkt dann mit.
    /// Bei 0 wird die Ausgabe ganz angehalten: manche USB-Kopfhörer rauschen, solange Ton läuft.
    var lautstaerke: Float = 1 {
        didSet {
            ring.verstaerkung = lautstaerke
            guard let e = engine else { return }
            if lautstaerke <= 0 { if e.isRunning { e.pause() } }
            else if !e.isRunning {
                // Während der Pause hat die Karte weitergeschrieben – den alten Ton verwerfen,
                // sonst läuft er danach verzögert weiter (bis zu einer halben Sekunde).
                ring.gelesen.store(ring.geschrieben.load(ordering: .acquiring), ordering: .relaxed)
                ring.neuAuffuellen.store(1, ordering: .relaxed)
                do { try e.start() } catch {
                    protokoll("Ton: Ausgabe startet nicht (\(error))")
                    ausgabeErholen("Ausgabe startete nach dem Lauterstellen nicht")
                }
            }
        }
    }

    /// zählt bei jedem Start/Stopp hoch: geplante Neustarts/Erholungen eines älteren Laufs verfallen
    private var generation = 0
    private var laufendNetz = false
    /// Xbox („xbox:48000“): Ton kommt vom eigenen WebRTC-Tongerät (xbox.swift), das alle 5 ms 240 Frames abholt –
    /// lokal getaktet, ohne Netz-Schwankung (die gleicht WebRTCs NetEq vorher aus) → kleinere Reserve als beim PS-Netz-Ton
    private var laufendTakt = false
    /// USB-Ton („usb:48000“, usbton.swift): Direktweg liest den Ton der Karte selbst über USB, alle 2 ms ein Block –
    /// lokal getaktet wie das Xbox-Tongerät, ohne Netz-Schwankung; kein Core-Audio-Eingang (kein Mikrofon-Symbol)
    private var laufendUsb = false
    /// Puffer der Karte (Frames), für die Latenzangabe
    private var eingangPuffer: UInt32 = 128
    /// Ausgabe-Erholung (nur die Ausgabe – die Karte bzw. ihr Eingang bleibt dabei offen)
    private var ausVersuche = 0
    private var ausErholungGeplant = false
    private var ausNullZyklen = 0
    private var ausUeberlast: (AudioDeviceID, AudioObjectPropertyListenerBlock)?
    /// Eingang der Karte steht (z. B. kein Signal): nur selten und mit wachsendem Abstand neu öffnen
    private var eingangNeustarts = 0
    private var eingangNeustartAb = 0.0
    private var eingangStillGemeldet = false

    /// läuft der Tonweg schon genau so? (dann muss nichts neu geöffnet werden)
    func laeuft(eingabe: String?, ausgabe: String?) -> Bool {
        guard let eingabe, eingabe == eingabeUID, ausgabe == ausgabeUID else { return false }
        if laufendNetz { return engine != nil }
        // Karte hat sich neu angemeldet (gleiche UID, neue Geräte-Nummer) → der alte Eingang ist tot, neu öffnen
        guard procID != nil, caDevice(uid: eingabe) == eingabeID, caLebt(eingabeID) else { return false }
        return true
    }

    func starte(eingabe: String?, ausgabe: String?) {
        stoppe()
        gestartetUm = CACurrentMediaTime()
        eingabeUID = eingabe; ausgabeUID = ausgabe
        guard let eingabe else { ratenZuruecksetzen(alle: true); return }
        // Fernspiel: Ton kommt vom Netz („netz:48000“, PS) oder vom Xbox-Tongerät („xbox:48000“) statt von einem Gerät –
        // der Ring wird von netzSchreiben gefüllt
        let takt = eingabe.hasPrefix("xbox:")
        let usb = eingabe.hasPrefix("usb:")
        let netz = eingabe.hasPrefix("netz:") || takt || usb
        laufendNetz = netz; laufendTakt = takt; laufendUsb = usb
        var ein: AudioDeviceID = 0
        if !netz, let e0 = caDevice(uid: eingabe) { ein = e0 }
        else if !netz {
            // Ton der Karte (noch) nicht da – z. B. nach USB-Aussetzer meldet er sich später als das Bild
            protokoll("Ton: Eingang fehlt gerade – warte auf ihn")
            var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let b: AudioObjectPropertyListenerBlock = tonHop("Geräteliste (Eingang wartet)") { [weak self] in
                guard let self, let w = self.eingabeUID, caDevice(uid: w) != nil else { return }
                self.neustartBald("Ton der Karte ist wieder da")
            }
            eingangLauscher = b
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, tonLauscherQ, b)
            return
        }
        let rate = netz ? (Double(eingabe.drop(while: { $0 != ":" }).dropFirst()) ?? 48000) : (caRate(ein) > 0 ? caRate(ein) : 48000)
        // Puffer der Karte: richtet sich nach der Stufe (Gemessen: Eingang mit 64 Frames verliert unter Last ab und zu
        // Blöcke → Eingangslücken → Aussetzer. Deshalb liest die Karte immer mit mindestens 128 Frames.)
        let ausVorab = ausgabe.flatMap { caDevice(uid: $0) } ?? caStandardAusgabe()
        let artVorab = caTransport(ausVorab)
        let btVorab = artVorab == kAudioDeviceTransportTypeBluetooth || artVorab == kAudioDeviceTransportTypeBluetoothLE
        let internVorab = artVorab == kAudioDeviceTransportTypeBuiltIn || geraeteLatenz(ausVorab, eingabe: false) < 25
        let stufeVorab = btVorab ? 2 : (internVorab ? self.stufe : max(self.stufe, 1))
        schlafBeobachten()
        eingangPuffer = usb ? UInt32(48 * UsbTon.auftragMs) : takt ? UInt32(XboxTongeraet.block) : max(128, [64, 128, 256][max(0, min(2, stufeVorab))])
        if !netz { caPuffer(ein, eingangPuffer) }

        let r = Ring(frames: Int(rate))
        let ticksJeSekEin = 1e9 / machNsJeTick
        laufendeRate = rate
        r.extra = Int(rate * verzoegerungMs / 1000)
        mitschnittSperre.lock(); ring = r; mitschnittRate = rate; mitschnittAn = true; mitschnittSperre.unlock()
        if netz { netzSperre.lock(); netzRing = r; netzSperre.unlock() }

        // 1) Karte lesen (beim Netz-Ton schreibt netzSchreiben)
        if !netz {
        var pid: AudioDeviceIOProcID?
        let st = AudioDeviceCreateIOProcIDWithBlock(&pid, ein, nil) { _, eingang, zeit, _, _ in
            // Echtzeit-Faden der Karte: kein Text, keine Sperre, kein Speicher anlegen, kein Objective-C –
            // nur Zahlen in den Ring und in atomare Zähler. Das Protokoll schreibt der Wächter auf dem Hauptfaden.
            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: eingang))
            // unsinnige Pufferliste (Gerät meldet sich gerade neu) → nichts lesen
            guard abl.count > 0, abl.count <= 16 else { r.ungueltigeListen.add(1, ordering: .relaxed); return }
            r.lebenEin.add(1, ordering: .relaxed)
            let jetztEin = Int(truncatingIfNeeded: mach_absolute_time())
            r.eingangZuletzt.store(jetztEin, ordering: .relaxed)
            // Sprünge der Sample-Zeit erkennen und trennen: ruhten die Aufrufe (echte Lücke, z. B. macOS startete den
            // Eingang neu) oder sprang nur die Zeit (Daten lückenlos → keine Stille, nur Zeitachse neu)? Siehe EingangsUhr.
            let nn = Int(abl[0].mDataByteSize) / 4 / max(1, Int(abl[0].mNumberChannels))
            r.eingangBlock.store(nn, ordering: .relaxed)
            let st = zeit.pointee.mFlags.contains(.sampleTimeValid) ? zeit.pointee.mSampleTime : nil
            let u = r.uhr.aufruf(sampleZeit: st, frames: nn, jetzt: jetztEin, rate: rate, ticksJeSek: ticksJeSekEin)
            switch u.fall {
            case .ok: break
            case .lueckeEcht:
                r.eingangsLuecken.add(1, ordering: .relaxed); r.eingangsLueckenFrames.add(u.sprung, ordering: .relaxed)
                r.ereignisseEin.melde(10, u.sprung, u.ruhe, 1)
            case .neustartEcht:
                // nach einem Neustart zählt die Ruhe der Aufrufe (die Sample-Zeit selbst beginnt von vorn)
                r.eingangsLuecken.add(1, ordering: .relaxed); r.eingangsLueckenFrames.add(u.ruhe, ordering: .relaxed)
                r.eingangsNeustarts.add(1, ordering: .relaxed)
                r.ereignisseEin.melde(11, u.sprung, u.ruhe, 1)
            case .lueckeNurZeit:
                r.zeitSpruenge.add(1, ordering: .relaxed); r.ereignisseEin.melde(10, u.sprung, u.ruhe, 0)
            case .ruecksprungNurZeit:
                r.zeitSpruenge.add(1, ordering: .relaxed); r.ereignisseEin.melde(11, u.sprung, u.ruhe, 0)
            }
            if r.einmal.exchange(1, ordering: .relaxed) == 0 {
                r.ersteKanaele.store(Int(abl[0].mNumberChannels), ordering: .relaxed)
                r.ersteBytes.store(Int(abl[0].mDataByteSize), ordering: .relaxed)
                r.ersteAnzahl.store(abl.count, ordering: .releasing)
            }
            var w = r.geschrieben.load(ordering: .relaxed)
            // Pegel je Strom messen (die Karte liefert mehrere Stereo-Ströme)
            for b in 0..<min(abl.count, 4) {
                guard let p = abl[b].mData?.assumingMemoryBound(to: Float.self) else { continue }
                let cnt = Int(abl[b].mDataByteSize) / 4
                var spitze: Float = 0
                for k in 0..<cnt { spitze = max(spitze, abs(p[k])) }
                r.pegel[b] = max(r.pegel[b], Int(spitze * 10000))
            }
            // Strom wählen: den gewählten, sonst den ersten
            let b = min(r.strom, abl.count - 1)
            guard let p = abl[b].mData?.assumingMemoryBound(to: Float.self) else { return }
            let ch = max(1, Int(abl[b].mNumberChannels))
            let n = Int(abl[b].mDataByteSize) / 4 / ch
            if ch == 1, abl.count >= 2, b == 0, let p1 = abl[1].mData?.assumingMemoryBound(to: Float.self), abl[1].mNumberChannels == 1 {
                // echtes Stereo als zwei Mono-Puffer
                for i in 0..<n { let j = (w % r.kap) * 2; r.daten[j] = p[i]; r.daten[j + 1] = p1[i]; w += 1 }
            } else {
                for i in 0..<n {
                    let j = (w % r.kap) * 2
                    r.daten[j] = p[i * ch]
                    r.daten[j + 1] = ch > 1 ? p[i * ch + 1] : p[i * ch]
                    w += 1
                }
            }
            r.geschrieben.store(w, ordering: .releasing)
        }
        guard st == noErr, let pid else { protokoll("Ton: Karte nicht lesbar (\(st))"); return }
        procID = pid; eingabeID = ein
        }

        // 2) Ausgabe – eigener Baustein, damit sie allein neu aufgebaut werden kann, ohne die Karte zu schließen
        ausgabeBauen(grund: nil)

        if !netz, let pid = procID {
            AudioDeviceStart(ein, pid)
            var oa = AudioObjectPropertyAddress(mSelector: kAudioDeviceProcessorOverload, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let blk: AudioObjectPropertyListenerBlock = { _, _ in r.ueberlastEin.add(1, ordering: .relaxed); r.ueberlastEinSumme.add(1, ordering: .relaxed) }
            AudioObjectAddPropertyListenerBlock(ein, &oa, tonLauscherQ, blk)
            ueberlastLauscher.append((ein, blk))
            // Karte meldet sich ab (USB neu angemeldet, abgesteckt) → sofort neu verbinden statt 3 s Stille abzuwarten
            var la = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let gen = generation
            let lb: AudioObjectPropertyListenerBlock = tonHop("Karte lebt?") { [weak self] in
                guard let self, gen == self.generation, !caLebt(ein) else { return }
                protokoll("Ton-Protokoll: Gerätewechsel – Eingang der Karte hat sich abgemeldet, verbinde neu, sobald er wieder da ist")
                self.neustartBald("Eingang der Karte ist weg")
            }
            AudioObjectAddPropertyListenerBlock(ein, &la, tonLauscherQ, lb)
            eingangAliveLauscher = (ein, lb)
            // Abtastrate der Karte ändert sich zur Laufzeit (Karte selbst, Audio-MIDI-Setup, anderes Programm) → Ring,
            // Ausgabeformat und Mitschnitt hängen an der Rate: neu aufbauen
            var ra = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let rb: AudioObjectPropertyListenerBlock = tonHop("Rate der Karte") { [weak self] in
                guard let self, gen == self.generation else { return }
                let neu = caRate(ein)
                guard neu > 0, abs(neu - self.laufendeRate) > 1 else { return }
                protokoll("Ton: Karte wechselt Rate \(Int(self.laufendeRate)) → \(Int(neu)) Hz – baue neu auf")
                self.neustartBald("Abtastrate der Karte geändert")
            }
            AudioObjectAddPropertyListenerBlock(ein, &ra, tonLauscherQ, rb)
            rateLauscher = (ein, rb)
        }
        // Wächter: Ausgabe oder Karte bleiben stumm stehen, ohne dass macOS etwas meldet.
        // Ausgabe steht → NUR die Ausgabe neu aufbauen (mit wachsendem Abstand), die Karte bleibt offen.
        // Karte liefert nichts (z. B. Konsole aus, kein Signal) → das ist kein Defekt: Eingang offen lassen und warten,
        // höchstens selten (15 s, 1, 3, 10 min) neu öffnen – sonst springt das Mikrofon-Symbol von macOS dauernd an und aus.
        // Außerdem schreibt er die Ereignisse der Echtzeit-Fäden als „Ton-Protokoll“-Zeilen (je Ereignis eine).
        waechter?.invalidate()
        var letztAus = -1, letztEin = -1, stillAus = 0, stillEin = 0, gutAus = 0, gutEin = 0
        var letztW = r.geschrieben.load(ordering: .relaxed), letztT = CACurrentMediaTime(), wenigEin = 0
        var letztUeberEin = 0, letztUeberAus = 0, rateFalsch = 0
        waechter = TonTakt(1, "Ton-Wächter") { [weak self] in
            guard let self else { return }
            self.ereignisseSchreiben(r, rate: rate)
            let a = r.lebenAus.load(ordering: .relaxed), i = r.lebenEin.load(ordering: .relaxed)
            let ausSoll = self.lautstaerke > 0 && self.engine != nil && !self.ausErholungGeplant
            stillAus = (ausSoll && a == letztAus) ? stillAus + 1 : 0
            gutAus = (ausSoll && a != letztAus) ? gutAus + 1 : 0
            stillEin = i == letztEin ? stillEin + 1 : 0
            gutEin = i != letztEin ? gutEin + 1 : 0
            letztAus = a; letztEin = i
            // Eingangsrate je Sekunde (nach dem Aufwachen lieferte die Karte schon nur noch ~20 % – mit lauter Lücken)
            let tJetzt = CACurrentMediaTime(), wJetzt = r.geschrieben.load(ordering: .relaxed)
            let einHz = Double(wJetzt - letztW) / max(0.001, tJetzt - letztT)
            letztW = wJetzt; letztT = tJetzt
            wenigEin = (!netz && gutEin > 0 && einHz > 0 && einHz < rate * 0.5) ? wenigEin + 1 : 0
            // Absicherung, falls der Raten-Lauscher nicht feuert: Eingang liefert 4 s lang über 5 % daneben UND das Gerät
            // meldet wirklich eine andere Nennrate → neu aufbauen
            rateFalsch = (!netz && gutEin > 0 && einHz > 0 && abs(einHz - rate) > rate * 0.05) ? rateFalsch + 1 : 0
            if rateFalsch >= 4 {
                rateFalsch = 0
                let nenn = caRate(ein)
                if nenn > 0 && abs(nenn - rate) > 1 {
                    protokoll("Ton: Karte liefert \(Int(einHz)) statt \(Int(rate)) Frames/s, Nennrate jetzt \(Int(nenn)) Hz – baue neu auf")
                    self.neustartBald("Abtastrate der Karte geändert")
                }
            }
            // Überlast (macOS: Echtzeit-Frist verpasst) – eine Zeile je Sekunde mit Überlast
            let ue = r.ueberlastEinSumme.load(ordering: .relaxed), ua = r.ueberlastAusSumme.load(ordering: .relaxed)
            if ue > letztUeberEin { protokoll("Ton-Protokoll: Überlast Karte ×\(ue - letztUeberEin) (macOS meldet verpasste Echtzeit-Frist am Eingang)") }
            if ua > letztUeberAus {
                protokoll("Ton-Protokoll: Überlast Ausgabe ×\(ua - letztUeberAus) (macOS meldet verpasste Echtzeit-Frist an der Ausgabe)")
                self.ausUeberlastZeiten = self.ausUeberlastZeiten.filter { tJetzt - $0 < 30 } + Array(repeating: tJetzt, count: min(8, ua - letztUeberAus))
            }
            letztUeberEin = ue; letztUeberAus = ua
            if gutAus >= 10 && self.ausVersuche > 0 { protokoll("Ton: Ausgabe läuft wieder (nach \(self.ausVersuche) Erholungsversuch(en))"); self.ausVersuche = 0 }
            if gutEin >= 10 && wenigEin == 0 { self.eingangNeustarts = 0; self.eingangStillGemeldet = false }
            guard CACurrentMediaTime() - self.gestartetUm > 3 else { return }
            if stillAus >= 2 { stillAus = 0; self.ausgabeErholen("Ausgabe steht still") }
            // wiederholte Überlast der Ausgabe: Gerätepuffer eine Stufe größer (die gewählte Stufe bleibt das Minimum)
            if self.ausUeberlastZeiten.count >= 3 && self.ausStufeZusatz < 2 && !self.ausErholungGeplant {
                self.ausUeberlastZeiten.removeAll()
                self.ausStufeZusatz += 1
                protokoll("Ton-Protokoll: Ausgabe überlastet (3× in 30 s) – Puffer der Ausgabe von selbst eine Stufe größer (+\(self.ausStufeZusatz))")
                self.ausgabeErholen("Überlast der Ausgabe – größerer Puffer", sofort: true)
            }
            let kaum = wenigEin >= 5
            if !netz && (stillEin >= 3 || kaum) {
                stillEin = 0; wenigEin = 0
                let jetzt = CACurrentMediaTime()
                if !caLebt(ein) { self.neustartBald("Eingang der Karte ist weg") }
                else if jetzt >= self.eingangNeustartAb {
                    let pause = [15.0, 60, 180, 600][min(self.eingangNeustarts, 3)]
                    self.eingangNeustarts += 1
                    self.eingangNeustartAb = jetzt + pause
                    self.eingangStillGemeldet = false
                    if kaum {
                        protokoll("Ton-Protokoll: Karte liefert seit 5 s nur \(Int(einHz)) von \(Int(rate)) Frames/s – öffne ihren Eingang einmal neu (nächster Versuch frühestens in \(Int(pause)) s)")
                        self.neustartBald("Karte liefert zu wenig Ton")
                    } else {
                        protokoll("Ton: Karte liefert keinen Ton – öffne ihren Eingang einmal neu (nächster Versuch frühestens in \(Int(pause)) s)")
                        self.neustartBald("Karte liefert keinen Ton mehr")
                    }
                } else if !self.eingangStillGemeldet {
                    self.eingangStillGemeldet = true
                    protokoll(kaum ? "Ton: Karte liefert weiter zu wenig Ton – Eingang bleibt offen, warte ruhig"
                                   : "Ton: Karte liefert weiter keinen Ton (vermutlich kein Signal) – Eingang bleibt offen, warte ruhig")
                }
            }
        }
        let hz = rate
        statusTimer?.invalidate()
        var sW = r.geschrieben.load(ordering: .relaxed), sR = r.gelesen.load(ordering: .relaxed), sT = CACurrentMediaTime()
        statusTimer = TonTakt(30, "Ton-Status") { [weak self] in
            let u = r.unterlaeufe.exchange(0, ordering: .relaxed), still = r.stilleFrames.exchange(0, ordering: .relaxed)
            let sp = r.spruenge.exchange(0, ordering: .relaxed)
            let wJetzt = r.geschrieben.load(ordering: .relaxed), rJetzt = r.gelesen.load(ordering: .relaxed), tJetzt = CACurrentMediaTime()
            // durch die echte Zeit teilen: feuert der Zeitgeber später (Hauptfaden beschäftigt), stimmen die Raten trotzdem
            let dauer = max(1, tJetzt - sT)
            let karteHz = Int(Double(wJetzt - sW) / dauer), liestHz = Int(Double(rJetzt - sR) / dauer)
            let abrufe = Int(Double(r.abrufe.exchange(0, ordering: .relaxed)) / dauer)
            let stumm = (self?.lautstaerke ?? 1) <= 0
            protokoll("Ton: Karte \(karteHz) Frames/s, Ausgabe liest \(liestHz) Frames/s in \(abrufe) Abrufen/s" + (stumm ? " (Lautstärke 0 – Ausgabe absichtlich angehalten)" : ""))
            sW = wJetzt; sR = rJetzt; sT = tJetzt
            protokoll("Ton: Spitzenpegel je Strom " + (0..<4).map { String(format: "%.3f", Double(r.pegel[$0]) / 10000) }.joined(separator: " / "))
            for k in 0..<4 { r.pegel[k] = 0 }
            if let self, self.kleineAenderungen > 0 { protokoll("Ton: \(self.kleineAenderungen)× Änderungsmeldung der Ausgabe ohne Folgen (ignoriert)"); self.kleineAenderungen = 0 }
            let ms = { (f: Int) in String(format: "%.1f", Double(f) / hz * 1000) }
            let minF = r.minFuellung.exchange(Int.max, ordering: .relaxed)
            let lueckenN = r.eingangsLuecken.exchange(0, ordering: .relaxed), lueckenF = r.eingangsLueckenFrames.exchange(0, ordering: .relaxed)
            let neustartsN = r.eingangsNeustarts.exchange(0, ordering: .relaxed), zeitN = r.zeitSpruenge.exchange(0, ordering: .relaxed)
            protokoll("Ton: Vorlauf \(ms(r.fuellung.load(ordering: .relaxed))) ms (kleinster \(minF == Int.max ? "–" : ms(minF)) ms), größter Abruf \(r.groessterAbruf.load(ordering: .relaxed)) Frames, Reserve +\(ms(r.reserveZusatz.load(ordering: .relaxed))) ms, Gleichlauf \(r.gleichlaufPPM.load(ordering: .relaxed)) ppm, Aussetzer \(u) (Stille \(ms(still)) ms), Sprünge \(sp), Eingangslücken \(lueckenN) (\(ms(lueckenF)) ms fehlten wirklich, davon Neustarts durch macOS \(neustartsN)), Zeitsprünge ohne Lücke \(zeitN), Überlast Karte \(r.ueberlastEin.exchange(0, ordering: .relaxed)) / Ausgabe \(r.ueberlastAus.exchange(0, ordering: .relaxed))")
            // Ausgabe holt nichts ab, obwohl sie laufen soll (z. B. nach kAUStartIO-Fehler) → nach 2 Meldungen nur die Ausgabe neu aufbauen
            guard let self else { return }
            if !stumm && self.engine != nil && !self.ausErholungGeplant && (abrufe == 0 || (liestHz == 0 && karteHz > 1000)) {
                self.ausNullZyklen += 1
                if self.ausNullZyklen >= 2 { self.ausNullZyklen = 0; self.ausgabeErholen("Ausgabe liest seit 2 Statusmeldungen 0 Frames/s") }
            } else { self.ausNullZyklen = 0 }
        }
    }

    /// Ereignisse der Echtzeit-Fäden (Karte, Ausgabe) als je eine „Ton-Protokoll“-Zeile schreiben – Hauptfaden, jede Sekunde
    private func ereignisseSchreiben(_ r: Ring, rate: Double) {
        let ms = { (f: Int) in String(format: "%.1f", Double(f) / rate * 1000) }
        let n = r.ersteAnzahl.exchange(-1, ordering: .acquiring)
        if n >= 0 { protokoll("Ton: Karte liefert \(n) Puffer, erster mit \(r.ersteKanaele.load(ordering: .relaxed)) Kanälen, \(r.ersteBytes.load(ordering: .relaxed)) Bytes") }
        let ug = r.ungueltigeListen.exchange(0, ordering: .relaxed)
        if ug > 0 { protokoll("Ton-Protokoll: Karte lieferte \(ug)× eine unbrauchbare Pufferliste (Gerät meldet sich gerade neu?)") }
        r.ereignisseEin.hole { art, a, ruhe, echt in
            switch (art, echt) {
            case (10, 1):
                protokoll("Ton-Protokoll: ECHTE LÜCKE – Eingang fehlte \(ms(a)) ms: die Karte hat \(a) Frames nicht geliefert, ihre Aufrufe ruhten \(ms(ruhe)) ms")
            case (10, _):
                protokoll("Ton-Protokoll: NUR ZEITSPRUNG – Sample-Zeit der Karte sprang \(ms(a)) ms vor, ihre Aufrufe kamen pünktlich weiter (Ruhe \(ms(ruhe)) ms) – im Ring lückenlos, keine Stille (hörbar höchstens als winziger Ruck), Zeitachse neu")
            case (11, 1):
                protokoll("Ton-Protokoll: ECHTE LÜCKE – macOS hat den Karten-Eingang neu gestartet: Aufrufe ruhten \(ms(ruhe)) ms, Sample-Zeit beginnt von vorn (stand bei \(String(format: "%.1f", Double(-a) / rate)) s). Ton fehlte wirklich – Auslöser ist meist ein USB-Übertragungsfehler am Ton-Endpunkt der Karte (Systemprotokoll: usbaudiod „transaction status error“)")
            case (11, _):
                protokoll("Ton-Protokoll: NUR ZEITSPRUNG – Sample-Zeit der Karte sprang \(ms(-a)) ms zurück, Daten kamen lückenlos weiter (Aufrufe pünktlich, Ruhe \(ms(ruhe)) ms) – Zeitachse neu, keine Stille")
            default: break
            }
        }
        r.ereignisseAus.hole { art, a, b, c in
            switch art {
            case 1:
                let grund = b == 1 ? "Eingang fehlte (Karte lieferte in dieser Zeit nichts)" : "Unterlauf Ausgabe (Vorlauf zu knapp für die Ausgabe)"
                protokoll("Ton-Protokoll: Aussetzer \(ms(a)) ms Stille – \(grund); weich aus- und eingeblendet, Reserve jetzt +\(ms(c)) ms")
            case 2:
                protokoll("Ton-Protokoll: Vorlauf war \(ms(b)) ms (zu groß) – \(ms(a)) ms weich übersprungen, damit der Ton nicht hinterherhinkt")
            case 3:
                protokoll("Ton-Protokoll: seit 90 s kein Aussetzer – Reserve gesenkt auf +\(ms(a)) ms")
            default: break
            }
        }
        let v = r.ereignisseEin.verloren.exchange(0, ordering: .relaxed) + r.ereignisseAus.verloren.exchange(0, ordering: .relaxed)
        if v > 0 { protokoll("Ton-Protokoll: \(v) Ereignis(se) nicht protokolliert (zu viele auf einmal)") }
    }

    /// Ruhezustand im Protokoll (danach meldet sich die Ausgabe gern mit kAUStartIO-Fehler, die Karte mit Lücken)
    private func schlafBeobachten() {
        guard schlafBeobachter.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        schlafBeobachter.append(nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            protokoll("Ton-Protokoll: Mac geht in den Ruhezustand")
        })
        schlafBeobachter.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            protokoll("Ton-Protokoll: Mac ist aufgewacht – Wächter prüft Eingang und Ausgabe")
        })
    }

    /// Ausgabe aufbauen: AVAudioEngine NUR als Ausgabe (inputNode wird nie angefasst, Eingang der Ausgabe-Einheit
    /// ausdrücklich aus) → macOS zeigt dafür kein Mikrofon an. Die Karte (Eingang) wird hier nie geöffnet oder geschlossen.
    private func ausgabeBauen(grund: String?) {
        let netz = laufendNetz, takt = laufendTakt, usb = laufendUsb
        let r = ring, rate = laufendeRate
        let ausgabe = ausgabeUID
        let aus = ausgabe.flatMap { caDevice(uid: $0) } ?? caStandardAusgabe()
        guard aus != 0 else { protokoll("Ton: kein Ausgabegerät gefunden"); ausgabeErholen("kein Ausgabegerät"); return }
        // andere Ausgabe als vorher: deren umgestellte Rate zurücksetzen
        if laufendeAusgabe != 0 && laufendeAusgabe != aus { rateZuruecksetzen(laufendeAusgabe) }
        laufendeAusgabe = aus
        let artAus = caTransport(aus)
        // AirPods/Bluetooth: eigene Abstimmung – gleiche Rate wie die Karte (keine Umrechnung), größerer, ruhiger Puffer
        let bluetooth = artAus == kAudioDeviceTransportTypeBluetooth || artAus == kAudioDeviceTransportTypeBluetoothLE
        if gleicheRate || bluetooth {
            let jetzt = caRate(aus)
            if jetzt != rate {
                // Rate davor merken (nur beim ersten Umstellen), damit sie beim Beenden/Abwählen zurückkommt
                let vorher = urRate[aus]?.vorher ?? jetzt
                caSetzeRate(aus, rate)
                urRate[aus] = (vorher, rate)
            }
        } else {
            rateZuruecksetzen(aus)     // „Same rate“ wurde ausgeschaltet
        }
        eqParameter.schreibe(TonEQRechner.parameter(eq, rate: rate))   // Ausgleich hängt (leicht) von der Rate ab
        // nur träge Ausgänge (eigene Verzögerung über 25 ms, z. B. Studio-Display-Lautsprecher ~60 ms) bekommen mehr Puffer
        let intern = artAus == kAudioDeviceTransportTypeBuiltIn || geraeteLatenz(aus, eingabe: false) < 25
        // Externe Ausgänge (Studio Display, USB, HDMI, Thunderbolt) haken mit 64 Frames gern –
        // ihre eigene Verzögerung ist ohnehin 10–70 ms, die 2–4 ms mehr Puffer hört man nicht.
        // + selbst erhöhte Stufe nach wiederholter Überlast (die gewählte Stufe bleibt das Minimum)
        let stufe = min(2, (bluetooth ? 2 : (intern ? self.stufe : max(self.stufe, 1))) + ausStufeZusatz)
        let puffer: UInt32 = [64, 128, 256][max(0, min(2, stufe))]
        caPuffer(aus, bluetooth ? 512 : (intern ? puffer : max(puffer, 256)))
        // Sicherheit über dem größten Abruf; Bluetooth liefert in unregelmäßigen Schüben → mehr Reserve gegen Knacksen
        // Netz: Opus kommt in 10-ms-Blöcken mit Schwankung → 20 ms Reserve
        // Xbox-Tongerät: gleichmäßig alle 5 ms 240 Frames (eigener Echtzeit-Faden) → 8 ms Reserve (Bluetooth 15 ms);
        // nach Aussetzern wächst sie von selbst (+1,5 ms je Aussetzer, höchstens +20 ms)
        // USB-Ton: Blöcke à 2 ms im Bustakt, Rückmeldungen zittern um 1–2 ms → 6 ms (Bluetooth 15 ms); fehlende Pakete füllt
        // der USB-Ton selbst mit kurzem Ersatz auf, der Vorlauf läuft dabei nicht leer
        let reserve = Int(rate * (usb ? (bluetooth ? 0.015 : 0.006) : takt ? (bluetooth ? 0.015 : 0.008) : netz ? 0.02 : (bluetooth ? 0.015 : [0.003, 0.004, 0.008][max(0, min(2, stufe))])))

        let e = AVAudioEngine()
        if let au = e.outputNode.audioUnit {
            // reine Ausgabe: Eingangsseite der Ein-/Ausgabe-Einheit aus (Standard, hier ausdrücklich – kein Mikrofon)
            var nein: UInt32 = 0
            AudioUnitSetProperty(au, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &nein, UInt32(MemoryLayout<UInt32>.size))
            var d = aus
            AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &d, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        // Der Mischer ruft je nach Umrechnung unterschiedlich große Blöcke ab (oft >500 Frames) – der Vorlauf richtet sich
        // nach dem größten Abruf + Reserve (Stufe) + Zusatzreserve (wächst nach Aussetzern, sinkt nach 90 s Ruhe langsam).
        // Uhren-Drift Karte ↔ Ausgabe: feine Umrechnung (Hermite, höchstens ±0,5 %) statt einzelne Frames wegzuwerfen
        // oder zu doppeln (das knackt). Leerlauf: weich ausblenden, auffüllen, weich einblenden. Viel zu viel Vorlauf:
        // überblendet nach vorn springen. Alles echtzeitsicher: keine Sperre, kein Speicher, kein Text, kein Objective-C.
        let leser = AusgabeLeser(ring: r, rate: rate, reserve: reserve, netz: netz && !takt && !usb, eingangPuffer: Int(eingangPuffer), roh: true)
        // EQ + Lautstärke + Begrenzer hinter dem Gleichlauf (bei „Flat“/aus bitgenau wie früher, ohne Zusatzlatenz)
        let kette = TonKette(rate: rate, parameter: eqParameter, analyse: analyse, ring: r)
        r.reserveZusatz.store(0, ordering: .relaxed)
        let quelle = AVAudioSourceNode(format: format) { stille, _, anzahl, ausgabe in
            let abl = UnsafeMutableAudioBufferListPointer(ausgabe)
            guard anzahl > 0, abl.count >= 2, let l = abl[0].mData?.assumingMemoryBound(to: Float.self), let rr = abl[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let n = Int(anzahl), g = r.verstaerkung
            let still = leser.fuelle(l, rr, n)
            if still { kette.leeren(l, rr, n, verstaerkung: g) } else { kette.verarbeite(l, rr, n, verstaerkung: g) }
            stille.pointee = ObjCBool(still)
            return noErr
        }
        e.attach(quelle)
        e.connect(quelle, to: e.mainMixerNode, format: format)
        e.mainMixerNode.outputVolume = 1
        r.verstaerkung = lautstaerke
        engine = e
        e.prepare()
        var startOk = true
        // Lautstärke 0: Ausgabe gar nicht erst starten (manche USB-Kopfhörer rauschen, solange Ton läuft)
        if lautstaerke > 0 {
            do { try e.start() } catch { startOk = false; protokoll("Ton: Ausgabe startet nicht (\(error))") }
        }
        // Gerät weg, Rate geändert, Audio-Dienst neu → AVAudioEngine bleibt sonst stumm stehen
        let startFormat = e.outputNode.outputFormat(forBus: 0)
        // Meldung kommt auf einem Faden von AVAudioEngine → nur auf die Ton-Steuerung weiterreichen (nie auf den Hauptfaden)
        engineLauscher = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: nil) { [weak self] _ in
          tonSteuerQ.async { tonMessen("Ausgabe-Änderung") {
            guard let self, let e = self.engine else { return }
            let jetzt = e.outputNode.outputFormat(forBus: 0)
            let gleich = caLebt(aus) && jetzt.channelCount == startFormat.channelCount && jetzt.sampleRate == startFormat.sampleRate
                && (ausgabe != nil || caStandardAusgabe() == aus)
            if gleich {
                // nichts Wesentliches (passiert beim Studio Display ständig) → Engine nur weiterlaufen lassen
                if !e.isRunning && self.lautstaerke > 0 {
                    do { try e.start() } catch { self.ausgabeErholen("Ausgabe lief nach Änderungsmeldung nicht wieder an") }
                }
                self.kleineAenderungen += 1
                return
            }
            self.ausgabeErholen("Ausgabe hat sich geändert", sofort: true)
          } }
        }
        // Bluetooth-Kopfhörer hinken stark hinterher
        if bluetooth && grund == nil {
            let name = caString(aus, kAudioObjectPropertyName) ?? "Bluetooth"
            protokoll("Ton: \(name) ist Bluetooth – AirPods-Abstimmung (Puffer 512, Reserve 15 ms, \(Int(caRate(aus))) Hz)")
            DispatchQueue.main.async { self.meldung?("\(name): AirPods mode on. In full screen, macOS Game Mode lowers Bluetooth latency.") }
        }
        var oa = AudioObjectPropertyAddress(mSelector: kAudioDeviceProcessorOverload, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let blk: AudioObjectPropertyListenerBlock = { _, _ in r.ueberlastAus.add(1, ordering: .relaxed); r.ueberlastAusSumme.add(1, ordering: .relaxed) }
        AudioObjectAddPropertyListenerBlock(aus, &oa, tonLauscherQ, blk)
        ausUeberlast = (aus, blk)
        if grund == nil {
            protokoll("Ton: geschätzte Gesamtlatenz ca. \(String(format: "%.1f", (netz ? 0 : geraeteLatenz(eingabeID, eingabe: true)) + geraeteLatenz(aus, eingabe: false) + Double(Int(eingangPuffer) + reserve) / rate * 1000)) ms (Geräte + Vorlauf), Stufe \(stufe), Puffer \(puffer)" + (takt ? " · Xbox-Tongerät: Abruf \(eingangPuffer) Frames, Reserve \(String(format: "%.1f", Double(reserve) / rate * 1000)) ms" : "")
                      + (usb ? " · USB-Ton direkt (an Core Audio vorbei): Blöcke \(eingangPuffer) Frames, Reserve \(String(format: "%.1f", Double(reserve) / rate * 1000)) ms" : ""))
            protokoll("Ton: Engine-Ausgabe \(e.outputNode.outputFormat(forBus: 0)), Mischer \(e.mainMixerNode.outputFormat(forBus: 0))")
            protokoll("Ton: EQ \(eq.protokollText)")
            protokoll("Ton: \(Int(rate)) Hz → Ausgabe \(Int(caRate(aus))) Hz" + (caRate(aus) == rate ? " (ohne Umrechnung)" : " (umgerechnet)") + (lautstaerke <= 0 ? " · Lautstärke 0 – Ausgabe bleibt angehalten" : ""))
        } else {
            let name = caString(aus, kAudioObjectPropertyName) ?? "Ausgabe"
            protokoll("Ton: Ausgabe neu aufgebaut auf „\(name)“ (\(grund!)) – " + (lautstaerke <= 0 ? "Lautstärke 0, bleibt angehalten" : (startOk ? "läuft" : "Start ging wieder nicht")))
        }

        // Systemausgabe gewählt → bei Wechsel (z. B. Kopfhörer eingesteckt) mitgehen
        // Gewähltes Gerät fehlt gerade → auf der Systemausgabe spielen und auf seine Rückkehr warten
        let wunschFehlt = ausgabe != nil && ausgabe.flatMap({ caDevice(uid: $0) }) == nil
        if ausgabe == nil || wunschFehlt {
            var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let b: AudioObjectPropertyListenerBlock = tonHop("Systemausgabe") { [weak self] in
                guard let self, caStandardAusgabe() != self.laufendeAusgabe else { return }
                self.ausgabeErholen("Systemausgabe gewechselt", sofort: true)
            }
            standardLauscher = b
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, tonLauscherQ, b)
        }
        if wunschFehlt {
            protokoll("Ton: gewähltes Ausgabegerät fehlt – spiele auf der Systemausgabe, bis es wieder da ist")
            var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let b: AudioObjectPropertyListenerBlock = tonHop("Geräteliste (Ausgabe wartet)") { [weak self] in
                guard let self, let w = self.ausgabeUID, caDevice(uid: w) != nil else { return }
                self.ausgabeErholen("gewähltes Ausgabegerät ist wieder da", sofort: true)
            }
            geraeteLauscher = b
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, tonLauscherQ, b)
        }
        // z. B. kAUStartIO-Fehler 35 (Gerät noch nicht bereit, etwa nach dem Aufwachen) → mit wachsendem Abstand erneut
        if !startOk { ausgabeErholen("Ausgabe startete nicht") }
    }

    /// nur die Ausgabe abbauen (Engine + ihre Lauscher); die Karte läuft weiter
    private func ausgabeAbbauen() {
        if let b = standardLauscher {
            var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, tonLauscherQ, b)
            standardLauscher = nil
        }
        if let b = geraeteLauscher {
            var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, tonLauscherQ, b)
            geraeteLauscher = nil
        }
        if let (dev, blk) = ausUeberlast {
            var oa = AudioObjectPropertyAddress(mSelector: kAudioDeviceProcessorOverload, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(dev, &oa, tonLauscherQ, blk)
            ausUeberlast = nil
        }
        if let l = engineLauscher { NotificationCenter.default.removeObserver(l); engineLauscher = nil }
        engine?.stop(); engine = nil
    }

    /// Ausgabe-Erholung: nur die Ausgabe neu aufbauen (Engine neu auf dem Ausgabegerät), mit wachsendem Abstand
    /// 0,5 · 1 · 2 · 4 · 8 · 15 · 30 s. `sofort` = gewollter Wechsel (anderes Gerät), zählt nicht als Fehlversuch.
    private func ausgabeErholen(_ grund: String, sofort: Bool = false) {
        guard !ausErholungGeplant, eingabeUID != nil else { return }
        ausErholungGeplant = true
        let warten = sofort ? 0.3 : [0.5, 1, 2, 4, 8, 15, 30][min(ausVersuche, 6)]
        if !sofort { ausVersuche += 1 }
        let gen = generation
        if sofort { protokoll("Ton-Protokoll: Ausgabe wird neu aufgebaut – \(grund) (Ton setzt kurz aus, Karte bleibt offen)") }
        protokoll(sofort ? "Ton: \(grund) – baue nur die Ausgabe neu auf (Karte bleibt offen)"
                         : "Ton: \(grund) – Ausgabe-Erholung, Versuch \(ausVersuche) in \(String(format: "%.1f", warten)) s (Karte bleibt offen)")
        tonSteuerQ.asyncAfter(deadline: .now() + warten) { [weak self] in tonMessen("geplanter Schritt") {
            guard let self, gen == self.generation else { return }
            self.ausErholungGeplant = false
            guard self.eingabeUID != nil, self.procID != nil || self.laufendNetz else { return }
            self.ausgabeAbbauen()
            // alten Ton verwerfen, frisch auffüllen
            self.ring.gelesen.store(self.ring.geschrieben.load(ordering: .acquiring), ordering: .relaxed)
            self.ring.neuAuffuellen.store(1, ordering: .relaxed)
            self.ausNullZyklen = 0
            self.ausgabeBauen(grund: grund)
        } }
    }

    /// Neustart des Tonwegs, zusammengefasst und nicht schneller als 1 s nach dem letzten Start
    /// (beim Start selbst feuern die Lauscher gern – das darf weder eine Schleife noch einen verschluckten Wechsel geben).
    /// Öffnet die Karte neu – deshalb nur, wenn sich am Eingang wirklich etwas geändert hat (die Ausgabe hat ausgabeErholen).
    private var neustartGeplant = false
    private func neustartBald(_ grund: String) {
        guard !neustartGeplant, eingabeUID != nil else { return }
        neustartGeplant = true
        // Schleifenbremse: mehr als 3 Neustarts in 20 s → 10 s Ruhe, damit der Ton nicht dauernd abreißt
        let t = CACurrentMediaTime()
        neustartZeiten = neustartZeiten.filter { t - $0 < 20 } + [t]
        var warten = max(0.1, 1.0 - (t - gestartetUm))
        if neustartZeiten.count > 3 { warten = 10; protokoll("Ton: zu viele Neustarts – warte 10 s") }
        let gen = generation
        tonSteuerQ.asyncAfter(deadline: .now() + warten) { [weak self] in tonMessen("geplanter Schritt") {
            guard let self else { return }
            self.neustartGeplant = false
            // inzwischen schon neu gestartet/gestoppt (z. B. neue Karte gewählt) → nicht noch einmal öffnen
            guard gen == self.generation else { protokoll("Ton: geplanter Neustart (\(grund)) entfällt – Tonweg wurde inzwischen neu gestartet"); return }
            protokoll("Ton: \(grund) – starte Tonweg neu")
            self.starte(eingabe: self.eingabeUID, ausgabe: self.ausgabeUID)
        } }
    }

    func stoppe() {
        generation += 1
        ausErholungGeplant = false
        netzSperre.lock(); netzRing = nil; netzSperre.unlock()
        mitschnittSperre.lock(); mitschnittAn = false; mitschnittSperre.unlock()
        waechter?.invalidate(); waechter = nil
        if let b = eingangLauscher {
            var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, tonLauscherQ, b)
            eingangLauscher = nil
        }
        if let pid = procID {
            AudioDeviceStop(eingabeID, pid)
            AudioDeviceDestroyIOProcID(eingabeID, pid)
            procID = nil
        }
        if let (dev, blk) = eingangAliveLauscher {
            var la = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(dev, &la, tonLauscherQ, blk)
            eingangAliveLauscher = nil
        }
        if let (dev, blk) = rateLauscher {
            var ra = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(dev, &ra, tonLauscherQ, blk)
            rateLauscher = nil
        }
        for (dev, blk) in ueberlastLauscher {
            var oa = AudioObjectPropertyAddress(mSelector: kAudioDeviceProcessorOverload, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(dev, &oa, tonLauscherQ, blk)
        }
        ueberlastLauscher.removeAll()
        ausgabeAbbauen()
        laufendNetz = false; laufendTakt = false; laufendUsb = false
        statusTimer?.invalidate(); statusTimer = nil
    }

    /// von Bypass umgestellte Rate eines Ausgabegeräts zurücksetzen – nur, wenn es noch auf unserer Rate steht
    /// (sonst hat der Nutzer sie inzwischen selbst geändert)
    private func rateZuruecksetzen(_ dev: AudioDeviceID) {
        guard let e = urRate.removeValue(forKey: dev) else { return }
        let jetzt = caRate(dev)
        guard jetzt > 0, abs(jetzt - e.gesetzt) < 1, abs(e.vorher - e.gesetzt) >= 1, e.vorher > 0 else { return }
        protokoll("Ton: Ausgabe zurück auf \(Int(e.vorher)) Hz (Bypass hatte sie für „Same rate“ auf \(Int(e.gesetzt)) Hz gestellt)")
        caSetzeRate(dev, e.vorher)
    }
    /// alle (beim Beenden, beim Anhalten des Tonwegs)
    func ratenZuruecksetzen(alle: Bool) {
        if alle { ausgabeAbbauen() }
        for dev in Array(urRate.keys) { rateZuruecksetzen(dev) }
        if alle { laufendeAusgabe = 0 }
    }
}

/// Lautstärke vor dem Stummschalten – gespeichert, damit M nach einem Neustart den alten Wert zurückbringt und Bypass nie
/// unbemerkt stumm startet
enum TonStart {
    static var vorStumm: Float {
        get { let v = ud.object(forKey: "vorStumm") as? Float ?? 1; return v > 0 && v.isFinite ? min(4, v) : 1 }
        set { if newValue > 0 && newValue.isFinite { ud.set(min(4, newValue), forKey: "vorStumm") } }
    }
}

/// Latenz eines Geräts in ms: Gerät + Sicherheitsabstand + Puffer + Strom
func geraeteLatenz(_ id: AudioDeviceID, eingabe: Bool) -> Double {
    let scope = eingabe ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
    func u32(_ sel: AudioObjectPropertySelector, _ sc: AudioObjectPropertyScope) -> UInt32 {
        var a = AudioObjectPropertyAddress(mSelector: sel, mScope: sc, mElement: kAudioObjectPropertyElementMain)
        var v: UInt32 = 0; var s = UInt32(4)
        AudioObjectGetPropertyData(id, &a, 0, nil, &s, &v); return v
    }
    var frames = Double(u32(kAudioDevicePropertyLatency, scope) + u32(kAudioDevicePropertySafetyOffset, scope) + u32(kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal))
    // Stromlatenz
    var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var sz: UInt32 = 0
    AudioObjectGetPropertyDataSize(id, &a, 0, nil, &sz)
    var stroeme = [AudioStreamID](repeating: 0, count: Int(sz) / 4)
    AudioObjectGetPropertyData(id, &a, 0, nil, &sz, &stroeme)
    if let st = stroeme.first {
        var la = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyLatency, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var v: UInt32 = 0; var s4 = UInt32(4)
        AudioObjectGetPropertyData(st, &la, 0, nil, &s4, &v); frames += Double(v)
    }
    let r = caRate(id)
    return r > 0 ? frames / r * 1000 : 0
}

/// Abtastrate eines Geräts setzen, wenn es sie kann
func caSetzeRate(_ id: AudioDeviceID, _ rate: Double) {
    var rr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyAvailableNominalSampleRates, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var sz: UInt32 = 0
    AudioObjectGetPropertyDataSize(id, &rr, 0, nil, &sz)
    var bereiche = [AudioValueRange](repeating: AudioValueRange(), count: Int(sz) / MemoryLayout<AudioValueRange>.size)
    AudioObjectGetPropertyData(id, &rr, 0, nil, &sz, &bereiche)
    guard bereiche.contains(where: { $0.mMinimum <= rate && rate <= $0.mMaximum }) else { protokoll("Ton: Ausgabe kann \(Int(rate)) Hz nicht"); return }
    var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var r = rate
    let st = AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<Double>.size), &r)
    // kurz warten, bis das Gerät umgestellt hat
    for _ in 0..<20 where caRate(id) != rate { usleep(25_000) }
    protokoll("Ton: Ausgabe auf \(Int(rate)) Hz gestellt (\(st == noErr ? "ok" : "Fehler \(st)"))")
}

/// Sanfter Begrenzer: bis 0,8 unverändert, darüber weich gegen 1 – kein hartes Übersteuern
@inline(__always) func sanft(_ x: Float) -> Float {
    let a = abs(x)
    guard a > 0.8 else { return x }
    let y = 0.8 + 0.2 * tanh((a - 0.8) / 0.2)
    return x < 0 ? -y : y
}

// MARK: - Selbsttest `Bypass --ton-eq-test [Ordner]` – ohne Gerät, ohne Oberfläche, schreibt nichts ins Protokoll.
// Optional: Ordner → dort landen sweep_ein.wav / sweep_<Voreinstellung>.wav zum Anhören.

/// true = alles bestanden
func tonEQSelbsttest() -> Bool {
    setvbuf(stdout, nil, _IOLBF, 0)
    var ok = true
    func pruefe(_ b: Bool, _ t: String) { print((b ? "OK    " : "FEHLER ") + t); if !b { ok = false } }
    let args = CommandLine.arguments
    var wavOrdner: URL?
    if let i = args.firstIndex(of: "--ton-eq-test"), i + 1 < args.count, !args[i + 1].hasPrefix("--") { wavOrdner = URL(fileURLWithPath: args[i + 1], isDirectory: true) }
    var zufall: UInt64 = 0x9E3779B97F4A7C15
    func rauschen() -> Float { zufall = zufall &* 6364136223846793005 &+ 1442695040888963407; return Float(Int64(bitPattern: zufall >> 11) - (1 << 52)) / Float(1 << 52) }
    func db(_ x: Double) -> Double { 20 * log10(max(1e-12, x)) }
    let tick = 1e9 / machNsJeTick

    /// Signal blockweise (512) durch eine Kette
    func lauf(_ k: TonKette, _ l: inout [Float], _ r: inout [Float], g: Float = 1, block: Int = 512) {
        let n = l.count
        l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
            var i = 0
            while i < n { let m = min(block, n - i); k.verarbeite(lp.baseAddress! + i, rp.baseAddress! + i, m, verstaerkung: g); i += m }
        } }
    }
    func einschwingen(_ k: TonKette, _ rate: Double) { var a = [Float](repeating: 0, count: Int(rate)), b = a; lauf(k, &a, &b) }

    // 1) Flat bitgenau: Ring + AusgabeLeser alt (mit Lautstärke) gegen roh + Kette (aus, Flat, und „an → wieder Flat“)
    do {
        let rate = 48000.0
        var maxAbw: Float = 0, blöcke = 0
        for (fall, g) in [("aus", Float(1)), ("aus, Lautstärke 250 %", 2.5), ("Flat an", 0.7), ("nach Voice → Flat", 1.3)] {
            let r1 = Ring(frames: 48000), r2 = Ring(frames: 48000)
            r1.verstaerkung = g; r2.verstaerkung = g
            let alt = AusgabeLeser(ring: r1, rate: rate, reserve: 192, netz: false, eingangPuffer: 128)
            let neu = AusgabeLeser(ring: r2, rate: rate, reserve: 192, netz: false, eingangPuffer: 128, roh: true)
            let par = TonEQParameter()
            let k = TonKette(rate: rate, parameter: par, ring: r2)
            if fall == "Flat an" { par.schreibe(TonEQRechner.parameter(TonEQEinstellung.voreinstellung("Flat")!, rate: rate)) }
            if fall == "nach Voice → Flat" {
                par.schreibe(TonEQRechner.parameter(.stimme, rate: rate))
                var a = [Float](repeating: 0.1, count: 24000), b = a; lauf(k, &a, &b)
                par.schreibe(TonEQRechner.parameter(.flat, rate: rate)); einschwingen(k, rate)
            }
            var ein = [Float](repeating: 0, count: 256), t = 0
            var jetzt = 1_000_000_000
            let a1 = UnsafeMutablePointer<Float>.allocate(capacity: 512), b1 = UnsafeMutablePointer<Float>.allocate(capacity: 512)
            let a2 = UnsafeMutablePointer<Float>.allocate(capacity: 512), b2 = UnsafeMutablePointer<Float>.allocate(capacity: 512)
            for blk in 0..<1500 {
                // Eingang: 128er-Blöcke, Sinus + Rauschen laut (Begrenzer greift bei 250 %), dazwischen eine Pause
                for _ in 0..<4 where !(blk > 600 && blk < 640) {
                    for i in 0..<128 { let s = Float(sin(2 * Double.pi * 997 * Double(t) / rate)) * 0.6 + rauschen() * 0.2; ein[i * 2] = s; ein[i * 2 + 1] = -s * 0.8; t += 1 }
                    jetzt += Int(128 / rate * tick)
                    ein.withUnsafeBufferPointer { ringSchreibeStereo(r1, $0.baseAddress!, 128, zeit: jetzt); ringSchreibeStereo(r2, $0.baseAddress!, 128, zeit: jetzt) }
                }
                if blk > 600 && blk < 640 { jetzt += Int(512 / rate * tick) }
                let s1 = alt.fuelle(a1, b1, 512, jetzt: jetzt)
                let s2 = neu.fuelle(a2, b2, 512, jetzt: jetzt)
                if s2 { k.leeren(a2, b2, 512, verstaerkung: g) } else { k.verarbeite(a2, b2, 512, verstaerkung: g) }
                if s1 != s2 { maxAbw = .infinity }
                for i in 0..<512 { maxAbw = max(maxAbw, abs(a1[i] - a2[i]), abs(b1[i] - b2[i])); if a1[i].bitPattern != a2[i].bitPattern && !(a1[i] == 0 && a2[i] == 0) { maxAbw = max(maxAbw, 1e-30) } }
                blöcke += 1
            }
            pruefe(maxAbw == 0, "Flat bitgenau (\(fall)): \(blöcke) Blöcke à 512 Frames, größte Abweichung \(maxAbw)")
            maxAbw = 0; blöcke = 0
            a1.deallocate(); b1.deallocate(); a2.deallocate(); b2.deallocate()
        }
    }

    // 2) Frequenzgang: gestufter Sinus 20 Hz – 20 kHz (1/12 Oktave), gegen die Rechnung (±0,1 dB) und je Voreinstellung
    //    an den Bandmitten gegen die Regler (±1 dB) – bei 44,1 und 48 kHz
    var wavDaten: [(String, [Float])] = []
    for rate in [44100.0, 48000.0] {
        var schlimmsteRechnung = 0.0, schlimmsteVoreinst = 0.0, schlimmsterName = "", zickzack = 0.0
        let fs: [Double] = (0...120).map { 20 * pow(2, Double($0) / 12) }.filter { $0 <= 20000 && $0 < rate * 0.48 }
        let proben = TonEQEinstellung.voreinstellungen + [TonEQEinstellung(an: true, voreinstellung: "Custom", baender: [12, -12, 12, -12, 12, -12, 12, -12, 12, -12]),
                                                          TonEQEinstellung(an: true, voreinstellung: "Custom", baender: Array(repeating: 12, count: 10))]
        for var e in proben {
            e.nacht = false; e.leicht = false          // nur der EQ (der Kompressor ist Test 7)
            let par = TonEQParameter(); par.schreibe(TonEQRechner.parameter(e, rate: rate))
            let k = TonKette(rate: rate, parameter: par)
            einschwingen(k, rate)
            let g = TonEQRechner.filterGewinne(e.baender, rate: rate), pre = TonEQRechner.vorverstaerkung(e.baender, rate: rate)
            var gemessen: [Double: Double] = [:]
            for f in fs + TonEQEinstellung.frequenzen.filter({ $0 < rate * 0.48 }) {
                let perioden = max(1, Int(0.4 * f)), n = Int((Double(perioden) * rate / f).rounded())
                let vor = Int(0.1 * rate)
                var l = (0..<(vor + n)).map { Float(0.05 * sin(2 * Double.pi * f * Double($0) / rate)) }, r = l
                let roh = l
                lauf(k, &l, &r)
                var pe = 0.0, pa = 0.0
                for i in vor..<(vor + n) { pe += Double(roh[i] * roh[i]); pa += Double(l[i] * l[i]) }
                let m = 10 * log10(pa / pe)
                gemessen[f] = m
                let soll = TonEQRechner.gangDB(filter: g, f: f, rate: rate) + pre
                schlimmsteRechnung = max(schlimmsteRechnung, abs(m - soll))
            }
            if e.an {
                let istZickzack = e.baender[0] == 12 && e.baender[1] == -12
                for (i, f) in TonEQEinstellung.frequenzen.enumerated() where f < rate * 0.45 {
                    let a = abs((gemessen[f] ?? 0) - pre - Double(e.baender[i]))
                    if istZickzack { zickzack = max(zickzack, a); continue }
                    if a > schlimmsteVoreinst { schlimmsteVoreinst = a; schlimmsterName = "\(e.voreinstellung) \(TonEQEinstellung.bandNamen[i])" }
                }
            }
            if rate == 48000 && wavOrdner != nil && e.voreinstellung != "Custom" {
                // logarithmischer Sweep 20 Hz – 20 kHz, 10 s, zum Anhören
                let n = Int(10 * rate); var ph = 0.0
                var l = (0..<n).map { i -> Float in let f = 20 * pow(1000, Double(i) / Double(n)); ph += 2 * Double.pi * f / rate; return Float(0.25 * sin(ph)) }, r = l
                if wavDaten.isEmpty { wavDaten.append(("sweep_ein", l)) }
                if e.an { lauf(k, &l, &r); wavDaten.append(("sweep_" + e.voreinstellung.replacingOccurrences(of: " / ", with: "_").replacingOccurrences(of: " ", with: "_"), l)) }
            }
        }
        pruefe(schlimmsteRechnung <= 0.1, "Frequenzgang \(Int(rate)) Hz: gemessen gegen gerechnet, \(fs.count) Frequenzen × \(proben.count) Einstellungen – größte Abweichung \(String(format: "%.4f", schlimmsteRechnung)) dB (≤ 0,1)")
        pruefe(schlimmsteVoreinst <= 1, "Voreinstellungen \(Int(rate)) Hz an den Bandmitten gegen die Regler (Wechselwirkung ausgeglichen): größte Abweichung \(String(format: "%.2f", schlimmsteVoreinst)) dB bei \(schlimmsterName) (≤ 1)")
        print("       Extremfall Zickzack ±12 dB von Band zu Band (mit Oktavfiltern nicht genau baubar, Filter auf ±18 dB begrenzt): größte Abweichung \(String(format: "%.1f", zickzack)) dB")
    }
    for (name, pre) in [("Bass boost", TonEQEinstellung.bass), ("Footsteps", .schritte), ("alle +12", TonEQEinstellung(an: true, voreinstellung: "Custom", baender: Array(repeating: 12, count: 10)))] {
        print("       Preamp \(name): \(String(format: "%.1f", pre.vorverstaerkungDB)) dB")
    }
    if let o = wavOrdner {
        for (n, d) in wavDaten { tonEQWavSchreiben(o.appendingPathComponent(n + ".wav"), d, rate: 48000) }
        print("       Sweeps zum Anhören: \(o.path)/sweep_*.wav")
    }

    // 3) Latenz 0: Impuls bei Flat an Probe 0; Kreuzkorrelation Rauschen ein/aus bei aktiver Voreinstellung → Versatz 0
    do {
        let rate = 48000.0
        let par = TonEQParameter(); let k = TonKette(rate: rate, parameter: par)
        var l = [Float](repeating: 0, count: 4096); l[0] = 0.5; var r = l
        lauf(k, &l, &r)
        let spitze = l.indices.max { abs(l[$0]) < abs(l[$1]) } ?? -1
        pruefe(spitze == 0 && l[0] == 0.5, "Latenz Flat: Impuls kommt bei Probe \(spitze) (soll 0), Wert unverändert")
        for e in [TonEQEinstellung.stimme, .schritte, .kopfhoerer, .bass] {
            var x = e; x.leicht = false
            par.schreibe(TonEQRechner.parameter(x, rate: rate)); einschwingen(k, rate)
            let n = 48000
            let ein = (0..<n).map { _ in rauschen() * 0.1 }
            var a = ein, b = ein
            lauf(k, &a, &b)
            var best = -999, bestW = -Double.infinity
            for lag in -64...64 {
                var s = 0.0
                for i in 1000..<(n - 1000) { s += Double(ein[i]) * Double(a[i + lag]) }
                if s > bestW { bestW = s; best = lag }
            }
            pruefe(best == 0, "Latenz \(e.voreinstellung): Kreuzkorrelation ein/aus größter Wert bei Versatz \(best) Proben (soll 0)")
        }
        // ganzer Ring + Leser: mit EQ an und aus gleicher Vorlauf und gleiche Aussetzer (die Kette ändert am Takt nichts)
        var erg: [(Int, Int)] = []
        for an in [false, true] {
            let rg = Ring(frames: 48000)
            let le = AusgabeLeser(ring: rg, rate: rate, reserve: 384, netz: false, eingangPuffer: 240, roh: true)
            let p2 = TonEQParameter(); if an { p2.schreibe(TonEQRechner.parameter(.nachtmodus, rate: rate)) }
            let k2 = TonKette(rate: rate, parameter: p2, ring: rg)
            var jetzt = 1_000_000_000, summe = 0, n = 0, t = 0
            var ein = [Float](repeating: 0, count: 480)
            let a1 = UnsafeMutablePointer<Float>.allocate(capacity: 512), b1 = UnsafeMutablePointer<Float>.allocate(capacity: 512)
            var schuld = 0.0
            for _ in 0..<20000 {      // Xbox-ähnlich: 240 Frames alle 5 ms rein, Ausgabe holt 256 je 5,33 ms
                schuld += 256.0 / 240.0
                while schuld >= 1 {
                    schuld -= 1
                    for i in 0..<240 { let s = Float(sin(Double(t) * 0.05)) * 0.3; ein[i * 2] = s; ein[i * 2 + 1] = s; t += 1 }
                    ein.withUnsafeBufferPointer { ringSchreibeStereo(rg, $0.baseAddress!, 240, zeit: jetzt) }
                }
                jetzt += Int(256 / rate * tick)
                let st = le.fuelle(a1, b1, 256, jetzt: jetzt)
                if st { k2.leeren(a1, b1, 256, verstaerkung: 1) } else { k2.verarbeite(a1, b1, 256, verstaerkung: 1) }
                summe += rg.fuellung.load(ordering: .relaxed); n += 1
            }
            erg.append((summe / n, rg.unterlaeufe.load(ordering: .relaxed)))
            a1.deallocate(); b1.deallocate()
        }
        pruefe(erg[0] == erg[1], "Latenz im ganzen Weg (Ring → Leser → Kette, Xbox-Takt): mittlerer Vorlauf aus/an \(erg[0].0)/\(erg[1].0) Frames, Aussetzer \(erg[0].1)/\(erg[1].1)")
    }

    // 4) Belastung: alle Bänder +12, Nachtmodus, Vollaussteuerung (weißes + rosa Rauschen), 60 s; Blockzeiten; Denormals
    do {
        let rate = 48000.0
        let par = TonEQParameter()
        par.schreibe(TonEQRechner.parameter(TonEQEinstellung(an: true, voreinstellung: "Custom", baender: Array(repeating: 12, count: 10), nacht: true), rate: rate))
        let k = TonKette(rate: rate, parameter: par)
        let a = UnsafeMutablePointer<Float>.allocate(capacity: 512), b = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        var zeiten: [Double] = [], schlecht = false, maxOut: Float = 0
        var p0 = 0.0, p1 = 0.0, p2 = 0.0
        for blk in 0..<(60 * 48000 / 512) {
            for i in 0..<512 {
                let w = rauschen()
                if blk % 2 == 0 { a[i] = w; b[i] = rauschen() } else {
                    // rosa (Paul Kellet, vereinfacht)
                    p0 = 0.99765 * p0 + Double(w) * 0.0990460; p1 = 0.96300 * p1 + Double(w) * 0.2965164; p2 = 0.57000 * p2 + Double(w) * 1.0526913
                    let pk = Float((p0 + p1 + p2 + Double(w) * 0.1848) * 0.25); a[i] = max(-1, min(1, pk)); b[i] = -a[i]
                }
            }
            let t0 = mach_absolute_time()
            k.verarbeite(a, b, 512, verstaerkung: 1)
            zeiten.append(Double(mach_absolute_time() - t0) * machNsJeTick / 1000)
            for i in 0..<512 { if !a[i].isFinite || !b[i].isFinite { schlecht = true }; maxOut = max(maxOut, abs(a[i]), abs(b[i])) }
        }
        var laut = zeiten.sorted()
        let p999 = laut[Int(Double(laut.count) * 0.999)], mittel = laut.reduce(0, +) / Double(laut.count), maxZ = laut.last ?? 0
        pruefe(!schlecht && maxOut <= 1, "Belastung (alle +12 dB, Nachtmodus, 0 dBFS Rauschen, 60 s): kein NaN/Inf, größter Ausgabewert \(String(format: "%.4f", maxOut)) (≤ 1)")
        pruefe(p999 < 50, "CPU: 512 Frames in Ø \(String(format: "%.1f", mittel)) µs, 99,9 % unter \(String(format: "%.1f", p999)) µs, schlechtester \(String(format: "%.1f", maxZ)) µs (Frist 10 667 µs; Grenze 50 µs) – \(String(format: "%.3f", mittel / 10667 * 100)) % eines Kerns")
        // Stille nach lautem Ton: keine Denormal-Einbrüche
        var still: [Double] = []
        for _ in 0..<(5 * 48000 / 512) {
            for i in 0..<512 { a[i] = 0; b[i] = 0 }
            let t0 = mach_absolute_time()
            k.verarbeite(a, b, 512, verstaerkung: 1)
            still.append(Double(mach_absolute_time() - t0) * machNsJeTick / 1000)
        }
        still.sort(); laut.removeAll()
        let ms = still[still.count / 2]
        pruefe(ms <= max(mittel * 1.5, mittel + 2), "Denormals: Stille nach lautem Ton Median \(String(format: "%.1f", ms)) µs je Block (laut Ø \(String(format: "%.1f", mittel)) µs) – kein Einbruch")
        // Flat kostet fast nichts
        let pf = TonEQParameter(); let kf = TonKette(rate: rate, parameter: pf)
        var fz: [Double] = []
        for _ in 0..<2000 { for i in 0..<512 { a[i] = rauschen(); b[i] = a[i] }; let t0 = mach_absolute_time(); kf.verarbeite(a, b, 512, verstaerkung: 1); fz.append(Double(mach_absolute_time() - t0) * machNsJeTick / 1000) }
        fz.sort()
        print("       CPU Flat (durchgereicht): Median \(String(format: "%.2f", fz[fz.count / 2])) µs je 512 Frames")
        a.deallocate(); b.deallocate()
    }

    // 5) Knacken beim Ziehen: 1-kHz-Sinus, Band 1k alle 100 ms zwischen −12 und +12 – Energie über 12 kHz
    do {
        let rate = 48000.0
        func hfPegel(glatt: Bool) -> Double {
            let par = TonEQParameter()
            let k = TonKette(rate: rate, parameter: par, glaettung: glatt)
            let n = Int(rate * 2)
            var l = [Float](repeating: 0, count: n), r = l
            for i in 0..<n { l[i] = Float(0.05 * sin(2 * Double.pi * 1000 * Double(i) / rate)); r[i] = l[i] }
            var e = TonEQEinstellung(an: true, voreinstellung: "Custom", baender: Array(repeating: 0, count: 10))
            l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                var i = 0, stufe = 0
                while i < n {
                    if i % 4800 == 0 { e.setzeBand(5, stufe % 2 == 0 ? 12 : -12); par.schreibe(TonEQRechner.parameter(e, rate: rate)); stufe += 1 }
                    k.verarbeite(lp.baseAddress! + i, rp.baseAddress! + i, 480, verstaerkung: 1); i += 480
                }
            } }
            // Hochpass 12 kHz, 8. Ordnung (4 Biquads, Butterworth)
            var y = l.map(Double.init)
            for qq in [0.5098, 0.6013, 0.8999, 2.5629] {
                let w0 = 2 * Double.pi * 12000 / rate, al = sin(w0) / (2 * qq), c = cos(w0), a0 = 1 + al
                let b0 = (1 + c) / 2 / a0, b1 = -(1 + c) / a0, b2 = (1 + c) / 2 / a0, a1 = -2 * c / a0, a2 = (1 - al) / a0
                var z1 = 0.0, z2 = 0.0
                for i in 0..<y.count { let x = y[i], o = b0 * x + z1; z1 = b1 * x - a1 * o + z2; z2 = b2 * x - a2 * o; y[i] = o }
            }
            var p = 0.0; let ab = Int(rate * 0.05)
            for i in ab..<y.count { p += y[i] * y[i] }
            return 10 * log10(max(1e-30, p / Double(y.count - ab) * 2))     // dBFS (Sinus-Bezug)
        }
        let mit = hfPegel(glatt: true), ohne = hfPegel(glatt: false)
        pruefe(mit < -80, "Knacken: Band 1k alle 100 ms −12 ↔ +12 dB – Energie über 12 kHz \(String(format: "%.1f", mit)) dBFS mit Glättung (≤ −80), ohne Glättung \(String(format: "%.1f", ohne)) dBFS")
    }

    // 6) Seqlock: Schreiber setzt 3 s lang mit 1 kHz alle Bänder auf denselben Zufallswert, Leser sieht nie gemischte Werte
    do {
        let par = TonEQParameter()
        let stop = Atomic<Bool>(false)
        let t = Thread {
            var z: UInt64 = 12345
            while !stop.load(ordering: .relaxed) {
                z = z &* 6364136223846793005 &+ 1; let v = Float(z >> 40) / Float(1 << 24) * 24 - 12
                par.schreibe([Float](repeating: v, count: TonEQRechner.feld))
                usleep(1000)
            }
        }
        t.start()
        let ziel = UnsafeMutablePointer<Float>.allocate(capacity: TonEQRechner.feld); ziel.initialize(repeating: 0, count: TonEQRechner.feld)
        var version = -1, gemischt = 0, wechsel = 0, laeufe = 0, maxNs = 0.0
        let ende = CACurrentMediaTime() + 3
        while CACurrentMediaTime() < ende {
            let t0 = mach_absolute_time()
            let v = par.lies(ziel, bekannt: version)
            maxNs = max(maxNs, Double(mach_absolute_time() - t0) * machNsJeTick)
            if v != version { wechsel += 1; version = v }
            for i in 1..<TonEQRechner.feld where ziel[i] != ziel[0] { gemischt += 1; break }
            laeufe += 1
        }
        stop.store(true, ordering: .relaxed)
        usleep(5000)
        ziel.deallocate()
        pruefe(gemischt == 0 && wechsel > 1000, "Seqlock: \(laeufe) Lesungen, \(wechsel) neue Stände übernommen, gemischte Stände \(gemischt) (soll 0), längste Lesung \(Int(maxNs)) ns (wartet nie)")
    }

    // 7) Nachtmodus: Tonstöße −40 → −6 dBFS; Attack ~5 ms, Release ~150 ms (±30 %), Dynamik passend zu 4:1, Begrenzer −1 dBFS
    do {
        let rate = 48000.0
        let par = TonEQParameter()
        par.schreibe(TonEQRechner.parameter(TonEQEinstellung(an: true, voreinstellung: "Custom", baender: Array(repeating: 0, count: 10), nacht: true), rate: rate))
        let k = TonKette(rate: rate, parameter: par)
        einschwingen(k, rate)
        let n = Int(rate * 3), sprung1 = Int(rate * 1), sprung2 = Int(rate * 2)
        let leise = pow(10, -40.0 / 20), laut = pow(10, -6.0 / 20)
        // Hüllkurve: 1-ms-Effektivwert, als Gewinn (Ausgabe/Eingabe in dB)
        var l = (0..<n).map { i -> Float in let a = (i >= sprung1 && i < sprung2) ? laut : leise; return Float(a * sin(2 * Double.pi * 1000 * Double(i) / rate)) }
        let roh = l; var r = l
        lauf(k, &l, &r)
        let fen = Int(rate * 0.001)
        func gewinn(_ ab: Int) -> Double {
            var pe = 0.0, pa = 0.0
            for i in ab..<(ab + fen) { pe += Double(roh[i] * roh[i]); pa += Double(l[i] * l[i]) }
            return 10 * log10(pa / pe)
        }
        let gLeise = gewinn(sprung1 - 10 * fen), gLaut = gewinn(sprung2 - 10 * fen)
        // Attack: Zeit bis 63 % des Gewinn-Wechsels
        func zeitBis(_ von: Int, _ start: Double, _ ziel: Double) -> Double {
            var i = von
            while i + fen < n { if abs(gewinn(i) - start) >= 0.632 * abs(ziel - start) { return Double(i - von) / rate * 1000 }; i += fen / 4 }
            return .infinity
        }
        let att = zeitBis(sprung1, gLeise, gLaut)
        let rel = zeitBis(sprung2, gLaut, gewinn(n - 2 * fen))
        let ausLeise = db(leise) + gLeise, ausLaut = db(laut) + gLaut
        pruefe(att >= 3.5 && att <= 6.5, "Nachtmodus Attack: \(String(format: "%.1f", att)) ms (Soll 5 ms ±30 %)")
        pruefe(rel >= 105 && rel <= 195, "Nachtmodus Release: \(String(format: "%.0f", rel)) ms (Soll 150 ms ±30 %)")
        let spanne = ausLaut - ausLeise
        pruefe(abs(spanne - 16) <= 2, "Nachtmodus Dynamik: −40 → \(String(format: "%.1f", ausLeise)) dBFS, −6 → \(String(format: "%.1f", ausLaut)) dBFS: Spanne \(String(format: "%.1f", spanne)) statt 34 dB (4:1 ab −30, +8 → Soll 16 ±2)")
        // Begrenzer: Vollaussteuerung + 12 dB Bass, Ausgabe nie über −1 dBFS
        let p2 = TonEQParameter()
        p2.schreibe(TonEQRechner.parameter(TonEQEinstellung(an: true, voreinstellung: "Custom", baender: [12, 12, 6, 0, 0, 0, 0, 0, 0, 0], nacht: true), rate: rate))
        let k2 = TonKette(rate: rate, parameter: p2)
        einschwingen(k2, rate)
        var x = (0..<(5 * 48000)).map { i -> Float in Float(sin(2 * Double.pi * 50 * Double(i) / rate)) * 0.9 + rauschen() * 0.1 }, y = x
        lauf(k2, &x, &y)
        let mx = x.map { abs($0) }.max() ?? 0
        pruefe(Double(mx) <= pow(10, -1.0 / 20) + 1e-6, "Nachtmodus Begrenzer: 0 dBFS + Bass +12 dB → größter Wert \(String(format: "%.2f", db(Double(mx)))) dBFS (≤ −1)")
    }

    // 8) Stille und Wiederanlauf: Leser meldet „still“ → leeren(); beim Wiedereinsetzen kein Sprung (weich wie die 2-ms-Einblendung)
    do {
        let rate = 48000.0
        let rg = Ring(frames: 48000)
        let le = AusgabeLeser(ring: rg, rate: rate, reserve: 192, netz: false, eingangPuffer: 128, roh: true)
        let par = TonEQParameter(); par.schreibe(TonEQRechner.parameter(.bass, rate: rate))
        let k = TonKette(rate: rate, parameter: par, ring: rg)
        var jetzt = 1_000_000_000, t = 0, stilleGesehen = false, groessterSchritt: Float = 0, normalSchritt: Float = 0
        var ein = [Float](repeating: 0, count: 256)
        let a = UnsafeMutablePointer<Float>.allocate(capacity: 512), b = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        var letzt: Float = 0
        for blk in 0..<600 {
            let pause = blk >= 200 && blk < 300
            if !pause {
                for _ in 0..<4 {
                    for i in 0..<128 { let s = Float(sin(2 * Double.pi * 220 * Double(t) / rate)) * 0.3; ein[i * 2] = s; ein[i * 2 + 1] = s; t += 1 }
                    ein.withUnsafeBufferPointer { ringSchreibeStereo(rg, $0.baseAddress!, 128, zeit: jetzt) }
                }
            }
            jetzt += Int(512 / rate * tick)
            let st = le.fuelle(a, b, 512, jetzt: jetzt)
            if st { stilleGesehen = true; k.leeren(a, b, 512, verstaerkung: 1) } else { k.verarbeite(a, b, 512, verstaerkung: 1) }
            for i in 0..<512 {
                let d = abs(a[i] - letzt); letzt = a[i]
                if blk >= 300 && blk < 320 { groessterSchritt = max(groessterSchritt, d) }
                if blk >= 100 && blk < 200 { normalSchritt = max(normalSchritt, d) }
            }
        }
        a.deallocate(); b.deallocate()
        pruefe(stilleGesehen && groessterSchritt <= normalSchritt * 1.5, "Stille/Wiederanlauf: Leser meldete still (Kette geleert), größter Schritt beim Wiedereinsetzen \(String(format: "%.4f", groessterSchritt)) (laufend \(String(format: "%.4f", normalSchritt)))")
    }

    // 9) Spektrum: 1-kHz-Sinus mit Vollaussteuerung → Band 1k ≈ 0 dBFS, entfernte Bänder weit darunter
    do {
        let rate = 48000.0
        let an = TonAnalyse(); an.an.store(true, ordering: .relaxed)
        let par = TonEQParameter(); let k = TonKette(rate: rate, parameter: par, analyse: an)
        var l = (0..<8192).map { Float(sin(2 * Double.pi * 1000 * Double($0) / rate)) * 0.7 }, r = l
        lauf(k, &l, &r)
        let s = an.spektrum()
        let t = an.spektrum(mitten: TonAnalyse.terzen)
        pruefe(abs(Double(s[5]) - db(0.7)) <= 1 && s[0] < -60 && s[9] < -60 && t.count == 31,
               "Spektrum: Sinus 1 kHz bei \(String(format: "%.1f", db(0.7))) dBFS → Band 1k \(String(format: "%.1f", s[5])) dBFS, 31 Hz \(String(format: "%.0f", s[0])), 16k \(String(format: "%.0f", s[9])) dBFS; 31 Terzbänder")
    }

    // 10) Ton in Aufnahmen: Karte +32 ppm bzw. −35 ppm gegen die Mac-Uhr, Ausleszittern ±4 ms, 10 min
    for ppm in [32.0, -35.0] {
        var gl = TonGleichlauf()
        let rate = 48000.0, echteRate = rate * (1 + ppm / 1e6)
        var kartenFrames = 0.0, gelesen = 0, ende = -1.0, ueberlapp = 0, maxFehler = 0.0, frames = 0
        var macZeit = 100.0
        let start = macZeit
        for schritt in 0..<(10 * 60 * 50) {
            macZeit += 0.02
            let lese = macZeit + Double(rauschen()) * 0.004
            kartenFrames = (((lese - start) * echteRate) / 128).rounded(.down) * 128   // Karte liefert in 128er-Blöcken
            let neu = Int(kartenFrames) - gelesen
            guard neu > 0 else { continue }
            gelesen += neu
            let d = [Float](repeating: 0.1, count: neu * 2)
            guard let s = gl.stueck(d, rate: rate, beginn: lese - Double(neu) / rate) else { continue }
            if ende >= 0 && s.t < ende - 1e-9 { ueberlapp += 1 }
            ende = s.t + s.dauer; frames += s.daten.count / 2
            // Fehler: Zeitachse am Stückende gegen die Mac-Zeit, zu der dieser Ton wirklich ankam
            if schritt > 50 * 20 { maxFehler = max(maxFehler, abs(ende - lese)) }
        }
        pruefe(ueberlapp == 0 && maxFehler < 0.006 && gl.neuansaetze == 0,
               "Aufnahme-Ton, Karte \(ppm > 0 ? "+" : "")\(Int(ppm)) ppm, 10 min: Abweichung zum Bild nach 20 s höchstens \(String(format: "%.1f", maxFehler * 1000)) ms (früher bis 80 ms), Korrektur \(String(format: "%+.0f", gl.korrektur * 1e6)) ppm, Überlappungen \(ueberlapp), Neuansätze \(gl.neuansaetze)")
    }
    do {
        // Pause und Sprung zurück: nie überlappend
        var gl = TonGleichlauf()
        var ende = -1.0, ueberlapp = 0
        var t = 10.0
        for i in 0..<400 {
            t += 0.02
            var beginn = t - 0.02
            if i == 200 { beginn -= 0.5 }          // Mac-Uhr „springt“ 0,5 s zurück
            if let s = gl.stueck([Float](repeating: 0, count: 1920), rate: 48000, beginn: beginn) {
                if ende >= 0 && s.t < ende - 1e-9 { ueberlapp += 1 }
                ende = max(ende, s.t + s.dauer)
            }
        }
        pruefe(ueberlapp == 0, "Aufnahme-Ton: Zeitsprung −0,5 s → neu angesetzt ohne Überlappung (\(gl.neuansaetze) Neuansatz/-sätze)")
    }

    print(ok ? "ERGEBNIS: ALLE EQ-PRÜFUNGEN BESTANDEN" : "ERGEBNIS: FEHLER")
    return ok
}

/// 32-Bit-Float-WAV (mono) – nur für den Selbsttest
func tonEQWavSchreiben(_ url: URL, _ d: [Float], rate: Int) {
    var h = Data()
    func u32(_ v: UInt32) { var x = v.littleEndian; h.append(Data(bytes: &x, count: 4)) }
    func u16(_ v: UInt16) { var x = v.littleEndian; h.append(Data(bytes: &x, count: 2)) }
    h.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + d.count * 4)); h.append("WAVE".data(using: .ascii)!)
    h.append("fmt ".data(using: .ascii)!); u32(16); u16(3); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 4)); u16(4); u16(32)
    h.append("data".data(using: .ascii)!); u32(UInt32(d.count * 4))
    d.withUnsafeBytes { h.append(contentsOf: $0) }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? h.write(to: url)
}
