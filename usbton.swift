// USB-Ton – Ton der Capture Card im Direktweg selbst über USB lesen, an Core Audio vorbei (29.11.).
// Anlass: bei 1080p120 im Direktweg meldet der Ton-Endpunkt der Karte einzelne isochrone Übertragungsfehler
// („AppleUSBXHCIIsochronousRequest … Live Gamer Ultra 2.1 endpoint 0x83/0x86: status 0xe00002ed“ = kIOReturnNotResponding).
// usbaudiod lässt coreaudiod den Eingang dann neu starten → ~300 ms Stille alle 5–80 s. Außerdem zeigt macOS den orangen
// Mikrofon-Punkt, solange ein Toneingang offen ist.
// Hier: das AudioStreaming-Interface (USB Audio Class 1) wird gleich nach dem Bild-Interface gegriffen (gleiches Rennen gegen
// macOS nach der Neuanmeldung, karte10.swift), die Alternativ-Einstellung für 48 kHz Stereo 16 Bit gewählt und der isochrone
// IN-Endpunkt mit IOUSBHostPipe (IOUSBHostIsochronousTransaction, ab macOS 12) gelesen – mehrere Aufträge gleichzeitig unterwegs,
// auf einer eigenen Warteschlange mit höchster Priorität. Einzelne fehlerhafte oder leere Pakete halten nichts an: für ein
// fehlendes Paket wird höchstens seine Soll-Dauer (125 µs ≈ 6 Frames) als weich abklingender Ersatz eingefügt, danach blendet
// der echte Ton in ~0,5 ms wieder ein; der Auftrag geht sofort wieder hinaus.
// Der Ton geht als Quelle „usb:48000“ in den bestehenden Tonweg (Ring, AusgabeLeser mit Gleichlauf-Regelung, Lautstärke,
// Pegel, Mitschnitt) – wie der Xbox-Ton. Die Zeitstempel der USB-Pakete (mach-Zeit) melden dem Leser, wann Ton kam.
// Abschalten: defaults write local.zockfenster direktUsbTon -bool NO  (dann wie früher über Core Audio)
import Foundation
import IOKit
import IOUSBHost
import QuartzCore

// MARK: - Beschreibungen (USB Audio Class)

/// Eine Alternativ-Einstellung eines AudioStreaming-Interfaces mit isochronem IN-Endpunkt
struct UsbTonStrom: Equatable {
    var interfaceNummer: UInt8 = 0
    var alt: UInt8 = 0
    /// 1 = USB Audio Class 1, 2 = UAC 2 (Interface-Protokoll 0x20)
    var uac = 1
    /// UAC1 wFormatTag (1 = PCM); UAC2: 1, wenn bmFormats PCM enthält
    var formatTag = 0
    /// Format-Typ (1 = Typ I, lineares PCM in Frames)
    var formatTyp = 0
    var kanaele = 0
    var bytesJeProbe = 0
    var bits = 0
    var raten: [Int] = []
    var bereich: ClosedRange<Int>?
    var endpunkt: UInt8 = 0
    var maxPaket = 0
    var zusatzTransaktionen = 0
    var bInterval: UInt8 = 1
    /// 0 keine, 1 asynchron, 2 adaptiv, 3 synchron
    var sync = 0
    var ssBytesJeIntervall: Int?
    var ssBurst = 0, ssMult = 0
    /// UAC1: Endpunkt hat eine Abtastraten-Steuerung (SET_CUR an den Endpunkt)
    var rateSteuerung = false
    var terminalLink = 0

    var bytesJeFrame: Int { kanaele * bytesJeProbe }
    var bytesJeIntervall: Int { ssBytesJeIntervall.map { max($0, 0) } ?? maxPaket * (1 + zusatzTransaktionen) }
    func kann(_ r: Int) -> Bool { raten.contains(r) || (bereich?.contains(r) ?? false) }
    var text: String {
        let syncName = ["ohne Sync", "asynchron", "adaptiv", "synchron"][sync & 3]
        let r = raten.isEmpty ? (bereich.map { "\($0.lowerBound)–\($0.upperBound)" } ?? "?") : raten.map(String.init).joined(separator: "/")
        return "Interface \(interfaceNummer) Alt \(alt): UAC\(uac), \(formatTag == 1 ? "PCM" : "Format \(formatTag)"), \(kanaele) Kanäle, \(bits) Bit in \(bytesJeProbe) Byte, \(r) Hz, "
            + String(format: "Endpunkt 0x%02x", endpunkt) + " isochron \(syncName), max. Paket \(maxPaket) B" + (zusatzTransaktionen > 0 ? " ×\(1 + zusatzTransaktionen)" : "")
            + (ssBytesJeIntervall.map { ", SuperSpeed \($0) B/Intervall (Burst \(ssBurst), Mult \(ssMult))" } ?? "")
            + ", bInterval \(bInterval)" + (rateSteuerung ? ", Abtastraten-Steuerung am Endpunkt" : "") + ", Terminal \(terminalLink)"
    }
}

enum UsbTonBeschreibung {
    /// alle AudioStreaming-Alternativen mit isochronem IN-Datenendpunkt (Rückkopplungs-Endpunkte zählen nicht)
    static func lies(_ b: [UInt8]) -> [UsbTonStrom] {
        var aus: [UsbTonStrom] = []
        var cur: UsbTonStrom?
        var inAS = false
        func abschliessen() { if let c = cur, c.endpunkt != 0 { aus.append(c) }; cur = nil }
        func le16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
        func le24(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 }
        var i = 0
        while i + 1 < b.count {
            let l = Int(b[i])
            if l < 2 || i + l > b.count { break }
            let t = b[i + 1]
            switch t {
            case 4 where l >= 9:
                abschliessen()
                inAS = b[i + 5] == 1 && b[i + 6] == 2
                if inAS { var s = UsbTonStrom(); s.interfaceNummer = b[i + 2]; s.alt = b[i + 3]; s.uac = b[i + 7] == 0x20 ? 2 : 1; cur = s }
            case 0x24 where inAS && cur != nil && l >= 3:
                let sub = b[i + 2]
                if sub == 1 {                                   // AS_GENERAL
                    if cur!.uac == 1, l >= 7 { cur!.terminalLink = Int(b[i + 3]); cur!.formatTag = le16(i + 5) }
                    else if cur!.uac == 2, l >= 16 {
                        cur!.terminalLink = Int(b[i + 3]); cur!.formatTyp = Int(b[i + 5])
                        cur!.formatTag = b[i + 6] & 1 != 0 ? 1 : 0; cur!.kanaele = Int(b[i + 10])
                    }
                } else if sub == 2 {                            // FORMAT_TYPE
                    if cur!.uac == 1, l >= 8 {
                        cur!.formatTyp = Int(b[i + 3]); cur!.kanaele = Int(b[i + 4]); cur!.bytesJeProbe = Int(b[i + 5]); cur!.bits = Int(b[i + 6])
                        let n = Int(b[i + 7])
                        if n == 0 { if l >= 14 { cur!.bereich = min(le24(i + 8), le24(i + 11))...max(le24(i + 8), le24(i + 11)) } }
                        else { for k in 0..<n where 8 + 3 * k + 2 < l { cur!.raten.append(le24(i + 8 + 3 * k)) } }
                    } else if cur!.uac == 2, l >= 6 { cur!.formatTyp = Int(b[i + 3]); cur!.bytesJeProbe = Int(b[i + 4]); cur!.bits = Int(b[i + 5]) }
                }
            case 5 where inAS && cur != nil && l >= 7:
                let adr = b[i + 2], attr = b[i + 3]
                // isochron, IN, kein reiner Rückkopplungs-Endpunkt (Nutzungsart 1)
                if attr & 3 == 1 && adr & 0x80 != 0 && (attr >> 4) & 3 != 1 && cur!.endpunkt == 0 {
                    let mp = le16(i + 4)
                    cur!.endpunkt = adr; cur!.maxPaket = mp & 0x7ff; cur!.zusatzTransaktionen = (mp >> 11) & 3
                    cur!.bInterval = b[i + 6]; cur!.sync = Int((attr >> 2) & 3)
                }
            case 0x30 where cur != nil && cur!.endpunkt != 0 && cur!.ssBytesJeIntervall == nil && l >= 6:   // SuperSpeed-Begleiter
                cur!.ssBurst = Int(b[i + 2]); cur!.ssMult = Int(b[i + 3] & 3); cur!.ssBytesJeIntervall = le16(i + 4)
            case 0x25 where cur != nil && l >= 4 && b[i + 2] == 1:                                          // CS_ENDPOINT
                if cur!.uac == 1 { cur!.rateSteuerung = b[i + 3] & 1 != 0 }
            default: break
            }
            i += l
        }
        abschliessen()
        return aus
    }

    /// passende Alternative: UAC1, PCM Typ I, 1–8 Kanäle, 16/24/32 Bit; bevorzugt 48 kHz, Stereo, 16 Bit.
    /// Ohne Wunsch-Interface: das AudioStreaming-Interface mit der kleinsten Nummer (= erster Strom bei Core Audio,
    /// bei der Live Gamer Ultra 2.1 der mit dem HDMI-Ton). Ergebnis: Strom + Rate, oder ein Grund, warum nicht.
    static func waehle(_ alle: [UsbTonStrom], interface wunsch: Int? = nil) -> (strom: UsbTonStrom, rate: Int)? {
        let brauchbar = alle.filter {
            $0.uac == 1 && $0.formatTag == 1 && $0.formatTyp == 1 && (1...8).contains($0.kanaele) && [2, 3, 4].contains($0.bytesJeProbe)
                && $0.bytesJeIntervall >= $0.bytesJeFrame && (!$0.raten.isEmpty || $0.bereich != nil)
        }
        let nr: UInt8
        if let wunsch { nr = UInt8(truncatingIfNeeded: wunsch) } else if let n = brauchbar.map(\.interfaceNummer).min() { nr = n } else { return nil }
        let kand = brauchbar.filter { $0.interfaceNummer == nr }
        func rang(_ s: UsbTonStrom) -> (Int, Int, Int, Int) { (s.kann(48000) ? 0 : 1, s.kanaele == 2 ? 0 : 1, s.bytesJeProbe == 2 ? 0 : 1, Int(s.alt)) }
        guard let s = kand.min(by: { rang($0) < rang($1) }) else { return nil }
        let rate = s.kann(48000) ? 48000 : (s.raten.first ?? s.bereich!.lowerBound)
        return (s, rate)
    }

    /// warum nichts passt (für das Protokoll)
    static func grund(_ alle: [UsbTonStrom]) -> String {
        if alle.isEmpty { return "keine AudioStreaming-Alternative mit isochronem IN-Endpunkt gefunden" }
        if alle.allSatisfy({ $0.uac == 2 }) { return "die Karte spricht USB Audio Class 2 (Abtastrate hängt an der Taktquelle) – das kann der USB-Ton noch nicht" }
        return "kein PCM-Format mit 1–8 Kanälen und 16/24/32 Bit"
    }
}

// MARK: - Zeitplan der isochronen Aufträge

/// Wie viele Transaktionen (Dienst-Intervalle) ein Auftrag hat und wie viele ms er abdeckt
struct UsbTonPlan: Equatable {
    let transaktionen: Int
    let msJeAuftrag: Int
    /// Länge eines Dienst-Intervalls in µs (High/SuperSpeed: 125 µs × 2^(bInterval−1), Full Speed: 1 ms × 2^(bInterval−1))
    let usJeTransaktion: Double
    let bytesJeTransaktion: Int

    /// `geschwindigkeit` = „Device Speed“ aus der IORegistry (0 low, 1 full, 2 high, 3+ super)
    static func berechne(geschwindigkeit: Int, bInterval: UInt8, bytesJeIntervall: Int, wunschMs: Int) -> UsbTonPlan {
        let bi = Int(max(1, min(16, bInterval)))
        let periodeMikro = geschwindigkeit >= 2 ? (1 << (bi - 1)) : 8 * (1 << (bi - 1))
        let periodeMs = max(1, periodeMikro / 8)
        let ms = max(periodeMs, (max(1, wunschMs) + periodeMs - 1) / periodeMs * periodeMs)
        let n = max(1, ms * 8 / periodeMikro)
        return UsbTonPlan(transaktionen: n, msJeAuftrag: ms, usJeTransaktion: Double(periodeMikro) * 125, bytesJeTransaktion: max(1, bytesJeIntervall))
    }
}

// MARK: - Pakete zerlegen (reine Rechnung, offline prüfbar: --usbton-test)

let usbIOErfolg: Int32 = 0
let usbIOUnterlauf = Int32(bitPattern: 0xe00002e7)     // kIOReturnUnderrun: kürzeres Paket als angefragt – bei Ton normal
let usbIOUeberlauf = Int32(bitPattern: 0xe00002e8)     // kIOReturnOverrun
let usbIOAbgebrochen = Int32(bitPattern: 0xe00002eb)   // kIOReturnAborted
let usbIOAntwortetNicht = Int32(bitPattern: 0xe00002ed) // kIOReturnNotResponding – der „transaction error“ vom 29.11.
let usbIOZuAlt = Int32(bitPattern: 0xe00002ee)         // kIOReturnIsoTooOld
let usbIOZuNeu = Int32(bitPattern: 0xe00002ef)         // kIOReturnIsoTooNew
let usbIOUngueltig = Int32(bitPattern: 0xe0000001)     // kIOReturnInvalid (Transaktion lief nie)
/// Fehler, bei denen das Interface wirklich weg ist (kein Weitermachen)
let usbIOEndgueltig: Set<Int32> = [Int32(bitPattern: 0xe00002c0), Int32(bitPattern: 0xe00002cd), Int32(bitPattern: 0xe00002d7), Int32(bitPattern: 0xe00002d9)]
func usbIOText(_ c: Int32) -> String {
    switch c {
    case usbIOAntwortetNicht: return "0xe00002ed (Übertragungsfehler)"
    case usbIOZuAlt: return "0xe00002ee (zu spät eingeplant)"
    case usbIOZuNeu: return "0xe00002ef (zu weit voraus)"
    case usbIOUeberlauf: return "0xe00002e8 (Überlauf)"
    case usbIOAbgebrochen: return "0xe00002eb (abgebrochen)"
    case usbIOUngueltig: return "0xe0000001 (nicht gelaufen)"
    default: return String(format: "0x%08x", UInt32(bitPattern: c))
    }
}

/// Zerlegt die Transaktionen eines Auftrags in Stereo-Float (verschachtelt). Fehlende/fehlerhafte Pakete → höchstens ihre
/// Soll-Dauer als abklingender Ersatz (letzter Wert × `abkling` je Frame), danach blendet der echte Ton über `blend` Frames
/// aus dem weiter abklingenden Ersatz ein. Kurze Pakete (asynchroner Takt: 5/6/7 Frames) sind normal. Leere Pakete ohne
/// Fehler fügen nichts ein. Echtzeitsicher: keine Speicheranlage, kein Text.
struct UsbTonZerleger {
    let kanaele: Int, bytesJeProbe: Int, bytesJeFrame: Int
    /// Soll-Frames je Transaktion (48 kHz × 125 µs = 6)
    let nennFrames: Double
    let blend: Int
    let abkling: Float
    private(set) var letztL: Float = 0, letztR: Float = 0
    private var ersatzL: Float = 0, ersatzR: Float = 0
    private var einblenden = 0
    private var bruch = 0.0
    // Zähler (gehören dem Aufrufer-Faden; die Statusmeldung liest und leert sie dort)
    var pakete = 0, leer = 0, krumm = 0, fehler = 0, fehlerMitDaten = 0
    var echteFrames = 0, eingefuegt = 0, luecken = 0, laengsteLuecke = 0
    private(set) var lueckeJetzt = 0
    var letzterFehler: Int32 = 0
    var fehlerArten: [Int32: Int] = [:]

    init(kanaele: Int, bytesJeProbe: Int, rate: Double, usJeTransaktion: Double) {
        self.kanaele = max(1, kanaele); self.bytesJeProbe = bytesJeProbe; bytesJeFrame = self.kanaele * bytesJeProbe
        nennFrames = rate * usJeTransaktion / 1e6
        blend = max(8, Int(rate * 0.0005))                    // 0,5 ms einblenden
        abkling = Float(pow(0.001, 1 / max(1, rate * 0.001)))  // in ~1 ms auf −60 dB
        fehlerArten.reserveCapacity(8)
    }

    @inline(__always) private func probe(_ p: UnsafePointer<UInt8>) -> Float {
        switch bytesJeProbe {
        case 2: return Float(Int16(bitPattern: UInt16(p[0]) | UInt16(p[1]) << 8)) * (1 / 32768)
        case 3: return Float(Int32(bitPattern: UInt32(p[0]) << 8 | UInt32(p[1]) << 16 | UInt32(p[2]) << 24)) * (1 / 2147483648)
        default: return Float(Int32(bitPattern: UInt32(p[0]) | UInt32(p[1]) << 8 | UInt32(p[2]) << 16 | UInt32(p[3]) << 24)) * (1 / 2147483648)
        }
    }

    /// eine Transaktion; schreibt höchstens `frei` Frames nach `aus` (Stereo verschachtelt) und gibt ihre Zahl zurück
    mutating func transaktion(_ p: UnsafePointer<UInt8>, status: Int32, bytes: Int, aus: UnsafeMutablePointer<Float>, frei: Int) -> Int {
        let gut = status == usbIOErfolg || status == usbIOUnterlauf
        if gut && bytes == 0 { leer += 1; return 0 }
        if !gut || bytes < bytesJeFrame {
            // fehlendes/kaputtes Paket: Daten verwerfen, Soll-Dauer abklingend auffüllen (Bruchteile sammeln sich)
            if !gut {
                fehler += 1; letzterFehler = status; if bytes > 0 { fehlerMitDaten += 1 }
                if fehlerArten.count < 8 || fehlerArten[status] != nil { fehlerArten[status, default: 0] += 1 }
            } else { krumm += 1 }
            if lueckeJetzt == 0 { luecken += 1; ersatzL = letztL; ersatzR = letztR }
            bruch += nennFrames
            var n = Int(bruch); bruch -= Double(n)
            n = max(0, min(n, frei))
            for k in 0..<n {
                ersatzL *= abkling; ersatzR *= abkling
                aus[2 * k] = ersatzL; aus[2 * k + 1] = ersatzR
            }
            if n > 0 { letztL = ersatzL; letztR = ersatzR }
            lueckeJetzt += n; eingefuegt += n
            if lueckeJetzt > laengsteLuecke { laengsteLuecke = lueckeJetzt }
            einblenden = blend
            return n
        }
        pakete += 1
        if bytes % bytesJeFrame != 0 { krumm += 1 }
        let n = max(0, min(bytes / bytesJeFrame, frei))
        lueckeJetzt = 0
        var q = p
        let rechts = kanaele > 1 ? bytesJeProbe : 0
        for k in 0..<n {
            var l = probe(q), r = probe(q + rechts)
            if einblenden > 0 {
                ersatzL *= abkling; ersatzR *= abkling
                let t = Float(blend - einblenden + 1) / Float(blend + 1)
                l = ersatzL * (1 - t) + l * t; r = ersatzR * (1 - t) + r * t
                einblenden -= 1
            }
            aus[2 * k] = l; aus[2 * k + 1] = r
            q += bytesJeFrame
        }
        if n > 0 { letztL = aus[2 * n - 2]; letztR = aus[2 * n - 1] }
        echteFrames += n
        return n
    }

    /// Zähler für die 30-s-Meldung holen und leeren (die längste Lücke läuft weiter, wenn gerade eine offen ist)
    mutating func zaehlerHolen() -> (pakete: Int, leer: Int, krumm: Int, fehler: Int, fehlerMitDaten: Int, echt: Int, eingefuegt: Int, luecken: Int, laengste: Int, arten: [Int32: Int]) {
        let r = (pakete, leer, krumm, fehler, fehlerMitDaten, echteFrames, eingefuegt, luecken, laengsteLuecke, fehlerArten)
        pakete = 0; leer = 0; krumm = 0; fehler = 0; fehlerMitDaten = 0; echteFrames = 0; eingefuegt = 0; luecken = 0
        laengsteLuecke = lueckeJetzt; fehlerArten.removeAll(keepingCapacity: true)
        return r
    }
}

// MARK: - Daten-Wächter (1.12.): Karte schickt nur leere Pakete

/// Anlass (Log 1.12. 14:09–14:14 und 30.11. 02:55): nach dem Greifen schickte die Karte 5 Minuten lang auf dem Ton-Endpunkt
/// nur leere isochrone Pakete (Status Erfolg, 0 Byte). Die Rückmeldungen kamen pünktlich, also schlug der Stillstands-Wächter
/// nie an – der Ton blieb stumm, bis der Nutzer die Karte von Hand neu startete. Leere Pakete sind KEINE Stille (stiller Ton
/// kommt als volle Pakete mit Nullen) – „nur leer“ heißt: die Ton-Engine der Karte läuft nicht.
/// Stufen: nach `frist` s ohne echte Frames (bei laufenden Rückmeldungen) Ton-Interface neu einstellen (Alt 0 → Alt n,
/// Abtastrate setzen, neuer Zeitplan), höchstens `maxNeu`-mal im Abstand von `abstand` s; hilft das nicht, einmal `.weiter`
/// (der Aufrufer greift das Interface neu bzw. startet die Karte neu). Kamen danach wieder 20 s lang Daten, beginnt alles von vorn.
/// Reine Rechnung (offline prüfbar: --usbton-test).
struct UsbTonDatenWaechter: Equatable {
    enum Schritt: Equatable { case nichts, neuEinstellen(Int), weiter }
    var frist = 1.5, abstand = 3.0, maxNeu = 2, erholt = 20.0
    private(set) var versuche = 0
    private(set) var weitergegeben = false
    private var letzterSchritt = -1e9
    private var datenSeit = -1.0

    /// jetzt = Uhr (s); letzteDaten = wann zuletzt echte Frames kamen (oder Start des Lesens); rueckmeldungFrisch = Aufträge
    /// kommen noch zurück (sonst ist das ein Fall für den Stillstands-Wächter)
    mutating func pruefe(jetzt: Double, letzteDaten: Double, rueckmeldungFrisch: Bool) -> Schritt {
        let ohne = jetzt - letzteDaten
        if ohne < frist {
            // Daten fließen: nach `erholt` s ohne Unterbrechung gilt die Karte wieder als gesund
            if datenSeit < 0 { datenSeit = letzteDaten }
            if jetzt - datenSeit >= erholt { versuche = 0; weitergegeben = false; letzterSchritt = -1e9 }
            return .nichts
        }
        datenSeit = -1
        guard rueckmeldungFrisch, jetzt - letzterSchritt >= abstand else { return .nichts }
        if versuche < maxNeu { versuche += 1; letzterSchritt = jetzt; return .neuEinstellen(versuche) }
        if !weitergegeben { weitergegeben = true; letzterSchritt = jetzt; return .weiter }
        return .nichts
    }
}

// MARK: - USB-Ton (Gerät)

/// Fortnite-120 (1.12.): alles, was zum Greifen nötig ist, VOR der Neuanmeldung aus dem Speicher von macOS lesen – danach
/// bleibt beim Greifen nur das Öffnen des Interface (Log 1.12.: 6 von 6 Fehlschlägen, weil macOS' Audiotreiber das Ton-Interface
/// band, während Bypass noch Beschreibungen las und Geräte suchte; erfolgreiche Starts griffen nach 1–3 ms).
struct UsbTonVorbereitung {
    let strom: UsbTonStrom, rate: Int, plan: UsbTonPlan, alle: [UsbTonStrom], geschwindigkeit: Int
    /// nil + Grund, wenn kein passender Strom da ist
    static func lies(_ ziel: DirektZiel) -> (UsbTonVorbereitung?, String) {
        guard let konf = karteKonfiguration(ziel) else { return (nil, "Beschreibungen der Karte nicht lesbar") }
        let alle = UsbTonBeschreibung.lies(konf)
        let wunsch = ud.object(forKey: "direktUsbTonInterface") as? Int
        guard let (s, r) = UsbTonBeschreibung.waehle(alle, interface: wunsch) else {
            for a in alle { protokoll("USB-Ton: gefunden – " + a.text) }
            return (nil, "kein passender Ton-Strom (" + UsbTonBeschreibung.grund(alle) + (wunsch.map { ", gewünscht Interface \($0)" } ?? "") + ")")
        }
        var geschw = 3
        for d in dienste("IOUSBHostDevice") {
            if istZiel(d, ziel), let v = IORegistryEntryCreateCFProperty(d, "Device Speed" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber { geschw = v.intValue }
            IOObjectRelease(d)
        }
        let p = UsbTonPlan.berechne(geschwindigkeit: geschw, bInterval: s.bInterval, bytesJeIntervall: s.bytesJeIntervall, wunschMs: UsbTon.auftragMs)
        return (UsbTonVorbereitung(strom: s, rate: r, plan: p, alle: alle, geschwindigkeit: geschw), "")
    }
}

final class UsbTon: @unchecked Sendable {
    enum Zustand: Int { case greift, laeuft, gescheitert, aus }
    /// Schalter: defaults write local.zockfenster direktUsbTon -bool NO. Ohne Eintrag: wie in der Fähigkeiten-Tabelle
    /// (KartenFaehigkeiten.usbTonStandard), aus für Versuchskarten (die nur mit ausdrücklichem YES)
    static func erlaubt(_ z: DirektZiel) -> Bool { (ud.object(forKey: "direktUsbTon") as? Bool) ?? (z.faehigkeit?.usbTonStandard ?? false) }
    /// ms Ton je Auftrag (1–8, Standard 2) und Aufträge gleichzeitig unterwegs (4–32, Standard 12)
    static var auftragMs: Int { min(8, max(1, (ud.object(forKey: "direktUsbTonMs") as? Int) ?? 2)) }
    static var imFlug: Int { min(32, max(4, (ud.object(forKey: "direktUsbTonAuftraege") as? Int) ?? 12)) }

    let ziel: DirektZiel
    private let senke: (UnsafePointer<Float>, Int, UInt64) -> Void
    /// eigene serielle Warteschlange mit höchster Priorität – hier laufen Greifen, Rückmeldungen und Neu-Einreihen
    private let q = DispatchQueue(label: "Direktweg.USB-Ton", qos: .userInteractive, autoreleaseFrequency: .workItem)
    private let sperre = NSLock()
    private var _zustand = Zustand.greift
    private var _stopp = false
    private var _rate = 48000.0
    var zustand: Zustand { sperre.lock(); defer { sperre.unlock() }; return _zustand }
    var rate: Double { sperre.lock(); defer { sperre.unlock() }; return _rate }
    private var stopp: Bool { sperre.lock(); defer { sperre.unlock() }; return _stopp }
    /// Zustand geändert (Hauptfaden) – unter `sperre` lesen/setzen (wird bei der Übergabe an eine neue Karten-Instanz getauscht)
    private var _geaendert: ((Zustand) -> Void)?
    var geaendert: ((Zustand) -> Void)? {
        get { sperre.lock(); defer { sperre.unlock() }; return _geaendert }
        set { sperre.lock(); _geaendert = newValue; sperre.unlock() }
    }
    /// vor der Neuanmeldung gelesen (Karte10.schnappen) – dann liest greifen() nichts mehr, bevor es das Interface öffnet
    var vorbereitet: UsbTonVorbereitung?
    private var _gestartet = false
    var gestartet: Bool { sperre.lock(); defer { sperre.unlock() }; return _gestartet }
    /// schon vor starte() geöffnet (fruehGreifen), Zeitpunkt
    private var fruehUm = 0.0

    // nur auf q
    private var ifc: IOUSBHostInterface?
    private var pipe: IOUSBHostPipe?
    private var zerleger: UsbTonZerleger?
    private var plan: UsbTonPlan?
    private final class Auftrag {
        let daten: NSMutableData
        let liste: UnsafeMutablePointer<IOUSBHostIsochronousTransaction>
        let n: Int, groesse: Int
        /// gerade beim Host-Controller (zwischen erfolgreichem Einreihen und Rückmeldung) bzw. Wiederholung in 1 ms geplant –
        /// verhindert, dass derselbe Puffer doppelt hinausgeht (Wächter + Wiederholung)
        var unterwegs = false, wartet = false
        init(daten: NSMutableData, n: Int, groesse: Int) {
            self.daten = daten; self.n = n; self.groesse = groesse
            liste = .allocate(capacity: n)
        }
        deinit { liste.deallocate() }
    }
    private var auftraege: [Auftrag] = []
    private var naechsterFrame: UInt64 = 0
    private var offen = 0
    private let alleZurueck = DispatchSemaphore(value: 0)
    private var wartetAufRueckkehr = false
    private var aus: UnsafeMutablePointer<Float>?
    private var ausKap = 0
    private var takt: DispatchSourceTimer?
    // Messwerte (nur q)
    private var neuAnsaetze = 0, einreihFehler = 0, endgueltigeFehler = 0
    private var auftraegeFertig = 0
    private var groessterAbstand = 0.0, letzteRueckmeldung = 0.0
    private var fensterZeit0: UInt64 = 0, fensterFrames = 0
    private var gesamtStart: UInt64 = 0, gesamtFrames = 0
    private var spitze: Float = 0
    private var gestorben = false
    /// Interface tot/unbrauchbar bereits gemeldet (einmal scheitern, einmal abgeben)
    private var totGemeldet = false
    private var totGrund = "Ton-Interface ist weg (Karte neu angemeldet oder abgesteckt)"
    /// seit wann (CACurrentMediaTime) jedes Einreihen scheitert, 0 = zuletzt geklappt
    private var einreihFehlerSeit = 0.0
    private var letzterEinreihFehler: Int32 = 0
    /// Wächter (alle 0,5 s): Stillstand erkennen und neu ansetzen
    private var waechter: DispatchSourceTimer?
    private var letzterNeustartWaechter = 0.0
    private var waechterNeustarts = 0
    private let ticksJeSek = 1e9 / machNsJeTick
    // Daten-Wächter (1.12.): nur leere Pakete → Interface neu einstellen, dann an den Direktweg weitergeben
    private var strom: UsbTonStrom?
    private var rateWahl = 48000
    /// wann zuletzt echte Frames kamen (CACurrentMediaTime; beim Start = Startzeit)
    private var letzteDaten = 0.0
    private var datenWaechter = UsbTonDatenWaechter()
    /// Interface wird gerade neu eingestellt: Aufträge abgebrochen, warten bis alle zurück sind (seit, Nummer)
    private var umstellenSeit = 0.0
    private var umstellenNr = 0
    private var ohneDatenGemeldet = false
    private var neuEingestellt = 0
    /// Karte schickt trotz Neu-Einstellen nur leere Pakete – der Direktweg soll weitermachen (Interface neu greifen,
    /// Karte neu starten oder auf Core Audio zurück). Kommt auf einer fremden Warteschlange, nie auf q.
    var ohneDaten: (() -> Void)?

    init(ziel: DirektZiel, senke: @escaping (UnsafePointer<Float>, Int, UInt64) -> Void) { self.ziel = ziel; self.senke = senke }
    deinit { aus?.deallocate() }

    /// beim Neu-Greifen (Karte10.usbTonNeuGreifen): das Ende dieser Instanz nicht melden – main soll nicht auf Core Audio umschalten
    private var _leise = false
    private func setze(_ z: Zustand) {
        sperre.lock(); let alt = _zustand; _zustand = z; let leise = _leise; sperre.unlock()
        guard alt != z, !leise else { return }
        DispatchQueue.main.async { self.geaendert?(z) }
    }
    private func scheitern(_ grund: String) {
        protokoll("USB-Ton: \(grund) – Ton der Karte läuft über Core Audio")
        setze(.gescheitert)
    }

    /// greifen und lesen (kehrt sofort zurück; alles weitere auf der eigenen Warteschlange)
    func starte() { sperre.lock(); _gestartet = true; sperre.unlock(); q.async { self.greifen() } }

    /// Fortnite-120 (1.12.): ein einzelner Öffnen-Versuch (ohne „Ergreifen“), noch vor starte() – aus der Übernahme-Schleife der
    /// Karte, gleich wenn die neue Anmeldung auftaucht, damit das Ton-Interface nicht erst nach dem Bild-Interface drankommt.
    /// true = offen (greifen() nimmt es dann direkt).
    @discardableResult
    func fruehGreifen() -> Bool {
        guard let v = vorbereitet, !stopp else { return false }
        return q.sync { () -> Bool in
            if ifc != nil { return true }
            guard let i = einmalOeffnen(v.strom.interfaceNummer, seize: false).ifc else { return false }
            ifc = i; fruehUm = CACurrentMediaTime()
            return true
        }
    }
    /// früh geöffnetes Interface wieder abgeben (vor einer erneuten Neuanmeldung, die es ohnehin ungültig macht)
    func fruehLoslassen() {
        var weg: IOUSBHostInterface?
        q.sync { if !gestartetQ, let i = ifc { weg = i; ifc = nil; fruehUm = 0 } }
        weg?.destroy()
    }
    private var gestartetQ: Bool { sperre.lock(); defer { sperre.unlock() }; return _gestartet }
    /// Neustart der Karte ohne Neuanmeldung (Fortnite-120, Log 1.12. 14:33/14:47): das laufende Ton-Interface NICHT freigeben –
    /// sonst bindet macOS' Audiotreiber es sofort, und die neue Karten-Instanz kann es nicht mehr greifen (→ Core Audio mit
    /// ~300-ms-Lücken). Geparkt meldet die Instanz nichts; die nächste Instanz übernimmt sie mit `uebernehmen`.
    func parken() { sperre.lock(); _leise = true; sperre.unlock() }
    func uebernehmen(geaendert g: ((Zustand) -> Void)?, ohneDaten o: (() -> Void)?) {
        sperre.lock(); _geaendert = g; _leise = false; sperre.unlock()
        q.sync { ohneDaten = o }
    }

    /// anhalten und Interface freigeben – wartet, bis die laufenden Aufträge zurück sind (höchstens 0,6 s). Nie vom Hauptfaden.
    func stoppe(leise: Bool = false) {
        sperre.lock(); _stopp = true; if leise { _leise = true }; sperre.unlock()
        var warten = false
        q.sync {
            takt?.cancel(); takt = nil
            waechter?.cancel(); waechter = nil
            if let pipe, offen > 0 { wartetAufRueckkehr = true; warten = true; try? pipe.__abort(with: .asynchronous) }
        }
        if warten && alleZurueck.wait(timeout: .now() + 0.6) == .timedOut { protokoll("USB-Ton: Aufträge kamen beim Anhalten nicht alle zurück – gebe trotzdem frei") }
        var weg: IOUSBHostInterface?
        q.sync {
            wartetAufRueckkehr = false
            weg = ifc
            pipe = nil; ifc = nil
            if weg != nil { protokoll("USB-Ton: Ton-Interface freigegeben" + statistikKurz()) }
        }
        // destroy nie auf der eigenen IO-Warteschlange (falls IOUSBHost dabei auf sie wartet) – hier ist der Lesefaden des Direktwegs
        weg?.destroy()
        sperre.lock(); let z = _zustand; sperre.unlock()
        if z == .laeuft || z == .greift { setze(.aus) }
    }

    private func statistikKurz() -> String {
        guard gesamtStart > 0, gesamtFrames > 0 else { return "" }
        let s = Double(mach_absolute_time() &- gesamtStart) * machNsJeTick / 1e9
        return String(format: " (lief %.0f s, %d Aufträge)", s, auftraegeFertig)
    }

    /// Interface wieder abgeben, während wir auf q laufen: destroy auf einer fremden Warteschlange (nie auf q selbst)
    private func abgeben(_ i: IOUSBHostInterface) {
        pipe = nil; ifc = nil
        let g = DispatchGroup(); g.enter()
        DispatchQueue.global(qos: .userInitiated).async { i.destroy(); g.leave() }
        // kurz warten (der Direktweg meldet die Karte womöglich gleich neu an) – höchstens 0,3 s
        _ = g.wait(timeout: .now() + 0.3)
    }

    // MARK: Greifen

    /// ein Öffnen-Versuch des Ton-Interface `nummer` (nur q). gefunden = das Interface steht in der IORegistry
    private func einmalOeffnen(_ nummer: UInt8, seize: Bool) -> (ifc: IOUSBHostInterface?, gefunden: Bool, fehler: String) {
        var offenIfc: IOUSBHostInterface?
        var gefunden = false, zuletzt = ""
        for dienst in dienste("IOUSBHostInterface") {
            defer { IOObjectRelease(dienst) }
            guard offenIfc == nil else { continue }
            var par: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(dienst, kIOServicePlane, &par) == KERN_SUCCESS else { continue }
            let passt = istZiel(par, ziel); IOObjectRelease(par)
            guard passt, let nr = IORegistryEntryCreateCFProperty(dienst, "bInterfaceNumber" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber,
                  nr.intValue == Int(nummer) else { continue }
            gefunden = true
            // eigene Referenz für IOUSBHost (es hält und gibt sie selbst wieder frei)
            IOObjectRetain(dienst)
            do {
                offenIfc = try IOUSBHostInterface(__ioService: dienst, options: seize ? [.deviceSeize] : [], queue: q) { [weak self] _, art, _ in
                    // kIOMessageServiceIsTerminated: Interface weg (Neuanmeldung, abgesteckt)
                    if art == 0xe0000010 { self?.q.async { guard let self else { return }; self.gestorben = true; self.pruefeTot() } }
                }
            } catch {
                IOObjectRelease(dienst)
                zuletzt = (error as NSError).localizedDescription + String(format: " (0x%08x)", UInt32(truncatingIfNeeded: (error as NSError).code))
            }
        }
        return (offenIfc, gefunden, zuletzt)
    }

    private func greifen() {
        guard !stopp else { if let i = ifc { abgeben(i) }; setze(.aus); return }
        let vor: UsbTonVorbereitung
        if let v = vorbereitet { vor = v } else {
            let (v, grund) = UsbTonVorbereitung.lies(ziel)
            guard let v else { scheitern(grund); return }
            vor = v
        }
        let s = vor.strom, r = vor.rate, p = vor.plan, alle = vor.alle, geschw = vor.geschwindigkeit
        protokoll("USB-Ton: gewählt – " + s.text + String(format: " · Plan: %d Transaktionen à %.0f µs (%d B) je Auftrag = %d ms, %d Aufträge unterwegs, Gerät-Geschwindigkeit %d",
                                                         p.transaktionen, p.usJeTransaktion, p.bytesJeTransaktion, p.msJeAuftrag, UsbTon.imFlug, geschw))
        for a in alle where a != s { protokoll("USB-Ton: weitere Alternative – " + a.text) }

        // Interface greifen: erst normal, ab 0,4 s auch „ergreifen“ (bittet den Besitzer – usbaudiod – zu schließen)
        let greifenErlaubt = ud.object(forKey: "direktUsbTonGreifen") as? Bool ?? true
        let ab = CACurrentMediaTime()
        var versuche = 0, zuletzt = ""
        var offenIfc: IOUSBHostInterface? = ifc
        let frueh = offenIfc != nil
        while offenIfc == nil && CACurrentMediaTime() - ab < 2.0 && !stopp {
            let seize = greifenErlaubt && CACurrentMediaTime() - ab > 0.4
            let v = einmalOeffnen(s.interfaceNummer, seize: seize)
            if v.gefunden { versuche += 1 }
            if !v.fehler.isEmpty { zuletzt = v.fehler }
            offenIfc = v.ifc
            if offenIfc == nil { usleep(v.gefunden ? 2_000 : 500) }
        }
        guard let i = offenIfc else {
            if stopp { setze(.aus); return }
            scheitern("Ton-Interface \(s.interfaceNummer) nicht greifbar nach \(versuche) Versuchen in \(Int((CACurrentMediaTime() - ab) * 1000)) ms" + (zuletzt.isEmpty ? " (nicht gefunden)" : " – \(zuletzt)"))
            return
        }
        if frueh { protokoll(String(format: "USB-Ton: Ton-Interface schon während der Übernahme gegriffen (%.0f ms vor dem Start)", max(0, ab - fruehUm) * 1000)) }
        ifc = i
        let greifMs = Int((CACurrentMediaTime() - ab) * 1000)
        do {
            try i.selectAlternateSetting(Int(s.alt))
        } catch {
            abgeben(i)
            scheitern("Alternative \(s.alt) nicht wählbar (\((error as NSError).localizedDescription))"); return
        }
        // Abtastrate IMMER setzen, wenn der Endpunkt eine Raten-Steuerung hat (1.12.: früher nur bei mehreren Raten – die Karte
        // bietet nur 48 kHz, die Rate wurde nie gesetzt; Linux und macOS setzen sie bei UAC1 immer, sonst startet die Ton-Engine
        // mancher Realtek-Firmware nicht zuverlässig → nur leere Pakete)
        strom = s; rateWahl = r
        rateSetzen(i, s, r, protokollieren: true)
        let pp: IOUSBHostPipe
        do { pp = try i.copyPipe(withAddress: Int(s.endpunkt)) } catch {
            try? i.selectAlternateSetting(0); abgeben(i)
            scheitern(String(format: "Endpunkt 0x%02x nicht offen (%@)", s.endpunkt, (error as NSError).localizedDescription)); return
        }
        pipe = pp; plan = p
        sperre.lock(); _rate = Double(r); sperre.unlock()
        zerleger = UsbTonZerleger(kanaele: s.kanaele, bytesJeProbe: s.bytesJeProbe, rate: Double(r), usJeTransaktion: p.usJeTransaktion)
        // Puffer: je Auftrag Transaktionen × Intervall-Bytes (vom Kernel bereitgestellt, ohne Umkopieren)
        ausKap = p.transaktionen * (p.bytesJeTransaktion / max(1, s.bytesJeFrame) + Int(zerleger!.nennFrames) + 2)
        aus = .allocate(capacity: ausKap * 2)
        for _ in 0..<UsbTon.imFlug {
            guard let d = try? i.ioData(withCapacity: p.transaktionen * p.bytesJeTransaktion) else { break }
            auftraege.append(Auftrag(daten: d, n: p.transaktionen, groesse: p.bytesJeTransaktion))
        }
        guard auftraege.count >= 2 else { abgeben(i); scheitern("kein Speicher für USB-Aufträge"); return }
        naechsterFrame = i.__frameNumber(withTime: nil) + 3
        for a in auftraege { schicke(a) }
        guard offen > 0 else { abgeben(i); scheitern("Aufträge ließen sich nicht einreihen"); return }
        protokoll("USB-Ton: läuft – Interface \(s.interfaceNummer) gegriffen nach \(greifMs) ms (\(versuche) Versuch\(versuche == 1 ? "" : "e")), \(offen) Aufträge unterwegs, \(r) Hz")
        letzteRueckmeldung = CACurrentMediaTime()
        letzteDaten = letzteRueckmeldung; datenWaechter = UsbTonDatenWaechter(); ohneDatenGemeldet = false
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 30, repeating: 30, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.statusMelden() }
        t.resume(); takt = t
        let w = DispatchSource.makeTimerSource(queue: q)
        w.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(50))
        w.setEventHandler { [weak self] in self?.waechterPruefen() }
        w.resume(); waechter = w
        setze(.laeuft)
    }

    // MARK: Aufträge

    private func schicke(_ a: Auftrag) {
        guard let pipe, let ifc, !gestorben, !a.unterwegs, !stopp else { return }
        // Zeitplan prüfen: liegt der nächste Rahmen schon in der Vergangenheit (Rückmeldungen kamen zu spät) oder viel zu weit
        // voraus, neu ansetzen (2 ms voraus). Der Ton fehlt dann so lange wirklich – der Leser blendet weich.
        let jetzt = ifc.__frameNumber(withTime: nil)
        if jetzt > 0 && (naechsterFrame <= jetzt || naechsterFrame > jetzt + UInt64(4 * UsbTon.imFlug * (plan?.msJeAuftrag ?? 1) + 50)) {
            neuAnsaetze += 1; naechsterFrame = jetzt + 2
        }
        for k in 0..<a.n {
            a.liste[k] = IOUSBHostIsochronousTransaction(status: usbIOUngueltig, requestCount: UInt32(a.groesse), offset: UInt32(k * a.groesse),
                                                         completeCount: 0, timeStamp: 0, options: [])
        }
        for versuch in 0..<2 {
            do {
                try pipe.enqueueIORequest(with: a.daten, transactionList: a.liste, transactionListCount: a.n, firstFrameNumber: naechsterFrame, options: []) { [weak self] st, liste in
                    self?.zurueck(a, st, liste)
                }
                naechsterFrame += UInt64(plan?.msJeAuftrag ?? 1)
                offen += 1
                a.unterwegs = true
                einreihFehlerSeit = 0
                return
            } catch {
                let c = Int32(truncatingIfNeeded: (error as NSError).code)
                einreihFehler += 1; letzterEinreihFehler = c
                if usbIOEndgueltig.contains(c) {
                    endgueltigeFehler += 1
                    if endgueltigeFehler >= 3 { gestorben = true; totGrund = "Ton-Interface ist weg (Einreihen: \(usbIOText(c)))" }
                    pruefeTot(); return
                }
                // scheitert jedes Einreihen über 2 s, während nichts mehr unterwegs ist: Pipe unbrauchbar → aufgeben (Rückfall)
                let t0 = CACurrentMediaTime()
                if einreihFehlerSeit == 0 { einreihFehlerSeit = t0 }
                else if t0 - einreihFehlerSeit > 2 && offen <= 0 {
                    gestorben = true; totGrund = "USB-Ton ließ sich 2 s lang nicht einreihen (\(usbIOText(c)))"
                    pruefeTot(); return
                }
                // zu spät/zu früh eingeplant: neu ansetzen (2 ms voraus) und gleich noch einmal
                neuAnsaetze += 1
                let jetzt2 = ifc.__frameNumber(withTime: nil)
                naechsterFrame = c == usbIOZuNeu ? jetzt2 + 2 : max(naechsterFrame, jetzt2 + 2)
                if versuch == 1 && !a.wartet {
                    // nicht gleich aufgeben: in 1 ms erneut
                    a.wartet = true
                    q.asyncAfter(deadline: .now() + 0.001) { [weak self] in a.wartet = false; self?.schicke(a) }
                }
            }
        }
    }

    private func zurueck(_ a: Auftrag, _ st: IOReturn, _ liste: UnsafeMutablePointer<IOUSBHostIsochronousTransaction>) {
        offen = max(0, offen - 1)
        a.unterwegs = false
        if stopp || wartetAufRueckkehr {
            if offen <= 0 && wartetAufRueckkehr { wartetAufRueckkehr = false; alleZurueck.signal() }
            return
        }
        // Interface wird neu eingestellt: Rückläufer nur einsammeln, sobald alle da sind umstellen
        if umstellenSeit > 0 {
            // nicht im Rückruf selbst umstellen (synchrone IOUSBHost-Aufrufe) – gleich danach auf q
            if offen <= 0 { q.async { [weak self] in self?.umstellenAusfuehren() } }
            return
        }
        auftraegeFertig += 1
        let jetzt = CACurrentMediaTime()
        if letzteRueckmeldung > 0 { groessterAbstand = max(groessterAbstand, jetzt - letzteRueckmeldung) }
        letzteRueckmeldung = jetzt
        // Daten zerlegen (auch bei Gesamtfehler: jede Transaktion hat ihren eigenen Status)
        // (Zerleger in seinem Speicherplatz verändern – keine Kopie, keine Speicheranlage je Rückmeldung)
        if zerleger != nil, let aus {
            let basis = UnsafeRawPointer(a.daten.mutableBytes).assumingMemoryBound(to: UInt8.self)
            var n = 0, ts: UInt64 = 0
            var zeitFalsch = 0
            let echtVorher = zerleger!.echteFrames
            for k in 0..<a.n {
                let t = liste[k]
                if t.status == usbIOZuAlt || t.status == usbIOZuNeu { zeitFalsch += 1 }
                // Gesamtstatus „abgebrochen“ und Transaktion nie gelaufen: kein Ton erfinden (Auftrag kommt sofort wieder)
                if st == usbIOAbgebrochen && t.status == usbIOUngueltig { continue }
                n += zerleger!.transaktion(basis + k * a.groesse, status: t.status, bytes: min(Int(t.completeCount), a.groesse), aus: aus + 2 * n, frei: ausKap - n)
                if t.timeStamp != 0 { ts = t.timeStamp }
            }
            if zerleger!.echteFrames > echtVorher {
                letzteDaten = jetzt
                if ohneDatenGemeldet {
                    ohneDatenGemeldet = false
                    protokoll("USB-Ton: Karte schickt wieder Ton" + (neuEingestellt > 0 ? " (nach \(neuEingestellt)× Neu-Einstellen)" : ""))
                }
            }
            // ganzer Auftrag „zu spät/zu früh eingeplant“: Zeitplan neu ansetzen (sonst liefe jeder weitere Auftrag ins Leere)
            if zeitFalsch * 2 > a.n, let ifc { neuAnsaetze += 1; naechsterFrame = max(naechsterFrame, ifc.__frameNumber(withTime: nil) + 2) }
            // Zeitstempel nur für die Ratenmessung; unplausibel (0, Zukunft, älter als 0,1 s) → jetzt
            let jetztT = mach_absolute_time()
            if ts == 0 || ts > jetztT || Double(jetztT - ts) > 0.1 * ticksJeSek { ts = jetztT }
            if n > 0 {
                for k in 0..<(2 * n) { spitze = max(spitze, abs(aus[k])) }
                // Ring: Zeit des Schreibens (wie Netz-/Karten-Eingang) – der Leser rechnet damit, was seitdem „unterwegs“ ist
                senke(aus, n, jetztT)
                if gesamtStart == 0 { gesamtStart = ts }
                if fensterZeit0 == 0 { fensterZeit0 = ts }
                fensterFrames += n; gesamtFrames += n
            }
        }
        if gestorben { pruefeTot(); return }
        schicke(a)
    }

    /// Interface tot (abgemeldet, Pipe unbrauchbar): sobald nichts mehr unterwegs ist, Interface abgeben und einmal scheitern
    /// (main fällt dann auf Core Audio zurück). Nur auf q.
    private func pruefeTot() {
        guard gestorben, offen <= 0, !stopp, !totGemeldet else { return }
        totGemeldet = true
        waechter?.cancel(); waechter = nil
        if let i = ifc { abgeben(i) }
        scheitern(totGrund)
    }

    /// UAC1: Abtastrate per SET_CUR an den Endpunkt (nur wenn er eine Raten-Steuerung hat). Fehler werden nur protokolliert.
    private func rateSetzen(_ i: IOUSBHostInterface, _ s: UsbTonStrom, _ r: Int, protokollieren: Bool) {
        guard s.rateSteuerung else { return }
        let m = NSMutableData(length: 3)!
        let b = m.mutableBytes.assumingMemoryBound(to: UInt8.self)
        b[0] = UInt8(r & 0xff); b[1] = UInt8((r >> 8) & 0xff); b[2] = UInt8((r >> 16) & 0xff)
        let req = IOUSBDeviceRequest(bmRequestType: 0x22, bRequest: 0x01, wValue: 0x0100, wIndex: UInt16(s.endpunkt), wLength: 3)
        var n = 0
        do { try i.__send(req, data: m, bytesTransferred: &n, completionTimeout: 1); if protokollieren { protokoll("USB-Ton: Abtastrate \(r) Hz am Endpunkt gesetzt") } }
        catch { protokoll("USB-Ton: Abtastrate setzen ging nicht (\((error as NSError).localizedDescription)) – lese trotzdem") }
    }

    /// Neu-Einstellen Schritt 1 (nur q): alle Aufträge abbrechen; wenn sie zurück sind (oder nach 1 s) → umstellenAusfuehren
    private func umstellenBeginnen(_ nr: Int) {
        guard let pipe else { return }
        umstellenSeit = CACurrentMediaTime(); umstellenNr = nr
        if offen > 0 { try? pipe.__abort(with: .asynchronous) } else { umstellenAusfuehren() }
    }

    /// Neu-Einstellen Schritt 2 (nur q): Alt 0 → gewählte Alternative, Abtastrate setzen, Pipe neu holen, neuer Zeitplan
    private func umstellenAusfuehren() {
        guard umstellenSeit > 0 else { return }
        umstellenSeit = 0
        guard !stopp, !gestorben, let i = ifc, let s = strom else { return }
        neuEingestellt += 1
        do {
            try i.selectAlternateSetting(0)
            usleep(20_000)
            try i.selectAlternateSetting(Int(s.alt))
        } catch {
            gestorben = true; totGrund = "Ton-Interface ließ sich nicht neu einstellen (\((error as NSError).localizedDescription))"
            pruefeTot(); return
        }
        rateSetzen(i, s, rateWahl, protokollieren: false)
        guard let pp = try? i.copyPipe(withAddress: Int(s.endpunkt)) else {
            gestorben = true; totGrund = String(format: "Endpunkt 0x%02x nach dem Neu-Einstellen nicht offen", s.endpunkt)
            pruefeTot(); return
        }
        pipe = pp
        for a in auftraege { a.unterwegs = false; a.wartet = false }
        naechsterFrame = i.__frameNumber(withTime: nil) + 3
        for a in auftraege { schicke(a) }
        letzteRueckmeldung = CACurrentMediaTime()
        protokoll("USB-Ton: Ton-Interface neu eingestellt (\(umstellenNr). Mal, Alt \(s.alt), \(rateWahl) Hz, \(offen) Aufträge unterwegs)")
    }

    /// Daten-Wächter von vorn (der Direktweg hat einen Eingriff zurückgestellt, z. B. weil gerade gar kein Signal kommt)
    func datenWaechterNeu() { q.async { self.datenWaechter = UsbTonDatenWaechter() } }

    /// USB-Ton endgültig aufgeben → Ton über Core Audio (main fällt beim Zustand .gescheitert zurück). Von jeder Warteschlange.
    func aufgeben(_ grund: String) {
        q.async {
            guard !self.stopp, !self.totGemeldet else { return }
            self.gestorben = true; self.totGrund = grund
            if let pipe = self.pipe, self.offen > 0 { try? pipe.__abort(with: .asynchronous) }
            self.pruefeTot()
        }
    }

    /// alle 0,5 s: kommen keine Rückmeldungen mehr (Controller hat die Aufträge verloren, Zeitplan hängt), Aufträge
    /// abbrechen – sie kommen als „abgebrochen“ zurück und gehen mit neuem Zeitplan wieder hinaus. Ist nichts unterwegs,
    /// die ruhenden Aufträge neu einreihen. Interface tot und keine Rückmeldung mehr seit 1 s → aufgeben.
    private func waechterPruefen() {
        guard !stopp, !totGemeldet, let pipe else { return }
        let jetzt = CACurrentMediaTime(), still = jetzt - letzteRueckmeldung
        if gestorben {
            if still > 1 && offen > 0 { protokoll("USB-Ton: \(offen) Aufträge kamen nach dem Abmelden nicht zurück"); offen = 0 }
            pruefeTot(); return
        }
        // Neu-Einstellen wartet auf abgebrochene Aufträge: höchstens 1 s, dann ohne sie weiter
        if umstellenSeit > 0 {
            if jetzt - umstellenSeit > 1 {
                if offen > 0 { protokoll("USB-Ton: \(offen) Aufträge kamen beim Neu-Einstellen nicht zurück – stelle trotzdem um"); offen = 0 }
                for a in auftraege { a.unterwegs = false }
                umstellenAusfuehren()
            }
            return
        }
        // Daten-Wächter: Rückmeldungen kommen, aber nur leere Pakete
        switch datenWaechter.pruefe(jetzt: jetzt, letzteDaten: letzteDaten, rueckmeldungFrisch: still < 0.5) {
        case .nichts: break
        case .neuEinstellen(let nr):
            ohneDatenGemeldet = true
            protokoll(String(format: "USB-Ton: Karte schickt seit %.1f s nur leere Pakete (Ton-Engine der Karte steht) – Ton-Interface neu einstellen (%d. Mal, ohne Karten-Neustart)", jetzt - letzteDaten, nr))
            umstellenBeginnen(nr)
            return
        case .weiter:
            ohneDatenGemeldet = true
            protokoll(String(format: "USB-Ton: auch nach %d× Neu-Einstellen seit %.1f s nur leere Pakete – Direktweg übernimmt (Interface neu greifen, sonst Karte neu starten)", datenWaechter.versuche, jetzt - letzteDaten))
            if let f = ohneDaten { DispatchQueue.global(qos: .userInitiated).async { f() } }
        }
        if offen > 0 && still > 0.5 && jetzt - letzterNeustartWaechter > 1 {
            letzterNeustartWaechter = jetzt; waechterNeustarts += 1
            protokoll(String(format: "USB-Ton: seit %.0f ms keine Rückmeldung (%d unterwegs) – Aufträge abbrechen und neu ansetzen (%d. Mal)", still * 1000, offen, waechterNeustarts))
            try? pipe.__abort(with: .asynchronous)
        } else if offen <= 0 {
            for a in auftraege where !a.unterwegs && !a.wartet { schicke(a) }
        }
    }

    /// alle 30 s: „USB-Ton: Pakete …, Fehler …, längste Lücke … ms“
    private func statusMelden() {
        guard zerleger != nil, let p = plan else { return }
        let c = zerleger!.zaehlerHolen()
        let r = rate
        let ms = { (f: Int) in String(format: "%.1f", Double(f) / r * 1000) }
        // gemessene Rate der Karte über die USB-Zeitstempel (mach-Zeit) – Abweichung zur Mac-Uhr in ppm
        var rateText = "–"
        let jetzt = mach_absolute_time()
        if fensterZeit0 > 0, jetzt > fensterZeit0 {
            let s = Double(jetzt - fensterZeit0) * machNsJeTick / 1e9
            if s > 1 { let hz = Double(fensterFrames) / s; rateText = String(format: "%.1f Hz (%+.0f ppm)", hz, (hz / r - 1) * 1e6) }
        }
        fensterZeit0 = jetzt; fensterFrames = 0
        let arten = c.arten.sorted { $0.value > $1.value }.prefix(3).map { "\(usbIOText($0.key)) ×\($0.value)" }.joined(separator: ", ")
        protokoll("USB-Ton: Pakete \(c.pakete) (leer \(c.leer), krumm \(c.krumm)), Fehler \(c.fehler)" + (c.fehlerMitDaten > 0 ? " (davon mit Daten \(c.fehlerMitDaten))" : "")
                  + (arten.isEmpty ? "" : " [\(arten)]") + ", Lücken \(c.luecken), längste Lücke \(ms(c.laengste)) ms, eingefügt \(ms(c.eingefuegt)) ms, echt \(c.echt) Frames"
                  + ", Karte \(rateText), Aufträge \(auftraegeFertig) (\(p.msJeAuftrag) ms, \(offen) unterwegs), längster Abstand der Rückmeldungen \(String(format: "%.1f", groessterAbstand * 1000)) ms"
                  + ", Neuansätze \(neuAnsaetze), Einreih-Fehler \(einreihFehler)" + (einreihFehler > 0 ? " (zuletzt \(usbIOText(letzterEinreihFehler)))" : "")
                  + ", Wächter-Neustarts \(waechterNeustarts)" + (neuEingestellt > 0 ? ", neu eingestellt \(neuEingestellt)" : "") + ", Spitze \(String(format: "%.3f", spitze))"
                  + (c.pakete == 0 && c.leer > 0 ? " – NUR LEERE PAKETE (kein Ton von der Karte)" : ""))
        groessterAbstand = 0; neuAnsaetze = 0; einreihFehler = 0; spitze = 0
    }
}

// MARK: - Lesefreundliche Beschreibung ohne die Karte anzufassen (--usbton-beschreibung)

/// liest nur die Konfigurations-Beschreibung, die macOS schon im Speicher hat (kein Öffnen, nichts an die Karte)
func usbTonBeschreibungZeigen() {
    let z = DirektZiel.ultra21
    guard let k = karteKonfiguration(z) else { print("Live Gamer Ultra 2.1 nicht gefunden"); return }
    print("Konfiguration: \(k.count) Bytes")
    var hex = ""
    for (n, b) in k.enumerated() { hex += String(format: "%02x", b); hex += (n % 32 == 31) ? "\n" : " " }
    print(hex)
    let alle = UsbTonBeschreibung.lies(k)
    for s in alle { print("  " + s.text) }
    if let (s, r) = UsbTonBeschreibung.waehle(alle) { print("Gewählt: Interface \(s.interfaceNummer) Alt \(s.alt), \(r) Hz") }
    else { print("Nicht nutzbar: " + UsbTonBeschreibung.grund(alle)) }
}

// MARK: - Prüfstand ohne Karte (--usbton-test)

func usbTonTestLaufen() {
    setvbuf(stdout, nil, _IOLBF, 0)
    var ok = true
    func pruefe(_ b: Bool, _ t: String) { print((b ? "OK    " : "FEHLER ") + t); if !b { ok = false } }

    // 1) Beschreibungen: nachgebaute Karte (UAC1, zwei AudioStreaming-Interfaces, je Alt 0 ohne / Alt 1 mit Endpunkt)
    func asInterface(_ nr: UInt8, ep: UInt8) -> [UInt8] {
        [9, 4, nr, 0, 0, 1, 2, 0, 0,                                  // Alt 0: keine Endpunkte
         9, 4, nr, 1, 1, 1, 2, 0, 0,                                  // Alt 1
         7, 0x24, 1, 3, 1, 1, 0,                                      // AS_GENERAL: Terminal 3, PCM
         11, 0x24, 2, 1, 2, 2, 16, 1, 0x80, 0xbb, 0x00,               // FORMAT_TYPE I: 2 Kanäle, 2 Byte, 16 Bit, 48000
         9, 5, ep, 0x05, 28, 0, 1, 0, 0,                              // isochron asynchron IN, 28 B, bInterval 1
         6, 0x30, 0, 0, 28, 0,                                        // SuperSpeed-Begleiter
         7, 0x25, 1, 0, 0, 0, 0]                                      // CS_ENDPOINT: keine Ratensteuerung
    }
    let ac: [UInt8] = [9, 4, 2, 0, 0, 1, 1, 0, 0, 10, 0x24, 1, 0, 1, 30, 0, 2, 3, 4]
    let video: [UInt8] = [9, 4, 0, 0, 1, 0x0e, 2, 0, 0, 7, 5, 0x82, 2, 0, 4, 0]
    var konf: [UInt8] = [9, 2, 0, 0, 5, 1, 0, 0x80, 50] + video + ac + asInterface(3, ep: 0x83) + asInterface(4, ep: 0x86)
    konf[2] = UInt8(konf.count & 0xff); konf[3] = UInt8(konf.count >> 8)
    let alle = UsbTonBeschreibung.lies(konf)
    pruefe(alle.count == 2 && alle.map(\.endpunkt) == [0x83, 0x86], "Beschreibung: 2 Ton-Ströme mit Endpunkt 0x83/0x86 erkannt (\(alle.map { String(format: "%02x", $0.endpunkt) }))")
    if let s = alle.first {
        pruefe(s.uac == 1 && s.kanaele == 2 && s.bytesJeProbe == 2 && s.bits == 16 && s.raten == [48000] && s.sync == 1 && s.maxPaket == 28 && s.ssBytesJeIntervall == 28,
               "Beschreibung: " + s.text)
    }
    let w = UsbTonBeschreibung.waehle(alle)
    pruefe(w?.strom.interfaceNummer == 3 && w?.strom.alt == 1 && w?.rate == 48000, "Wahl: kleinstes Interface (3), Alt 1, 48 kHz")
    pruefe(UsbTonBeschreibung.waehle(alle, interface: 4)?.strom.endpunkt == 0x86, "Wahl: gewünschtes Interface 4 → Endpunkt 0x86")
    var uac2 = konf
    for i in 0..<uac2.count - 8 where uac2[i] == 9 && uac2[i + 1] == 4 && uac2[i + 5] == 1 && uac2[i + 6] == 2 { uac2[i + 7] = 0x20 }
    let a2 = UsbTonBeschreibung.lies(uac2)
    pruefe(UsbTonBeschreibung.waehle(a2) == nil && UsbTonBeschreibung.grund(a2).contains("Class 2"), "UAC2 → nicht nutzbar, Rückfall auf Core Audio („\(UsbTonBeschreibung.grund(a2))“)")
    // 44,1 + 48 kHz mit Ratensteuerung, 24 Bit
    var konf24: [UInt8] = [9, 2, 0, 0, 1, 1, 0, 0x80, 50, 9, 4, 1, 1, 1, 1, 2, 0, 0, 7, 0x24, 1, 3, 1, 1, 0,
                           14, 0x24, 2, 1, 2, 3, 24, 2, 0x44, 0xac, 0x00, 0x80, 0xbb, 0x00, 9, 5, 0x81, 0x0d, 0x24, 0x01, 4, 0, 0, 7, 0x25, 1, 1, 0, 0, 0]
    konf24[2] = UInt8(konf24.count)
    let a24 = UsbTonBeschreibung.lies(konf24)
    pruefe(a24.first.map { $0.raten == [44100, 48000] && $0.bytesJeProbe == 3 && $0.rateSteuerung && $0.sync == 3 && $0.maxPaket == 292 && $0.zusatzTransaktionen == 0 } ?? false,
           "Beschreibung 24 Bit, 44,1/48 kHz, Ratensteuerung: " + (a24.first?.text ?? "–"))

    // 2) Zeitplan
    let p1 = UsbTonPlan.berechne(geschwindigkeit: 4, bInterval: 1, bytesJeIntervall: 28, wunschMs: 2)
    pruefe(p1.transaktionen == 16 && p1.msJeAuftrag == 2 && p1.usJeTransaktion == 125, "Plan SuperSpeed bInterval 1: 16 Transaktionen à 125 µs = 2 ms")
    let p2 = UsbTonPlan.berechne(geschwindigkeit: 2, bInterval: 4, bytesJeIntervall: 196, wunschMs: 2)
    pruefe(p2.transaktionen == 2 && p2.usJeTransaktion == 1000, "Plan High Speed bInterval 4: 2 Transaktionen à 1 ms")
    let p3 = UsbTonPlan.berechne(geschwindigkeit: 2, bInterval: 5, bytesJeIntervall: 400, wunschMs: 3)
    pruefe(p3.transaktionen == 2 && p3.msJeAuftrag == 4, "Plan bInterval 5 (2 ms): 3 ms Wunsch → 4 ms, 2 Transaktionen")
    let p4 = UsbTonPlan.berechne(geschwindigkeit: 1, bInterval: 1, bytesJeIntervall: 196, wunschMs: 2)
    pruefe(p4.transaktionen == 2 && p4.usJeTransaktion == 1000, "Plan Full Speed: 1 Transaktion je ms")

    // 3) Zerleger mit künstlichen Paketen
    let puf = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096); defer { puf.deallocate() }
    let aus = UnsafeMutablePointer<Float>.allocate(capacity: 8192); defer { aus.deallocate() }
    var phase = 0
    func sinus(_ i: Int) -> Int16 { Int16(16000 * sin(Double(i) * 2 * .pi * 440 / 48000)) }
    /// n Frames Stereo 16 Bit (links Sinus, rechts −Sinus) in den Puffer
    func fuelle(_ n: Int) -> Int {
        for k in 0..<n {
            let v = sinus(phase + k), u = UInt16(bitPattern: v), m = UInt16(bitPattern: v == Int16.min ? Int16.max : -v)
            puf[4 * k] = UInt8(u & 0xff); puf[4 * k + 1] = UInt8(u >> 8); puf[4 * k + 2] = UInt8(m & 0xff); puf[4 * k + 3] = UInt8(m >> 8)
        }
        phase += n
        return n * 4
    }
    var z = UsbTonZerleger(kanaele: 2, bytesJeProbe: 2, rate: 48000, usJeTransaktion: 125)
    var n = 0
    for _ in 0..<8 { n += z.transaktion(puf, status: usbIOErfolg, bytes: fuelle(6), aus: aus + 2 * n, frei: 4096 - n) }
    let wert = aus[2 * 47], soll = Float(sinus(47)) / 32768
    pruefe(n == 48 && abs(wert - soll) < 1e-6 && abs(aus[2 * 47 + 1] + soll) < 1e-4, "Zerleger: 8 saubere Pakete à 6 Frames → 48 Frames, Werte stimmen (L \(wert), R \(aus[2 * 47 + 1]))")
    // asynchroner Takt: 5 und 7 Frames, Unterlauf-Status mit Daten
    n = 0
    n += z.transaktion(puf, status: usbIOErfolg, bytes: fuelle(5), aus: aus + 2 * n, frei: 4096 - n)
    n += z.transaktion(puf, status: usbIOErfolg, bytes: fuelle(7), aus: aus + 2 * n, frei: 4096 - n)
    n += z.transaktion(puf, status: usbIOUnterlauf, bytes: fuelle(5), aus: aus + 2 * n, frei: 4096 - n)
    pruefe(n == 17 && z.fehler == 0 && z.eingefuegt == 0, "Zerleger: kurze/lange Pakete (5/7) und kIOReturnUnderrun mit Daten sind normal → 17 Frames, keine Lücke")
    // leeres Paket ohne Fehler
    let vorLeer = z.leer
    n = z.transaktion(puf, status: usbIOErfolg, bytes: 0, aus: aus, frei: 4096)
    pruefe(n == 0 && z.leer == vorLeer + 1 && z.eingefuegt == 0, "Zerleger: leeres Paket ohne Fehler → nichts eingefügt")
    // krumme Byte-Zahl
    let vorKrumm = z.krumm
    n = z.transaktion(puf, status: usbIOErfolg, bytes: fuelle(6) + 2, aus: aus, frei: 4096)
    pruefe(n == 6 && z.krumm == vorKrumm + 1, "Zerleger: 26 Bytes → 6 Frames, als krumm gezählt")
    // einzelnes Fehlerpaket (transaction error) mitten im Sinus: 6 Frames Ersatz, danach weiches Einblenden, kein Sprung
    _ = z.zaehlerHolen()
    n = 0
    for _ in 0..<20 { n += z.transaktion(puf, status: usbIOErfolg, bytes: fuelle(6), aus: aus + 2 * n, frei: 4096 - n) }
    let vorFehler = n
    n += z.transaktion(puf, status: usbIOAntwortetNicht, bytes: 0, aus: aus + 2 * n, frei: 4096 - n)
    phase += 6   // die Karte hat diese 6 Frames wirklich nicht geliefert
    for _ in 0..<20 { n += z.transaktion(puf, status: usbIOErfolg, bytes: fuelle(6), aus: aus + 2 * n, frei: 4096 - n) }
    var groessterSchritt: Float = 0, normalSchritt: Float = 0
    for k in 1..<n { let d = abs(aus[2 * k] - aus[2 * k - 2]); if k > vorFehler - 2 && k < vorFehler + 40 { groessterSchritt = max(groessterSchritt, d) } else { normalSchritt = max(normalSchritt, d) } }
    let c1 = z.zaehlerHolen()
    pruefe(n == 246 && c1.fehler == 1 && c1.eingefuegt == 6 && c1.laengste == 6 && c1.luecken == 1,
           "Zerleger: 1 Fehlerpaket (0xe00002ed) → genau 6 Frames (0,125 ms) eingefügt, Strom läuft weiter (\(n) Frames)")
    pruefe(groessterSchritt < max(0.2, normalSchritt * 4), String(format: "Zerleger: Lücke weich (größter Schritt %.3f, normal %.3f) – kein Knacks", groessterSchritt, normalSchritt))
    // Fehler mit Daten: Daten verwerfen
    n = z.transaktion(puf, status: usbIOUeberlauf, bytes: fuelle(6), aus: aus, frei: 4096)
    let c2 = z.zaehlerHolen()
    pruefe(n == 6 && c2.fehlerMitDaten == 1 && c2.eingefuegt == 6, "Zerleger: Fehler mit Daten (Überlauf) → Daten verworfen, 6 Frames Ersatz")
    // Fehlerserie 5 ms (40 Pakete) → 240 Frames Ersatz, abgeklungen
    for _ in 0..<5 { _ = z.transaktion(puf, status: usbIOErfolg, bytes: fuelle(6), aus: aus, frei: 4096) }
    n = 0
    for _ in 0..<40 { n += z.transaktion(puf, status: usbIOAntwortetNicht, bytes: 0, aus: aus + 2 * n, frei: 4096 - n) }
    let rest = abs(aus[2 * (n - 1)])
    for _ in 0..<3 { _ = z.transaktion(puf, status: usbIOErfolg, bytes: fuelle(6), aus: aus, frei: 4096) }
    let c3 = z.zaehlerHolen()
    pruefe(n == 240 && c3.laengste == 240 && c3.fehler == 40 && rest < 1e-3, String(format: "Zerleger: 40 Fehlerpakete (5 ms) → 240 Frames, längste Lücke 5,0 ms, Ersatz auf %.5f abgeklungen", rest))
    // Bruchteile: 44,1 kHz → 5,5125 Frames je Paket
    var z44 = UsbTonZerleger(kanaele: 2, bytesJeProbe: 2, rate: 44100, usJeTransaktion: 125)
    n = 0
    for _ in 0..<80 { n += z44.transaktion(puf, status: usbIOAntwortetNicht, bytes: 0, aus: aus + 2 * n, frei: 4096 - n) }
    pruefe(n == 441, "Zerleger: 80 fehlende Pakete bei 44,1 kHz → 441 Frames (Bruchteile gesammelt, \(n))")
    // Platzgrenze
    n = z.transaktion(puf, status: usbIOErfolg, bytes: fuelle(6), aus: aus, frei: 3)
    pruefe(n == 3, "Zerleger: hält die Platzgrenze ein (3 von 6 Frames)")
    // Mono 24 Bit
    var zm = UsbTonZerleger(kanaele: 1, bytesJeProbe: 3, rate: 48000, usJeTransaktion: 1000)
    puf[0] = 0x00; puf[1] = 0x00; puf[2] = 0x40     // +0,5
    puf[3] = 0x00; puf[4] = 0x00; puf[5] = 0xc0     // −0,5
    n = zm.transaktion(puf, status: usbIOErfolg, bytes: 6, aus: aus, frei: 100)
    pruefe(n == 2 && abs(aus[0] - 0.5) < 1e-6 && aus[1] == aus[0] && abs(aus[2] + 0.5) < 1e-6, "Zerleger: Mono 24 Bit → beide Seiten gleich, Werte ±0,5")

    // 4) Ende zu Ende: USB-Quelle (Karte +60 ppm, Aufträge à 2 ms mit bis zu 1,5 ms Verspätung, Einzelfehler und alle 7 s eine
    //    Fehlerserie von 3 ms) → Ring → AusgabeLeser (512er Abruf). Erwartung: keine Aussetzer, Lücken nur als kurzer Ersatz.
    do {
        let rate = 48000.0, tick = 1e9 / machNsJeTick, start = 1_000_000_000.0
        let r = Ring(frames: Int(rate))
        let leser = AusgabeLeser(ring: r, rate: rate, reserve: Int(rate * 0.006), netz: false, eingangPuffer: 96)
        let l = UnsafeMutablePointer<Float>.allocate(capacity: 512), rr = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        defer { l.deallocate(); rr.deallocate() }
        var zz = UsbTonZerleger(kanaele: 2, bytesJeProbe: 2, rate: rate, usJeTransaktion: 125)
        var gen = SystemRandomNumberGenerator()
        var tAus = 0.0, tAuftrag = 0.0, kartenFrame = 0.0, fehlerSerieBis = -1.0, naechsteSerie = 7.0
        var ankunft: [(Double, Double)] = []      // (Ankunft, Ende des Auftrags in Kartenzeit)
        let ppm = 60.0
        var eingefuegt = 0, fehlerN = 0, folge = 0, laengsteFolge = 0
        phase = 0
        while tAus < 60 {
            let tNaechst = tAus + 512 / rate
            // Aufträge, die bis dahin fertig sind, „kommen an“ (mit Verspätung 0…1,5 ms)
            while tAuftrag + 0.002 <= tNaechst {
                tAuftrag += 0.002
                ankunft.append((tAuftrag + Double.random(in: 0...0.0015, using: &gen), tAuftrag))
            }
            ankunft.sort { $0.0 < $1.0 }
            while let a = ankunft.first, a.0 <= tNaechst {
                ankunft.removeFirst()
                var n = 0
                for k in 0..<16 {
                    let tk = a.1 - 0.002 + Double(k) * 0.000125
                    if tk >= naechsteSerie { fehlerSerieBis = tk + 0.003; naechsteSerie += 7 }
                    // Karte: 48000 × (1 + ppm) Frames/s, Pakete 5/6/7 Frames (asynchron)
                    let soll = (tk + 0.000125) * rate * (1 + ppm / 1e6)
                    let fr = Int(soll) - Int(kartenFrame); kartenFrame = Double(Int(soll))
                    let fehlt = tk < fehlerSerieBis || Int.random(in: 0..<2000, using: &gen) == 0
                    folge = fehlt ? folge + 1 : 0; laengsteFolge = max(laengsteFolge, folge)
                    if fehlt { fehlerN += 1; phase += fr; n += zz.transaktion(puf, status: usbIOAntwortetNicht, bytes: 0, aus: aus + 2 * n, frei: 4096 - n) }
                    else { n += zz.transaktion(puf, status: usbIOErfolg, bytes: fuelle(fr), aus: aus + 2 * n, frei: 4096 - n) }
                }
                // wie TonwegKern.usbSchreiben
                ringSchreibeStereo(r, aus, n, zeit: Int(start + a.0 * tick))
            }
            tAus = tNaechst
            _ = leser.fuelle(l, rr, 512, jetzt: Int(start + tAus * tick))
        }
        let c = zz.zaehlerHolen(); eingefuegt = c.eingefuegt
        let u = r.unterlaeufe.load(ordering: .relaxed)
        print(String(format: "USB-Ton-Simulation: %d Fehlerpakete, %.1f ms Ersatz eingefügt, längste Lücke %.1f ms, Vorlauf %.1f ms, Aussetzer %d, Gleichlauf %d ppm",
                     fehlerN, Double(eingefuegt) / rate * 1000, Double(c.laengste) / rate * 1000, Double(r.fuellung.load(ordering: .relaxed)) / rate * 1000, u, r.gleichlaufPPM.load(ordering: .relaxed)))
        pruefe(u == 0, "USB-Ton-Simulation: 60 s mit Einzelfehlern und 3-ms-Fehlerserien → keine Aussetzer (\(u))")
        pruefe(c.laengste == laengsteFolge * 6, "USB-Ton-Simulation: längste Lücke genau so lang wie die längste Folge fehlender Pakete (\(laengsteFolge) × 125 µs = \(String(format: "%.3f", Double(c.laengste) / rate * 1000)) ms)")
        pruefe(abs(r.gleichlaufPPM.load(ordering: .relaxed) - 60) < 400, "USB-Ton-Simulation: Gleichlauf-Regelung bleibt ruhig bei +60 ppm Kartenuhr (Umrechnung zuletzt \(r.gleichlaufPPM.load(ordering: .relaxed)) ppm, Grenze ±400)")
    }
    // 5) Selbstheilung (1.12.): Daten-Wächter, Standbild-Wächter, Reserve-Regler am Anschlag
    for (b, t) in selbstheilungSelbsttest() { pruefe(b, t) }
    for (b, t) in fortnite120Selbsttest() { pruefe(b, t) }
    // Direktweg-Bild: Leseaufträge (Plan) und Übertragungsmessung je Bild (29.11. abends) – teilt sich den Bulk-Bus mit dem Ton
    for (b, t) in direktLeseSelbsttest() { pruefe(b, t) }
    for (b, t) in direktWahlSelbsttest() { pruefe(b, t) }
    print(ok ? "ERGEBNIS: ALLE USB-TON-PRÜFUNGEN BESTANDEN" : "ERGEBNIS: FEHLER")
    exit(ok ? 0 : 1)
}

// MARK: - Prüfstand Selbstheilung (1.12., Teil von --usbton-test)

/// Nachgestellt aus dem Log vom 1.12.: USB-Ton liefert nur leere Pakete; Karte stockt 856 ms und schickt danach ein Standbild;
/// Reserve-Regler im 4K-Vollbild mit gekapptem Vorlauf.
func selbstheilungSelbsttest() -> [(Bool, String)] {
    var e: [(Bool, String)] = []
    // a) Daten-Wächter: nur leere Pakete ab Start, Rückmeldungen laufen
    do {
        var w = UsbTonDatenWaechter()
        var schritte: [(Double, UsbTonDatenWaechter.Schritt)] = []
        var t = 0.0
        while t <= 12 { let s = w.pruefe(jetzt: t, letzteDaten: 0, rueckmeldungFrisch: true); if s != .nichts { schritte.append((t, s)) }; t += 0.5 }
        let soll: [UsbTonDatenWaechter.Schritt] = [.neuEinstellen(1), .neuEinstellen(2), .weiter]
        e.append((schritte.map(\.1) == soll && schritte.first!.0 == 1.5 && schritte[1].0 == 4.5 && schritte[2].0 == 7.5,
                  "USB-Ton-Daten-Wächter: nur leere Pakete → Neu-Einstellen bei 1,5 s und 4,5 s, danach einmal an den Direktweg (7,5 s), dann Ruhe (\(schritte.map { "\($0.0) s" }))"))
        // Ton läuft normal: nie ein Schritt
        var g = UsbTonDatenWaechter(); var still = true
        t = 0; while t <= 60 { if g.pruefe(jetzt: t, letzteDaten: t - 0.002, rueckmeldungFrisch: true) != .nichts { still = false }; t += 0.5 }
        e.append((still, "USB-Ton-Daten-Wächter: Ton läuft (Daten alle 2 ms) → 60 s lang kein Eingriff"))
        // Rückmeldungen stehen (anderer Wächter zuständig): kein Neu-Einstellen
        var r = UsbTonDatenWaechter()
        e.append((r.pruefe(jetzt: 5, letzteDaten: 0, rueckmeldungFrisch: false) == .nichts, "USB-Ton-Daten-Wächter: ohne Rückmeldungen greift er nicht ein (Stillstands-Wächter ist zuständig)"))
        // Neu-Einstellen hilft (Daten kommen ab 2 s), nach 25 s wieder leer → wieder ab Stufe 1
        var h = UsbTonDatenWaechter()
        _ = h.pruefe(jetzt: 1.5, letzteDaten: 0, rueckmeldungFrisch: true)
        t = 2; while t <= 27 { _ = h.pruefe(jetzt: t, letzteDaten: t, rueckmeldungFrisch: true); t += 0.5 }
        let neu = h.pruefe(jetzt: 29, letzteDaten: 27, rueckmeldungFrisch: true)
        e.append((neu == .neuEinstellen(1), "USB-Ton-Daten-Wächter: nach 20 s mit Ton gilt die Karte als gesund – neuer Ausfall beginnt wieder bei Stufe 1 (\(neu))"))
    }
    // b) Standbild-Wächter: Log 14:22:46 – 856 ms Pause, danach 30 Bilder/s, fast alle gleich
    do {
        var w = StandbildWaechter()
        var t = 100.0, schritte: [(Double, StandbildWaechter.Schritt)] = []
        // vorher normales Spiel (jedes 2. Bild neu): nichts
        for k in 0..<300 { let s = w.bild(gleichWieVorher: k % 2 == 1, jetzt: t); if s != .nichts { schritte.append((t, s)) }; t += 1.0 / 30 }
        e.append((schritte.isEmpty && !w.beobachtet, "Standbild-Wächter: ohne Aussetzer kein Eingriff, auch bei vielen gleichen Bildern"))
        // Pausenmenü ohne Aussetzer (alle Bilder gleich): nichts
        var p = StandbildWaechter(); var pausenEingriff = false
        for _ in 0..<600 { if p.bild(gleichWieVorher: true, jetzt: t) != .nichts { pausenEingriff = true }; t += 1.0 / 30 }
        e.append((!pausenEingriff, "Standbild-Wächter: Pausenmenü (20 s nur gleiche Bilder) ohne Aussetzer → kein Eingriff"))
        // kurze Pause (100 ms) zählt nicht
        w.pause(0.1, jetzt: t)
        e.append((!w.beobachtet, "Standbild-Wächter: 100 ms Pause ist kein Aussetzer"))
        // Aussetzer 856 ms, danach Standbild (1 neues Bild je Sekunde)
        w.pause(0.856, jetzt: t)
        var n = 0
        func lauf(_ sek: Double) { let ende = t + sek; while t < ende { n += 1; let s = w.bild(gleichWieVorher: n % 30 != 0, jetzt: t); if s != .nichts { schritte.append((t, s)) }; t += 1.0 / 30 } }
        lauf(5)
        e.append((schritte.map(\.1) == [.stromNeu], "Standbild-Wächter: 856 ms Aussetzer, danach fast nur gleiche Bilder → nach 4 s Bildstrom neu (Stufe 1) (\(schritte.map(\.1)))"))
        // Strom neu → weiter Standbild: nach 5 s noch NICHT (Log 14:27: Karte fing sich nach 17 s von selbst), erst nach 20 s → Karte neu
        w.nachEingriff(jetzt: t); lauf(5)
        let nach5 = schritte.map(\.1)
        lauf(16)
        e.append((nach5 == [.stromNeu] && schritte.map(\.1) == [.stromNeu, .karteNeu], "Standbild-Wächter: bleibt Standbild → Karte neu anmelden (Stufe 2) erst nach 20 s, nicht schon nach 5 s (\(nach5) → \(schritte.map(\.1)))"))
        // Karte neu → immer noch Standbild → aufgegeben, danach nichts mehr
        w.nachEingriff(jetzt: t); lauf(21)
        w.pause(0.9, jetzt: t); lauf(10)
        e.append((schritte.map(\.1) == [.stromNeu, .karteNeu, .aufgegeben], "Standbild-Wächter: auch danach Standbild → aufgeben (Quelle zeigt wirklich ein Standbild), weitere Aussetzer lösen nichts mehr aus"))
        // nach 2 min Ruhe wieder bereit
        var nn = 0
        let ende = t + 125; while t < ende { nn += 1; _ = w.bild(gleichWieVorher: nn % 2 == 0, jetzt: t); t += 1.0 / 30 }
        w.pause(0.9, jetzt: t); schritte.removeAll(); lauf(5)
        e.append((schritte.map(\.1) == [.stromNeu], "Standbild-Wächter: nach 2 min normalem Bild wieder ab Stufe 1"))
        // Aussetzer, danach normales Spiel → nichts
        var q = StandbildWaechter(); q.pause(0.9, jetzt: 0); var tq = 0.0, eingriff = false, k = 0
        while tq < 6 { k += 1; if q.bild(gleichWieVorher: k % 2 == 0, jetzt: tq) != .nichts { eingriff = true }; tq += 1.0 / 60 }
        e.append((!eingriff && !q.beobachtet, "Standbild-Wächter: Aussetzer, danach bewegtes Bild → kein Eingriff, Beobachtung endet"))
    }
    // c) Stichprobe: gleiche Daten gleich, ein geändertes Feld anders
    do {
        let w = 3840, h = 2160
        let p = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h); defer { p.deallocate() }
        for i in 0..<(w * h) { p[i] = UInt8(truncatingIfNeeded: i &* 31 &+ i / w) }
        let a = bildStichprobe(p, zeile: w, zeilenBytes: w, zeilen: h), b = bildStichprobe(p, zeile: w, zeilenBytes: w, zeilen: h)
        p[(h / 2 + h / 32) * w + w / 2 + w / 32] &+= 1
        for i in 0..<(w * h) where i % 997 == 0 { p[i] &+= 3 }
        let c = bildStichprobe(p, zeile: w, zeilenBytes: w, zeilen: h)
        e.append((a == b && a != c, "Bild-Stichprobe: gleiches Bild → gleich, verändertes Bild → anders"))
        // einfarbig (Schwarz beim HDMI-Neuaushandeln) erkannt, normales Bild nicht; P010-Schwarz (0x1000 je Wert) auch
        let schwarz = UnsafeMutablePointer<UInt16>.allocate(capacity: w * h); defer { schwarz.deallocate() }
        schwarz.initialize(repeating: 0x1000, count: w * h)
        let sp = UnsafeRawPointer(schwarz).assumingMemoryBound(to: UInt8.self)
        let einf = bildEinfarbig(sp, zeile: 2 * w, zeilenBytes: 2 * w, zeilen: h)
        let bunt = bildEinfarbig(p, zeile: w, zeilenBytes: w, zeilen: h)
        e.append((einf && !bunt, "Bild-Stichprobe: einfarbiges Bild (P010-Schwarz) erkannt, normales Bild nicht"))
        // Standbild-Wächter mit lauter schwarzen Bildern nach Aussetzer (gleich = false, weil einfarbig): kein Eingriff
        var sw = StandbildWaechter(); sw.pause(0.9, jetzt: 0); var ts = 0.0, swEingriff = false
        while ts < 25 { if sw.bild(gleichWieVorher: false, jetzt: ts) != .nichts { swEingriff = true }; ts += 1.0 / 120 }
        e.append((!swEingriff, "Standbild-Wächter: schwarze Bilder nach Aussetzer (Quelle handelt HDMI neu aus) → kein Eingriff"))
    }
    // d) Reserve-Regler am Anschlag (Log 1.12. 14:20–14:22: alle 2 s „→ Reserve +2/+3 ms“ ohne Wirkung)
    do {
        var r = AnzeigeNachregler()
        var meldungen = 0
        for _ in 0..<60 {
            r.kappen(0)                                     // Vorlauf schon ohne Zusatz gekappt
            for k in 0..<120 { r.merke(abweichung: k % 3 == 0 ? 0.004 : 0, reserve: k % 3 == 0 ? 0.001 : 0.004, vollbild: true, T: 1.0 / 60) }
            if r.auswerten() != nil { meldungen += 1 }
        }
        e.append((r.extra == 0 && meldungen <= 4, "Reserve-Regler: Vorlauf gekappt, 33 % knapp → keine Schein-Erhöhung, höchstens alle 30 s eine Meldung (\(meldungen) in 2 min, Reserve +\(Int(r.extra * 1000)) ms)"))
        var f = AnzeigeNachregler()
        for k in 0..<120 { f.merke(abweichung: k % 3 == 0 ? 0.004 : 0, reserve: 0.001, vollbild: true, T: 1.0 / 60) }
        let m = f.auswerten()
        e.append((f.extra > 0.0015 && m != nil, "Reserve-Regler: mit Luft unter der Grenze wird weiter erhöht (+\(Int((f.extra * 1000).rounded())) ms)"))
        // Grenze nur für eine Auswertung: einmal kappen(0), danach kein kappen mehr (Verfahren gewechselt) → wieder erhöhbar
        var g = AnzeigeNachregler(); g.kappen(0)
        for _ in 0..<4 { for k in 0..<120 { g.merke(abweichung: k % 3 == 0 ? 0.004 : 0, reserve: 0.001, vollbild: true, T: 1.0 / 60) }; _ = g.auswerten() }
        e.append((g.extra > 0.0015, "Reserve-Regler: alte Grenze 0 bleibt nicht stehen, wenn kappen() nicht mehr kommt (+\(Int((g.extra * 1000).rounded())) ms)"))
    }
    return e
}

// MARK: - Prüfstand Fortnite 120 Hz (1.12., Teil von --usbton-test)

/// Nachgestellt aus dem Log vom 1.12. (Fortnite, Quelle 119,87 Hz): 120-Deckel der Frame-Gen-Automatik, „alle Bilder gleich spät“
/// im Reserve-Regler, Obergrenze der Bereitzeit in der Ankunfts-Glättung.
func fortnite120Selbsttest() -> [(Bool, String)] {
    var e: [(Bool, String)] = []
    // a) Frame-Gen-Automatik: Spiel 60 fps im 120-Hz-Signal → 120; eine kurze Spitze (3 s „teuer“) sperrt 120 nicht mehr
    do {
        var f = FgAuto()
        var t = 0.0
        func sekunde(teuer: Bool) { for _ in 0..<60 { f.spielbild(abstand: 1.0 / 60) }; _ = f.auswerten(jetzt: t, signalHz: 120, bildschirmHz: 120, obergrenze: 120, spaet: 0, gesamt: 60, teuer120: teuer); t += 1 }
        for _ in 0..<10 { sekunde(teuer: false) }
        let auf120 = f.zielHz == 120
        for _ in 0..<3 { sekunde(teuer: true) }
        sekunde(teuer: false)
        e.append((auf120 && f.zielHz == 120 && f.deckel60Bis == 0, "Frame Gen Auto: 60 → 120, Spitze von 3 s „zu teuer“ → kein Deckel (Ziel \(f.zielHz), Deckel bis \(f.deckel60Bis))"))
        // dauerhaft teuer (4 s): Deckel 60 s, danach wieder 120; Aufheben wirkt sofort
        for _ in 0..<4 { sekunde(teuer: true) }
        let gedeckelt = f.deckel60Bis > t - 1
        let dauer = f.deckel60Bis - (t - 1)
        for _ in 0..<3 { sekunde(teuer: false) }
        let zielGedeckelt = f.zielHz
        let auf60 = zielGedeckelt == 60 || zielGedeckelt == 0
        f.deckelAufheben()
        for _ in 0..<6 { sekunde(teuer: false) }
        e.append((gedeckelt && abs(dauer - FgAuto.deckelStart) < 0.01 && auf60 && f.zielHz == 120,
                  String(format: "Frame Gen Auto: 4 s zu teuer → Deckel %.0f s (%@), Ziel danach %d, Aufheben (Moduswechsel/Neustart) → wieder 120 (Ziel %d)", dauer, gedeckelt ? "an" : "aus", zielGedeckelt, f.zielHz)))
        // Wiederholung: höchstens 5 min statt 30
        var g = FgAuto(); t = 0
        func sek(_ teuer: Bool) { for _ in 0..<60 { g.spielbild(abstand: 1.0 / 60) }; _ = g.auswerten(jetzt: t, signalHz: 120, bildschirmHz: 120, obergrenze: 120, spaet: 0, gesamt: 60, teuer120: teuer); t += 1 }
        var laengste = 0.0
        for _ in 0..<8 {
            for _ in 0..<10 { sek(false) }
            while g.zielHz != 120 { sek(false); if t > 100000 { break } }
            for _ in 0..<4 { sek(true) }
            laengste = max(laengste, g.deckel60Bis - (t - 1))
            t = g.deckel60Bis + 1
        }
        e.append((laengste <= FgAuto.deckelHoechst + 0.01, String(format: "Frame Gen Auto: wiederholter Deckel höchstens %.0f s (vorher bis 1800 s)", laengste)))
    }
    // b) Reserve-Regler: alle Bilder ~20 ms zu spät bei 2–3 ms GPU-Reserve (Phase/Warteschlange) → keine Erhöhung
    do {
        var r = AnzeigeNachregler()
        var meldungen = 0
        for runde in 0..<20 {
            for k in 0..<120 { r.merke(abweichung: 0.020 + Double((k + runde) % 7) * 0.0002, reserve: 0.002 + Double(k % 3) * 0.001, vollbild: true, T: 1.0 / 120) }
            if r.auswerten() != nil { meldungen += 1 }
        }
        e.append((r.extra == 0 && meldungen == 0 && r.phasenFolge == 20, "Reserve-Regler: alle Bilder gleich spät (20 ms, Streuung 1,2 ms) → Phasenfehler, Reserve bleibt +0 ms, keine Meldungen (\(meldungen))"))
        // gemischte Verspätung bei knapper Reserve → weiter erhöhen (alter Fall bleibt)
        var m = AnzeigeNachregler()
        for k in 0..<120 { m.merke(abweichung: k % 2 == 0 ? Double(k % 11) * 0.002 : 0, reserve: 0.002, vollbild: true, T: 1.0 / 120) }
        _ = m.auswerten()
        e.append((m.extra > 0.0015, "Reserve-Regler: gemischt späte Bilder bei knapper Reserve → weiterhin erhöht (+\(Int((m.extra * 1000).rounded())) ms)"))
        // Gegenprüfung 1.12.: alle Bilder genau EINEN Takt zu spät (8,3 ms bei 120 Hz, knappe Reserve) = echter Reserve-Mangel → erhöhen
        var t1 = AnzeigeNachregler()
        for k in 0..<120 { t1.merke(abweichung: 0.0085 + Double(k % 5) * 0.0002, reserve: 0.002, vollbild: true, T: 1.0 / 120) }
        _ = t1.auswerten()
        e.append((t1.extra > 0.0015 && t1.phasenFolge == 0, "Reserve-Regler: alle Bilder einen Takt zu spät (8,5 ms) bei knapper Reserve → kein Phasenfehler, erhöht (+\(Int((t1.extra * 1000).rounded())) ms)"))
    }
    // c) Ankunfts-Glättung: Bereitzeit gedeckelt (120 Hz ≤ 4,2 ms statt bis 27,6 ms)
    do {
        let g120 = MetalBild.glattBereitGrenze(quelleHz: 120), g60 = MetalBild.glattBereitGrenze(quelleHz: 60), g30 = MetalBild.glattBereitGrenze(quelleHz: 30)
        e.append((g120 < 0.0042 && g60 <= 0.008 && g30 == 0.008, String(format: "Ankunfts-Glättung: Bereitzeit höchstens %.1f ms (120 Hz) / %.1f ms (60 Hz) / %.1f ms (30 Hz)", g120 * 1000, g60 * 1000, g30 * 1000)))
    }
    return e
}
