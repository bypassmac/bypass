// Karte10 – Direktweg: Bypass liest eine UVC-Capture-Card selbst über USB, an macOS vorbei (echtes 10-Bit-HDR, alle Modi).
// Allgemein für JEDE UVC-Karte mit Bulk-Bildstrom: Formate, Bildgrößen, Intervalle und Farbraum kommen aus den
// USB-Beschreibungen der Karte; der Modus wird passend zum HDMI-Eingang gewählt. Kartenbesonderes (erprobte Karten,
// alte Einstellungsschlüssel, Ton-Name) steht NUR in der Fähigkeiten-Tabelle (KartenFaehigkeiten).
// macOS (UVCAssistant) gibt nur 8-Bit-Formate weiter und hält die Karte exklusiv. Deshalb:
//  1. HDR→SDR-Umrechnung der Karte aus (Realtek-AT-Befehl 0x1f über die Erweiterungseinheit) – nur, wenn die Karte
//     AT-Befehle wirklich beantwortet; sonst ist nur das 10-Bit-Format (P010) echtes HDR
//  2. Karte per Software neu anmelden und das VideoStreaming-Interface öffnen, bevor macOS es greift
//  3. Modus aushandeln (PROBE/COMMIT), Bulk-Daten selbst lesen und zu Bildern zusammensetzen
// Beim Beenden: Interface frei, neu anmelden (macOS bekommt die Karte zurück), Umrechnung wieder an.
import Foundation
import IOKit
import IOKit.usb
import IOKit.usb.IOUSBLib
import CoreMedia
import CoreVideo
import QuartzCore
import VideoToolbox

// MARK: - Fähigkeiten-Tabelle (einziger Ort für kartenbezogenes Wissen)

/// Was Bypass über eine bestimmte Karte fest weiß. Alles andere liest der Direktweg aus der Karte selbst.
struct KartenFaehigkeit {
    let vid: Int, pid: Int, name: String
    /// im Direktweg erprobt (sonst läuft er als Versuch)
    let erprobt: Bool
    /// alte Einstellungsschlüssel ohne Kennung („direktweg“, „hdr10“, „direktModus“) – nur die erste erprobte Karte
    let alteSchluessel: Bool
    /// Direktweg standardmäßig an
    let direktStandard: Bool
    /// Ton direkt über USB (usbton.swift) standardmäßig an
    let usbTonStandard: Bool
    /// Namensteil des Tongeräts der Karte bei macOS
    let tonStamm: String
    /// beantwortet erprobt AT-Befehle (sonst wird beim Start erst nachgefragt, ob die Karte antwortet)
    let atErprobt: Bool
}

enum KartenFaehigkeiten {
    static let tabelle: [KartenFaehigkeit] = [
        KartenFaehigkeit(vid: 0x07CA, pid: 0x2553, name: "Live Gamer Ultra 2.1", erprobt: true, alteSchluessel: true,
                         direktStandard: true, usbTonStandard: true, tonStamm: "Live Gamer", atErprobt: true),
    ]
    static func fuer(vid: Int, pid: Int) -> KartenFaehigkeit? { tabelle.first { $0.vid == vid && $0.pid == pid } }
}

/// Karte des Direktwegs: Hersteller- und Gerätenummer (USB), Name für Meldungen
struct DirektZiel: Equatable {
    let vid: Int, pid: Int, name: String
    var kennung: String { String(format: "%04x:%04x", vid, pid) }
    /// Eintrag der Fähigkeiten-Tabelle (nil = unbekannte UVC-Karte, läuft als Versuch)
    var faehigkeit: KartenFaehigkeit? { KartenFaehigkeiten.fuer(vid: vid, pid: pid) }
    /// Karte mit den alten Einstellungsschlüsseln (Name bleibt für bestehende Aufrufer; kommt aus der Tabelle)
    var istUltra21: Bool { faehigkeit?.alteSchluessel == true }
    /// im Direktweg erprobt
    var erprobt: Bool { faehigkeit?.erprobt == true }
    /// Namensteil des Tongeräts bei macOS
    var tonStamm: String { faehigkeit?.tonStamm ?? name }
    /// erste Karte der Tabelle (Standard für alte Aufrufer)
    static let ultra21: DirektZiel = { let f = KartenFaehigkeiten.tabelle[0]; return DirektZiel(vid: f.vid, pid: f.pid, name: f.name) }()
    /// alle Karten der Tabelle
    static var bekannte: [DirektZiel] { KartenFaehigkeiten.tabelle.map { DirektZiel(vid: $0.vid, pid: $0.pid, name: $0.name) } }
}
/// die Karte, die AT-Befehle und Beschreibungen gerade meinen (setzt der laufende Direktweg)
var direktZielJetzt = DirektZiel.ultra21

// IOKit-Plugin-UUIDs (in Swift nicht als Konstanten verfügbar)
private let kUserClientInterface = CFUUIDGetConstantUUIDWithBytes(nil, 0x2d, 0x97, 0x86, 0xc6, 0x9e, 0xf3, 0x11, 0xd4, 0xad, 0x51, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61)!
private let kUserClientDevice = CFUUIDGetConstantUUIDWithBytes(nil, 0x9d, 0xc7, 0xb7, 0x80, 0x9e, 0xc0, 0x11, 0xd4, 0xa5, 0x4f, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61)!
private let kPlugIn = CFUUIDGetConstantUUIDWithBytes(nil, 0xc2, 0x44, 0xe8, 0x58, 0x10, 0x9c, 0x11, 0xd4, 0x91, 0xd4, 0x00, 0x50, 0xe4, 0xc6, 0x42, 0x6f)!
private let kIfc942 = CFUUIDGetConstantUUIDWithBytes(nil, 0x87, 0x52, 0x66, 0x3b, 0xc0, 0x7b, 0x4b, 0xae, 0x95, 0x84, 0x22, 0x03, 0x2f, 0xab, 0x9c, 0x5a)!
private let kDev942 = CFUUIDGetConstantUUIDWithBytes(nil, 0x56, 0xad, 0x08, 0x9d, 0x87, 0x8d, 0x4b, 0xea, 0xa1, 0xf5, 0x2c, 0x8d, 0xc4, 0x3e, 0x8a, 0x98)!

typealias IfcRef = UnsafeMutablePointer<UnsafeMutablePointer<IOUSBInterfaceInterface942>>
typealias DevRef = UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface942>>

/// USB-Fehler, nach denen das geöffnete Interface tot ist (Karte hat sich neu angemeldet oder ist weg)
let rcKeinGeraet = IOReturn(bitPattern: 0xe00002c0)      // kIOReturnNoDevice
let rcNichtAngeschlossen = IOReturn(bitPattern: 0xe00002d9) // kIOReturnNotAttached
let rcAntwortetNicht = IOReturn(bitPattern: 0xe00002ed)   // kIOReturnNotResponding
func geraetIstWeg(_ r: IOReturn) -> Bool { r == rcKeinGeraet || r == rcNichtAngeschlossen || r == rcAntwortetNicht }

func dienste(_ klasse: String) -> [io_service_t] {
    var it: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(klasse), &it) == KERN_SUCCESS else { return [] }
    defer { IOObjectRelease(it) }
    var r: [io_service_t] = []
    while case let s = IOIteratorNext(it), s != 0 { r.append(s) }
    return r
}
private func name(_ s: io_service_t) -> String {
    var n = [CChar](repeating: 0, count: 128); IORegistryEntryGetName(s, &n); return String(cString: n)
}
private func plugin<T>(_ s: io_service_t, typ: CFUUID, iid: CFUUID) -> UnsafeMutablePointer<UnsafeMutablePointer<T>>? {
    var pi: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
    var score: Int32 = 0
    guard IOCreatePlugInInterfaceForService(s, typ, kPlugIn, &pi, &score) == KERN_SUCCESS, let pi, let p = pi.pointee else { return nil }
    defer { _ = p.pointee.Release(pi) }
    var out: LPVOID?
    guard p.pointee.QueryInterface(pi, CFUUIDGetUUIDBytes(iid), &out) == S_OK, let out else { return nil }
    return out.assumingMemoryBound(to: UnsafeMutablePointer<T>.self)
}

private func zahl(_ s: io_registry_entry_t, _ k: String) -> Int? {
    (IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
}
func istZiel(_ s: io_registry_entry_t, _ z: DirektZiel) -> Bool { zahl(s, "idVendor") == z.vid && zahl(s, "idProduct") == z.pid }

/// Hängt diese Karte am USB?
func direktKarteDa(_ z: DirektZiel) -> Bool {
    var da = false
    for s in dienste("IOUSBHostDevice") { if istZiel(s, z) { da = true }; IOObjectRelease(s) }
    return da
}
/// Hängt irgendeine Karte der Fähigkeiten-Tabelle (oder die gerade gehaltene Karte) am USB?
func direktKarteDa() -> Bool {
    var ziele = DirektZiel.bekannte
    if let g = Karte10.gehalten, !ziele.contains(g) { ziele.append(g) }
    var da = false
    for s in dienste("IOUSBHostDevice") { if ziele.contains(where: { istZiel(s, $0) }) { da = true }; IOObjectRelease(s) }
    return da
}

/// USB-Geschwindigkeit der Karte in Gbit/s (0 = unbekannt) – nur IORegistry, schickt nichts an die Karte
func karteGbit(_ z: DirektZiel) -> Double {
    var g = 0.0
    for s in dienste("IOUSBHostDevice") {
        if g == 0 && istZiel(s, z), let n = IORegistryEntryCreateCFProperty(s, "UsbLinkSpeed" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber {
            g = n.doubleValue / 1e9
        }
        IOObjectRelease(s)
    }
    return g
}

/// Gerät der Karte (nur Steuerbefehle – geht auch, während macOS die Karte benutzt)
func karteGeraet(_ z: DirektZiel = direktZielJetzt) -> DevRef? {
    var r: DevRef?
    for s in dienste("IOUSBHostDevice") {
        if r == nil && istZiel(s, z) { r = plugin(s, typ: kUserClientDevice, iid: kDev942) }
        IOObjectRelease(s)
    }
    return r
}

/// rohe Konfigurations-Beschreibung der Karte (aus dem Speicher von macOS – geht ohne Öffnen, schickt nichts an die Karte)
func karteKonfiguration(_ z: DirektZiel = direktZielJetzt) -> [UInt8]? {
    guard let d = karteGeraet(z) else { return nil }
    defer { _ = d.pointee.pointee.Release(d) }
    var cd: IOUSBConfigurationDescriptorPtr?
    guard d.pointee.pointee.GetConfigurationDescriptorPtr(d, 0, &cd) == kIOReturnSuccess, let cd else { return nil }
    let len = Int(UInt16(littleEndian: cd.pointee.wTotalLength))
    guard len >= 9 else { return nil }
    return Array(UnsafeBufferPointer(start: UnsafeRawPointer(cd).assumingMemoryBound(to: UInt8.self), count: len))
}

/// Farbraum aus der UVC-Beschreibung VS_COLORFORMAT (Color Matching). Fehlt sie, gelten laut UVC-Norm BT.709-Primärfarben
/// und -Kurve mit der Matrix SMPTE 170M (BT.601); HDMI-Karten liefern in der Praxis BT.709 – darum ohne Beschreibung 709.
struct UVCFarbe: Equatable {
    /// bColorPrimaries, bTransferCharacteristics, bMatrixCoefficients (UVC 1.5, Tabelle 3-19)
    var primaer: UInt8 = 1, kurve: UInt8 = 1, matrix: UInt8 = 1
    /// steht so in der Beschreibung der Karte (false = angenommen)
    var ausBeschreibung = false
    var matrix601: Bool { matrix == 3 || matrix == 4 }
    var matrixText: String {
        switch matrix { case 1: return "BT.709"; case 2: return "FCC"; case 3: return "BT.470 BG (BT.601)"; case 4: return "SMPTE 170M (BT.601)"; case 5: return "SMPTE 240M"; default: return "unknown" }
    }
    var primaerText: String {
        switch primaer { case 1: return "BT.709"; case 2: return "BT.470 M"; case 3: return "BT.470 BG"; case 4: return "SMPTE 170M"; case 5: return "SMPTE 240M"; default: return "unknown" }
    }
    /// Anhänge für CVPixelBuffer (SDR)
    var cvPrimaer: CFString {
        switch primaer { case 3: return kCVImageBufferColorPrimaries_EBU_3213; case 4: return kCVImageBufferColorPrimaries_SMPTE_C; default: return kCVImageBufferColorPrimaries_ITU_R_709_2 }
    }
    var cvMatrix: CFString {
        switch matrix { case 3, 4: return kCVImageBufferYCbCrMatrix_ITU_R_601_4; case 5: return kCVImageBufferYCbCrMatrix_SMPTE_240M_1995; default: return kCVImageBufferYCbCrMatrix_ITU_R_709_2 }
    }
    var cvKurve: CFString {
        switch kurve { case 5: return kCVImageBufferTransferFunction_SMPTE_240M_1995; case 7: return kCVImageBufferTransferFunction_sRGB; default: return kCVImageBufferTransferFunction_ITU_R_709_2 }
    }
}

/// ein Format aus den Beschreibungen (auch die, die der Direktweg nicht lesen kann – für die Anzeige)
struct DirektFormat: Equatable {
    var index: UInt8
    /// nil = Format, das der Direktweg nicht lesen kann (z. B. H.264, UYVY)
    var art: DirektModus.Art?
    var name: String
    var farbe = UVCFarbe()
}

/// Was der Direktweg über eine Karte wissen muss – aus ihren USB-Beschreibungen
struct DirektAufbau {
    var modi: [DirektModus] = []
    /// alle Formate in der Reihenfolge der Beschreibung (auch nicht lesbare)
    var formate: [DirektFormat] = []
    /// UVC-Version (0x100, 0x110, 0x150) → Länge der Aushandlung
    var uvc = 0x100
    /// Erweiterungseinheit mit den Realtek-AT-Befehlen (HDR→SDR-Umrechnung, Eingangssignal) – nur gefunden, nicht geprüft
    var atEinheit: UInt8?
    var vcNummer: UInt8 = 0
    /// Bildstrom über Bulk (isochron kann der Direktweg nicht)
    var bulk = false
    var isochron = false
    var probeLaenge: Int { uvc >= 0x150 ? 48 : uvc >= 0x110 ? 34 : 26 }
    var uvcText: String { String(format: "%x.%02x", uvc >> 8, uvc & 0xff) }
}

/// GUID der Erweiterungseinheit mit den Realtek-AT-Befehlen (u. a. AVerMedia-Karten mit Realtek-Chip)
private let atGUID: [UInt8] = [0xc7, 0x73, 0x10, 0x96, 0xf7, 0x49, 0xf2, 0x44, 0xab, 0x42, 0xe9, 0x40, 0x40, 0x59, 0x40, 0xc2]

/// UVC-Beschreibungen auswerten (reine Funktion – auch für den Prüfstand ohne Karte)
func uvcBeschreibungLesen(_ p: [UInt8]) -> DirektAufbau {
    let len = p.count
    var a = DirektAufbau()
    var vs = false, vc = false, art: DirektModus.Art?, fIdx: UInt8 = 0
    var farben: [UInt8: UVCFarbe] = [:]
    var i = 0
    while i + 2 < len {
        let l = Int(p[i]); if l == 0 || i + l > len { break }
        let t = p[i + 1]
        if t == 4 && l >= 9 {
            vs = p[i + 5] == 0x0e && p[i + 6] == 2
            vc = p[i + 5] == 0x0e && p[i + 6] == 1
            if vc { a.vcNummer = p[i + 2] }
        }
        if t == 5 && vs && l >= 7 && p[i + 2] & 0x80 != 0 {
            if p[i + 3] & 3 == 2 { a.bulk = true } else if p[i + 3] & 3 == 1 { a.isochron = true }
        }
        if t == 0x24 && vc && l >= 5 && p[i + 2] == 0x01 { a.uvc = Int(p[i + 3]) | Int(p[i + 4]) << 8 }
        if t == 0x24 && vc && l >= 20 && p[i + 2] == 0x06 && (0..<16).allSatisfy({ p[i + 4 + $0] == atGUID[$0] }) { a.atEinheit = p[i + 3] }
        if t == 0x24 && vs && l > 3 {
            let sub = p[i + 2]
            if sub == 0x04 && l >= 21 {                // unkomprimiertes Format: GUID (erste 4 Byte = FourCC)
                fIdx = p[i + 3]
                let cc = (5..<9).map { p[i + $0] }
                switch (cc[0], cc[1], cc[2], cc[3]) {
                case (0x59, 0x55, 0x59, 0x32): art = .yuy2
                case (0x4e, 0x56, 0x31, 0x32): art = .nv12
                case (0x50, 0x30, 0x31, 0x30): art = .p010
                default: art = nil
                }
                let fourcc = String(bytes: cc.map { (0x20...0x7e).contains($0) ? $0 : 0x3f }, encoding: .ascii) ?? "????"
                a.formate.append(DirektFormat(index: fIdx, art: art, name: art?.rawValue ?? fourcc))
            } else if sub == 0x06 && l >= 4 {
                fIdx = p[i + 3]; art = .mjpeg
                a.formate.append(DirektFormat(index: fIdx, art: .mjpeg, name: "MJPEG"))
            } else if sub == 0x10 || sub == 0x12 {             // rahmenbasierte (H.264 …) und Stream-Formate: nicht lesbar
                fIdx = l >= 4 ? p[i + 3] : 0; art = nil
                var n = sub == 0x10 ? "frame-based" : "stream-based"
                if sub == 0x10 && l >= 9 {
                    let cc = (5..<9).map { p[i + $0] }
                    if cc.allSatisfy({ (0x20...0x7e).contains($0) }) { n = String(bytes: cc, encoding: .ascii) ?? n }
                }
                a.formate.append(DirektFormat(index: fIdx, art: nil, name: n))
            } else if sub == 0x0d && l >= 6 {               // Color Matching: gilt für das Format davor
                farben[fIdx] = UVCFarbe(primaer: p[i + 3], kurve: p[i + 4], matrix: p[i + 5], ausBeschreibung: true)
            } else if (sub == 0x05 || sub == 0x07), let f = art, l >= 26 {
                let w = Int(p[i + 5]) | Int(p[i + 6]) << 8, h = Int(p[i + 7]) | Int(p[i + 8]) << 8
                let n = Int(p[i + 25])
                // Bildraten mit dem GENAUEN Intervall aus der Beschreibung (29.11.: aus der Rate neu gerechnet wurde 60 Hz zu
                // 166667, die Karte führt 166666 – sie lehnte 4K60 MJPEG ab und fiel auf 30 Hz bzw. ihr altes Format zurück)
                var raten: [(Int, UInt32)] = []
                let ivAt = { (o: Int) -> Int in Int(p[o]) | Int(p[o + 1]) << 8 | Int(p[o + 2]) << 16 | Int(p[o + 3]) << 24 }
                if n == 0 && l >= 38 {
                    // stufenlos (min, max, Schritt): die üblichen Raten anbieten, die in den Bereich fallen
                    let lo = ivAt(i + 26), hi = ivAt(i + 30), st = max(1, ivAt(i + 34))
                    for r in [240, 165, 144, 120, 100, 60, 50, 30, 25] {
                        let iv = Int((1e7 / Double(r)).rounded(.down))
                        let q = lo + ((iv - lo) / st) * st
                        if q >= lo && q <= hi && !raten.contains(where: { $0.0 == r }) { raten.append((r, UInt32(q))) }
                    }
                }
                for k in 0..<max(n, 0) where 26 + 4 * k + 3 < l {
                    let iv = ivAt(i + 26 + 4 * k)
                    if iv > 0 { let r = Int((1e7 / Double(iv)).rounded()); if r >= 24 && !raten.contains(where: { $0.0 == r }) { raten.append((r, UInt32(iv))) } }
                }
                if w > 0 && h > 0 {
                    for (r, iv) in raten { a.modi.append(DirektModus(art: f, formatIndex: fIdx, frameIndex: p[i + 3], w: w, h: h, fps: r, intervall: iv)) }
                }
            }
        }
        i += l
    }
    for k in a.formate.indices { if let f = farben[a.formate[k].index] { a.formate[k].farbe = f } }
    for k in a.modi.indices { if let f = farben[a.modi[k].formatIndex] { a.modi[k].farbe = f } }
    a.modi.sort { ($0.h, $0.w, -$0.fps) < ($1.h, $1.w, -$1.fps) }
    return a
}

/// Beschreibungen lesen (geht auch, während macOS die Karte benutzt). Nicht zwischenspeichern:
/// an USB 2 meldet dieselbe Karte andere Modi als an USB 3.
func karteAufbau(_ z: DirektZiel = direktZielJetzt) -> DirektAufbau? {
    guard let k = karteKonfiguration(z) else { return nil }
    return uvcBeschreibungLesen(k)
}

/// Realtek-AT-Befehl über die Erweiterungseinheit: Sel 2 = Länge, Sel 1 = Paket.
/// Paket: A1, Länge+2, 00, 00, Befehl (4 Byte LE), Argumente, Prüfsumme (= −Summe). Antwort gleich aufgebaut.
/// AT-Befehle nie gleichzeitig (Lesefaden fragt das Signal ab, HDR-Schalter kommt von außen) – Befehl und Antwort gehören zusammen.
/// Nur, wenn die Karte antwortet: antwortet eine nicht erprobte Karte zweimal hintereinander nicht (und hat nie geantwortet),
/// gelten ihre AT-Befehle als stumm – jeder Befehl kostete sonst bis ~1,5 s.
private let atSperre = NSLock()
private var atStummeKarten = Set<String>()
private var atBestaetigteKarten = Set<String>()
private var atFehlversuche: [String: Int] = [:]
private var atEinheitCache: [String: (einheit: UInt8, vc: UInt8, t: Double)] = [:]
/// AT-Befehle dieser Karte antworten nicht (bis zum nächsten Direktweg-Start)
func karteATStumm(_ z: DirektZiel) -> Bool { atSperre.lock(); defer { atSperre.unlock() }; return atStummeKarten.contains(z.kennung) }
/// hat schon einmal geantwortet
func karteATBestaetigt(_ z: DirektZiel) -> Bool { atSperre.lock(); defer { atSperre.unlock() }; return atBestaetigteKarten.contains(z.kennung) }
/// neuer Start: noch einmal nachfragen dürfen
func karteATNeuPruefen(_ z: DirektZiel) {
    atSperre.lock(); atStummeKarten.remove(z.kennung); atFehlversuche[z.kennung] = 0; atEinheitCache[z.kennung] = nil; atSperre.unlock()
}
@discardableResult
func karteAT(_ befehl: UInt32, _ arg: [UInt8] = [], geraet: DevRef? = nil, ziel z: DirektZiel = direktZielJetzt) -> [UInt8]? {
    atSperre.lock(); defer { atSperre.unlock() }
    if atStummeKarten.contains(z.kennung) { return nil }
    let jetzt = CACurrentMediaTime()
    var einheit: UInt8, vcNr: UInt8
    if let c = atEinheitCache[z.kennung], jetzt - c.t < 10 { einheit = c.einheit; vcNr = c.vc }
    else {
        guard let auf = karteAufbau(z), let e = auf.atEinheit else { return nil }
        einheit = e; vcNr = auf.vcNummer
        atEinheitCache[z.kennung] = (e, vcNr, jetzt)
    }
    let wIndex = UInt16(einheit) << 8 | UInt16(vcNr)
    guard let d = geraet ?? karteGeraet(z) else { return nil }
    defer { if geraet == nil { _ = d.pointee.pointee.Release(d) } }
    func xu(_ get: Bool, _ sel: UInt16, _ buf: UnsafeMutableRawPointer, _ len: Int) -> (IOReturn, Int) {
        var q = IOUSBDevRequestTO(bmRequestType: get ? 0xA1 : 0x21, bRequest: get ? 0x81 : 0x01, wValue: sel << 8, wIndex: wIndex,
                                  wLength: UInt16(len), pData: buf, wLenDone: 0, noDataTimeout: 1000, completionTimeout: 1000)
        let r = d.pointee.pointee.DeviceRequestTO(d, &q)
        return (r, Int(q.wLenDone))
    }
    func fehlschlag() -> [UInt8]? {
        // erprobte Karten nie stumm schalten (kurz beschäftigt, meldet sich gerade neu an …)
        if z.faehigkeit?.atErprobt != true && !atBestaetigteKarten.contains(z.kennung) {
            let n = (atFehlversuche[z.kennung] ?? 0) + 1
            atFehlversuche[z.kennung] = n
            if n >= 2 { atStummeKarten.insert(z.kennung); protokoll("Direktweg: \(z.name) beantwortet keine AT-Befehle – ohne AT-Befehle weiter (HDR nur über 10 Bit)") }
        }
        return nil
    }
    var p: [UInt8] = [0xA1, UInt8((4 + arg.count + 2) & 0x7f), 0, 0,
                      UInt8(befehl & 0xff), UInt8((befehl >> 8) & 0xff), UInt8((befehl >> 16) & 0xff), UInt8(befehl >> 24)] + arg
    p.append(UInt8(truncatingIfNeeded: -Int(p.reduce(0) { $0 &+ $1 })))
    var l = UInt16(p.count)
    guard xu(false, 2, &l, 2).0 == kIOReturnSuccess, xu(false, 1, &p, p.count).0 == kIOReturnSuccess else { return fehlschlag() }
    for _ in 0..<25 {
        usleep(20_000)
        var n: UInt16 = 0
        guard xu(true, 2, &n, 2).0 == kIOReturnSuccess else { continue }
        if n == 0 { continue }
        var a = [UInt8](repeating: 0, count: Int(n))
        let (r, done) = xu(true, 1, &a, Int(n))
        if r == kIOReturnSuccess {
            atBestaetigteKarten.insert(z.kennung); atFehlversuche[z.kennung] = 0
            return Array(a.prefix(done))
        }
    }
    return fehlschlag()
}

/// HDR→SDR-Umrechnung der Karte (an = Karte rechnet HDR in SDR um, so wie macOS es sonst bekommt)
func karteHDRzuSDR(_ an: Bool, ziel z: DirektZiel = direktZielJetzt) { karteAT(0x1f, [an ? 1 : 0], ziel: z) }

/// Eingangssignal (HDMI) der Karte – dreiwertig: ein AT-Fehler ist KEIN fehlendes Signal
enum KartenEingang: Equatable {
    case signal(Int, Int)
    /// die Karte antwortet und meldet 0 × 0
    case keinSignal
    /// keine (brauchbare) Antwort – Karte beschäftigt, meldet sich neu an oder kann keine AT-Befehle
    case unbekannt
    var masse: (Int, Int)? { if case let .signal(w, h) = self { return (w, h) }; return nil }
    var text: String {
        switch self {
        case let .signal(w, h): return "\(w)×\(h)"
        case .keinSignal: return "No signal"
        case .unbekannt: return "Unknown"
        }
    }
}
/// Eingangssignal lesen (AT 0x37, nur lesen). Langsam (USB-Steuerbefehle) – nie auf dem Hauptfaden.
func karteEingangLesen(_ z: DirektZiel = direktZielJetzt) -> KartenEingang {
    guard let a = karteAT(0x37, ziel: z), a.count >= 14 else { return .unbekannt }
    let w = Int(a[12]) | Int(a[13]) << 8, h = Int(a[10]) | Int(a[11]) << 8
    return w > 0 && h > 0 ? .signal(w, h) : .keinSignal
}
/// Eingangssignal: Breite, Höhe (nil = kein Signal ODER unbekannt) – nie auf dem Hauptfaden
func karteEingang() -> (Int, Int)? { karteEingangLesen().masse }

/// Weitere Felder der AT-0x37-Antwort (1.12., aus den Protokollen vom 29./30.11. abgeleitet – NICHT dokumentiert):
/// Byte 18–19 = Bildwiederholrate × 100 (gesehen 5993/5994 und 11987/11988 = 59,94 / 119,88 Hz).
/// Byte 28–30: zwei Muster – „01 01 01“ (Sitzungen in SDR, 120 Hz) und „02 00 02“ (Sitzungen mit HDR an der Konsole, 60 Hz).
/// Deutung als HDR-Kennung (InfoFrame: EOTF 2 = PQ) ist eine VERMUTUNG → nur Protokoll, steuert nichts.
struct KartenEingangInfo: Equatable {
    var hz: Double?
    /// true = Muster „02 00 02“ (vermutlich PQ), false = „01 01 01“ (vermutlich SDR), nil = unbekanntes Muster/zu kurz
    var hdrVermutet: Bool?
    var text: String {
        [hz.map { String(format: "%.2f Hz", $0) }, hdrVermutet.map { $0 ? "HDR-Kennung vermutlich an (Byte 28–30 = 02 00 02)" : "HDR-Kennung vermutlich aus (01 01 01)" }]
            .compactMap { $0 }.joined(separator: " · ")
    }
    static func deuten(_ a: [UInt8]) -> KartenEingangInfo {
        var i = KartenEingangInfo()
        guard a.count >= 31 else { return i }
        let w = Int(a[12]) | Int(a[13]) << 8, h = Int(a[10]) | Int(a[11]) << 8
        guard w > 0 && h > 0 else { return i }
        let z = Int(a[18]) | Int(a[19]) << 8
        if z >= 2300 && z <= 24500 { i.hz = Double(z) / 100 }
        let m = Array(a[28...30])
        if m == [2, 0, 2] { i.hdrVermutet = true } else if m == [1, 1, 1] { i.hdrVermutet = false }
        return i
    }
}

/// Ein Bildmodus der Karte, direkt aus ihren USB-Beschreibungen
struct DirektModus: Equatable {
    enum Art: String { case yuy2 = "YUY2", nv12 = "NV12", p010 = "P010", mjpeg = "MJPEG" }
    var art: Art, formatIndex: UInt8, frameIndex: UInt8, w: Int, h: Int, fps: Int
    /// Bildintervall (100 ns) genau so, wie die Karte es in ihrer Beschreibung führt (0 = unbekannt → aus fps gerechnet)
    var intervall: UInt32 = 0
    /// Farbraum aus der Beschreibung (nil = keine Angabe → BT.709)
    var farbe: UVCFarbe? = nil
    /// das Intervall, das ausgehandelt wird
    var aushandelIntervall: UInt32 { intervall > 0 ? intervall : UInt32((1e7 / Double(fps)).rounded()) }
    static func == (a: DirektModus, b: DirektModus) -> Bool {
        a.art == b.art && a.formatIndex == b.formatIndex && a.frameIndex == b.frameIndex && a.w == b.w && a.h == b.h && a.fps == b.fps
    }
    var schluessel: String { "\(w)x\(h)@\(fps)/\(art.rawValue)" }
    var formatName: String {
        switch art { case .yuy2: return "YUY2 (4:2:2)"; case .nv12: return "NV12 (4:2:0)"; case .p010: return "P010 (10-bit)"; case .mjpeg: return "MJPEG (compressed)" }
    }
    /// Bits je Bildpunkt unkomprimiert (MJPEG = 0)
    var bitsJePixel: Int { switch art { case .yuy2: return 16; case .nv12: return 12; case .p010: return 24; case .mjpeg: return 0 } }
    /// Datenrate auf dem USB in Gbit/s (MJPEG: 0 = komprimiert)
    var gbit: Double { Double(w * h * fps * bitsJePixel) / 1e9 }
    /// „4K60“, „1440p120“, „1080p60“
    var kurzname: String { (w >= 3840 ? "4K" : "\(h)p") + "\(fps)" }
    var text: String { "\(w)×\(h) @ \(fps) Hz · \(art.rawValue)" }
}

/// HDR folgt dem ausdrücklich gewählten Format (1.12., Nutzer): P010 → HDR an, anderes Format → HDR aus.
/// Reine Logik (ohne Karte) – geprüft mit --hdrformat-test.
enum FormatHDRKopplung {
    struct Entscheidung: Equatable {
        /// neuer HDR-Zustand (nil = bleibt)
        let hdrNeu: Bool?
        /// true: automatisch wechseln, NICHT als direktModus merken (P010 gemerkt → jeder Start höchstens 60 Hz)
        let automatisch: Bool
    }
    static func entscheide(art: DirektModus.Art, hdrAn: Bool, achtBitHDR: Bool) -> Entscheidung {
        if art == .p010 { return Entscheidung(hdrNeu: hdrAn ? nil : true, automatisch: true) }
        // Option hdrAchtBitVoll: 8-Bit-HDR ist ausdrücklich gewollt → HDR bleibt
        return Entscheidung(hdrNeu: hdrAn && !achtBitHDR ? false : nil, automatisch: false)
    }
    /// statt P010 merken: dieselbe Auflösung in 8 Bit (NV12, sonst YUY2) mit den meisten Hz – nie P010
    static func merkModus(fuer m: DirektModus, modi: [DirektModus]) -> DirektModus? {
        let gleich = modi.filter { $0.w == m.w && $0.h == m.h && $0.art != .p010 && $0.art != .mjpeg }
        return gleich.filter { $0.art == .nv12 }.max(by: { $0.fps < $1.fps }) ?? gleich.max(by: { $0.fps < $1.fps })
    }
    /// Auflösung/Bildrate in den Einstellungen gewählt, während HDR an ist: P010 bevorzugen. rateFest = Nutzer hat die Rate
    /// gewählt (dann nur diese Rate); sonst (Auflösung gewählt) die meisten P010-Hz dieser Auflösung. nil = kein P010 → HDR aus.
    static func p010Ziel<T>(_ kand: [T], rate: Int, rateFest: Bool, fps: (T) -> Int, istP010: (T) -> Bool) -> T? {
        let p = kand.filter(istP010)
        if let x = p.first(where: { fps($0) == rate }) { return x }
        return rateFest ? nil : p.max(by: { fps($0) < fps($1) })
    }
    static func selbsttest() -> Bool {
        var ok = true
        func pruef(_ b: Bool, _ t: String) { print((b ? "ok   " : "FEHLER ") + t); if !b { ok = false } }
        let e1 = entscheide(art: .p010, hdrAn: false, achtBitHDR: false)
        pruef(e1 == Entscheidung(hdrNeu: true, automatisch: true), "P010 bei HDR aus → HDR an, automatisch")
        pruef(entscheide(art: .p010, hdrAn: true, achtBitHDR: false) == Entscheidung(hdrNeu: nil, automatisch: true), "P010 bei HDR an → bleibt an, automatisch")
        for a in [DirektModus.Art.nv12, .yuy2, .mjpeg] {
            pruef(entscheide(art: a, hdrAn: true, achtBitHDR: false) == Entscheidung(hdrNeu: false, automatisch: false), "\(a.rawValue) bei HDR an → HDR aus, Wahl gemerkt")
            pruef(entscheide(art: a, hdrAn: false, achtBitHDR: false) == Entscheidung(hdrNeu: nil, automatisch: false), "\(a.rawValue) bei HDR aus → nichts an HDR")
            pruef(entscheide(art: a, hdrAn: true, achtBitHDR: true).hdrNeu == nil, "\(a.rawValue) mit hdrAchtBitVoll → HDR bleibt")
        }
        func m(_ a: DirektModus.Art, _ w: Int, _ h: Int, _ f: Int) -> DirektModus { DirektModus(art: a, formatIndex: 1, frameIndex: 1, w: w, h: h, fps: f) }
        let modi = [m(.nv12, 3840, 2160, 30), m(.nv12, 3840, 2160, 60), m(.p010, 3840, 2160, 30), m(.mjpeg, 3840, 2160, 120),
                    m(.yuy2, 2560, 1440, 60), m(.p010, 2560, 1440, 60), m(.nv12, 2560, 1440, 120), m(.nv12, 1920, 1080, 60)]
        let g = merkModus(fuer: m(.p010, 3840, 2160, 30), modi: modi)
        pruef(g?.schluessel == "3840x2160@60/NV12", "P010 4K30 → gemerkt wird 4K60 NV12 (\(g?.schluessel ?? "nil"))")
        pruef(modi.allSatisfy { merkModus(fuer: $0, modi: modi)?.art != .p010 }, "nie P010 gemerkt (kein 60-Hz-Start)")
        let k1440 = modi.filter { $0.w == 2560 }
        pruef(p010Ziel(k1440, rate: 120, rateFest: true, fps: { $0.fps }, istP010: { $0.art == .p010 }) == nil, "HDR an, 1440p120 gewählt → kein P010 → HDR aus")
        pruef(p010Ziel(k1440, rate: 120, rateFest: false, fps: { $0.fps }, istP010: { $0.art == .p010 })?.schluessel == "2560x1440@60/P010", "HDR an, Auflösung 1440p gewählt → P010 1440p60")
        pruef(p010Ziel(k1440, rate: 60, rateFest: true, fps: { $0.fps }, istP010: { $0.art == .p010 })?.schluessel == "2560x1440@60/P010", "HDR an, 1440p60 → P010")
        let k1080 = modi.filter { $0.w == 1920 }
        pruef(p010Ziel(k1080, rate: 60, rateFest: false, fps: { $0.fps }, istP010: { $0.art == .p010 }) == nil, "1080p ohne P010 → HDR aus")
        print(ok ? "hdrformat-test: alles ok" : "hdrformat-test: FEHLER")
        return ok
    }
}

/// 1.12. abends (Nutzer): HDR ist an, das Spiel liefert aber SDR (Konsole auf „HDR nur wenn unterstützt“) → vorübergehend
/// 8 Bit SDR mit voller Bildrate; kommt wieder HDR, zurück auf 10 Bit. Die HDR-Einstellung selbst bleibt unverändert.
/// Grundlage: AT 0x37 Byte 28–30 (KartenEingangInfo.hdrVermutet) – gedeutet, nicht dokumentiert → erst nach 2 gleichen
/// Messungen in Folge umschalten, unbekannte Muster (nil) ändern nichts.
struct SdrSpielWaechter: Equatable {
    enum Aktion: Equatable { case aufAchtBit, zurueckAufHDR }
    private(set) var aktiv = false
    private var sdrFolge = 0, hdrFolge = 0
    static let noetig = 2
    mutating func zuruecksetzen() { self = SdrSpielWaechter() }
    mutating func melde(_ hdrVermutet: Bool?) -> Aktion? {
        guard let v = hdrVermutet else { return nil }
        if v { hdrFolge += 1; sdrFolge = 0 } else { sdrFolge += 1; hdrFolge = 0 }
        if !aktiv && sdrFolge >= Self.noetig { aktiv = true; return .aufAchtBit }
        if aktiv && hdrFolge >= Self.noetig { aktiv = false; return .zurueckAufHDR }
        return nil
    }
    /// Ziel beim Umschalten auf 8 Bit: gleiche Auflösung, meiste Hz, NV12 vor YUY2 (nie P010, nie MJPEG)
    static func achtBitZiel(_ jetzt: DirektModus, modi: [DirektModus]) -> DirektModus? {
        let g = modi.filter { $0.w == jetzt.w && $0.h == jetzt.h && ($0.art == .nv12 || $0.art == .yuy2) }
        return g.max { ($0.fps, $0.art == .nv12 ? 1 : 0) < ($1.fps, $1.art == .nv12 ? 1 : 0) }
    }
    static func selbsttest() -> Bool {
        var ok = true
        func pruef(_ b: Bool, _ t: String) { print((b ? "ok   " : "FEHLER ") + t); if !b { ok = false } }
        var w = SdrSpielWaechter()
        pruef(w.melde(false) == nil && !w.aktiv, "1× SDR gemessen → noch nichts (Zufall abwarten)")
        pruef(w.melde(false) == .aufAchtBit && w.aktiv, "2× SDR in Folge → auf 8 Bit")
        pruef(w.melde(false) == nil, "weiter SDR → bleibt, keine neue Aktion")
        pruef(w.melde(nil) == nil && w.aktiv, "unbekanntes Muster → ändert nichts")
        pruef(w.melde(true) == nil && w.aktiv, "1× HDR → noch nicht zurück")
        pruef(w.melde(false) == nil && w.aktiv, "dazwischen SDR → Zählung beginnt neu")
        pruef(w.melde(true) == nil && w.melde(true) == .zurueckAufHDR && !w.aktiv, "2× HDR in Folge → zurück auf 10 Bit")
        var h = SdrSpielWaechter()
        pruef(h.melde(true) == nil && h.melde(true) == nil && !h.aktiv, "HDR-Spiel bei HDR an → nie umschalten")
        func m(_ a: DirektModus.Art, _ b: Int, _ hh: Int, _ f: Int) -> DirektModus { DirektModus(art: a, formatIndex: 1, frameIndex: 1, w: b, h: hh, fps: f) }
        let modi = [m(.p010, 3840, 2160, 30), m(.nv12, 3840, 2160, 60), m(.yuy2, 3840, 2160, 60), m(.mjpeg, 3840, 2160, 120),
                    m(.p010, 2560, 1440, 60), m(.nv12, 2560, 1440, 120), m(.yuy2, 2560, 1440, 120)]
        pruef(achtBitZiel(m(.p010, 3840, 2160, 30), modi: modi)?.schluessel == "3840x2160@60/NV12", "4K P010 → 4K60 NV12")
        pruef(achtBitZiel(m(.p010, 2560, 1440, 60), modi: modi)?.schluessel == "2560x1440@120/NV12", "1440p P010 → 1440p120 NV12")
        pruef(achtBitZiel(m(.p010, 1920, 1080, 60), modi: modi) == nil, "kein 8-Bit-Modus in der Auflösung → nichts")
        return ok
    }
}

/// Alle Bildmodi aus den Beschreibungen der Karte lesen (VideoStreaming-Interface)
func karteModi(_ z: DirektZiel = direktZielJetzt) -> [DirektModus] { karteAufbau(z)?.modi ?? [] }

/// Was der Direktweg erkannt hat – für die Oberfläche (Einstellungen › Source). Alle Texte Englisch.
struct DirektErkannt: Equatable {
    /// „Live Gamer Ultra 2.1 (07ca:2553) · UVC 1.10 · USB 10 Gbit/s · AT commands“
    var karte = ""
    /// erprobte Karte (sonst Versuch)
    var erprobt = false
    /// Eingangssignal: „3840×2160“, „No signal“, „Unknown – the card doesn’t report it“
    var eingang = ""
    /// gewählter Modus: „3840×2160 @ 60 Hz · NV12“ (leer = noch keiner)
    var modus = ""
    /// warum dieser Modus (ein Satz)
    var warum = ""
    /// automatisch gewählt (false = Wahl des Nutzers)
    var automatisch = true
    /// Farbraum: „BT.709 · limited range (from the card)“
    var farbe = ""
    /// lesbare Formate („P010 (10-bit) · NV12 · YUY2 · MJPEG“) und nicht lesbare („H264“)
    var formate = ""
    var nichtLesbar = ""
    /// 10-Bit-Modi je Auflösung („4K30 · 1440p60 · 1080p120“), leer = keine
    var zehnBit = ""
    /// HDR möglich: AT-Umschaltung oder 10-Bit-Format
    var hdrMoeglich = false
    /// Karte beantwortet AT-Befehle (Eingangssignal, HDR-Umschaltung)
    var at = false
    /// gemessene Bilder/s der Karte (0 = noch nicht gemessen)
    var geliefertHz = 0.0
    /// eine Zeile für Protokoll/Diagnose
    var zeile: String {
        [karte, "input " + eingang, modus.isEmpty ? "" : "mode " + modus + (automatisch ? " (auto)" : " (your choice)"), warum, farbe,
         geliefertHz > 0 ? String(format: "card delivers %.1f fps", geliefertHz) : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Automatische Moduswahl (reine Funktion, damit der Prüfstand sie ohne Karte prüfen kann).
/// Regeln: Auflösung = HDMI-Eingang (sonst die nächstkleinere, ohne Eingang 1080p); Bildrate = höchste echte Rate der Karte
/// bis zur Eingangsrate (die kennt keine Karte über UVC → bis 60 Hz, die übliche Konsolenausgabe); bei HDR 10 Bit, wenn die
/// Karte es in dieser Auflösung hat; sonst unkomprimiert (NV12 vor YUY2), wenn der USB-Anschluss es trägt, sonst MJPEG.
/// achtBitHDR (Option 1.12., defaults hdrAchtBitVoll): bei HDR mit AT-Befehlen 8 Bit mit voller Bildrate statt 10 Bit mit weniger Hz
/// (4K: NV12 60 Hz statt P010 30 Hz – halbe Übertragungszeit je Bild, 16,8 statt 33,5 ms; PQ in 8 Bit, Debanding an)
func direktAutoWahl(_ liste: [DirektModus], eingang: (Int, Int)?, hdr: Bool, hatAT: Bool, gbit: Double, hzGrenze: Int = 60, achtBitHDR: Bool = false) -> (modus: DirektModus, warum: String)? {
    guard !liste.isEmpty else { return nil }
    func passtUSB(_ m: DirektModus) -> Bool { m.art == .mjpeg || gbit < 0.4 || m.gbit <= gbit * 0.7 }
    func usbText() -> String { gbit >= 0.4 ? (gbit < 1 ? "USB 2" : String(format: "%g Gbit/s", (gbit * 10).rounded() / 10)) : "the port" }
    var teile: [String] = []
    // 1. Auflösung
    var aufl: (Int, Int)
    let groessen = liste.map { ($0.w, $0.h) }
    if let e = eingang, groessen.contains(where: { $0 == e }) {
        aufl = e; teile.append("matches the \(e.0)×\(e.1) input")
    } else if let e = eingang {
        let kleiner = groessen.filter { $0.0 <= e.0 && $0.1 <= e.1 }.max { $0.0 * $0.1 < $1.0 * $1.1 }
        aufl = kleiner ?? groessen.min { $0.0 * $0.1 < $1.0 * $1.1 }!
        teile.append("the card has no \(e.0)×\(e.1) mode – closest \(aufl.0)×\(aufl.1)")
    } else if groessen.contains(where: { $0 == (1920, 1080) }) {
        aufl = (1920, 1080); teile.append("input resolution unknown – 1080p as a safe default")
    } else {
        let unkomprimiert = liste.filter { $0.art != .mjpeg && passtUSB($0) }
        aufl = (unkomprimiert.isEmpty ? liste : unkomprimiert).map { ($0.w, $0.h) }.max { $0.0 * $0.1 < $1.0 * $1.1 }!
        teile.append("input resolution unknown – largest mode \(aufl.0)×\(aufl.1)")
    }
    let gleich = liste.filter { $0.w == aufl.0 && $0.h == aufl.1 }
    // 2. Bildrate: höchste echte Rate bis zur Grenze
    let zielFps = gleich.map(\.fps).filter { $0 <= hzGrenze }.max() ?? gleich.map(\.fps).min() ?? 60
    // 3. Format
    if hdr {
        let p = gleich.filter { $0.art == .p010 && $0.fps <= zielFps && passtUSB($0) }
        if let m = p.max(by: { $0.fps < $1.fps }) {
            // Option: mit AT-Befehlen kommt PQ auch in 8 Bit unverändert an → volle Bildrate (NV12 vor YUY2: weniger Daten je Bild)
            if achtBitHDR && hatAT && m.fps < zielFps,
               let a = gleich.filter({ $0.fps == zielFps && ($0.art == .nv12 || $0.art == .yuy2) && passtUSB($0) })
                .min(by: { $0.bitsJePixel < $1.bitsJePixel }) {
                teile.append("HDR in 8-bit at \(a.fps) Hz instead of 10-bit at \(m.fps) Hz (lower latency, debanding on)")
                return (a, teile.joined(separator: " · "))
            }
            teile.append("10-bit for HDR" + (m.fps < zielFps ? " (10-bit only up to \(m.fps) Hz at this resolution)" : ""))
            return (m, teile.joined(separator: " · "))
        }
        if !hatAT {
            // ohne Umschaltbefehl rechnet die Karte 8 Bit selbst in SDR um → HDR nur mit P010, notfalls in kleinerer Auflösung
            let alle = liste.filter { $0.art == .p010 && passtUSB($0) }
            if let m = alle.filter({ $0.w <= aufl.0 && $0.h <= aufl.1 && $0.fps <= zielFps }).max(by: { ($0.w * $0.h, $0.fps) < ($1.w * $1.h, $1.fps) })
                ?? alle.max(by: { ($0.w * $0.h, $0.fps) < ($1.w * $1.h, $1.fps) }) {
                teile.append("HDR needs 10-bit – this card has it only at \(m.w)×\(m.h) @ \(m.fps) Hz")
                return (m, teile.joined(separator: " · "))
            }
            teile.append("no 10-bit format – HDR isn’t possible with this card")
        } else {
            teile.append("no 10-bit mode here – HDR in 8-bit")
        }
    }
    func rang(_ a: DirektModus.Art) -> Int { switch a { case .nv12: return 3; case .yuy2: return 2; case .p010: return 1; case .mjpeg: return 0 } }
    let kand = gleich.filter { $0.fps == zielFps }
    if let m = kand.filter({ $0.art != .mjpeg && ($0.art != .p010 || hdr) && passtUSB($0) }).max(by: { rang($0.art) < rang($1.art) }) {
        teile.append("uncompressed \(m.art.rawValue) at \(m.fps) Hz" + (gbit >= 0.4 ? " (fits \(usbText()))" : ""))
        return (m, teile.joined(separator: " · "))
    }
    if let m = kand.first(where: { $0.art == .mjpeg }) {
        let roh = kand.filter { $0.art != .mjpeg }.map(\.gbit).min()
        teile.append("MJPEG" + (roh.map { String(format: " – uncompressed needs %.1f Gbit/s, %@ is too slow", $0, usbText()) } ?? " – the only format at \(m.fps) Hz"))
        return (m, teile.joined(separator: " · "))
    }
    // gleiche Auflösung, weniger Hz, unkomprimiert und passend
    if let m = gleich.filter({ $0.art != .mjpeg && ($0.art != .p010 || hdr) && passtUSB($0) }).max(by: { ($0.fps, rang($0.art)) < ($1.fps, rang($1.art)) }) {
        teile.append("\(m.fps) Hz is the highest rate that fits")
        return (m, teile.joined(separator: " · "))
    }
    // irgendein Modus: größter unkomprimierter, der passt (NV12 vor YUY2, höchste Bildrate)
    if let m = liste.filter({ $0.art != .mjpeg && $0.art != .p010 && passtUSB($0) }).max(by: { ($0.w * $0.h, $0.fps, rang($0.art)) < ($1.w * $1.h, $1.fps, rang($1.art)) }) {
        teile.append("largest mode that fits \(usbText())")
        return (m, teile.joined(separator: " · "))
    }
    let m = gleich.first ?? liste[0]
    teile.append("fallback")
    return (m, teile.joined(separator: " · "))
}

// MARK: - Leseaufträge (Bulk) und Übertragungsmessung

/// Wie viele Bulk-Leseaufträge wie groß gleichzeitig unterwegs sind.
/// Befund 29.11. (Protokoll 4K30 P010, 6 × 8 MB): 745 MB/s = genau die Bilddaten (24,9 MB × 30), mindestens 5 von 6 Aufträgen
/// immer offen (der Mac wartet nie auf sich selbst), längste Pause zwischen Rückmeldungen 11,5 ms ≈ 33,3 ms / 3 Aufträge
/// je Bild; bei 4K30 YUY2 (16,6 MB, 2 Aufträge) 22,6 ms = Lücke + 8 MB bei ≈ 770 MB/s. Die Karte schickt ein Bild also am
/// Stück mit ihrer eigenen Höchstrate (≈ 750–770 MB/s, weit unter 10 Gbit/s) – P010 4K30 füllt damit fast den ganzen
/// Bildabstand. Mehr Aufträge machen die Karte nicht schneller; kleinere Aufträge verkürzen aber die Arbeit NACH dem
/// Bildende (das letzte Stück wird erst bei seiner Rückmeldung kopiert: bei 8 MB ≈ 11 ms Daten auf einmal).
/// Einstellbar: defaults write local.zockfenster direktLeseAuftraege -int 12 (2…32)
///              defaults write local.zockfenster direktLeseGroesse -int 2 (MB, 1…16; Werte über 64 = Bytes)
/// Alter Stand (vor 29.11. abends): direktLeseAuftraege 6, direktLeseGroesse 8.
struct DirektLesePlan: Equatable {
    var anzahl: Int, groesse: Int, ausDefaults: Bool
    var text: String {
        String(format: "%d × %d KB (%.0f MB unterwegs)", anzahl, groesse / 1024, Double(anzahl * groesse) / 1e6) + (ausDefaults ? ", aus defaults" : ", automatisch")
    }
    /// bildBytes = Nutzdaten je Bild (MJPEG: 0), nutzlast = dwMaxPayloadTransferSize aus der Aushandlung
    static func plane(bildBytes: Int, nutzlast: Int, mjpeg: Bool, anzahlWunsch: Int? = nil, groesseWunsch: Int? = nil) -> DirektLesePlan {
        let nl = max(1024, nutzlast)
        /// Vielfaches der Nutzlast (kein UVC-Paket über zwei Aufträge geteilt; Nutzlast ist selbst ein Vielfaches der Paketgröße)
        func runde(_ b: Int) -> Int { max(nl, (b / nl) * nl) }
        let mb = 1 << 20
        var g: Int, n: Int
        if mjpeg {
            // jedes Bildende ist ein kurzes Paket und beendet einen Auftrag → viele kleinere Aufträge (wie bisher)
            g = runde(mb); n = 16
        } else {
            // ≈ 12 Aufträge je Bild (1–4 MB), zusammen ≥ 1,5 Bilder unterwegs, 8–16 Aufträge
            g = runde(min(4 * mb, max(mb, bildBytes / 12)))
            // mindestens 16 MB unterwegs: bei kleinen Bildern (1080p120 NV12 ≈ 373 MB/s) reichten 8 × 1 MB nur ≈ 21 ms –
            // stockt der Rückruf-Faden länger, hat die Karte keinen offenen Auftrag mehr und verwirft Bilder (vorher 48 MB)
            n = min(16, max(8, Int((max(1.5 * Double(bildBytes), Double(16 * mb)) / Double(g)).rounded(.up))))
        }
        var aus = false
        if let w = anzahlWunsch, w > 0 { n = min(32, max(2, w)); aus = true }
        if let w = groesseWunsch, w > 0 {
            let bytes = w <= 64 ? w * mb : w
            g = runde(min(16 * mb, max(nl, bytes))); aus = true
        }
        return DirektLesePlan(anzahl: n, groesse: g, ausDefaults: aus)
    }
    static func ausDefaults(bildBytes: Int, nutzlast: Int, mjpeg: Bool) -> DirektLesePlan {
        let a = ud.object(forKey: "direktLeseAuftraege") as? Int, g = ud.object(forKey: "direktLeseGroesse") as? Int
        return plane(bildBytes: bildBytes, nutzlast: nutzlast, mjpeg: mjpeg, anzahlWunsch: a, groesseWunsch: g)
    }
}

/// Misst je Bild, wie lange die Übertragung dauert (erster Kopf → Bildende) und wie lang die Lücke bis zum nächsten Bild ist.
/// Gefüttert wird je Rückmeldung eines Leseauftrags (Zeit, Bytes, ggf. Byte-Stelle des ersten Kopfs eines neuen Bildes
/// und Ende des EOF-Pakets). Die Daten eines Auftrags kommen nacheinander an, gesehen wird nur seine Rückmeldung: der Anfang
/// eines Bildes wird deshalb aus der Rate der folgenden Aufträge zurückgerechnet (frühestens ab der vorigen Rückmeldung).
struct BildUebertragung {
    struct Bericht { var bilder = 0, mittel = 0.0, max = 0.0, luecke = 0.0, rateMB = 0.0, nachEnde = 0.0, nachEndeMax = 0.0 }
    private var letzteT = 0.0, letztesEnde = 0.0
    private var laeuft = false, ersteT = 0.0, vorT = 0.0, ersteBytes = 0, bytes = 0
    private var n = 0, summe = 0.0, hoch = 0.0, lSumme = 0.0, lN = 0, bSumme = 0.0, dSumme = 0.0
    private var eN = 0, eSumme = 0.0, eHoch = 0.0

    mutating func rueckmeldung(t: Double, bytes len: Int, anfang: Int?, ende: Int?) {
        if laeuft {
            if let e = ende, anfang == nil || e <= anfang! { bytes += e; abschliessen(t) }
            else if let a = anfang { bytes += a; abschliessen(letzteT > 0 ? letzteT : t) }   // neues Bild ohne EOF des alten
            else { bytes += len }
        }
        if let a = anfang {
            laeuft = true; ersteT = t; vorT = letzteT
            if let e = ende, e > a { ersteBytes = e - a; bytes = ersteBytes; abschliessen(t) }
            else { ersteBytes = len - a; bytes = ersteBytes }
        }
        letzteT = t
    }
    private mutating func abschliessen(_ tEnde: Double) {
        laeuft = false
        guard vorT > 0 else { letztesEnde = tEnde; return }
        var start = vorT
        if bytes > ersteBytes && tEnde > ersteT {
            let rate = Double(bytes - ersteBytes) / (tEnde - ersteT)
            start = max(vorT, ersteT - Double(ersteBytes) / rate)
        }
        let d = tEnde - start
        if d > 0 && d < 1 {
            n += 1; summe += d; hoch = max(hoch, d); bSumme += Double(bytes); dSumme += d
            if letztesEnde > 0 && start >= letztesEnde { lSumme += start - letztesEnde; lN += 1 }
        }
        letztesEnde = tEnde
    }
    /// Zeit vom Bildende (Rückmeldung) bis das fertige Bild weitergegeben ist (Kopieren des letzten Stücks + Ausgabe)
    mutating func ausgegeben(nachEnde s: Double) { eN += 1; eSumme += s; eHoch = max(eHoch, s) }
    mutating func bericht() -> Bericht {
        var b = Bericht()
        b.bilder = n
        if n > 0 { b.mittel = summe / Double(n) * 1000; b.max = hoch * 1000; b.rateMB = dSumme > 0 ? bSumme / dSumme / 1e6 : 0 }
        if lN > 0 { b.luecke = lSumme / Double(lN) * 1000 }
        if eN > 0 { b.nachEnde = eSumme / Double(eN) * 1000; b.nachEndeMax = eHoch * 1000 }
        n = 0; summe = 0; hoch = 0; lSumme = 0; lN = 0; bSumme = 0; dSumme = 0; eN = 0; eSumme = 0; eHoch = 0
        return b
    }
}

/// Prüfstand ohne Karte (läuft in --usbton-test mit): Auftragsplan und Übertragungsmessung mit nachgebauten Strömen
func direktLeseSelbsttest() -> [(Bool, String)] {
    var r: [(Bool, String)] = []
    let nl = 16384
    let p010 = 3840 * 2160 * 3
    let a = DirektLesePlan.plane(bildBytes: p010, nutzlast: nl, mjpeg: false)
    r.append((a.anzahl == 16 && a.groesse % nl == 0 && a.groesse >= 1 << 20 && a.groesse <= 4 << 20 && a.anzahl * a.groesse >= p010,
              "Leseplan 4K P010: " + a.text))
    let b = DirektLesePlan.plane(bildBytes: 1920 * 1080 * 3 / 2, nutzlast: nl, mjpeg: false)
    r.append((b.anzahl == 16 && b.groesse == 1 << 20, "Leseplan 1080p NV12: " + b.text))
    let c = DirektLesePlan.plane(bildBytes: 0, nutzlast: nl, mjpeg: true)
    r.append((c.anzahl == 16 && c.groesse == 1 << 20, "Leseplan MJPEG: " + c.text))
    let d = DirektLesePlan.plane(bildBytes: p010, nutzlast: nl, mjpeg: false, anzahlWunsch: 6, groesseWunsch: 8)
    r.append((d.anzahl == 6 && d.groesse == 8 << 20 && d.ausDefaults, "Leseplan aus defaults (alter Stand 6 × 8 MB): " + d.text))
    let e = DirektLesePlan.plane(bildBytes: p010, nutzlast: nl, mjpeg: false, anzahlWunsch: 99, groesseWunsch: 3_000_000)
    r.append((e.anzahl == 32 && e.groesse % nl == 0 && e.groesse <= 3_000_000, "Leseplan begrenzt (99 Aufträge, 3 000 000 B): " + e.text))
    // Ströme nachbauen: Bild 24,9 MB alle 33,3 ms, Aufträge je 2 MB; EOF beendet einen Auftrag (kurzes Paket)
    func simuliere(rate: Double) -> BildUebertragung.Bericht {
        var m = BildUebertragung()
        let g = a.groesse, abstand = 1.0 / 30
        var t = 0.0
        for k in 0..<20 {
            let anfangT = Double(k) * abstand
            t = max(t, anfangT)
            var rest = p010, erster = true
            while rest > 0 {
                let teil = min(g, rest)
                t += Double(teil) / rate
                rest -= teil
                m.rueckmeldung(t: t, bytes: teil, anfang: erster ? 0 : nil, ende: rest == 0 ? teil : nil)
                erster = false
            }
        }
        return m.bericht()
    }
    let stoss = simuliere(rate: 1.2e9)          // am Stück mit 1,2 GB/s: 20,7 ms Übertragung, 12,6 ms Lücke
    r.append((abs(stoss.mittel - 20.7) < 0.6 && abs(stoss.luecke - 12.6) < 0.8 && abs(stoss.rateMB - 1200) < 30,
              String(format: "Messung Stoß (1,2 GB/s): Übertragung %.1f ms, Lücke %.1f ms, %.0f MB/s", stoss.mittel, stoss.luecke, stoss.rateMB)))
    let takt = simuliere(rate: Double(p010) * 30)  // über den ganzen Bildabstand verteilt: 33,3 ms, keine Lücke
    r.append((abs(takt.mittel - 33.3) < 0.6 && takt.luecke < 0.5,
              String(format: "Messung getaktet (746 MB/s): Übertragung %.1f ms, Lücke %.1f ms, %.0f MB/s", takt.mittel, takt.luecke, takt.rateMB)))
    return r
}

/// Steckbrief der Karte nur aus dem, was macOS schon weiß (IORegistry + Konfigurations-Beschreibung) – schickt nichts an
/// die Karte. Bekannte AT-Befehle sind nur 0x1f (Umrechnung SCHREIBEN) und 0x37 (Eingangssignal lesen); eine Abfrage für
/// Firmware/Chip-Kennung ist nicht bekannt, unbekannte Befehlsnummern werden bewusst NICHT ausprobiert (könnten schreiben).
func karteSteckbrief(_ z: DirektZiel = direktZielJetzt) -> String {
    var teile: [String] = []
    var gefunden = false
    for s in dienste("IOUSBHostDevice") {
        defer { IOObjectRelease(s) }   // alle freigeben (kein break: sonst blieben die übrigen Dienste offen)
        guard !gefunden, istZiel(s, z) else { continue }
        gefunden = true
        func text(_ k: [String]) -> String? {
            for n in k { if let v = IORegistryEntryCreateCFProperty(s, n as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String, !v.isEmpty { return v } }
            return nil
        }
        let hersteller = text(["kUSBVendorString", "USB Vendor Name"]), produkt = text(["kUSBProductString", "USB Product Name"])
        if let bcd = zahl(s, "bcdDevice") { teile.append(String(format: "Firmware (bcdDevice) %x.%02x", bcd >> 8, bcd & 0xff)) }
        if hersteller != nil || produkt != nil { teile.append("Gerät „\([hersteller, produkt].compactMap { $0 }.joined(separator: " "))“") }
        if let usb = zahl(s, "bcdUSB") { teile.append(String(format: "USB %x.%x", usb >> 8, (usb >> 4) & 0xf)) }
    }
    // Erweiterungseinheiten (UVC VC_EXTENSION_UNIT) aus der Konfigurations-Beschreibung: Nummer, GUID, Zahl der Steuerungen
    if let k = karteKonfiguration(z) {
        var i = 0, vc = false, xus: [String] = []
        while i + 2 < k.count {
            let l = Int(k[i]); if l == 0 { break }
            if k[i + 1] == 4 && l >= 9 && i + 6 < k.count { vc = k[i + 5] == 0x0e && k[i + 6] == 1 }
            if vc && k[i + 1] == 0x24 && l >= 22 && i + l <= k.count && k[i + 2] == 0x06 {
                let g = (0..<16).map { String(format: "%02x", k[i + 4 + $0]) }.joined()
                let realtek = Array(k[(i + 4)..<(i + 20)]) == atGUID
                xus.append("Einheit \(k[i + 3]) {\(g)} \(k[i + 20]) Steuerungen" + (realtek ? " (Realtek-AT)" : ""))
            }
            i += l
        }
        if !xus.isEmpty { teile.append("Erweiterungen: " + xus.joined(separator: "; ")) }
    }
    return teile.joined(separator: ", ")
}

/// 4K-Modi über 60 Hz, die die Karte gerade anbietet (für Protokoll und Wunschprüfung)
func vierKUeber60(_ modi: [DirektModus]) -> [DirektModus] { modi.filter { $0.w >= 3840 && $0.h >= 2160 && $0.fps > 60 } }

/// Ergebnis eines Stroms (stroemen)
/// Standbild nach einem Aussetzer der Karte (Log 1.12. 14:22:49): der USB-Bildstrom stand ~0,86 s, die Uhr der Karte (SCR)
/// sprang, danach schickte die Karte 60 s lang mit vollen 30 Bildwechseln/s fast nur noch dasselbe Bild – bis der Nutzer sie
/// von Hand zurücksetzte. Die Wächter (stumm, kein fertiges Bild, Stillstand) greifen da nicht: Daten kommen ja.
/// Hier: nach einem Aussetzer (Pause zwischen Rückmeldungen ≥ `pauseGrenze`) werden die nächsten `standDauer` s beobachtet.
/// Sind ≥ `anteil` der Bilder gleich dem vorigen (Stichprobe der Helligkeit), steht die Karte → Stufe 1: Bildstrom neu
/// aushandeln; steht sie danach wieder `standDauer` s → Stufe 2: Karte neu anmelden und neu übernehmen (= Zurücksetzen von
/// Hand). Danach nichts mehr (dann zeigt die Quelle wirklich ein Standbild, z. B. Pause), bis `ruhe` s lang alles normal lief.
/// Ohne vorherigen Aussetzer greift er nie ein – ein Pausenmenü allein löst nichts aus. Reine Rechnung (--usbton-test).
struct StandbildWaechter: Equatable {
    enum Schritt: Equatable { case nichts, stromNeu, karteNeu, aufgegeben }
    var pauseGrenze = 0.3, standDauer = 4.0, anteil = 0.9, ruhe = 120.0
    /// Prüfung 1.12.: nach Stufe 1 erst nach so langer Beobachtung die Karte neu anmelden. Log 14:27:00–14:27:17 (1440p120,
    /// nach Aussetzern von 815/930 ms): 17 s lang nur gleiche Bilder, danach lief die Karte VON SELBST weiter – mit 4 s wäre
    /// dort unnötig die ganze Karte neu angemeldet worden (Bild und Ton weg, die Quelle handelt HDMI evtl. neu aus).
    var standDauerNach = 20.0
    /// mindestens so viele Bilder im Beobachtungsfenster
    var mindestBilder = 20
    private(set) var stufe = 0
    private var beobachtenAb = -1.0
    private var gleich = 0, gesamt = 0
    private var stufeUm = -1e9

    var beobachtet: Bool { beobachtenAb >= 0 }
    /// Pause zwischen zwei Rückmeldungen des Bildstroms (s) – ab `pauseGrenze` beginnt die Beobachtung
    mutating func pause(_ dauer: Double, jetzt: Double) {
        guard dauer >= pauseGrenze else { return }
        beobachtenAb = jetzt; gleich = 0; gesamt = 0
    }
    /// neuer Bildstrom nach einem Eingriff: gleich wieder beobachten (hilft Stufe 1 nicht, folgt Stufe 2)
    mutating func nachEingriff(jetzt: Double) { if stufe > 0 && stufe < 3 { beobachtenAb = jetzt; gleich = 0; gesamt = 0 } }
    /// je fertigem Bild: gleich dem vorigen?
    mutating func bild(gleichWieVorher: Bool, jetzt: Double) -> Schritt {
        if stufe > 0 && beobachtenAb < 0 && jetzt - stufeUm > ruhe { stufe = 0 }
        guard beobachtenAb >= 0 else { return .nichts }
        gesamt += 1; if gleichWieVorher { gleich += 1 }
        guard jetzt - beobachtenAb >= (stufe >= 1 ? standDauerNach : standDauer) else { return .nichts }
        let steht = gesamt >= mindestBilder && Double(gleich) >= anteil * Double(gesamt)
        beobachtenAb = -1
        guard steht else { return .nichts }
        stufeUm = jetzt
        switch stufe {
        case 0: stufe = 1; return .stromNeu
        case 1: stufe = 2; return .karteNeu
        case 2: stufe = 3; return .aufgegeben
        default: return .nichts
        }
    }
    /// Kurzwerte für das Protokoll
    var zaehler: (gleich: Int, gesamt: Int) { (gleich, gesamt) }
}

/// Stichprobe eines Bildes für den Standbild-Wächter: 16×16 Stellen je 8 Byte aus der ersten Ebene (Helligkeit), FNV-1a
func bildStichprobe(_ basis: UnsafePointer<UInt8>, zeile: Int, zeilenBytes: Int, zeilen: Int) -> UInt64 {
    var h: UInt64 = 0xcbf29ce484222325
    guard zeilen > 0, zeilenBytes >= 8 else { return h }
    for yi in 0..<16 {
        let y = (2 * yi + 1) * zeilen / 32
        let z = basis + y * zeile
        for xi in 0..<16 {
            let x = min(zeilenBytes - 8, ((2 * xi + 1) * zeilenBytes / 32) & ~7)
            for k in 0..<8 { h = (h ^ UInt64(z[x + k])) &* 0x100000001b3 }
        }
    }
    return h
}

/// Prüfung 1.12.: einfarbiges Bild (alle Stichproben-Stellen byte-gleich: Schwarz beim HDMI-Neuaushandeln der Quelle,
/// Bild während eines Modus-Wechsels) ist kein „Karte hängt“ – das zählt der Standbild-Wächter nicht als gleiches Bild.
func bildEinfarbig(_ basis: UnsafePointer<UInt8>, zeile: Int, zeilenBytes: Int, zeilen: Int) -> Bool {
    guard zeilen > 0, zeilenBytes >= 8 else { return false }
    let x0 = min(zeilenBytes - 8, (zeilenBytes / 32) & ~7)
    let erst = UnsafeRawPointer(basis + (zeilen / 32) * zeile + x0).loadUnaligned(as: UInt64.self)
    for yi in 0..<16 {
        let z = basis + ((2 * yi + 1) * zeilen / 32) * zeile
        for xi in 0..<16 {
            let x = min(zeilenBytes - 8, ((2 * xi + 1) * zeilenBytes / 32) & ~7)
            if UnsafeRawPointer(z + x).loadUnaligned(as: UInt64.self) != erst { return false }
        }
    }
    return true
}

private struct StromErgebnis {
    /// Standbild nach Aussetzer: Bildstrom neu aushandeln (Endpunkt zurücksetzen)
    var standbild = false
    /// es kam mindestens ein Byte
    var lief = false
    /// nach dem Aushandeln kam kein Byte (Wächter)
    var stumm = false
    /// das Interface ist tot (Karte hat sich neu angemeldet oder ist weg) → neu greifen
    var geraetWeg = false
    /// lief, stand dann aber still (kein Rückruf mehr) → normaler Abbruch mit Neuanlauf
    var stillstand = false
}

/// Direktweg: Bypass steuert die Karte selbst (an macOS vorbei) – alle Formate, Wechsel im laufenden Betrieb.
final class Karte10 {
    /// welche Karte (erprobte Karten stehen in KartenFaehigkeiten, andere laufen als Versuch)
    let ziel: DirektZiel
    private var _aufbau: DirektAufbau
    /// Beschreibungen der Karte (nach einer Neuanmeldung neu gelesen)
    var aufbau: DirektAufbau { sperre.lock(); defer { sperre.unlock() }; return _aufbau }
    /// Karte beantwortet AT-Befehle (HDR→SDR-Umrechnung abschaltbar, Eingangssignal lesbar) – sonst ist HDR nur P010.
    /// Nicht erprobte Karten mit AT-Einheit: erst true, wenn sie beim Start wirklich geantwortet haben.
    var hatAT: Bool { sperre.lock(); defer { sperre.unlock() }; return _aufbau.atEinheit != nil && _atAntwortet }
    private var _atAntwortet: Bool
    var istVersuch: Bool { !ziel.erprobt }
    /// Karte, die Bypass gerade hält (auch während eines Neustarts mit `behalten`) – damit die Suche sie findet, obwohl
    /// sie bei AVFoundation nicht angemeldet ist. Nur Lesefaden schreibt; Lesen von überall (einfacher Wert).
    private static let gehaltenSperre = NSLock()
    private static var _gehalten: DirektZiel?
    static var gehalten: DirektZiel? {
        get { gehaltenSperre.lock(); defer { gehaltenSperre.unlock() }; return _gehalten }
        set { gehaltenSperre.lock(); _gehalten = newValue; gehaltenSperre.unlock() }
    }
    private var pipe: UInt8 = 1
    private var vsNummer: UInt16 = 1
    private let senke: (CMSampleBuffer) -> Void
    var meldung: ((String) -> Void)?
    var beendet: ((String?) -> Void)?
    /// neuer Modus läuft (für Anzeige und Takt)
    var modusNeu: ((DirektModus) -> Void)?
    /// neuer Modus mit Herkunft: automatisch = von Bypass gewählt (Eingang, Rückfall, Ausweichmodus) – NICHT als Wahl des
    /// Nutzers speichern. Kommt auf dem Hauptfaden direkt vor modusNeu.
    var modusGewechselt: ((DirektModus, _ automatisch: Bool) -> Void)?
    /// „erkannt“ hat sich geändert (Hauptfaden)
    var erkanntNeu: ((DirektErkannt) -> Void)?
    // Modi und laufender Modus: der Lesefaden schreibt, Hauptfaden (Einstellungen, Statuszeile) liest → nur unter der Sperre
    var breite: Int { aktuell?.w ?? 0 }
    var hoehe: Int { aktuell?.h ?? 0 }
    var fps: Int { aktuell?.fps ?? 0 }
    private var _modi: [DirektModus] = []
    private(set) var modi: [DirektModus] {
        get { sperre.lock(); defer { sperre.unlock() }; return _modi }
        set { sperre.lock(); _modi = newValue; sperre.unlock() }
    }
    private var _aktuell: DirektModus?
    private(set) var aktuell: DirektModus? {
        get { sperre.lock(); defer { sperre.unlock() }; return _aktuell }
        set { sperre.lock(); _aktuell = newValue; sperre.unlock() }
    }
    var zehnBit: Bool { aktuell?.art == .p010 }
    /// laufender Modus als Text („3840×2160 @ 60 Hz · NV12“, „-“ = noch keiner) – ändert sich bei jedem Wechsel
    var modusText: String { aktuell?.text ?? "-" }
    /// der laufende Modus wurde von Bypass gewählt (nicht vom Nutzer)
    var wahlAutomatisch: Bool { sperre.lock(); defer { sperre.unlock() }; return _laufAutomatisch }
    private var _laufAutomatisch = true
    /// Zusammenfassung für die Oberfläche: Karte, Eingang, gewählter Modus, warum
    var erkannt: DirektErkannt { sperre.lock(); defer { sperre.unlock() }; return _erkannt }
    private var _erkannt = DirektErkannt()
    /// zuletzt gelesenes Eingangssignal (vom Lesefaden; nil = noch nicht gelesen) – billig, für Hauptfaden und Kartentest
    var letzterEingang: KartenEingang? { sperre.lock(); defer { sperre.unlock() }; return _eingang }
    private var _eingang: KartenEingang?
    /// USB-Geschwindigkeit (Gbit/s, 0 = unbekannt), beim Start gelesen
    private var usbGbit = 0.0
    /// beim Start: Karte war eben noch bei Bypass (Neustart) → erst schnell greifen, ohne Neuanmeldung.
    /// Sonst (frischer Start, auch nach einem abgeschossenen Bypass) immer volle Übernahme mit Neuanmeldung:
    /// am 29.11. lieferte eine „frei“ gegriffene Karte nach dem Aushandeln kein einziges Byte.
    var schnell = false
    private let sperre = NSLock()
    private var _wunsch: DirektModus?
    /// _wunsch kam von Bypass (Rückfall/Ausweichmodus), nicht vom Nutzer – mit Grund für „erkannt“
    private var _wunschAutomatisch = false
    private var _wunschGrund: String?
    /// letzte Wahl des Nutzers (für den Rückweg nach einem Ausweichmodus)
    private var _nutzerWunsch: DirektModus?
    /// Modi, die in dieser Sitzung nicht liefen (falsche Bildgröße, nicht angenommen) – die automatische Wahl meidet sie
    private var _gesperrt = Set<String>()
    /// Rückweg auf die Wahl des Nutzers schon versucht (je Modus einmal je Sitzung)
    private var rueckwegVersucht = Set<String>()
    private var _hdr = false
    private var wechsel = false
    /// Zeitpunkt des letzten Wunschs: schnelle Wechsel hintereinander werden zusammengefasst (nur der letzte wird ausgehandelt)
    private var wunschUm = 0.0
    /// Text, der beim nächsten Modus vor die Meldung kommt (z. B. Rückfall von MJPEG)
    private var ersatzHinweis: String?
    /// Leseaufträge, die nach dem Abbrechen nicht zurückkamen: am Leben halten, bis das Interface geschlossen ist
    /// (danach schreibt der Kernel nicht mehr hinein) – dann freigeben (nur Lesefaden)
    private var nachzuegler: [(objekt: AnyObject, puffer: UnsafeMutableRawPointer, groesse: Int)] = []
    /// letzter Wunsch überhaupt (für die Vorderflanke: ein einzelner Wechsel gilt sofort)
    private var letzterWunschUm = 0.0
    /// seit wann der Wunsch wartet (für „Einstellung wirksam nach … ms“); 0 = nichts offen
    private var wunschSeit = 0.0
    /// Start der Karte (für „Karte bereit nach … ms“); 0 = schon gemeldet
    private var startUm = 0.0
    /// erstes Bild eines neu ausgehandelten Stroms steht noch aus
    private var erstesBildOffen = false
    /// erstes Bild nach dem Start ist da (ms seit starte) – Hauptfaden
    var bereit: ((Double) -> Void)?
    /// Ladeanzeige (nur lesen, Hauptfaden): Start, Moduswechsel und HDR-Schalter bis zum ersten neuen Bild
    private(set) var gestartetUm = 0.0
    /// seit starte() kam noch kein Bild
    var startOffen: Bool { sperre.lock(); defer { sperre.unlock() }; return startUm > 0 }
    /// ein gewünschter Modus wartet auf sein erstes Bild (0 = nichts offen)
    var wechselSeit: Double { sperre.lock(); defer { sperre.unlock() }; return wunschSeit }
    /// der gewünschte Modus ist noch nicht ausgehandelt (sonst: wartet nur noch aufs erste Bild)
    var wechselWirdAusgehandelt: Bool { sperre.lock(); defer { sperre.unlock() }; return wechsel }
    /// HDR-Befehl an die Karte läuft oder das erste Bild danach fehlt noch
    var hdrUmschaltenOffen: Bool { sperre.lock(); defer { sperre.unlock() }; return atOffen > 0 || hdrBildAb >= 0 || hdrNachErstemBild }
    private var atOffen = 0
    private var hdrBildAb = -1
    /// beim Anhalten die Karte NICHT an macOS zurückgeben (Neustart: gleich wieder übernehmen, ohne Neuanmeldung)
    var behalten = false
    // USB-Ton (usbton.swift, 29.11.): Ton der Karte im Direktweg selbst über USB lesen statt über Core Audio.
    // main.swift setzt Erlaubnis und Senke vor starte(); gegriffen wird gleich nach dem Bild-Interface (gleiches Rennen gegen
    // macOS), losgelassen in freigeben() – also immer, BEVOR die Karte neu angemeldet und an macOS zurückgegeben wird.
    var usbTonErlaubt = false
    /// Stereo-PCM (Float, verschachtelt), Frames, mach-Zeit des letzten Pakets – kommt auf der USB-Ton-Warteschlange
    var usbTonSenke: ((UnsafePointer<Float>, Int, UInt64) -> Void)?
    /// Zustand des USB-Tons hat sich geändert (Hauptfaden)
    var usbTonMeldung: ((UsbTon.Zustand) -> Void)?
    private var _usbTon: UsbTon?
    /// .greift = wird noch gegriffen (main wartet dann mit dem Core-Audio-Weg), .laeuft, .gescheitert/.aus = Core-Audio-Weg
    var usbTonZustand: UsbTon.Zustand {
        sperre.lock(); let t = _usbTon, erlaubt = usbTonErlaubt, uebernommen = _uebernommen, versucht = _usbTonVersucht; sperre.unlock()
        if let t { return t.zustand }
        // Fortnite-120 (Log 1.12. 14:33:56): Core Audio wurde verbunden, bevor das Greifen überhaupt begann – solange in dieser
        // Instanz noch kein Greifen lief, gilt „greift“ (main wartet höchstens ~7,5 s, dann Core Audio)
        return erlaubt && (!uebernommen || !versucht) ? .greift : .aus
    }
    /// in dieser Instanz wurde das Greifen schon angestoßen
    private var _usbTonVersucht = false
    /// geparkter USB-Ton (Neustart ohne Neuanmeldung, siehe UsbTon.parken) – die nächste Instanz übernimmt ihn
    private static let parkSperre = NSLock()
    private static var _geparkt: (ziel: DirektZiel, ton: UsbTon)?
    /// geparkten USB-Ton endgültig freigeben (vor jeder Neuanmeldung, beim Zurückgeben an macOS) – nie vom Hauptfaden
    static func geparktenTonLoslassen() {
        parkSperre.lock(); let g = _geparkt; _geparkt = nil; parkSperre.unlock()
        guard let g else { return }
        protokoll("USB-Ton: geparktes Ton-Interface freigegeben (nicht übernommen)")
        g.ton.stoppe(leise: true)
    }
    private static func geparktenTonHolen(_ z: DirektZiel) -> UsbTon? {
        parkSperre.lock(); defer { parkSperre.unlock() }
        guard let g = _geparkt, g.ziel == z, g.ton.zustand == .laeuft else { return nil }
        _geparkt = nil
        return g.ton
    }
    /// vor der Neuanmeldung (schnappen voll): Instanz mit gelesener Beschreibung anlegen, noch nicht starten – die
    /// Übernahme-Schleife versucht damit das Ton-Interface schon zu öffnen, sobald die neue Anmeldung auftaucht
    private func usbTonVorab() -> UsbTon? {
        usbTonWechsel.lock(); defer { usbTonWechsel.unlock() }
        guard usbTonErlaubt, let senke = usbTonSenke else { return nil }
        sperre.lock(); let alt = _usbTon; sperre.unlock()
        if let alt { return alt.gestartet ? nil : alt }
        let (v, _) = UsbTonVorbereitung.lies(ziel)
        guard let v else { return nil }
        let t = UsbTon(ziel: ziel, senke: senke)
        t.vorbereitet = v
        t.geaendert = { [weak self] z in self?.usbTonMeldung?(z) }
        t.ohneDaten = { [weak self] in self?.usbTonOhneDaten() }
        sperre.lock(); _usbTon = t; sperre.unlock()
        return t
    }
    var usbTonRate: Double { sperre.lock(); defer { sperre.unlock() }; return _usbTon?.rate ?? 48000 }
    /// gleich nach dem Öffnen des Bild-Interfaces: Ton-Interface greifen (läuft auf der eigenen USB-Ton-Warteschlange weiter)
    private func usbTonGreifen() {
        // Prüfung 1.12.: nie gleichzeitig mit usbTonNeuGreifen (Rettungs-Warteschlange) – sonst greifen zwei Instanzen dasselbe Interface
        usbTonWechsel.lock(); defer { usbTonWechsel.unlock() }
        guard usbTonErlaubt, let senke = usbTonSenke else { return }
        sperre.lock(); let alt = _usbTon; _usbTonVersucht = true; sperre.unlock()
        if let alt {
            // vorab angelegt (schnappen voll): jetzt starten – das Interface ist womöglich schon offen
            if !alt.gestartet { alt.starte() }
            return
        }
        // Neustart ohne Neuanmeldung: den geparkten, laufenden USB-Ton der vorigen Instanz übernehmen
        if let g = Karte10.geparktenTonHolen(ziel) {
            g.uebernehmen(geaendert: { [weak self] z in self?.usbTonMeldung?(z) }, ohneDaten: { [weak self] in self?.usbTonOhneDaten() })
            sperre.lock(); _usbTon = g; sperre.unlock()
            protokoll("USB-Ton: läuft weiter über den Neustart (Ton-Interface blieb gegriffen)")
            let m = usbTonMeldung
            DispatchQueue.main.async { m?(.laeuft) }
            return
        }
        let t = UsbTon(ziel: ziel, senke: senke)
        // Beschreibung gleich hier (aus dem Speicher von macOS), damit greifen() sofort öffnet
        t.vorbereitet = UsbTonVorbereitung.lies(ziel).0
        t.geaendert = { [weak self] z in self?.usbTonMeldung?(z) }
        t.ohneDaten = { [weak self] in self?.usbTonOhneDaten() }
        sperre.lock(); _usbTon = t; sperre.unlock()
        t.starte()
    }
    /// Ton-Interface freigeben (wartet bis die laufenden Übertragungen zurück sind, höchstens ~0,7 s) – nur Lesefaden
    private func usbTonLoslassen() {
        usbTonWechsel.lock(); defer { usbTonWechsel.unlock() }
        sperre.lock(); let t = _usbTon; _usbTon = nil; let park = behalten && _stopp; sperre.unlock()
        // Neustart ohne Neuanmeldung (behalten): laufenden USB-Ton parken statt freigeben (Fortnite-120, siehe UsbTon.parken)
        if park, let t, t.zustand == .laeuft, ud.object(forKey: "direktUsbTonParken") as? Bool ?? true {
            Karte10.geparktenTonLoslassen()
            t.parken()
            Karte10.parkSperre.lock(); Karte10._geparkt = (ziel, t); Karte10.parkSperre.unlock()
            protokoll("USB-Ton: Ton-Interface bleibt für den Neustart gegriffen")
            return
        }
        t?.stoppe()
    }
    /// USB-Ton bleibt stumm, obwohl UsbTon sein Interface schon neu eingestellt hat (nur leere Pakete, Log 1.12. 14:09–14:14).
    /// Stufen, jeweils ohne Zutun des Nutzers: 1. Ton-Interface ganz freigeben und neu greifen (Bild läuft weiter),
    /// 2. Karte neu anmelden und neu übernehmen (wie Direktweg aus/an – half am 30.11. und 1.12. von Hand),
    /// 3. bleibt es auch danach stumm: USB-Ton aufgeben, Ton der Karte über Core Audio.
    private func usbTonOhneDaten() {
        Karte10.rettungQ.async { [weak self] in
            guard let self else { return }
            let jetzt = CACurrentMediaTime()
            self.sperre.lock()
            let nachKarteNeu = self.usbTonKarteNeuUm > 0 && jetzt - self.usbTonKarteNeuUm < 300
            self.usbTonRettungen = self.usbTonRettungen.filter { jetzt - $0 < 180 }
            let vorher = self.usbTonRettungen.count
            self.usbTonRettungen.append(jetzt)
            let t = self._usbTon, ok = self._uebernommen && !self._stopp
            self.sperre.unlock()
            guard ok, let t else { return }
            // kommt auch kein Bild (Konsole aus, kein Signal), ist leerer Ton normal – nichts neu starten, in 30 s neu prüfen
            let b0 = self.bilder; usleep(600_000)
            if self.bilder == b0 {
                self.sperre.lock(); self.usbTonRettungen.removeLast(); let folge = self.usbTonOhneBildFolge; self.usbTonOhneBildFolge += 1; self.sperre.unlock()
                let warte = min(300, 30 * pow(2, Double(min(folge, 4))))
                if folge < 3 || folge % 10 == 0 { protokoll("Direktweg: USB-Ton leer, aber auch kein Bild von der Karte (kein Signal?) – kein Neustart, prüfe in \(Int(warte)) s wieder") }
                Karte10.rettungQ.asyncAfter(deadline: .now() + warte) { t.datenWaechterNeu() }
                return
            }
            self.sperre.lock(); self.usbTonOhneBildFolge = 0; self.sperre.unlock()
            if nachKarteNeu {
                protokoll("Direktweg: USB-Ton bleibt auch nach dem Karten-Neustart stumm – Ton der Karte jetzt über Core Audio")
                t.aufgeben("die Karte schickt über USB nur leere Ton-Pakete")
            } else if vorher == 0 {
                protokoll("Direktweg: USB-Ton stumm – Ton-Interface ganz freigeben und neu greifen (Bild läuft weiter, Karte bleibt übernommen)")
                self.usbTonNeuGreifen()
            } else {
                protokoll("Direktweg: USB-Ton auch nach neuem Greifen stumm – Karte neu starten (wie Direktweg aus/an)")
                self.sperre.lock(); self.usbTonKarteNeuUm = jetzt; self.karteNeuWunsch = true; self.karteNeuGrund = "USB-Ton stumm"; self.sperre.unlock()
                self.abbrechen()
            }
        }
    }
    /// Ton-Interface freigeben und neu greifen, ohne dass main auf Core Audio umschaltet (die alte Instanz meldet ihr Ende
    /// nicht mehr; die neue schreibt in dieselbe Senke). Scheitert die neue, meldet sie das wie gewohnt (→ Core Audio).
    private func usbTonNeuGreifen() {
        usbTonWechsel.lock(); defer { usbTonWechsel.unlock() }
        sperre.lock(); let alt = _usbTon; _usbTon = nil; sperre.unlock()
        alt?.stoppe(leise: true)
        sperre.lock(); let ok = _uebernommen && !_stopp; sperre.unlock()
        if ok { usbTonGreifen() }
    }
    /// gewünschter Modus (Wechsel im laufenden Betrieb) – das ist die Wahl des NUTZERS (nil = automatisch).
    /// Ein einzelner Wechsel wird sofort ausgehandelt; kommen mehrere schnell hintereinander (Liste durchklicken),
    /// wartet die Karte, bis 0,3 s lang kein neuer kam, und handelt nur den letzten aus.
    var wunsch: DirektModus? {
        get { sperre.lock(); defer { sperre.unlock() }; return _wunsch }
        set {
            sperre.lock()
            let jetzt = CACurrentMediaTime()
            wunschUm = jetzt - letzterWunschUm < 0.3 ? jetzt : 0
            letzterWunschUm = jetzt
            _wunsch = newValue; _wunschAutomatisch = false; _wunschGrund = nil; _nutzerWunsch = newValue
            // ausdrücklich gewählt: in dieser Sitzung gesperrte Modi wieder erlauben (der Nutzer will es noch einmal versuchen)
            if let n = newValue { _gesperrt.remove(n.schluessel); rueckwegVersucht.remove(n.schluessel) }
            wechsel = true; wunschSeit = jetzt
            sperre.unlock(); abbrechen()
        }
    }
    /// Bypass wechselt selbst (HDR-Format angleichen) – wird NICHT als Wahl des Nutzers gespeichert (Fortnite-120, Log 1.12.:
    /// „HDR on“ wechselte still auf P010 mit weniger Hz, das wurde als direktModus gemerkt → jeder Start in 4K30/1440p60).
    /// Gilt in dieser Sitzung wie eine Wahl (kein stiller Rückweg nach 60 s).
    func wunschAutomatisch(_ m: DirektModus, grund: String) {
        sperre.lock()
        let jetzt = CACurrentMediaTime()
        wunschUm = 0; letzterWunschUm = jetzt
        _wunsch = m; _nutzerWunsch = m; _wunschAutomatisch = true; _wunschGrund = grund
        _gesperrt.remove(m.schluessel)
        wechsel = true; wunschSeit = jetzt
        sperre.unlock(); abbrechen()
    }
    /// AT-Befehle außerhalb des Lesefadens (HDR-Schalter, Kartentest): nicht auf dem Hauptfaden warten (bis 1,5 s je Befehl)
    static let atQ = DispatchQueue(label: "Direktweg.AT", qos: .userInitiated)
    /// Arbeit auf der AT-Warteschlange (USB-Steuerbefehle), Ergebnis auf dem Hauptfaden
    static func imHintergrund<T>(_ arbeit: @escaping () -> T, fertig: @escaping (T) -> Void) {
        atQ.async { let r = arbeit(); DispatchQueue.main.async { fertig(r) } }
    }
    /// Eingangssignal ohne den Hauptfaden zu blockieren: kennt der Lesefaden es schon, sofort (auf dem Hauptfaden);
    /// sonst per AT-Befehl auf der AT-Warteschlange. Karten ohne AT-Befehle → .unbekannt.
    func eingangAbfragen(_ fertig: @escaping (KartenEingang) -> Void) {
        if let e = letzterEingang, e != .unbekannt { DispatchQueue.main.async { fertig(e) }; return }
        guard hatAT else { DispatchQueue.main.async { fertig(.unbekannt) }; return }
        let z = ziel
        Karte10.imHintergrund({ karteEingangLesen(z) }, fertig: fertig)
    }
    /// HDR: Umrechnung der Karte aus, Bild wird als PQ/BT.2020 gezeigt
    var hdr: Bool {
        get { sperre.lock(); defer { sperre.unlock() }; return _hdr }
        set {
            sperre.lock(); _hdr = newValue; let wartet = hdrNachErstemBild; let at = _aufbau.atEinheit != nil && _atAntwortet
            if !wartet && at { atOffen += 1 }; sperre.unlock()
            // ohne AT-Befehle nichts an die Karte schicken (HDR geht dann nur über P010, main wechselt das Format)
            guard at else { return }
            // ein unkomprimierter Modus wird gerade ausgehandelt: der Lesefaden schaltet nach dem ersten Bild selbst um
            if wartet { return }
            let z = ziel
            Karte10.atQ.async { [weak self] in
                karteHDRzuSDR(!newValue, ziel: z)
                if let self {
                    self.sperre.lock(); self.umrechnungAus = newValue
                    self.atOffen -= 1; if self.atOffen == 0 { self.hdrBildAb = self._bilder + 2 }
                    self.sperre.unlock()
                }
            }
        }
    }
    /// HDR→SDR-Umrechnung der Karte ist gerade aus (AT 0x1f 0) – nur dann ist das Bild wirklich PQ
    private var umrechnungAus = false
    /// Unkomprimiert + HDR: ausgehandelt wird mit eingeschalteter Umrechnung (SDR), ausgeschaltet erst nach dem ersten
    /// fertigen Bild. So lief 4K30 P010 HDR am 26.11. (HDR kam nach dem Strom); Aushandeln mit Umrechnung aus ließ die
    /// Karte bei P010 (1080p60, 1440p60, 4K30) stumm – kein einziges Byte, bis sie neu angemeldet wurde.
    private var hdrNachErstemBild = false
    /// Modusliste schon einmal ins Protokoll geschrieben (je Direktweg-Start einmal)
    private var modiProtokolliert = false
    /// Modus des letzten Stroms (für das Zurücksetzen des Endpunkts beim Wechsel)
    private var letzterStrom: DirektModus?
    /// zuletzt protokollierter Auftragsplan (nur bei Änderung ins Protokoll)
    private var letzterPlan: DirektLesePlan?
    /// Wunschmodus, der gerade nicht in der Liste der Karte steht (einmal melden)
    private var fehlenderWunschGemeldet: String?
    /// nächster Strom: Endpunkt vorher zurücksetzen (nach einem stummen Strom)
    private var endpunktZuruecksetzen = false
    /// Modi, für die der Bild-Wächter (Daten, aber nie ein fertiges Bild) schon einmal ausgewichen ist
    private var bildWaechterGewechselt = Set<String>()
    /// Karte ist übernommen (Interface offen) – vorher läuft noch schnappen()
    var uebernommen: Bool { sperre.lock(); defer { sperre.unlock() }; return _uebernommen }
    private var _uebernommen = false
    private var uebernommenUm = 0.0
    /// Sekunden seit der Übernahme (0 = noch nicht übernommen) – kurz danach ordnet macOS seine Geräteliste noch um
    var seitUebernahme: Double { sperre.lock(); defer { sperre.unlock() }; return _uebernommen ? CACurrentMediaTime() - uebernommenUm : 0 }
    /// Karte ohne laufenden Direktweg an macOS zurückgeben (z. B. wenn ein Neustart nicht wieder übernehmen konnte)
    static func zurueckgeben(_ z: DirektZiel) {
        atQ.async {
            if gehalten == z { gehalten = nil }
            geparktenTonLoslassen()
            if let d = karteGeraet(z) { _ = d.pointee.pointee.USBDeviceOpen(d); _ = d.pointee.pointee.USBDeviceReEnumerate(d, 0); _ = d.pointee.pointee.Release(d) }
            usleep(300_000); karteHDRzuSDR(true, ziel: z)
            protokoll("Direktweg: Karte an macOS zurückgegeben")
        }
    }
    /// offenes Interface – nur unter der Sperre (abbrechen() kommt auch vom Hauptfaden: nie auf ein schon freigegebenes)
    private var _ifc: IfcRef?
    private var _stopp = false
    private var stopp: Bool { sperre.lock(); defer { sperre.unlock() }; return _stopp }
    /// stoppe() wurde schon gerufen (Lesefaden hält an, Ende kommt über `beendet`)
    var stoppt: Bool { stopp }
    private var faden: Thread?
    private var _bilder = 0
    var bilder: Int { sperre.lock(); defer { sperre.unlock() }; return _bilder }
    private let fertigSignal = DispatchSemaphore(value: 0)
    /// Abstand Host-Uhr (CMClock) – CACurrentMediaTime, für Zeitstempel aus Rückmeldezeiten
    private let hostVersatz = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) - CACurrentMediaTime()
    private var letztePts = 0.0
    // Selbstheilung (1.12.): Standbild nach Aussetzer (nur Lesefaden) und Wunsch „Karte neu starten“ (unter `sperre`)
    private var standbild = StandbildWaechter()
    private var karteNeuWunsch = false
    private var karteNeuGrund = ""
    /// USB-Ton blieb stumm (nur leere Pakete): Zeitpunkte der Rettungen (unter `sperre`) und des Karten-Neustarts deswegen
    private var usbTonRettungen: [Double] = []
    private var usbTonKarteNeuUm = 0.0
    /// Neu-Greifen des Ton-Interfaces und Loslassen nie gleichzeitig
    private let usbTonWechsel = NSRecursiveLock()
    /// USB-Ton leer ohne Bild (Konsole aus): Wartezeit bis zur nächsten Prüfung wächst (30 s … 5 min), statt alle 37 s
    /// das Ton-Interface zweimal neu einzustellen und das Protokoll zu füllen
    private var usbTonOhneBildFolge = 0
    private static let rettungQ = DispatchQueue(label: "Direktweg.Rettung", qos: .userInitiated)

    init(ziel: DirektZiel, senke: @escaping (CMSampleBuffer) -> Void) {
        self.ziel = ziel; self.senke = senke
        direktZielJetzt = ziel
        _aufbau = karteAufbau(ziel) ?? DirektAufbau()
        _atAntwortet = ziel.faehigkeit?.atErprobt ?? false
        _modi = _aufbau.modi
    }

    func starte(modus: DirektModus?, hdr: Bool) {
        sperre.lock()
        _wunsch = modus; _nutzerWunsch = modus; _wunschAutomatisch = false; _hdr = hdr
        startUm = CACurrentMediaTime(); gestartetUm = startUm
        sperre.unlock()
        let t = Thread { [weak self] in self?.lauf() }
        t.qualityOfService = .userInteractive; t.name = "Direktweg"
        faden = t; t.start()
    }
    func stoppe() { sperre.lock(); _stopp = true; sperre.unlock(); abbrechen() }
    /// beim Beenden der App: anhalten und warten, bis die Karte an macOS zurückgegeben ist (samt Nacharbeit auf atQ)
    func stoppeUndWarte() {
        stoppe(); _ = fertigSignal.wait(timeout: .now() + 4)
        let s = DispatchSemaphore(value: 0); Karte10.atQ.async { s.signal() }; _ = s.wait(timeout: .now() + 2.5)
    }
    private func abbrechen() { sperre.lock(); if let i = _ifc { _ = i.pointee.pointee.AbortPipe(i, pipe) }; sperre.unlock() }

    /// Zusammenfassung ändern; bei Änderung auf dem Hauptfaden melden
    private func erkanntSetzen(_ f: (inout DirektErkannt) -> Void) {
        sperre.lock(); var e = _erkannt; f(&e); let neu = e != _erkannt; _erkannt = e; sperre.unlock()
        if neu { DispatchQueue.main.async { self.erkanntNeu?(e) } }
    }
    private func eingangMerken(_ e: KartenEingang) {
        let at = hatAT
        sperre.lock(); _eingang = e; sperre.unlock()
        erkanntSetzen { $0.eingang = e == .unbekannt && !at ? "Unknown – the card doesn’t report it" : e.text }
    }
    /// Steckbrief für „erkannt“ (Karte, UVC, USB, AT, Formate, 10 Bit) – Lesefaden
    private func erkanntKarte() {
        let a = aufbau, at = hatAT, m = modi
        var k = "\(ziel.name) (\(ziel.kennung)) · UVC \(a.uvcText)"
        if usbGbit > 0 { k += " · " + gbitText(usbGbit) }
        k += at ? " · AT commands" : ""
        var lesbar: [String] = []
        for f in a.formate where f.art != nil { let n = f.art == .p010 ? "P010 (10-bit)" : f.name; if !lesbar.contains(n) { lesbar.append(n) } }
        var nicht: [String] = []
        for f in a.formate where f.art == nil && !nicht.contains(f.name) { nicht.append(f.name) }
        // 10-Bit je Auflösung: höchste Rate
        var zehn: [String] = []
        var gesehen = Set<String>()
        for x in m.filter({ $0.art == .p010 }).sorted(by: { ($0.h, $0.fps) > ($1.h, $1.fps) }) where !gesehen.contains("\(x.w)x\(x.h)") {
            gesehen.insert("\(x.w)x\(x.h)"); zehn.append(x.kurzname)
        }
        let versuch = istVersuch
        erkanntSetzen {
            $0.karte = k; $0.erprobt = !versuch; $0.at = at
            $0.formate = lesbar.joined(separator: " · "); $0.nichtLesbar = nicht.joined(separator: " · ")
            $0.zehnBit = zehn.joined(separator: " · "); $0.hdrMoeglich = at || !zehn.isEmpty
            if !at { $0.eingang = "Unknown – the card doesn’t report it" }
        }
    }

    private func videoInterface() -> IfcRef? {
        for s in dienste("IOUSBHostInterface") {
            defer { IOObjectRelease(s) }
            var par: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(s, kIOServicePlane, &par) == KERN_SUCCESS else { continue }
            let passt = istZiel(par, ziel); IOObjectRelease(par)
            guard passt else { continue }
            guard let i: IfcRef = plugin(s, typ: kUserClientInterface, iid: kIfc942) else { continue }
            var cls: UInt8 = 0, sub: UInt8 = 0
            _ = i.pointee.pointee.GetInterfaceClass(i, &cls); _ = i.pointee.pointee.GetInterfaceSubClass(i, &sub)
            if cls == 0x0e && sub == 2 { return i }
            _ = i.pointee.pointee.Release(i)
        }
        return nil
    }

    @discardableResult
    private func neuAnmelden() -> String {
        guard let d = karteGeraet(ziel) else { return "Device not found" }
        let o = d.pointee.pointee.USBDeviceOpen(d)
        let r = d.pointee.pointee.USBDeviceReEnumerate(d, 0)
        _ = d.pointee.pointee.Release(d)
        return String(format: "Open %08x, re-enumeration %08x", UInt32(bitPattern: o), UInt32(bitPattern: r))
    }

    /// Karte vor macOS öffnen. `voll` = false (Neustart, Karte war eben noch bei Bypass, oder sie hat sich eben selbst neu
    /// angemeldet): erst schauen, ob sie frei ist. Sonst klassisch: neu anmelden, warten bis weg, dann sofort greifen.
    /// Scheitert die klassische Übernahme, gleich ein zweiter voller Anlauf (macOS war schneller), bevor aufgegeben wird.
    private func schnappen(voll: Bool) -> IfcRef? {
        if !voll {
            if let i = videoInterface() {
                if i.pointee.pointee.USBInterfaceOpen(i) == kIOReturnSuccess { protokoll("Direktweg: Karte war frei"); usbTonGreifen(); return i }
                _ = i.pointee.pointee.Release(i)
            }
            protokoll("Direktweg: schnelle Übernahme ohne Neuanmeldung ging nicht")
            return nil
        }
        // jede Neuanmeldung macht ein geparktes Ton-Interface ungültig
        Karte10.geparktenTonLoslassen()
        // Ton-Beschreibung VOR der Neuanmeldung lesen (Fortnite-120): danach zählt jede Millisekunde gegen macOS' Audiotreiber
        let tonVorab = usbTonVorab()
        var tonVersucheFrueh = 0
        // Fortnite-120 / Start (Log 1.12. 11:14, 11:56, 29.11.): scheitert jeder Open-Versuch der neuen Anmeldung, hat macOS sie
        // zuerst geöffnet – Warten hilft dann nicht, nach 1,5 s gleich der nächste Anlauf (vorher 8 s); ein dritter Anlauf vor
        // dem Rückfall auf macOS
        for runde in 1...3 where !stopp {
            tonVorab?.fruehLoslassen()
            let ab = CACurrentMediaTime()
            let ergebnis = neuAnmelden()
            // Abmelden abwarten (Diagnose 29.11.: meldet sich die Karte gar nicht ab, greift die Übernahme die alte Anmeldung)
            var weg = false
            for _ in 0..<200 { if let i = videoInterface() { _ = i.pointee.pointee.Release(i); usleep(10_000) } else { weg = true; break } }
            let wegText = weg ? "abgemeldet nach \(Int(((CACurrentMediaTime() - ab) * 1000).rounded())) ms" : "meldete sich in 2 s nicht ab"
            let ende = CACurrentMediaTime() + 8
            var versuche = 0
            var ersterFehlversuch = 0.0
            var letzterFehler: IOReturn = 0
            var tonOffen = false
            while CACurrentMediaTime() < ende && !stopp {
                if let i = videoInterface() {
                    versuche += 1
                    let r = i.pointee.pointee.USBInterfaceOpen(i)
                    if r == kIOReturnSuccess {
                        usbTonGreifen()
                        protokoll("Direktweg: Karte übernommen (Versuch \(versuche)" + (runde > 1 ? ", Anlauf \(runde)" : "") + "; \(ergebnis), \(wegText))"
                                  + (tonOffen ? " · Ton-Interface schon gegriffen (\(tonVersucheFrueh) Versuche)" : ""))
                        return i
                    }
                    _ = i.pointee.pointee.Release(i)
                    letzterFehler = r
                    // Ton-Interface im selben Zug versuchen (nicht erst nach dem Bild-Interface)
                    if !tonOffen, let t = tonVorab { tonVersucheFrueh += 1; tonOffen = t.fruehGreifen() }
                    if ersterFehlversuch == 0 { ersterFehlversuch = CACurrentMediaTime() }
                    if runde < 3 && CACurrentMediaTime() - ersterFehlversuch > 1.5 { break }
                    usleep(500)
                } else {
                    if !tonOffen, let t = tonVorab { tonVersucheFrueh += 1; tonOffen = t.fruehGreifen() }
                    usleep(500)
                }
            }
            protokoll("Direktweg: Übernahme " + (stopp ? "abgebrochen" : "gescheitert") + " nach \(versuche) Versuchen (Anlauf \(runde), \(ergebnis), \(wegText)"
                      + (letzterFehler != 0 ? String(format: ", Open zuletzt 0x%08x", UInt32(bitPattern: letzterFehler)) : "") + ")")
        }
        // gescheitert: vorab angelegten USB-Ton (womöglich schon offen) wieder abgeben
        if tonVorab != nil { usbTonLoslassen() }
        return nil
    }

    private func steuer(_ i: IfcRef, set: Bool, sel: UInt16, _ b: inout [UInt8]) -> IOReturn {
        var q = IOUSBDevRequest(bmRequestType: set ? 0x21 : 0xA1, bRequest: set ? 0x01 : 0x81, wValue: sel << 8, wIndex: vsNummer,
                                wLength: UInt16(b.count), pData: &b, wLenDone: 0)
        return i.pointee.pointee.ControlRequest(i, 0, &q)
    }

    /// Antwortet eine (nicht erprobte) Karte mit AT-Einheit wirklich? Nur lesend (AT 0x37). Lesefaden, vor der Übernahme.
    private func atPruefen() {
        let a = aufbau
        guard a.atEinheit != nil, ziel.faehigkeit?.atErprobt != true else { return }
        var e = karteEingangLesen(ziel)
        if e == .unbekannt { usleep(300_000); e = karteEingangLesen(ziel) }
        let ok = e != .unbekannt
        sperre.lock(); _atAntwortet = ok; sperre.unlock()
        if ok { eingangMerken(e) }
        protokoll("Direktweg: AT-Einheit \(a.atEinheit ?? 0) " + (ok ? "antwortet (Eingang \(e.text)) – AT-Befehle an" : "antwortet nicht – ohne AT-Befehle (HDR nur über 10 Bit)"))
    }

    /// Eingang lesen, einen bloßen AT-Fehler einmal kurz wiederholen (Lesefaden)
    private func eingangJetzt() -> KartenEingang {
        guard hatAT else { return .unbekannt }
        var e = karteEingangLesen(ziel)
        if e == .unbekannt && !stopp { usleep(300_000); e = karteEingangLesen(ziel) }
        eingangMerken(e)
        return e
    }

    private struct Wahl { let modus: DirektModus; let automatisch: Bool; let warum: String }
    /// HDR auf Karten mit AT-Befehlen in 8 Bit mit voller Bildrate statt P010 mit weniger Hz (Fortnite-120: jetzt Standard –
    /// P010 kann höchstens 1440p60/4K30, 8-Bit-PQ kommt über AT unverändert an). Standard AUS (Nutzer will 10 Bit, auch mit weniger Hz – 1.12. abends bestätigt); an: defaults write … hdrAchtBitVoll -bool YES
    static var hdrAchtBitVoll: Bool { ud.object(forKey: "hdrAchtBitVoll") as? Bool ?? false }

    /// Modus wählen: Wahl des Nutzers (bzw. ein Rückfall), sonst automatisch passend zum Eingang (direktAutoWahl)
    private func waehle() -> Wahl? {
        sperre.lock(); let w = _wunsch, wAuto = _wunschAutomatisch, grund = _wunschGrund, gesperrt = _gesperrt, h = _hdr; sperre.unlock()
        let alle = modi
        let frei = alle.filter { !gesperrt.contains($0.schluessel) }
        let at = hatAT
        // ohne AT-Befehle rechnet die Karte HDR in 8 Bit in SDR um → bei HDR das 10-Bit-Format nehmen
        let zehnNoetig = h && !at && alle.contains { $0.art == .p010 }
        if let w, let m = alle.first(where: { $0.schluessel == w.schluessel }), !zehnNoetig || m.art == .p010,
           !wAuto ? true : !gesperrt.contains(m.schluessel) {
            return Wahl(modus: m, automatisch: wAuto, warum: wAuto ? (grund ?? "automatic fallback") : "your choice")
        }
        // Wunsch steht nicht in der Liste der Karte (z. B. 4K120 MJPEG, seit 26.11. abends nicht mehr angeboten): einmal melden
        if let w, !alle.contains(where: { $0.schluessel == w.schluessel }), fehlenderWunschGemeldet != w.schluessel {
            fehlenderWunschGemeldet = w.schluessel
            let hoch = vierKUeber60(alle).map(\.schluessel)
            protokoll("Direktweg: gewünschter Modus \(w.schluessel) steht nicht in der Liste der Karte (\(alle.count) Modi; 4K über 60 Hz: \(hoch.isEmpty ? "keine" : hoch.joined(separator: ", "))) – automatische Wahl")
        }
        var e = at ? eingangJetzt() : .unbekannt
        // Eingang noch nicht eingerastet (AT 0x37 nur Nullen, Log 1.12. 10:07/11:56/14:09): einmal kurz nachlesen
        if e == .keinSignal && !stopp { usleep(300_000); e = eingangJetzt() }
        var ein = e.masse
        if ein == nil, let alt = letzterEingang?.masse { ein = alt }
        // Fortnite-120 (1.12.): die Hz der Quelle (AT 0x37, Byte 18–19) steuern jetzt die Obergrenze der automatischen Wahl –
        // vorher fest 60, auch wenn die Konsole 120 Hz schickte
        var hzGrenze = 60
        // Gegenprüfung 1.12.: nur unter 4K – 4K über 60 Hz gibt es fast nur als MJPEG (bzw. P010 4K30 bei HDR); dort bleibt die
        // bisherige Wahl bis 60 Hz (4K-/4K-HDR-Weg unverändert), 4K120 nur auf Wunsch des Nutzers
        if at, let m = e.masse, m.1 < 2160, let r = karteAT(0x37, ziel: ziel), let hz = KartenEingangInfo.deuten(r).hz, hz >= 100 {
            hzGrenze = hz >= 130 ? 144 : 120
            protokoll(String(format: "Direktweg: Quelle schickt %.2f Hz – automatische Wahl bis %d Hz", hz, hzGrenze))
        }
        guard let a = direktAutoWahl(frei.isEmpty ? alle : frei, eingang: ein, hdr: h, hatAT: at, gbit: usbGbit, hzGrenze: hzGrenze,
                                     achtBitHDR: Karte10.hdrAchtBitVoll) else { return nil }
        var warum = a.warum
        if let w, w.schluessel != a.modus.schluessel, alle.contains(where: { $0.schluessel == w.schluessel }) {
            warum = "\(w.w)×\(w.h) @ \(w.fps) Hz didn’t work this session · " + warum
        }
        return Wahl(modus: a.modus, automatisch: true, warum: warum)
    }

    /// Bypass wählt selbst einen anderen Modus (Rückfall/Ausweichmodus) – NICHT die Wahl des Nutzers. Unter der Sperre rufen.
    private func automatischSetzen(_ m: DirektModus?, grund: String, hinweis: String?) {
        _wunsch = m; _wunschAutomatisch = true; _wunschGrund = grund
        wechsel = true; wunschUm = 0
        if let hinweis { ersatzHinweis = hinweis }
    }

    private func lauf() {
        func ende(_ fehler: String?) {
            fertigSignal.signal()
            DispatchQueue.main.async { self.beendet?(fehler) }
        }
        // Schalter schnell an und wieder aus (29.11.): schon vor der Übernahme gestoppt → die Karte gar nicht anfassen.
        // macOS hat sie noch (Sitzung nur angehalten), die Suche verbindet den macOS-Weg wieder – keine unnötige Neuanmeldung.
        if stopp && !behalten { Karte10.geparktenTonLoslassen(); protokoll("Direktweg: vor der Übernahme wieder ausgeschaltet – Karte bleibt bei macOS"); ende(nil); return }
        // ein eben beendeter Direktweg schaltet nach seiner Neuanmeldung im Hintergrund noch die Umrechnung an (atQ) –
        // erst abwarten, sonst käme dieser AT-Befehl mitten in unseren Start
        Karte10.atQ.sync {}
        // AT-Zustand neu prüfen (hier, nicht in init: die AT-Sperre kann bis ~1,5 s belegt sein – nie auf dem Hauptfaden warten)
        karteATNeuPruefen(ziel)
        usbGbit = karteGbit(ziel)
        // AT-Befehle nur, wenn die Karte sie beantwortet
        atPruefen()
        let hdrStart = hdr
        if hatAT { karteHDRzuSDR(!hdrStart, ziel: ziel) }
        sperre.lock(); umrechnungAus = hdrStart && _atAntwortet && _aufbau.atEinheit != nil; sperre.unlock()
        // Neustart: Karte war eben noch bei Bypass → erst ohne Neuanmeldung, sonst voll
        guard var i = (schnell ? schnappen(voll: false) : nil) ?? schnappen(voll: true) else {
            // angehalten, während die Übernahme noch lief (Neustart, Schalter aus): kein Fehler der Karte.
            // Beim Neustart greift der nächste Start sie gleich wieder (mit voller Übernahme, falls nötig).
            if stopp && behalten { protokoll("Direktweg: Übernahme für Neustart abgebrochen"); ende(nil); return }
            Karte10.gehalten = nil
            Karte10.geparktenTonLoslassen()
            if hatAT { karteHDRzuSDR(true, ziel: ziel) }
            neuAnmelden()
            ende(stopp ? nil : "Couldn’t take over the capture card"); return
        }
        Karte10.gehalten = ziel
        var quelle: Unmanaged<CFRunLoopSource>?
        var offen = false
        /// übernommenes Interface einrichten: Beschreibungen, Interface-Nummer, Bulk-Endpunkt, Rückruf-Quelle. false = kein Bulk-Endpunkt
        func einrichten(_ i: IfcRef) -> Bool {
            sperre.lock(); _uebernommen = true; _ifc = i; uebernommenUm = CACurrentMediaTime(); sperre.unlock()
            offen = true
            // nach einer Neuanmeldung neu lesen (an USB 2 meldet dieselbe Karte andere Modi)
            if let a = karteAufbau(ziel) { sperre.lock(); _aufbau = a; sperre.unlock() }
            modi = aufbau.modi
            usbGbit = karteGbit(ziel)
            var nr: UInt8 = 1; _ = i.pointee.pointee.GetInterfaceNumber(i, &nr); vsNummer = UInt16(nr)
            // Bildstrom-Endpunkt: erster Bulk-Eingang
            var anzahl: UInt8 = 0; _ = i.pointee.pointee.GetNumEndpoints(i, &anzahl)
            var bulkPipe: UInt8?
            for k in 1...max(1, anzahl) where bulkPipe == nil {
                var richtung: UInt8 = 0, nummer: UInt8 = 0, art: UInt8 = 0, paket: UInt16 = 0, takt: UInt8 = 0
                if i.pointee.pointee.GetPipeProperties(i, k, &richtung, &nummer, &art, &paket, &takt) == kIOReturnSuccess,
                   richtung == UInt8(kUSBIn), art == UInt8(kUSBBulk) { bulkPipe = k }
            }
            let a = aufbau
            protokoll("Direktweg: \(ziel.name) (\(ziel.kennung)\(istVersuch ? ", Versuch" : "")), UVC \(a.uvcText), \(modi.count) Modi, Bulk-Pipe \(bulkPipe.map(String.init) ?? "keine")"
                      + (hatAT ? ", AT-Befehle" : a.atEinheit != nil ? ", AT-Einheit stumm" : "") + (usbGbit > 0 ? ", " + gbitText(usbGbit) : ""))
            erkanntKarte()
            // vollständige Modusliste aus den Beschreibungen (je Format eine Zeile, mit den genauen Intervallen) – damit sich
            // später nachlesen lässt, was die Karte gerade anbietet (die Liste ändert sich: am 26.11. 80 Modi mit 4K120/144
            // MJPEG, seit dem Abend 76 Modi ohne 4K über 60 Hz)
            if !modiProtokolliert {
                modiProtokolliert = true
                for f in a.formate {
                    let fm = modi.filter { $0.formatIndex == f.index }
                    let farbe = f.farbe.ausBeschreibung ? " · Farbe \(f.farbe.primaerText)/\(f.farbe.matrixText) (Kurve \(f.farbe.kurve))" : ""
                    guard !fm.isEmpty else { protokoll("Direktweg: Beschreibung Format \(f.index) \(f.name) – nicht lesbar" + farbe); continue }
                    var bilder: [UInt8] = []
                    for m in fm where !bilder.contains(m.frameIndex) { bilder.append(m.frameIndex) }
                    let teile = bilder.sorted().map { b -> String in
                        let r = fm.filter { $0.frameIndex == b }
                        return "\(b): \(r[0].w)×\(r[0].h) " + r.map { "\($0.fps)(\($0.intervall))" }.joined(separator: " ")
                    }
                    protokoll("Direktweg: Beschreibung Format \(f.index) \(fm[0].art.rawValue) – " + teile.joined(separator: " · ") + farbe)
                }
                // 4K über 60 Hz (PS5 Pro: höchstens 4K120) – ausdrücklich, damit sofort zu sehen ist, ob die Karte es gerade anbietet
                let hoch = vierKUeber60(modi)
                let vierK = modi.filter { $0.w >= 3840 && $0.h >= 2160 }.map(\.fps).max()
                protokoll("Direktweg: 4K über 60 Hz " + (hoch.isEmpty ? "NICHT angeboten (4K höchstens \(vierK.map { "\($0) Hz" } ?? "gar nicht"))"
                                                       : "angeboten: " + hoch.map { "\($0.schluessel) (Intervall \($0.intervall))" }.joined(separator: ", ")))
                // Steckbrief nur aus dem, was macOS schon weiß (kein zusätzlicher Befehl an die Karte)
                let sb = karteSteckbrief(ziel)
                var ein = ""
                if hatAT, let r = karteAT(0x37, ziel: ziel) {
                    ein = ", Eingang (AT 0x37, nur lesen): " + r.map { String(format: "%02x", $0) }.joined(separator: " ")
                    let d = KartenEingangInfo.deuten(r)
                    if !d.text.isEmpty { ein += " (gedeutet: " + d.text + ")" }
                }
                protokoll("Karte: Chip " + (hatAT ? "Realtek (AT-Befehle über Erweiterungseinheit \(a.atEinheit ?? 0))" : "unbekannt (keine antwortende Realtek-AT-Einheit)")
                          + (sb.isEmpty ? "" : ", " + sb) + ein
                          + (hatAT ? " · Firmware-/Chip-Abfrage per AT nicht bekannt – nicht ausprobiert" : ""))
            }
            guard let bulkPipe else { return false }
            pipe = bulkPipe
            _ = i.pointee.pointee.CreateInterfaceAsyncEventSource(i, &quelle)
            if let quelle { CFRunLoopAddSource(CFRunLoopGetCurrent(), quelle.takeUnretainedValue(), .defaultMode) }
            return true
        }
        /// Interface schließen (erst aus der Sperre nehmen, damit abbrechen() vom Hauptfaden nie ein freigegebenes trifft).
        /// Danach schreibt der Kernel nicht mehr in Puffer von Leseaufträgen, die nie zurückkamen → jetzt freigeben.
        func freigeben(_ i: IfcRef) {
            guard offen else { return }
            offen = false
            // Ton-Interface zuerst frei (vor jeder Neuanmeldung), damit macOS' USB-Audio-Treiber es danach wieder bekommt
            usbTonLoslassen()
            if let q = quelle { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), q.takeUnretainedValue(), .defaultMode); quelle = nil }
            sperre.lock(); _ifc = nil; _uebernommen = false; sperre.unlock()
            _ = i.pointee.pointee.USBInterfaceClose(i)
            _ = i.pointee.pointee.Release(i)
            if !nachzuegler.isEmpty {
                let mb = Double(nachzuegler.reduce(0) { $0 + $1.groesse }) / 1e6
                protokoll(String(format: "Direktweg: %d Leseaufträge kamen nicht zurück – mit dem Interface freigegeben (%.0f MB)", nachzuegler.count, mb))
                for n in nachzuegler { n.puffer.deallocate() }
                nachzuegler.removeAll()
            }
        }
        guard einrichten(i) else {
            freigeben(i)
            Karte10.gehalten = nil
            neuAnmelden(); if hatAT { karteHDRzuSDR(true, ziel: ziel) }
            ende("The card sends its picture isochronously – Direct mode can’t handle that"); return
        }
        var fehler: String?
        /// harte Abbrüche in Folge (Lesefehler, Stillstand, kam nicht in Gang)
        var fehlschlaege = 0
        var ohneSignalGemeldet = false
        // stumme Ströme in Folge (nach dem Aushandeln kein Byte). Stufen (29.11.): 3× Endpunkt zurücksetzen und neu aushandeln,
        // dann EINMAL volle Übernahme (Karte neu anmelden, Interface neu greifen), dann EINMAL ein Ausweichmodus mit weniger
        // Hz (am 29.11. kam 1080p60 gar nicht, 1080p30 sofort). Danach: kam der Strom in diesem Direktweg nie in Gang →
        // zurück an macOS (gemerkt); lief er schon → Wächter BEHALTEN, mit wachsender Frist (4 → 10 → 30 s) neu anfahren.
        var stummFolge = 0, stummRunde = 0, stummGemeldet = false
        var vollNeuGemacht = false, ausgewichen = false
        let stummFristen = [4.0, 10.0, 30.0]
        /// lief der Bildstrom in diesem Direktweg schon einmal? Nur dann wird nie aufgegeben (Review 29.11.: kam er nie in Gang,
        /// z. B. eine Versuchskarte, die den Direktweg nicht kann, gilt wie früher: nach 3 Anläufen zurück an macOS + gemerkt)
        var jeGelaufen = false
        /// Obergrenze für Abbrüche ohne Bild: 20 in Folge oder 2 min → einmal voll neu übernehmen, dann an macOS zurück
        var letztesBildUm = CACurrentMediaTime()
        var notUebernahmeGemacht = false
        /// Neugreifen nach „Gerät weg“ in Folge ohne Bild (Karte meldet sich dauernd neu an)
        var neuGegriffen = 0
        /// unterbrechbare Pause (Stopp oder neuer Wunsch beenden sie) – false = abgebrochen
        func ruhe(_ sekunden: Double) -> Bool {
            let bis = CACurrentMediaTime() + sekunden
            while CACurrentMediaTime() < bis {
                sperre.lock(); let w = wechsel, s = _stopp; sperre.unlock()
                if s || w { return false }
                usleep(50_000)
            }
            return true
        }
        /// volle Neuübernahme (Karte neu anmelden, Interface neu greifen) – false = gescheitert (fehler gesetzt) oder gestoppt
        func vollNeu() -> Bool {
            freigeben(i)
            if stopp { return false }
            if hatAT { karteHDRzuSDR(!hdr, ziel: ziel) }
            guard let neu = schnappen(voll: true) else { if !stopp { fehler = "Couldn’t take over the capture card" }; return false }
            i = neu
            guard einrichten(neu) else { fehler = "The card sends its picture isochronously – Direct mode can’t handle that"; return false }
            sperre.lock(); umrechnungAus = _hdr && _atAntwortet && _aufbau.atEinheit != nil; sperre.unlock()
            letzterStrom = nil
            endpunktZuruecksetzen = false
            return true
        }
        while !stopp {
            // schnelle Wechsel hintereinander (Liste durchklicken): erst aushandeln, wenn 0,3 s lang kein neuer Wunsch kam
            while !stopp {
                sperre.lock(); let rest = 0.3 - (CACurrentMediaTime() - wunschUm); sperre.unlock()
                if rest <= 0 { break }
                usleep(UInt32(min(rest, 0.1) * 1e6))
            }
            if stopp { break }
            sperre.lock(); wechsel = false; sperre.unlock()
            guard let wahl = waehle() else { fehler = "No matching video mode"; break }
            let m = wahl.modus
            let start = CACurrentMediaTime()
            let bilderVorher = bilder
            let erg = stroemen(i, wahl, stummFrist: stummFristen[min(stummRunde, stummFristen.count - 1)])
            let gabBilder = bilder > bilderVorher
            if gabBilder { letztesBildUm = CACurrentMediaTime(); notUebernahmeGemacht = false; neuGegriffen = 0 }
            sperre.lock(); let w = wechsel; let kn = karteNeuWunsch; let knGrund = karteNeuGrund; karteNeuWunsch = false; sperre.unlock()
            if stopp { break }
            // Selbstheilung (1.12.): Karte neu anmelden und neu übernehmen – wie Direktweg aus/an, aber ohne die Karte an macOS
            // zurückzugeben (USB-Ton stumm trotz neuem Greifen, Standbild auch nach neuem Aushandeln)
            if kn && !erg.geraetWeg {
                protokoll("Direktweg: Selbstheilung (\(knGrund)) – Karte neu anmelden und neu übernehmen")
                DispatchQueue.main.async { self.meldung?("Restarting the capture card …") }
                guard vollNeu() else { break }
                standbild.nachEingriff(jetzt: CACurrentMediaTime())
                fehlschlaege = 0
                continue
            }
            // gewollter Wechsel (Einstellungen, Kartentest, Rückfall): kein Fehler – der neue Modus bekommt wieder den Wächter
            if w && !erg.geraetWeg { fehlschlaege = 0; stummFolge = 0; stummRunde = 0; ausgewichen = false; continue }
            if erg.lief { stummFolge = 0; stummRunde = 0; stummGemeldet = false; vollNeuGemacht = false; ausgewichen = false; jeGelaufen = true }
            // Strom lief eine Weile und brach dann ab (USB-Aussetzer) → Zähler neu, einfach wieder anfahren.
            if erg.lief && CACurrentMediaTime() - start > 5 { fehlschlaege = 0 }
            // Interface tot (Karte hat sich selbst neu angemeldet, z. B. wenn das HDMI-Signal zurückkommt): das alte Handle
            // freigeben und die neue Anmeldung greifen – sonst liefe jeder Anlauf für immer gegen die tote Anmeldung
            if erg.geraetWeg {
                protokoll("Direktweg: Interface ungültig (Karte hat sich neu angemeldet oder ist weg) – greife neu")
                freigeben(i)
                if stopp { break }
                var da = direktKarteDa(ziel)
                let bis = CACurrentMediaTime() + 5
                while !da && !stopp && CACurrentMediaTime() < bis { usleep(100_000); da = direktKarteDa(ziel) }
                if !da { protokoll("Direktweg: Karte hängt nicht mehr am USB – Direktweg endet"); fehler = "The capture card was disconnected"; break }
                neuGegriffen += 1
                if neuGegriffen > 5 { protokoll("Direktweg: Karte meldet sich dauernd neu an – zurück an macOS"); fehler = "The capture card keeps reconnecting"; break }
                // erst die frische Anmeldung ohne neue Neuanmeldung greifen (kurz warten, bis ihr Interface da ist)
                var neu: IfcRef?
                let frist = CACurrentMediaTime() + 1.5
                // Fortnite-120 (Log 1.12. 15:10:09–15): auch hier das Ton-Interface der frischen Anmeldung so früh wie möglich greifen
                let tonV = usbTonVorab()
                var tonOffen = false
                while neu == nil && !stopp && CACurrentMediaTime() < frist {
                    if !tonOffen, let t = tonV { tonOffen = t.fruehGreifen() }
                    if let n = videoInterface() {
                        if n.pointee.pointee.USBInterfaceOpen(n) == kIOReturnSuccess { neu = n; usbTonGreifen() } else { _ = n.pointee.pointee.Release(n) }
                    }
                    if neu == nil { usleep(tonOffen ? 20_000 : 2_000) }
                }
                if neu != nil { protokoll("Direktweg: neue Anmeldung der Karte frei gegriffen") }
                if neu == nil && !stopp {
                    if hatAT { karteHDRzuSDR(!hdr, ziel: ziel) }
                    neu = schnappen(voll: true)
                }
                guard let neu else { if !stopp { fehler = "Couldn’t take over the capture card" }; break }
                i = neu
                guard einrichten(neu) else { fehler = "The card sends its picture isochronously – Direct mode can’t handle that"; break }
                // nach einer Neuanmeldung steht die Umrechnung der Karte wieder auf ihrem Standard (an)
                if hatAT { karteHDRzuSDR(true, ziel: ziel) }
                sperre.lock(); umrechnungAus = false; sperre.unlock()
                letzterStrom = nil; endpunktZuruecksetzen = true
                continue
            }
            // Eingangssignal (nur Karten mit AT-Befehlen) – dreiwertig: nur „kein Signal“ heißt ruhig warten.
            // Kein Eingangssignal (Konsole aus/Ruhemodus): kein Defekt → Karte behalten und ruhig warten, statt aufzugeben.
            // Gewartet wird höchstens 60 s am Stück, dann ein neuer Anlauf auf derselben Karte (öffnet nichts neu).
            if hatAT {
                if !direktKarteDa(ziel) { protokoll("Direktweg: Karte hängt nicht mehr am USB – Direktweg endet"); fehler = "The capture card was disconnected"; break }
                let e = eingangJetzt()
                if e == .keinSignal {
                    if !ohneSignalGemeldet { ohneSignalGemeldet = true; protokoll("Direktweg: kein Eingangssignal – Karte bleibt übernommen, warte ruhig auf das Signal") }
                    fehlschlaege = 0
                    let bis = CACurrentMediaTime() + 60
                    var naechstePruefung = CACurrentMediaTime() + 2
                    var unbekanntFolge = 0
                    var weg = false
                    while !stopp && CACurrentMediaTime() < bis {
                        sperre.lock(); let w2 = wechsel; sperre.unlock()
                        if w2 { break }
                        if CACurrentMediaTime() >= naechstePruefung {
                            if !direktKarteDa(ziel) { weg = true; break }
                            let e1 = karteEingangLesen(ziel)
                            eingangMerken(e1)
                            if case let .signal(w1, h1) = e1 {
                                // 29.11. (1080p120): direkt nach dem Wiederkommen brach der Strom 3× in 1 s ab – die Quelle schaltet
                                // dann noch um (Modus, HDR, HDCP). Erst kurz ruhen lassen, den Eingang neu lesen, dann aushandeln.
                                guard ruhe(0.8) else { break }
                                let e2 = karteEingangLesen(ziel)
                                eingangMerken(e2)
                                guard case let .signal(w2b, h2b) = e2 else { naechstePruefung = CACurrentMediaTime() + 0.5; continue }
                                if (w2b, h2b) != (w1, h1) { _ = ruhe(0.8) }
                                protokoll("Direktweg: Eingangssignal ist wieder da (\(w2b)×\(h2b)\((w2b, h2b) != (w1, h1) ? ", vorher \(w1)×\(h1)" : "")) – nach kurzer Ruhe startet der Bildstrom")
                                ohneSignalGemeldet = false; endpunktZuruecksetzen = true; break
                            }
                            // AT hakt mehrmals hintereinander: das ist kein sicheres „kein Signal“ mehr → normaler Neuanlauf
                            if e1 == .unbekannt { unbekanntFolge += 1; if unbekanntFolge >= 3 { protokoll("Direktweg: Eingang beim Warten 3× unbekannt (AT-Fehler) – neuer Anlauf"); break } }
                            else { unbekanntFolge = 0 }
                            naechstePruefung = CACurrentMediaTime() + 2
                        }
                        usleep(100_000)
                    }
                    if weg { protokoll("Direktweg: Karte hängt nicht mehr am USB – Direktweg endet"); fehler = "The capture card was disconnected"; break }
                    letztesBildUm = CACurrentMediaTime()
                    continue
                }
                if e == .unbekannt { protokoll("Direktweg: Eingang unbekannt (AT-Befehl ohne Antwort) – gilt nicht als „kein Signal“") }
            }
            ohneSignalGemeldet = false
            // Signal ist da (oder unbekannt), aber die Karte schickt nach dem Aushandeln nichts
            if erg.stumm {
                stummFolge += 1
                endpunktZuruecksetzen = true
                if stummFolge <= 3 {
                    protokoll("Direktweg: \(m.schluessel) schickt nach dem Aushandeln keine Daten – Endpunkt zurücksetzen, neu aushandeln (\(stummFolge) von 3)")
                } else if !vollNeuGemacht && !rueckwegVersucht.contains(m.schluessel) {
                    // die Karte steckt fest (z. B. noch im Zustand des macOS-Wegs): ganz neu anmelden und neu greifen
                    vollNeuGemacht = true
                    protokoll("Direktweg: \(m.schluessel) bleibt nach 3× Zurücksetzen stumm – Karte ganz neu anmelden und neu übernehmen")
                    guard vollNeu() else { break }
                } else if !ausgewichen, let alt = ausweichModus(m) {
                    ausgewichen = true
                    protokoll("Direktweg: \(m.schluessel) bleibt auch nach neuer Übernahme stumm – Ausweichmodus \(alt.schluessel) (nur für diese Sitzung)")
                    sperre.lock(); automatischSetzen(alt, grund: "no picture at \(m.fps) Hz – using \(alt.fps) Hz", hinweis: "No picture at \(m.fps) Hz – using \(alt.fps) Hz"); wechsel = false; sperre.unlock()
                } else if !jeGelaufen {
                    protokoll("Direktweg: \(m.schluessel) bleibt stumm, der Bildstrom kam in diesem Direktweg nie in Gang – zurück an macOS")
                    fehler = "Video stream won’t start"; break
                } else {
                    // lief schon einmal: Wächter behalten, mit wachsender Frist und Pause neu anfahren (nie ohne Wächter warten)
                    stummRunde = min(stummRunde + 1, stummFristen.count - 1)
                    stummFolge = 0
                    protokoll("Direktweg: \(m.schluessel) bleibt stumm – neuer Anlauf mit \(Int(stummFristen[stummRunde])) s Wächter")
                    if !stummGemeldet { stummGemeldet = true; DispatchQueue.main.async { self.meldung?("No picture from the card – reconnecting …") } }
                    _ = ruhe(stummRunde >= 2 ? 5 : 2)
                }
                usleep(200_000)
                continue
            }
            fehlschlaege += 1
            // 29.11.: NIE mehr von selbst aufgeben, solange der Direktweg an ist und es noch Hoffnung gibt. Früher ging die
            // Karte nach 3 Abbrüchen an macOS zurück (Neuanmeldung am USB → Ton- und Bildgerät verschwinden und kommen wieder) –
            // genau dabei hing die App. Jetzt: Karte behalten, mit wachsendem Abstand neu aushandeln und es im Bild anzeigen.
            if !direktKarteDa(ziel) { protokoll("Direktweg: Karte hängt nicht mehr am USB – Direktweg endet"); fehler = "The capture card was disconnected"; break }
            if !jeGelaufen && fehlschlaege >= 3 { protokoll("Direktweg: Bildstrom kam nach 3 Anläufen nie in Gang – zurück an macOS"); fehler = "Video stream won’t start"; break }
            // Sicherheitsnetz: 20 Abbrüche in Folge oder 2 min ohne ein Bild → einmal voll neu übernehmen, dann an macOS zurück
            if fehlschlaege >= 20 || CACurrentMediaTime() - letztesBildUm > 120 {
                if !notUebernahmeGemacht {
                    notUebernahmeGemacht = true
                    protokoll("Direktweg: \(fehlschlaege) Abbrüche ohne Bild (\(Int(CACurrentMediaTime() - letztesBildUm)) s) – Karte einmal ganz neu übernehmen")
                    fehlschlaege = 0; letztesBildUm = CACurrentMediaTime()
                    guard vollNeu() else { break }
                    continue
                }
                protokoll("Direktweg: auch nach neuer Übernahme kein Bild – zurück an macOS")
                fehler = "No picture from the card"; break
            }
            let pause = [0.3, 0.6, 1.2, 2.5, 5.0][min(fehlschlaege - 1, 4)]
            protokoll("Direktweg: Bildstrom unterbrochen (\(fehlschlaege). Mal in Folge\(erg.standbild ? ", Standbild nach Aussetzer – Selbstheilung" : erg.stillstand ? ", Stillstand" : erg.lief ? "" : ", kam nicht in Gang")) – Karte bleibt übernommen, neuer Anlauf in \(String(format: "%.1f", pause)) s")
            if fehlschlaege == 2 || fehlschlaege % 10 == 0 {
                DispatchQueue.main.async { self.meldung?("Picture interrupted – reconnecting … (Direct mode stays on)") }
            }
            // ab dem dritten Abbruch (oder nach einem Stillstand): Endpunkt zurücksetzen – die Karte selbst bleibt übernommen
            if fehlschlaege >= 3 || erg.stillstand || erg.standbild { endpunktZuruecksetzen = true }
            if erg.standbild { standbild.nachEingriff(jetzt: CACurrentMediaTime()) }
            _ = ruhe(pause)
        }
        freigeben(i)
        sperre.lock(); _uebernommen = false; hdrNachErstemBild = false; hdrBildAb = -1; sperre.unlock()
        if behalten && stopp {
            // Neustart: Karte bleibt bei Bypass, der nächste Start greift sie sofort wieder (ohne Neuanmeldung bei macOS)
            protokoll("Direktweg: angehalten für Neustart – Karte bleibt übernommen")
        } else {
            Karte10.gehalten = nil
            // Umrechnung an, solange die Karte noch sicher am USB hängt; dann neu anmelden (macOS bekommt die Karte zurück).
            // Früher erst 0,3 s NACH der Neuanmeldung: der AT-Befehl traf die Karte mitten im Anmelden (bis 25 Wiederholungen
            // mit je 1 s Frist), so lange kam das Ende nicht beim Hauptfaden an – Schalter und macOS-Weg hingen so lange.
            let at = hatAT
            Karte10.geparktenTonLoslassen()
            if at { karteHDRzuSDR(true, ziel: ziel) }
            let r = neuAnmelden()
            protokoll("Direktweg: beendet, Karte an macOS zurückgegeben (\(r))")
            let z = ziel
            if at {
                Karte10.atQ.async {
                    // sicherheitshalber nach dem Wiederkommen noch einmal (falls die Neuanmeldung die Einstellung zurücksetzt)
                    let bis = CACurrentMediaTime() + 4
                    usleep(400_000)
                    while CACurrentMediaTime() < bis && !direktKarteDa(z) { usleep(100_000) }
                    usleep(200_000)
                    karteHDRzuSDR(true, ziel: z)
                }
            }
        }
        ende(stopp ? nil : fehler)
    }

    /// Ausweichmodus, wenn ein Modus dauerhaft stumm bleibt: gleiche Auflösung mit weniger Hz (gleiches Format zuerst)
    private func ausweichModus(_ m: DirektModus) -> DirektModus? {
        let zehnNoetig = hdr && !hatAT
        let k = modi.filter { $0.w == m.w && $0.h == m.h && $0.fps < m.fps && $0.art != .mjpeg && (!zehnNoetig || $0.art == .p010) }
        return k.filter { $0.art == m.art }.max { $0.fps < $1.fps } ?? k.max { $0.fps < $1.fps }
    }

    /// gemeinsamer Rückfall, wenn ein unkomprimierter Modus nicht läuft (nicht angenommen, falsche Bildgröße): bester
    /// anderer unkomprimierter Modus gleicher Auflösung (höchstens gleiche Hz), sonst die automatische Wahl. Der Modus wird
    /// für diese Sitzung gesperrt; der Nutzer kann ihn jederzeit wieder wählen.
    private func rueckfall(_ m: DirektModus, grund: String, hinweis: String) {
        let zehnNoetig = hdr && !hatAT
        sperre.lock(); _gesperrt.insert(m.schluessel); let gesperrt = _gesperrt; sperre.unlock()
        func rang(_ a: DirektModus.Art) -> Int { switch a { case .nv12: return 3; case .yuy2: return 2; case .p010: return hdr ? 4 : 1; case .mjpeg: return 0 } }
        let k = modi.filter { $0.art != .mjpeg && $0.w == m.w && $0.h == m.h && !gesperrt.contains($0.schluessel) && (!zehnNoetig || $0.art == .p010) }
        let ersatz = k.filter { $0.fps <= m.fps }.max { ($0.fps, rang($0.art)) < ($1.fps, rang($1.art)) } ?? k.max { ($0.fps, rang($0.art)) < ($1.fps, rang($1.art)) }
        protokoll("Direktweg: \(m.schluessel) – \(grund) – Rückfall auf \(ersatz?.schluessel ?? "automatische Wahl") (nur für diese Sitzung)")
        sperre.lock(); automatischSetzen(ersatz, grund: grund, hinweis: hinweis); sperre.unlock()
    }

    /// MJPEG liefert dauerhaft kaputte Bilder → bestes unkomprimiertes Format gleicher Auflösung (sonst automatische Wahl).
    /// Gilt als neue Wahl (darf gespeichert werden): MJPEG geht auf dieser Karte grundsätzlich nicht.
    private func mjpegRueckfall(_ m: DirektModus) {
        let zehnNoetig = hdr && !hatAT
        let kandidaten = modi.filter { $0.art != .mjpeg && $0.w == m.w && $0.h == m.h && (!zehnNoetig || $0.art == .p010) }
        func rang(_ a: DirektModus.Art) -> Int { switch a { case .nv12: return 3; case .yuy2: return 2; case .p010: return hdr ? 4 : 1; case .mjpeg: return 0 } }
        let ersatz = kandidaten.max { ($0.fps, rang($0.art)) < ($1.fps, rang($1.art)) }
        protokoll("Direktweg: MJPEG \(m.schluessel) liefert kaum brauchbare Bilder – Rückfall auf \(ersatz?.schluessel ?? "automatische Wahl")")
        sperre.lock()
        _wunsch = ersatz; _nutzerWunsch = ersatz; _wunschAutomatisch = ersatz == nil; _wunschGrund = ersatz == nil ? "MJPEG didn’t work" : nil
        _gesperrt.insert(m.schluessel)
        wechsel = true; wunschUm = 0
        ersatzHinweis = "MJPEG didn’t work – uncompressed"
        sperre.unlock()
    }

    /// einen Modus aushandeln und Bilder lesen, bis gestoppt oder gewechselt wird
    private func stroemen(_ i: IfcRef, _ wahl: Wahl, stummFrist: Double) -> StromErgebnis {
        var erg = StromErgebnis()
        let gewuenscht = wahl.modus
        var mjpeg = gewuenscht.art == .mjpeg
        // wie Linux (uvcvideo) beim Bulk-Strom: Endpunkt zurücksetzen, damit keine Reste des alten Formats im Puffer der Karte bleiben.
        // 29.11. (Protokoll 06:09–06:40): nach JEDEM Wechsel im laufenden Strom kam der neue Modus erst stumm (kein Byte,
        // „Lesefehler in Folge 2“ = der Endpunkt stand auf Halt), nach dem Zurücksetzen lief er sofort – auch im Kartentest,
        // der deshalb 0 von 16 Modi maß. Darum jetzt bei jedem Wechsel des Modus zurücksetzen (wie Linux bei Bulk-Strömen).
        let anderer = letzterStrom != nil && letzterStrom != gewuenscht
        letzterStrom = gewuenscht
        var zurueckgesetzt = false
        if mjpeg || endpunktZuruecksetzen || anderer { _ = i.pointee.pointee.ClearPipeStallBothEnds(i, pipe); zurueckgesetzt = true }
        endpunktZuruecksetzen = false
        // HDR-Umrechnung vor dem Aushandeln festlegen. Ausstehende HDR-Befehle (Schalter) zuerst abarbeiten,
        // damit kein später AT-Befehl zwischen Probe/Commit und erstes Bild fällt.
        Karte10.atQ.sync {}
        if hatAT {
            sperre.lock()
            let hdrJetzt = _hdr
            let sdrZuerst = !mjpeg && hdrJetzt
            hdrNachErstemBild = sdrZuerst
            let sollAus = sdrZuerst ? false : hdrJetzt
            let istAus = umrechnungAus
            sperre.unlock()
            if sollAus != istAus {
                karteHDRzuSDR(!sollAus, ziel: ziel)
                sperre.lock(); umrechnungAus = sollAus; sperre.unlock()
                // die Karte stellt nach dem AT-Befehl ihren Encoder um – kurz Ruhe, dann Endpunkt frei machen und aushandeln
                usleep(150_000)
                _ = i.pointee.pointee.ClearPipeStallBothEnds(i, pipe); zurueckgesetzt = true
            }
            if sdrZuerst { protokoll("Direktweg: \(gewuenscht.schluessel) mit HDR – Aushandeln mit Umrechnung an, HDR nach dem ersten Bild") }
        }
        // Aushandeln: SET_CUR PROBE → GET_CUR PROBE → (stimmt es?) → SET_CUR COMMIT mit dem, was die Karte zurückgab.
        // Nimmt die Karte Format/Bild/Intervall nicht an (GET_CUR meldet etwas anderes), einmal mit frei gemachtem Endpunkt
        // nachfassen; bleibt es dabei, wird der Modus genommen, den die Karte wirklich schickt (oder ein Rückfall).
        let iv = gewuenscht.aushandelIntervall
        let probeLaenge = aufbau.probeLaenge
        var probeRc = kIOReturnSuccess
        func probe() -> [UInt8] {
            var b = [UInt8](repeating: 0, count: probeLaenge)
            b[0] = 1; b[2] = gewuenscht.formatIndex; b[3] = gewuenscht.frameIndex
            b[4] = UInt8(iv & 0xff); b[5] = UInt8((iv >> 8) & 0xff); b[6] = UInt8((iv >> 16) & 0xff); b[7] = UInt8(iv >> 24)
            let r1 = steuer(i, set: true, sel: 1, &b), r2 = steuer(i, set: false, sel: 1, &b)
            probeRc = geraetIstWeg(r1) ? r1 : r2
            return b
        }
        func intervall(_ b: [UInt8]) -> UInt32 { UInt32(b[4]) | UInt32(b[5]) << 8 | UInt32(b[6]) << 16 | UInt32(b[7]) << 24 }
        func passt(_ b: [UInt8]) -> Bool { b[2] == gewuenscht.formatIndex && b[3] == gewuenscht.frameIndex && intervall(b) == iv }
        var b = probe()
        if geraetIstWeg(probeRc) {
            protokoll(String(format: "Direktweg: PROBE %08x – Interface ungültig", UInt32(bitPattern: probeRc)))
            erg.geraetWeg = true; return erg
        }
        var nachgefasst = false
        if !passt(b) {
            nachgefasst = true
            protokoll("Direktweg: \(gewuenscht.schluessel) – Karte meldet nach PROBE Format \(b[2])/Bild \(b[3]), Intervall \(intervall(b)) (gewünscht \(gewuenscht.formatIndex)/\(gewuenscht.frameIndex), \(iv)) – fasse nach")
            if !zurueckgesetzt { _ = i.pointee.pointee.ClearPipeStallBothEnds(i, pipe); zurueckgesetzt = true }
            usleep(100_000)
            b = probe()
        }
        let nutzlast = max(1024, Int(b[22]) | Int(b[23]) << 8 | Int(b[24]) << 16 | Int(b[25]) << 24)
        let rc = steuer(i, set: true, sel: 2, &b)
        let ivAus = intervall(b)
        let maxBild = b.count >= 22 ? Int(b[18]) | Int(b[19]) << 8 | Int(b[20]) << 16 | Int(b[21]) << 24 : 0
        let angenommen = passt(b)
        protokoll("Direktweg: \(gewuenscht.w)×\(gewuenscht.h) @ \(gewuenscht.fps) Hz \(gewuenscht.art.rawValue), Commit \(String(format: "%08x", rc)), Nutzlast \(nutzlast) B"
                  + (mjpeg || !angenommen || nachgefasst ? ", ausgehandelt Format \(b[2])/Bild \(b[3]) (gewünscht \(gewuenscht.formatIndex)/\(gewuenscht.frameIndex)), Intervall \(ivAus) (\(iv)), max. Bild \(maxBild / 1024) KB" : "")
                  + (angenommen ? "" : " – KARTE NIMMT DEN MODUS NICHT AN"))
        if geraetIstWeg(rc) { erg.geraetWeg = true; return erg }
        // MJPEG, aber die Karte bleibt bei einem anderen Format: der Strom wäre nur Datenmüll → gleich unkomprimiert
        if mjpeg && (b[2] != gewuenscht.formatIndex || b[3] != gewuenscht.frameIndex) {
            protokoll("Direktweg: \(gewuenscht.schluessel) – Karte bleibt bei Format \(b[2])/Bild \(b[3]) statt MJPEG")
            mjpegRueckfall(gewuenscht)
            return erg
        }
        // Unkomprimiert nicht angenommen: mit dem Modus weiterlesen, den die Karte wirklich gemeldet hat (sonst stimmte die
        // Bildgröße nicht und es würde nie ein Bild fertig) – gibt es ihn nicht, Rückfall
        var m = gewuenscht
        var zusatzHinweis: String?
        if !angenommen && !mjpeg {
            let treffer = modi.filter { $0.formatIndex == b[2] && $0.frameIndex == b[3] }
            if let n = treffer.min(by: { abs(Int64($0.aushandelIntervall) - Int64(ivAus)) < abs(Int64($1.aushandelIntervall) - Int64(ivAus)) }), n.art != .mjpeg {
                if n != gewuenscht {
                    m = n
                    zusatzHinweis = "Card switched to \(n.w)×\(n.h) @ \(n.fps) Hz"
                    protokoll("Direktweg: Karte schickt \(n.schluessel) statt \(gewuenscht.schluessel) – lese mit ihrem Modus")
                }
            } else {
                rueckfall(gewuenscht, grund: "the card didn’t accept \(gewuenscht.w)×\(gewuenscht.h) @ \(gewuenscht.fps) Hz \(gewuenscht.art.rawValue)",
                          hinweis: "Card didn’t accept \(gewuenscht.kurzname) \(gewuenscht.art.rawValue)")
                return erg
            }
        }
        mjpeg = m.art == .mjpeg
        let gleicherModus = aktuell == m
        aktuell = m
        // hat die Karte selbst einen anderen Modus gewählt, ist das nie die Wahl des Nutzers
        let automatisch = wahl.automatisch || m != gewuenscht
        sperre.lock()
        let zusatz = [ersatzHinweis, zusatzHinweis].compactMap { $0 }.joined(separator: " · ")
        ersatzHinweis = nil; erstesBildOffen = true; _laufAutomatisch = automatisch
        sperre.unlock()
        let farbe = m.farbe ?? UVCFarbe()
        erkanntSetzen {
            $0.modus = m.text; $0.automatisch = automatisch
            $0.warum = (zusatzHinweis.map { $0 + " · " } ?? "") + wahl.warum
            $0.farbe = "\(farbe.matrixText) · " + (mjpeg ? "JPEG" : "limited range") + (farbe.ausBeschreibung ? " (from the card)" : " (card doesn’t say – assumed)")
            $0.geliefertHz = 0
        }
        protokoll("Direktweg erkannt: " + erkannt.zeile)
        // neuer Anlauf im selben Modus (z. B. beim Warten auf das Signal): keinen Hinweis ins Bild
        if !gleicherModus || !zusatz.isEmpty { DispatchQueue.main.async { self.meldung?((zusatz.isEmpty ? "" : zusatz + " · ") + "\(m.w)×\(m.h) @ \(m.fps) Hz · \(m.art.rawValue)" + (self.hdr ? " · HDR" : "")) } }
        DispatchQueue.main.async { self.modusGewechselt?(m, automatisch); self.modusNeu?(m) }

        // Ziel-Puffer
        let pixel: OSType
        switch m.art {
        case .yuy2: pixel = kCVPixelFormatType_422YpCbCr8_yuvs
        case .nv12: pixel = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        // MJPEG (1.12.): im eigenen vollen Bereich entpacken (420f). Mit 420v muss VideoToolbox jeden Bildpunkt zusätzlich in den
        // begrenzten Bereich umrechnen – Prüfstand 4K (M3 Max, 1,0–1,5 MB je Bild): 420v 8,5–10,3 ms, 420f 5,2–6,8 ms je Bild.
        // Farbe gleich (Renderer dehnt 420v sonst wieder auf). Zurück: defaults write local.zockfenster mjpegVollbereich -bool false
        case .mjpeg: pixel = (ud.object(forKey: "mjpegVollbereich") as? Bool ?? true) ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        case .p010: pixel = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        }
        var pool: CVPixelBufferPool?
        let attr: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: pixel, kCVPixelBufferWidthKey as String: m.w, kCVPixelBufferHeightKey as String: m.h,
                                   kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
        if m.art != .mjpeg { CVPixelBufferPoolCreate(nil, nil, attr as CFDictionary, &pool) }
        // Ebenen: (Bytes je Zeile im Strom, Zeilen)
        let ebenen: [(zeile: Int, zeilen: Int)]
        switch m.art {
        case .yuy2: ebenen = [(m.w * 2, m.h)]
        case .nv12: ebenen = [(m.w, m.h), (m.w, m.h / 2)]
        case .p010: ebenen = [(m.w * 2, m.h), (m.w * 2, m.h / 2)]
        case .mjpeg: ebenen = []
        }
        let bildBytes = ebenen.reduce(0) { $0 + $1.zeile * $1.zeilen }
        var format: CMVideoFormatDescription?
        // Übertragung je Bild (erster Kopf → Bildende) und Zeit vom Bildende bis zur Ausgabe – alle 10 s ins Protokoll
        var messer = BildUebertragung()
        // Auftragsplan (29.11. abends): siehe DirektLesePlan – hier schon, weil der 10-s-Bericht ihn nennt
        let plan = DirektLesePlan.ausDefaults(bildBytes: bildBytes, nutzlast: nutzlast, mjpeg: mjpeg)
        var rueckmeldungT = 0.0

        var fid = -1, pos = 0
        var pb: CVPixelBuffer?
        var basis: [(UnsafeMutablePointer<UInt8>?, Int)] = []
        var mj = Data()
        /// Anfang des Bildes, das gerade zusammengesetzt wird (CACurrentMediaTime) – wird sein Zeitstempel (Karte→Bildschirm
        /// enthält damit die USB-Übertragung; vorher stand hier die Fertig-Zeit, die Übertragung fehlte in der Anzeige)
        var bildAnfangT = 0.0
        /// Bytes über der erwarteten Bildgröße (Karte schickt größere Bilder als ausgehandelt)
        var zuviel = 0
        // MJPEG: Zustand des Bildes, das gerade zusammengesetzt wird
        var mjKaputt = false, mjUeberspringen = true, mjNachEOF = false, mjGroesse = 1 << 20
        // ohne AT-Befehle ist nur P010 echtes HDR (8 Bit hat die Karte schon in SDR umgerechnet)
        // mit AT-Befehlen: PQ erst, wenn die Umrechnung der Karte wirklich aus ist (bis zum ersten Bild läuft sie bei HDR noch)
        let mitAT = hatAT
        let hdrJetzt = { () -> Bool in
            self.sperre.lock(); defer { self.sperre.unlock() }
            // mit AT: erst, wenn die Umrechnung wirklich aus ist und die Bilder danach angekommen sind (hdrBildAb < 0)
            return self._hdr && (mitAT ? self.umrechnungAus && self.hdrBildAb < 0 : m.art == .p010)
        }
        func neuesBild() {
            if let alt = pb { CVPixelBufferUnlockBaseAddress(alt, []) }
            pb = nil; basis = []; mj.removeAll(keepingCapacity: true); zuviel = 0
            guard let pool else { return }
            var p: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &p)
            guard let p else { return }
            CVPixelBufferLockBaseAddress(p, [])
            if CVPixelBufferIsPlanar(p) {
                basis = (0..<CVPixelBufferGetPlaneCount(p)).map { (CVPixelBufferGetBaseAddressOfPlane(p, $0)?.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetBytesPerRowOfPlane(p, $0)) }
            } else { basis = [(CVPixelBufferGetBaseAddress(p)?.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetBytesPerRow(p))] }
            pb = p
        }
        func schreibe(_ q: UnsafePointer<UInt8>, _ n: Int) {
            var rest = n, quelle = q
            while rest > 0 && pos < bildBytes {
                var o = pos, e = 0
                while e < ebenen.count && o >= ebenen[e].zeile * ebenen[e].zeilen { o -= ebenen[e].zeile * ebenen[e].zeilen; e += 1 }
                guard e < ebenen.count, e < basis.count else { pos = bildBytes; return }
                let zq = ebenen[e].zeile
                let zeile = o / zq, spalte = o % zq
                let k = min(rest, zq - spalte)
                if let ziel = basis[e].0 { memcpy(ziel + zeile * basis[e].1 + spalte, quelle, k) }
                pos += k; quelle += k; rest -= k
            }
            if rest > 0 && pos >= bildBytes { zuviel += rest }
        }
        func ausgeben(_ p: CVPixelBuffer, anfang: Double) {
            if hdrJetzt() {
                CVBufferSetAttachment(p, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
                CVBufferSetAttachment(p, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
                CVBufferSetAttachment(p, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            } else {
                // Farbraum aus der Color-Matching-Beschreibung der Karte (ohne Beschreibung: BT.709 wie bisher)
                CVBufferSetAttachment(p, kCVImageBufferColorPrimariesKey, farbe.cvPrimaer, .shouldPropagate)
                CVBufferSetAttachment(p, kCVImageBufferTransferFunctionKey, farbe.cvKurve, .shouldPropagate)
                CVBufferSetAttachment(p, kCVImageBufferYCbCrMatrixKey, farbe.cvMatrix, .shouldPropagate)
            }
            if format == nil || !CMVideoFormatDescriptionMatchesImageBuffer(format!, imageBuffer: p) {
                format = nil; CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: p, formatDescriptionOut: &format)
            }
            guard let format else { return }
            // Zeitstempel = Anfang der Übertragung dieses Bildes (Host-Uhr); nie in der Zukunft, nie älter als 1 s, steigend
            let jetzt = CACurrentMediaTime()
            var t = anfang > 0 && anfang <= jetzt && jetzt - anfang < 1 ? anfang : jetzt
            sperre.lock()
            if t <= letztePts { t = letztePts + 1e-6 }
            letztePts = t
            sperre.unlock()
            var zeit = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(m.fps)),
                                          presentationTimeStamp: CMTime(seconds: t + hostVersatz, preferredTimescale: 1_000_000_000), decodeTimeStamp: .invalid)
            var sb: CMSampleBuffer?
            CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: p, formatDescription: format, sampleTiming: &zeit, sampleBufferOut: &sb)
            guard let sb else { return }
            // Fertig-Zeit (Host-Uhr) für Metal: Übertragung Karte = fertig − pts (Haken K2)
            CMSetAttachment(sb, key: MetalBild.fertigSchluessel, value: NSNumber(value: jetzt + hostVersatz), attachmentMode: kCMAttachmentMode_ShouldNotPropagate)
            sperre.lock()
            _bilder += 1
            if hdrBildAb >= 0 && _bilder > hdrBildAb { hdrBildAb = -1 }
            let erst = erstesBildOffen; erstesBildOffen = false
            let su = erst ? startUm : 0, ws = erst ? wunschSeit : 0
            if erst { startUm = 0; wunschSeit = 0 }
            let hdrUmschalten = hdrNachErstemBild; hdrNachErstemBild = false
            sperre.unlock()
            senke(sb)
            if hdrUmschalten {
                // erstes Bild ist da: jetzt erst die HDR→SDR-Umrechnung der Karte ausschalten (wie beim Schalter im laufenden Strom)
                let z = ziel
                Karte10.atQ.async { [weak self] in
                    guard let self, self.hdr else { return }
                    karteHDRzuSDR(false, ziel: z)
                    // PQ erst kennzeichnen, wenn die Karte wirklich HDR schickt: 2 Bilder nach dem Befehl (Haken K1)
                    self.sperre.lock(); self.umrechnungAus = true; self.hdrBildAb = self._bilder + 2; self.sperre.unlock()
                    protokoll("Direktweg: HDR an nach dem ersten Bild (\(m.schluessel))")
                }
            }
            if erst {
                let jetzt = CACurrentMediaTime()
                if su > 0 {
                    let ms = (jetzt - su) * 1000
                    protokoll("Karte bereit nach \(Int(ms.rounded())) ms (Direktweg, \(m.schluessel))")
                    DispatchQueue.main.async { self.bereit?(ms) }
                } else if ws > 0 {
                    protokoll("Einstellung wirksam nach \(Int(((jetzt - ws) * 1000).rounded())) ms (Direktweg, \(m.schluessel))")
                }
            }
        }
        // MJPEG wird auf eigener Warteschlange in VideoToolbox entpackt – der USB-Lesefaden wartet nie auf den Decoder
        let mjWeg: MJPEGWeg? = mjpeg ? MJPEGWeg(w: m.w, h: m.h, attr: attr, ausgeben: { p, t in ausgeben(p, anfang: t) }) : nil
        func mjAbschliessen() {
            defer { mjKaputt = false; mjUeberspringen = false }
            guard !mj.isEmpty else { return }
            let daten = mj
            mj = Data(); mj.reserveCapacity(mjGroesse + mjGroesse / 2)
            // erstes Bild nach dem Start beginnt mitten im Bild → still weglassen
            if mjUeberspringen { return }
            if mjKaputt || daten.count < 600 { mjWeg?.schlecht(); return }
            mjGroesse = max(64 << 10, daten.count)
            mjWeg?.bild(daten, anfang: bildAnfangT)
        }
        // Befund für unkomprimierte Modi (alle 3 s ins Protokoll, wenn kein Bild fertig wird)
        var dKoepfe = 0, dUngueltig = 0, dFid = 0, dEof = 0, dFehlerBit = 0, dVoll = 0, dBytes = 0, dLetzteGroesse = -1, dZuKurz = 0, dZuLang = 0
        /// Bild-Wächter: Fenster in Folge, in denen Daten kamen, aber kein Bild fertig wurde
        var bildLosFenster = 0
        // Selbstheilung/Flackern (1.12.): Stichprobe je Bild (Standbild-Wächter), Fehler-Bit je Bild, verworfene Bilder
        var vorigeStichprobe: UInt64 = 0
        var standbildSchritt = StandbildWaechter.Schritt.nichts
        var bildFehlerBit = false, fehlerBitAnteil = 0.0
        var spaetFolge = 0, fehlerFolge = 0
        var dVerwFehler = 0, dVerwSpaet = 0, aussetzerN = 0, aussetzerGemeldet = 0.0, laengsterAussetzer = 0.0, uhrSpruenge = 0
        /// ein Bild, dessen Übertragung länger als 3 Bildabstände (mindestens 100 ms) dauerte, lief über einen Aussetzer der
        /// Karte – es ist alt und kann zerrissen sein (Log 1.12.: „Übertragung je Bild max 316,7 ms“) → nicht zeigen
        let spaetGrenze = max(0.1, 3.0 / Double(max(1, m.fps)))
        func fertig() {
            if m.art == .mjpeg { mjAbschliessen(); return }
            if pb != nil && pos != bildBytes && pos <= bildBytes && pos > 0 { dLetzteGroesse = pos; dZuKurz += 1 }
            if pb != nil && zuviel > 0 { dZuLang += 1; dLetzteGroesse = bildBytes + zuviel }
            guard let p = pb, pos == bildBytes else { return }
            dVoll += 1
            let jetztF = CACurrentMediaTime()
            if let b0 = basis.first?.0, let e0 = ebenen.first {
                let st = bildStichprobe(b0, zeile: basis[0].1, zeilenBytes: e0.zeile, zeilen: e0.zeilen)
                // einfarbig (Schwarz beim Neuaushandeln der Quelle) zählt nicht als „Karte hängt“
                let gleich = st == vorigeStichprobe && !bildEinfarbig(b0, zeile: basis[0].1, zeilenBytes: e0.zeile, zeilen: e0.zeilen)
                vorigeStichprobe = st
                let schritt = standbild.bild(gleichWieVorher: gleich, jetzt: jetztF)
                if schritt != .nichts { standbildSchritt = schritt }
            }
            CVPixelBufferUnlockBaseAddress(p, []); pb = nil; basis = []
            // Fehler-Bit der Karte (UVC 0x40): Bild verwerfen, außer die Karte markiert gerade fast alle Bilder (dann lieber zeigen)
            fehlerBitAnteil = fehlerBitAnteil * 0.9 + (bildFehlerBit ? 0.1 : 0)
            let spaet = bildAnfangT > 0 && jetztF - bildAnfangT > spaetGrenze
            spaetFolge = spaet ? spaetFolge + 1 : 0
            // Prüfung 1.12.: höchstens 2 Bilder in Folge verwerfen – markiert die Karte z. B. jedes 3. Bild, gäbe es sonst
            // dauerhaft Ruckeln (Anteil bliebe unter 0,5); so fehlt nie mehr als ein kurzer Moment
            fehlerFolge = bildFehlerBit ? fehlerFolge + 1 : 0
            if bildFehlerBit && fehlerBitAnteil < 0.5 && fehlerFolge <= 2 { dVerwFehler += 1; return }
            if spaet && spaetFolge <= 2 { dVerwSpaet += 1; return }
            ausgeben(p, anfang: bildAnfangT)
            if rueckmeldungT > 0 { messer.ausgegeben(nachEnde: CACurrentMediaTime() - rueckmeldungT) }
        }
        var bwechsel = 0, voll = 0, bytes = 0, messAb = CACurrentMediaTime(), gelesen = 0
        // Befund Ton-Aussetzer 29.11. (1080p120): Läuft die Bulk-Schlange leer oder stockt sie, kurz bevor der Ton-Endpunkt
        // der Karte einen USB-Übertragungsfehler meldet? Je 10 s: kleinste Zahl offener Leseaufträge, längste Pause zwischen Rückmeldungen
        var minOffen = Int.max, laengstePause = 0.0, letzteRueckmeldung = 0.0, auftraegeGesamt = 0
        /// Rückmeldung davor (Anfang der Daten des aktuellen Auftrags ≈ Ende des vorigen)
        var vorigeRueckmeldung = 0.0
        let bildAbstand = 1000 / Double(max(1, m.fps))
        // Latenz-Befund 1.12. (nur lesen, kostet nichts): UVC-Köpfe mit PTS (Erfassungsbeginn, Uhr der Karte) und SCR (Uhr der Karte
        // beim Senden). SCR − PTS am ersten Paket eines Bildes = wie lange die Karte das Bild hält, bevor es über USB geht
        // (≈ ein HDMI-Bild = puffert ganz; ≈ 0 = schickt schon während der Erfassung). Uhr-Takt aus SCR gegen die Host-Uhr.
        var uhrN = 0, uhrVerzug = 0.0, uhrVerzugN = 0, uhrStcSumme = 0.0, uhrTSumme = 0.0, uhrPtsSumme = 0.0, uhrPtsN = 0, uhrOhne = 0, uhrKopf = 0
        var uhrStcAlt: UInt32 = 0, uhrPtsAlt: UInt32 = 0, uhrTAlt = 0.0
        func uhrProbe(_ k: UnsafePointer<UInt8>, kopf: Int, flags: UInt8, t: Double) {
            uhrKopf = kopf
            guard kopf >= 12, flags & 0x0C == 0x0C else { uhrOhne += 1; return }
            func le32(_ i: Int) -> UInt32 { UInt32(k[i]) | UInt32(k[i + 1]) << 8 | UInt32(k[i + 2]) << 16 | UInt32(k[i + 3]) << 24 }
            let pts = le32(2), stc = le32(6)
            let v = stc &- pts
            if v < 1 << 31 { uhrVerzug += Double(v); uhrVerzugN += 1 }
            if uhrN > 0, t - uhrTAlt > 0.005, t - uhrTAlt < 0.5 {
                // Uhr der Karte springt (Log 1.12.: 976 MHz statt 27 MHz im 10-s-Mittel) – zählen, nicht ins Mittel nehmen
                let mhz = Double(stc &- uhrStcAlt) / (t - uhrTAlt) / 1e6
                if mhz < 13 || mhz > 54 { uhrSpruenge += 1; uhrStcAlt = stc; uhrPtsAlt = pts; uhrTAlt = t; uhrN += 1; return }
            }
            if uhrN > 0, t - uhrTAlt > 0, t - uhrTAlt < 0.5 {
                uhrStcSumme += Double(stc &- uhrStcAlt); uhrTSumme += t - uhrTAlt
                uhrPtsSumme += Double(pts &- uhrPtsAlt); uhrPtsN += 1
            }
            uhrStcAlt = stc; uhrPtsAlt = pts; uhrTAlt = t; uhrN += 1
        }
        func verarbeite(_ bp: UnsafePointer<UInt8>, _ len: Int, _ tR: Double) {
            bytes += len; gelesen += len; dBytes += len
            rueckmeldungT = tR
            defer { rueckmeldungT = 0 }
            // Daten dieses Auftrags kamen zwischen der vorigen Rückmeldung und jetzt an: Bildanfang anteilig schätzen
            let tVon = vorigeRueckmeldung > 0 && tR - vorigeRueckmeldung < 0.5 ? vorigeRueckmeldung : tR
            func zeitBei(_ o: Int) -> Double { len > 0 ? tVon + (tR - tVon) * Double(o) / Double(len) : tR }
            var anfang: Int?, ende: Int?
            var o = 0
            while o < len {
                let l = min(nutzlast, len - o)
                let kopf = Int(bp[o]), fl = bp[o + 1]
                if kopf >= 2 && kopf <= l {
                    let fd = Int(fl & 1)
                    if fd != fid && anfang == nil { anfang = o }
                    if fd != fid { uhrProbe(bp + o, kopf: kopf, flags: fl, t: zeitBei(o)) }
                    if fl & 2 != 0 && ende == nil { ende = o + l }
                    if mjpeg {
                        // neues Bild (FID wechselt): ein offenes Bild ohne EOF trotzdem abgeben – SOI/EOI-Prüfung entscheidet
                        if fd != fid { bwechsel += 1; if fid < 0 { mjUeberspringen = true; mj.removeAll(keepingCapacity: true) } else { mjAbschliessen() }; fid = fd; mjNachEOF = false; bildAnfangT = zeitBei(o) }
                        if !mjNachEOF {
                            if fl & 0x40 != 0 { mjKaputt = true }          // Fehler-Bit der Karte: dieses Bild verwerfen
                            mj.append(bp + o + kopf, count: l - kopf)
                            if mj.count > 32 << 20 { mjKaputt = true; mjAbschliessen() }   // nie ein Ende gesehen → nicht endlos sammeln
                            if fl & 2 != 0 { voll += 1; mjAbschliessen(); mjNachEOF = true }
                        }
                    } else {
                        dKoepfe += 1
                        if fd != fid { bwechsel += 1; dFid += 1; fertig(); fid = fd; pos = 0; neuesBild(); bildAnfangT = zeitBei(o); bildFehlerBit = false }
                        if fl & 0x40 != 0 { dFehlerBit += 1; bildFehlerBit = true }
                        if pb != nil { schreibe(bp + o + kopf, l - kopf) }
                        if fl & 2 != 0 { dEof += 1; if pos == bildBytes { voll += 1 }; fertig(); pos = bildBytes + 1 }
                    }
                } else if !mjpeg { dUngueltig += 1 }
                o += l
            }
            messer.rueckmeldung(t: tR, bytes: len, anfang: anfang, ende: ende)
            let jetzt = CACurrentMediaTime()
            if jetzt - messAb >= 10 {
                let d = jetzt - messAb
                protokoll(String(format: "Direktweg: Karte %.1f Bildwechsel/s, fertig %.1f/s, %.0f MB/s · Leseaufträge offen min %d/%d, längste Pause zwischen Rückmeldungen %.1f ms",
                                 Double(bwechsel) / d, Double(voll) / d, Double(bytes) / d / 1e6, minOffen == Int.max ? 0 : minOffen, auftraegeGesamt, laengstePause * 1000)
                          + (aussetzerN > 0 ? String(format: " · Aussetzer %d (längster %.0f ms)", aussetzerN, laengsterAussetzer * 1000) : "")
                          + (uhrSpruenge > 0 ? " · Karten-Uhr sprang \(uhrSpruenge)×" : "")
                          + (dVerwFehler + dVerwSpaet > 0 ? " · nicht gezeigt: \(dVerwFehler) mit Fehler-Bit, \(dVerwSpaet) über einen Aussetzer übertragen" : "")
                          + (fehlerBitAnteil >= 0.5 ? " · Karte markiert fast alle Bilder mit Fehler-Bit – werden trotzdem gezeigt" : ""))
                aussetzerN = 0; laengsterAussetzer = 0; uhrSpruenge = 0; dVerwFehler = 0; dVerwSpaet = 0
                let mb = Double(bytes) / d / 1e6
                let hz = Double(bwechsel) / d
                if hz > 1 { erkanntSetzen { $0.geliefertHz = (hz * 10).rounded() / 10 } }
                bwechsel = 0; voll = 0; bytes = 0; messAb = jetzt; minOffen = Int.max; laengstePause = 0
                let u = messer.bericht()
                if u.bilder > 0 {
                    // ≥ 85 % des Bildabstands: die Karte verteilt das Bild über das ganze Intervall (oder ist an ihrer Höchstrate) –
                    // dann bringen mehr/größere Aufträge nichts. Sonst schickt sie am Stück, die Lücke ist Leerlauf.
                    let art = u.mittel >= 0.85 * bildAbstand ? "Karte füllt fast den ganzen Bildabstand (getaktet bzw. an ihrer Höchstrate)" : "Karte schickt am Stück, dann Leerlauf"
                    protokoll(String(format: "Direktweg: Übertragung je Bild %.1f ms (max %.1f) bei %.1f ms Bildabstand · Lücke zwischen Bildern %.1f ms · %.0f MB/s während der Übertragung, %.0f MB/s im Schnitt%@ · %@ · Leseaufträge %@",
                                     u.mittel, u.max, bildAbstand, u.luecke, u.rateMB, mb,
                                     mjpeg ? "" : String(format: " · Bildende → Ausgabe %.2f ms (max %.2f)", u.nachEnde, u.nachEndeMax), art, plan.text))
                }
                if uhrPtsN >= 20 && uhrTSumme > 1 && uhrStcSumme > 0 {
                    let f = uhrStcSumme / uhrTSumme   // Takte der Karten-Uhr je Sekunde
                    protokoll(String(format: "Direktweg: Karten-Uhr (UVC-SCR) %.3f MHz · PTS-Abstand %.2f ms bei %.1f ms Bildabstand · Erfassung (PTS) → erstes USB-Paket (SCR) %.2f ms · Kopf %d B (%@)",
                                     f / 1e6, uhrPtsSumme / Double(uhrPtsN) / f * 1000, bildAbstand, uhrVerzugN > 0 ? uhrVerzug / Double(uhrVerzugN) / f * 1000 : -1, uhrKopf, m.schluessel))
                } else if uhrOhne > 0 && uhrN == 0 {
                    protokoll("Direktweg: UVC-Köpfe ohne PTS/SCR (Kopf \(uhrKopf) B, \(m.schluessel)) – Haltezeit der Karte nicht messbar")
                }
                uhrN = 0; uhrVerzug = 0; uhrVerzugN = 0; uhrStcSumme = 0; uhrTSumme = 0; uhrPtsSumme = 0; uhrPtsN = 0; uhrOhne = 0
            }
        }
        // Mehrere Leseaufträge gleichzeitig: die Karte hat nur wenig Puffer und lässt sonst ganze Bilder weg
        final class Auftrag { let puffer: UnsafeMutableRawPointer; let groesse: Int; var fertig: ((IOReturn, Int) -> Void)?
            /// beim Kernel unterwegs (absenden setzt, Rückmeldung löscht)
            var unterwegs = false
            init(_ g: Int) { groesse = g; puffer = UnsafeMutableRawPointer.allocate(byteCount: g, alignment: 16384) } }
        let rueckruf: IOAsyncCallback1 = { refcon, ergebnis, arg0 in
            guard let refcon else { return }
            let a = Unmanaged<Auftrag>.fromOpaque(refcon).takeUnretainedValue()
            a.unterwegs = false
            a.fertig?(ergebnis, Int(UInt(bitPattern: arg0)))
        }
        // Puffergröße immer ein Vielfaches der Nutzlast, damit kein UVC-Paket über zwei Aufträge geteilt wird.
        let auftraege = (0..<plan.anzahl).map { _ in Auftrag(plan.groesse) }
        if plan != letzterPlan { letzterPlan = plan; protokoll("Direktweg: Leseaufträge \(plan.text) für \(m.schluessel)" + (mjpeg ? "" : ", \(bildBytes / 1024) KB je Bild")) }
        var offen = 0, fehlerInFolge = 0
        auftraegeGesamt = auftraege.count
        // Wächter (unkomprimiert): nach dem Aushandeln kein einziges Byte → Strom beenden, lauf() handelt neu aus
        var stumm = false
        var geraetWeg = false
        func weiter() -> Bool { sperre.lock(); defer { sperre.unlock() }; return !_stopp && !wechsel && !stumm && !geraetWeg && !karteNeuWunsch }
        var ersterFehler: IOReturn = kIOReturnSuccess
        func absenden(_ a: Auftrag) {
            let r = i.pointee.pointee.ReadPipeAsync(i, pipe, a.puffer, UInt32(a.groesse), rueckruf, Unmanaged.passUnretained(a).toOpaque())
            if r == kIOReturnSuccess { offen += 1; a.unterwegs = true }
            else { fehlerInFolge += 1; if ersterFehler == kIOReturnSuccess { ersterFehler = r }; if geraetIstWeg(r) { geraetWeg = true } }
        }
        for a in auftraege {
            a.fertig = { r, n in
                offen -= 1
                if offen < minOffen { minOffen = offen }
                let tR = CACurrentMediaTime()
                if letzteRueckmeldung > 0 && tR - letzteRueckmeldung > laengstePause { laengstePause = tR - letzteRueckmeldung }
                // Aussetzer der Karte (1.12.: 856 ms ohne Daten, danach Standbild) – sofort melden, Standbild-Wächter schärfen
                if letzteRueckmeldung > 0 && gelesen > 0 && tR - letzteRueckmeldung >= self.standbild.pauseGrenze && weiter() {
                    let p = tR - letzteRueckmeldung
                    aussetzerN += 1; laengsterAussetzer = max(laengsterAussetzer, p)
                    self.standbild.pause(p, jetzt: tR)
                    if tR - aussetzerGemeldet > 2 {
                        aussetzerGemeldet = tR
                        protokoll(String(format: "Direktweg: Aussetzer der Karte – %.0f ms keine Daten über USB (%@, Signal/HDMI der Karte) – beobachte %.0f s, ob danach ein Standbild bleibt",
                                         p * 1000, m.schluessel, self.standbild.standDauer))
                    }
                }
                vorigeRueckmeldung = letzteRueckmeldung
                letzteRueckmeldung = tR
                if r == kIOReturnSuccess || r == kIOReturnUnderrun { fehlerInFolge = 0; verarbeite(a.puffer.assumingMemoryBound(to: UInt8.self), n, tR) }
                else if r != kIOReturnAborted { fehlerInFolge += 1; if geraetIstWeg(r) { geraetWeg = true } }
                if weiter() && fehlerInFolge <= 40 { absenden(a) }
                // alle Aufträge zurück (Wechsel/Stopp): Lauf-Schleife sofort weiter statt bis zu 0,25 s im Runloop zu warten
                if offen == 0 { CFRunLoopStop(CFRunLoopGetCurrent()) }
            }
            absenden(a)
        }
        // kein einziger Auftrag ging raus und schon die Aushandlung scheiterte → Interface tot
        if offen == 0 && (geraetWeg || rc != kIOReturnSuccess) {
            protokoll(String(format: "Direktweg: kein Leseauftrag angenommen (%08x, Commit %08x) – Interface gilt als ungültig", UInt32(bitPattern: ersterFehler), UInt32(bitPattern: rc)))
            geraetWeg = true
        }
        var abgebrochen = false
        let stromStart = CACurrentMediaTime()
        var mjMessAb = stromStart, mjFenster = 0, mjSchlechtFolge = 0, mjBytesAb = 0
        var dMessAb = stromStart
        /// Rückweg auf die Wahl des Nutzers: lief ein Ausweichmodus 60 s ohne Unterbrechung, einmal still zurück
        sperre.lock(); let rueckwegZiel = (_wunschAutomatisch && wahl.automatisch) ? _nutzerWunsch : nil; sperre.unlock()
        let rueckwegMoeglich = rueckwegZiel.map { r in r.schluessel != m.schluessel && !rueckwegVersucht.contains(r.schluessel) && modi.contains(where: { $0.schluessel == r.schluessel }) } ?? false
        while offen > 0 {
            CFRunLoopRunInMode(.defaultMode, 0.25, false)
            let jetzt = CACurrentMediaTime()
            // MJPEG: alle 3 s Bilanz; das erste Fenster (Umschalten, Einschwingen) zählt nicht.
            // Kommen zwei Fenster hintereinander überwiegend kaputte Bilder, zurück auf das beste unkomprimierte Format.
            if let mjWeg, jetzt - mjMessAb >= 3 {
                let d = jetzt - mjMessAb
                let st = mjWeg.bilanz()
                let mb = Double(gelesen - mjBytesAb) / 1e6
                protokoll(String(format: "Direktweg MJPEG: %.1f gute Bilder/s · kaputt %d · Decoderfehler %d · verworfen (Decoder voll) %d · %.1f MB/s · %.0f KB/Bild",
                                 Double(st.gut) / d, st.schlecht, st.fehler, st.verworfen, mb / d, Double(mjGroesse) / 1024) + st.entpackText
                          + (st.letzterFehler != 0 ? " · letzter Fehler \(st.letzterFehler)" : ""))
                mjFenster += 1
                if mjFenster >= 2 && weiter() {
                    let summe = st.gut + st.schlecht + st.fehler
                    let schlecht = (summe >= 8 && Double(st.gut) < 0.5 * Double(summe)) || (st.gut == 0 && mb > 5)
                    mjSchlechtFolge = schlecht ? mjSchlechtFolge + 1 : 0
                    if mjSchlechtFolge >= 2 { mjpegRueckfall(m) }
                }
                mjMessAb = jetzt; mjBytesAb = gelesen
            }
            // unkomprimiert: alle 3 s Befund, wenn kein Bild fertig wurde (Bytes/s, UVC-Köpfe, FID-Wechsel, EOF, Größe).
            // Bild-Wächter: zwei Fenster in Folge mit Daten, aber ohne ein einziges fertiges Bild (falsche Bildgröße, anderes
            // Format) → Rückfall auf einen anderen Modus (je Modus einmal, damit nichts pendelt)
            if !mjpeg, jetzt - dMessAb >= 3 {
                let d = jetzt - dMessAb
                if dVoll == 0 && weiter() {
                    protokoll(String(format: "Direktweg %@: kein fertiges Bild in %.0f s · %.1f MB/s · %d Köpfe (%d ungültig) · %d FID-Wechsel · %d EOF · %d Fehler-Bit · %d zu kurz · %d zu lang · erwartet %d B, zuletzt %@ · Aufträge offen %d, Lesefehler in Folge %d",
                                     m.schluessel, d, Double(dBytes) / d / 1e6, dKoepfe, dUngueltig, dFid, dEof, dFehlerBit, dZuKurz, dZuLang, bildBytes,
                                     dLetzteGroesse >= 0 ? "\(dLetzteGroesse) B" : "–", offen, fehlerInFolge))
                }
                if dVoll == 0 && dBytes > 0 && (dZuKurz > 0 || dZuLang > 0 || dEof > 0 || dFid > 1 || dUngueltig > 0) { bildLosFenster += 1 } else if dVoll > 0 { bildLosFenster = 0 }
                if bildLosFenster >= 2 && weiter() && !bildWaechterGewechselt.contains(m.schluessel) {
                    bildWaechterGewechselt.insert(m.schluessel)
                    let groesse = dLetzteGroesse >= 0 ? " (card sends \(dLetzteGroesse) B per picture, expected \(bildBytes) B)" : ""
                    rueckfall(m, grund: "data but never a complete picture" + groesse, hinweis: "No complete picture at \(m.kurzname) \(m.art.rawValue) – switching mode")
                }
                dKoepfe = 0; dUngueltig = 0; dFid = 0; dEof = 0; dFehlerBit = 0; dVoll = 0; dBytes = 0; dLetzteGroesse = -1; dZuKurz = 0; dZuLang = 0
                dMessAb = jetzt
            }
            // Stumm-Wächter: Lesefehler ohne ein einziges Byte (Endpunkt auf Halt) → nach 1,5 s neu anfahren; sonst nach der
            // Frist dieser Stufe (4 → 10 → 30 s) – der Wächter wird nie ganz abgeschaltet
            if !mjpeg && !stumm && gelesen == 0 && jetzt - stromStart > (fehlerInFolge > 0 ? 1.5 : stummFrist) && weiter() {
                sperre.lock(); stumm = true; sperre.unlock()
                erg.stumm = true
                abgebrochen = true; _ = i.pointee.pointee.AbortPipe(i, pipe)
            }
            // MJPEG ohne ein Byte: genauso (frühere Fassung wartete hier ewig)
            if mjpeg && !stumm && gelesen == 0 && jetzt - stromStart > max(6, stummFrist) && weiter() {
                sperre.lock(); stumm = true; sperre.unlock()
                erg.stumm = true
                abgebrochen = true; _ = i.pointee.pointee.AbortPipe(i, pipe)
            }
            // Stillstands-Wächter: Strom lief, aber seit 3 s kein Rückruf mehr (kein Byte, kein Fehler) → abbrechen, lauf()
            // zählt das als normalen Abbruch mit Neuanlauf (vorher wurde das nur protokolliert und stand für immer)
            if gelesen > 0 && !erg.stillstand && letzteRueckmeldung > 0 && jetzt - letzteRueckmeldung > 3 && weiter() {
                protokoll(String(format: "Direktweg: %@ – seit %.1f s keine Daten mehr (Stillstand) – breche ab", m.schluessel, jetzt - letzteRueckmeldung))
                erg.stillstand = true
                sperre.lock(); stumm = true; sperre.unlock()
                abgebrochen = true; _ = i.pointee.pointee.AbortPipe(i, pipe)
            }
            // Standbild nach Aussetzer (Selbstheilung, 1.12.): erst Bildstrom neu aushandeln, dann Karte neu anmelden
            if standbildSchritt != .nichts && !abgebrochen && weiter() {
                let schritt = standbildSchritt; standbildSchritt = .nichts
                let z = standbild.zaehler
                switch schritt {
                case .stromNeu:
                    protokoll("Direktweg: nach dem Aussetzer fast nur noch dasselbe Bild (\(z.gleich) von \(z.gesamt) in \(Int(standbild.standDauer)) s) – Karte hängt, Bildstrom neu aushandeln (Selbstheilung 1 von 2)")
                    erg.standbild = true
                    sperre.lock(); stumm = true; sperre.unlock()
                    abgebrochen = true; _ = i.pointee.pointee.AbortPipe(i, pipe)
                case .karteNeu:
                    protokoll("Direktweg: auch nach neuem Aushandeln Standbild (\(z.gleich) von \(z.gesamt)) – Karte neu anmelden und neu übernehmen (Selbstheilung 2 von 2)")
                    sperre.lock(); karteNeuWunsch = true; karteNeuGrund = "Standbild nach Aussetzer"; sperre.unlock()
                    abgebrochen = true; _ = i.pointee.pointee.AbortPipe(i, pipe)
                case .aufgegeben:
                    protokoll("Direktweg: Standbild auch nach Karten-Neustart – die Quelle zeigt wohl wirklich ein Standbild; keine weiteren Eingriffe, bis es 2 min normal lief")
                case .nichts: break
                }
            }
            // Rückweg: der Ausweichmodus lief 60 s ohne Unterbrechung → einmal still auf die Wahl des Nutzers zurück
            if rueckwegMoeglich, let r = rueckwegZiel, jetzt - stromStart > 60, letzteRueckmeldung > 0, jetzt - letzteRueckmeldung < 1, weiter() {
                rueckwegVersucht.insert(r.schluessel)
                protokoll("Direktweg: Ausweichmodus \(m.schluessel) lief 60 s stabil – versuche die gewählte \(r.schluessel) noch einmal")
                sperre.lock()
                _gesperrt.remove(r.schluessel)
                bildWaechterGewechselt.remove(r.schluessel)
                _wunsch = r; _wunschAutomatisch = false; _wunschGrund = nil; wechsel = true; wunschUm = 0
                sperre.unlock()
            }
            if geraetWeg && !abgebrochen { protokoll("Direktweg: Lesen meldet „kein Gerät“ – Interface ungültig"); abgebrochen = true; _ = i.pointee.pointee.AbortPipe(i, pipe) }
            if fehlerInFolge > 40 { protokoll("Direktweg: Lesen schlägt dauernd fehl"); _ = i.pointee.pointee.AbortPipe(i, pipe); _ = i.pointee.pointee.ClearPipeStallBothEnds(i, pipe); break }
            if !weiter() && !abgebrochen { abgebrochen = true; _ = i.pointee.pointee.AbortPipe(i, pipe) }
        }
        for _ in 0..<8 where offen > 0 { CFRunLoopRunInMode(.defaultMode, 0.25, false) }
        for a in auftraege { a.fertig = nil }
        // zurückgekommene Aufträge sofort freigeben; nur die noch unterwegs sind bis zum Schließen des Interfaces festhalten
        for a in auftraege {
            if a.unterwegs { nachzuegler.append((a, a.puffer, a.groesse)) } else { a.puffer.deallocate() }
        }
        if offen > 0 { protokoll(String(format: "Direktweg: %d Leseaufträge kamen nach dem Abbrechen nicht zurück (%.0f MB festgehalten bis zum Schließen)", offen, Double(offen * plan.groesse) / 1e6)) }
        if let p = pb { CVPixelBufferUnlockBaseAddress(p, []) }
        if let mjWeg {
            mjWeg.warteBisLeer()
            _ = i.pointee.pointee.ClearPipeStallBothEnds(i, pipe)
            let d = CACurrentMediaTime() - stromStart
            let st = mjWeg.gesamt
            protokoll(String(format: "Direktweg MJPEG Ende nach %.0f s: gut %d, kaputt %d, Decoderfehler %d, verworfen %d", d, st.gut, st.schlecht, st.fehler, st.verworfen))
        }
        // Strom über Alt-Setting/Commit beenden ist bei Bulk nicht nötig; neuer Commit startet den nächsten Modus
        erg.lief = gelesen > 0
        erg.geraetWeg = geraetWeg && !stopp
        if erg.geraetWeg { erg.stumm = false }
        return erg
    }
}

/// MJPEG-Weg: fertige JPEG-Bilder prüfen (SOI/EOI, Marker, fehlende Huffman-Tabellen) und auf eigener Warteschlange
/// in VideoToolbox entpacken. Höchstens 2 Bilder warten – kommt der Decoder nicht nach, fällt ein Bild weg statt dass
/// der USB-Lesefaden steht (dann läuft der kleine Puffer der Karte über und es kommen nur noch kaputte Bilder).
final class MJPEGWeg {
    struct Bilanz { var gut = 0, schlecht = 0, fehler = 0, verworfen = 0, letzterFehler: OSStatus = 0
        /// Zeit vom Bildende (EOF) bis das entpackte Bild weitergegeben ist (Warten + Prüfen + VideoToolbox), Summe/Max in s
        var entpackSumme = 0.0, entpackMax = 0.0, vtSumme = 0.0
        var entpackText: String {
            gut > 0 ? String(format: " · Bildende → Ausgabe %.1f ms (max %.1f, davon VideoToolbox %.1f)", entpackSumme / Double(gut) * 1000, entpackMax * 1000, vtSumme / Double(gut) * 1000) : ""
        }
    }
    private let q = DispatchQueue(label: "Direktweg.MJPEG", qos: .userInteractive)
    private let sperre = NSLock()
    private var wartend = 0
    private var fenster = Bilanz(), summe = Bilanz()
    private var dek: JPEGDekoder?
    private var dekW = 0, dekH = 0, fehlerInFolge = 0
    private var hardwareGemeldet = false
    private let attr: [String: Any]
    /// Bild und Anfang seiner Übertragung (CACurrentMediaTime, für den Zeitstempel)
    private let ausgeben: (CVPixelBuffer, Double) -> Void

    init(w: Int, h: Int, attr: [String: Any], ausgeben: @escaping (CVPixelBuffer, Double) -> Void) {
        self.attr = attr; self.ausgeben = ausgeben; dekW = w; dekH = h
    }
    /// Bilanz seit dem letzten Aufruf (für das 3-s-Fenster)
    func bilanz() -> Bilanz { sperre.lock(); defer { fenster = Bilanz(); sperre.unlock() }; return fenster }
    var gesamt: Bilanz { sperre.lock(); defer { sperre.unlock() }; return summe }
    private func zaehle(_ f: (inout Bilanz) -> Void) { sperre.lock(); f(&fenster); f(&summe); sperre.unlock() }
    /// Bild kam von der Karte schon kaputt an (Fehler-Bit, abgeschnitten)
    func schlecht() { zaehle { $0.schlecht += 1 } }
    /// fertiges Bild von der Karte (kehrt sofort zurück)
    func bild(_ daten: Data, anfang: Double) {
        sperre.lock()
        if wartend >= 2 { fenster.verworfen += 1; summe.verworfen += 1; sperre.unlock(); return }
        wartend += 1
        sperre.unlock()
        let ende = CACurrentMediaTime()
        q.async { [self] in
            entpacke(daten, anfang: anfang, ende: ende)
            sperre.lock(); wartend -= 1; sperre.unlock()
        }
    }
    /// am Ende des Stroms: laufende Bilder fertig machen, Decoder schließen
    func warteBisLeer() { q.sync { dek = nil } }

    private func entpacke(_ roh: Data, anfang: Double, ende: Double) {
        guard let j = JPEGPruefung.saeubern(roh) else { zaehle { $0.schlecht += 1 }; return }
        // Größe aus dem JPEG selbst (die Karte kann bei kleinerem Eingang anders liefern als ausgehandelt)
        if dek == nil || j.w != dekW || j.h != dekH {
            dekW = j.w; dekH = j.h
            var a = attr; a[kCVPixelBufferWidthKey as String] = j.w; a[kCVPixelBufferHeightKey as String] = j.h
            dek = JPEGDekoder(w: j.w, h: j.h, attr: a)
            if let dek, !hardwareGemeldet {
                hardwareGemeldet = true
                protokoll("Direktweg MJPEG: Decoder \(j.w)×\(j.h), Hardware \(dek.hardware.map { $0 ? "ja" : "nein" } ?? "unbekannt")"
                          + ((attr[kCVPixelBufferPixelFormatTypeKey as String] as? OSType) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ? ", Ausgabe 420f (voller Bereich)" : ", Ausgabe 420v")
                          + (j.tabellenErgaenzt ? ", Huffman-Tabellen ergänzt" : ""))
            }
        }
        guard let dek else { zaehle { $0.fehler += 1; $0.letzterFehler = -1 }; return }
        let tVT = CACurrentMediaTime()
        let (bild, status) = dek.dekodiere(j.daten)
        if let bild {
            fehlerInFolge = 0
            let jetzt = CACurrentMediaTime(), d = jetzt - ende, vt = jetzt - tVT
            zaehle { $0.gut += 1; $0.entpackSumme += d; $0.entpackMax = max($0.entpackMax, d); $0.vtSumme += vt }
            ausgeben(bild, anfang)
        } else {
            fehlerInFolge += 1
            zaehle { $0.fehler += 1; $0.letzterFehler = status }
            // Sitzung kaputt (z. B. nach Ruhezustand) oder viele Fehler hintereinander → neu anlegen
            if status == kVTInvalidSessionErr || fehlerInFolge >= 10 { self.dek = nil; fehlerInFolge = 0 }
        }
    }
}

/// JPEG-Bilder aus dem UVC-Strom prüfen und reparieren
enum JPEGPruefung {
    struct Ergebnis { let daten: Data; let w: Int; let h: Int; let tabellenErgaenzt: Bool }
    /// Normtabellen (JPEG Anhang K.3) als DHT-Segment – Motion-JPEG lässt sie oft weg (wie FFmpeg mjpeg2jpeg)
    static let standardDHT: Data = {
        let dcLb: [UInt8] = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0]
        let dcCb: [UInt8] = [0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0]
        let dcW: [UInt8] = Array(0...11)
        let acLb: [UInt8] = [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d]
        let acLw: [UInt8] = [
            0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07,
            0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xa1, 0x08, 0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0,
            0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28,
            0x29, 0x2a, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
            0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
            0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
            0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7,
            0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5,
            0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2,
            0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
            0xf9, 0xfa]
        let acCb: [UInt8] = [0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77]
        let acCw: [UInt8] = [
            0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71,
            0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0,
            0x15, 0x62, 0x72, 0xd1, 0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26,
            0x27, 0x28, 0x29, 0x2a, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
            0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68,
            0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87,
            0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5,
            0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3,
            0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda,
            0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
            0xf9, 0xfa]
        let tabellen: [(UInt8, [UInt8], [UInt8])] = [(0x00, dcLb, dcW), (0x10, acLb, acLw), (0x01, dcCb, dcW), (0x11, acCb, acCw)]
        // Selbstprüfung: Summe der Längen = Anzahl Werte, sonst lieber nichts einfügen
        guard tabellen.allSatisfy({ $0.1.count == 16 && $0.1.reduce(0) { $0 + Int($1) } == $0.2.count }) else { return Data() }
        var inhalt: [UInt8] = []
        for (kennung, laengen, werte) in tabellen { inhalt.append(kennung); inhalt += laengen; inhalt += werte }
        let l = inhalt.count + 2
        return Data([0xFF, 0xC4, UInt8(l >> 8), UInt8(l & 0xff)] + inhalt)
    }()

    /// SOI suchen (Anfang, Resync), letztes EOI suchen (Füllbytes dahinter weg), Marker bis SOS prüfen,
    /// Bildgröße aus SOF lesen, fehlende DHT ergänzen. nil = Bild unbrauchbar (abgeschnitten / zerstört).
    static func saeubern(_ roh: Data) -> Ergebnis? {
        roh.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Ergebnis? in
            guard let basis = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let n = raw.count
            guard n >= 600 else { return nil }
            var s = -1
            for i in 0..<min(n - 1, 1 << 16) where basis[i] == 0xFF && basis[i + 1] == 0xD8 { s = i; break }
            guard s >= 0 else { return nil }
            var e = -1, i = n - 2
            let grenze = max(s + 2, n - (1 << 16))
            while i >= grenze { if basis[i] == 0xFF && basis[i + 1] == 0xD9 { e = i + 2; break }; i -= 1 }
            guard e > s else { return nil }
            var k = s + 2, w = 0, h = 0, dht = false, sos = -1
            while k + 4 <= e {
                guard basis[k] == 0xFF else { return nil }
                let mk = basis[k + 1]
                if mk == 0xFF { k += 1; continue }                       // Füllbyte
                if mk == 0xDA { sos = k; break }
                if (0xD0...0xD7).contains(mk) || mk == 0x01 { k += 2; continue }
                let len = Int(basis[k + 2]) << 8 | Int(basis[k + 3])
                guard len >= 2, k + 2 + len <= e else { return nil }
                if mk == 0xC4 { dht = true }
                if [0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF].contains(mk), len >= 7 {
                    h = Int(basis[k + 5]) << 8 | Int(basis[k + 6]); w = Int(basis[k + 7]) << 8 | Int(basis[k + 8])
                }
                k += 2 + len
            }
            guard sos > s, w > 0, h > 0 else { return nil }
            if dht || standardDHT.isEmpty { return Ergebnis(daten: Data(bytes: basis + s, count: e - s), w: w, h: h, tabellenErgaenzt: false) }
            var neu = Data(capacity: e - s + standardDHT.count)
            neu.append(basis + s, count: sos - s)
            neu.append(standardDHT)
            neu.append(basis + sos, count: e - sos)
            return Ergebnis(daten: neu, w: w, h: h, tabellenErgaenzt: true)
        }
    }
}

/// MJPEG → NV12 über VideoToolbox (Hardware-JPEG-Decoder, wenn vorhanden)
final class JPEGDekoder {
    private var sitzung: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    /// nutzt VideoToolbox die Hardware? (nil = nicht abfragbar)
    private(set) var hardware: Bool?
    init?(w: Int, h: Int, attr: [String: Any]) {
        guard CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_JPEG, width: Int32(w), height: Int32(h), extensions: nil, formatDescriptionOut: &format) == noErr, let format else { return nil }
        var s: VTDecompressionSession?
        let spez = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder as String: true] as CFDictionary
        if VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: spez,
                                        imageBufferAttributes: attr as CFDictionary, outputCallback: nil, decompressionSessionOut: &s) != noErr || s == nil {
            s = nil
            guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                               imageBufferAttributes: attr as CFDictionary, outputCallback: nil, decompressionSessionOut: &s) == noErr else { return nil }
        }
        guard let s else { return nil }
        sitzung = s
        var wert: Unmanaged<CFTypeRef>?
        if VTSessionCopyProperty(s, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder, allocator: nil, valueOut: &wert) == noErr,
           let b = wert?.takeRetainedValue() as? Bool { hardware = b }
        VTSessionSetProperty(s, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
    }
    deinit { if let sitzung { VTDecompressionSessionWaitForAsynchronousFrames(sitzung); VTDecompressionSessionInvalidate(sitzung) } }
    /// ein Bild entpacken (läuft auf der MJPEG-Warteschlange, nie auf dem USB-Faden)
    func dekodiere(_ daten: Data) -> (CVPixelBuffer?, OSStatus) {
        guard let sitzung, let format else { return (nil, kVTInvalidSessionErr) }
        var block: CMBlockBuffer?
        let n = daten.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: n, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block else { return (nil, -2) }
        daten.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: n) }
        var sb: CMSampleBuffer?
        var groesse = n
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
                                        sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &groesse, sampleBufferOut: &sb) == noErr, let sb else { return (nil, -3) }
        var ergebnis: CVPixelBuffer?
        var fehler: OSStatus = noErr
        let rc = VTDecompressionSessionDecodeFrame(sitzung, sampleBuffer: sb, flags: [._1xRealTimePlayback], infoFlagsOut: nil) { status, _, bild, _, _ in
            if status == noErr, let bild { ergebnis = bild } else { fehler = status != noErr ? status : -4 }
        }
        // falls VideoToolbox doch asynchron arbeitet: auf dieses eine Bild warten (blockiert nur die MJPEG-Warteschlange)
        VTDecompressionSessionWaitForAsynchronousFrames(sitzung)
        if rc != noErr { return (nil, rc) }
        return (ergebnis, ergebnis == nil ? (fehler != noErr ? fehler : -4) : noErr)
    }
}

// MARK: - Prüfstand ohne Karte (läuft in --usbton-test mit): Beschreibungen, Farbraum, automatische Moduswahl

func direktWahlSelbsttest() -> [(Bool, String)] {
    var r: [(Bool, String)] = []
    func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8)] }
    func le32(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)] }
    func guid(_ cc: String) -> [UInt8] { Array(cc.utf8) + [0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71] }
    func frame(_ sub: UInt8, _ idx: UInt8, _ w: Int, _ h: Int, _ iv: [Int]) -> [UInt8] {
        var f: [UInt8] = [0, 0x24, sub, idx, 0] + le16(w) + le16(h) + le32(0) + le32(0) + le32(w * h * 2) + le32(iv[0]) + [UInt8(iv.count)]
        for v in iv { f += le32(v) }
        f[0] = UInt8(f.count); return f
    }
    let xu: [UInt8] = { var x: [UInt8] = [0, 0x24, 0x06, 4] + [0xc7, 0x73, 0x10, 0x96, 0xf7, 0x49, 0xf2, 0x44, 0xab, 0x42, 0xe9, 0x40, 0x40, 0x59, 0x40, 0xc2] + [8, 1, 2, 1, 0xff]; x[0] = UInt8(x.count); return x }()
    var k: [UInt8] = [9, 2, 0, 0, 2, 1, 0, 0x80, 50]
    k += [9, 4, 0, 0, 0, 0x0e, 1, 0, 0]                              // VideoControl
    k += [13, 0x24, 0x01] + le16(0x110) + le16(13) + le32(48_000_000) + [1, 1]   // VC-Kopf UVC 1.10
    k += xu
    k += [9, 4, 1, 0, 1, 0x0e, 2, 0, 0]                              // VideoStreaming
    k += [7, 5, 0x81, 2, 0, 4, 0]                                    // Bulk IN
    var fmt1: [UInt8] = [27, 0x24, 0x04, 1, 2] + guid("NV12") + [12, 1, 0, 0, 0, 0]; fmt1[0] = UInt8(fmt1.count)
    k += fmt1 + frame(0x05, 1, 1920, 1080, [166666, 333333]) + frame(0x05, 2, 3840, 2160, [166666])
    k += [6, 0x24, 0x0d, 1, 1, 4]                                    // Color Matching: BT.709, Matrix SMPTE 170M
    var fmt2: [UInt8] = [27, 0x24, 0x04, 2, 1] + guid("P010") + [24, 1, 0, 0, 0, 0]; fmt2[0] = UInt8(fmt2.count)
    k += fmt2 + frame(0x05, 1, 3840, 2160, [333333])
    k += [11, 0x24, 0x06, 3, 1, 0, 1, 0, 0, 0, 0] + frame(0x07, 1, 3840, 2160, [166666])   // MJPEG
    var fmt4: [UInt8] = [28, 0x24, 0x10, 4, 1] + guid("H264") + [16, 1, 0, 0, 0, 0, 1]; fmt4[0] = UInt8(fmt4.count)
    k += fmt4
    k[2] = UInt8(k.count & 0xff); k[3] = UInt8(k.count >> 8)
    let a = uvcBeschreibungLesen(k)
    let s = a.modi.map(\.schluessel)
    r.append((a.uvc == 0x110 && a.bulk && !a.isochron && a.atEinheit == 4 && a.vcNummer == 0 && a.probeLaenge == 34,
              "Beschreibung: UVC \(a.uvcText), Bulk, AT-Einheit \(a.atEinheit.map(String.init) ?? "–")"))
    r.append((s.count == 5 && s.contains("1920x1080@60/NV12") && s.contains("1920x1080@30/NV12") && s.contains("3840x2160@30/P010") && s.contains("3840x2160@60/MJPEG"),
              "Beschreibung: 5 Modi (\(s.joined(separator: ", ")))"))
    r.append((a.formate.map(\.name) == ["NV12", "P010", "MJPEG", "H264"] && a.formate[3].art == nil, "Formate: " + a.formate.map { $0.name + ($0.art == nil ? " (nicht lesbar)" : "") }.joined(separator: ", ")))
    let nv = a.modi.first { $0.art == .nv12 }
    r.append((nv?.farbe?.ausBeschreibung == true && nv?.farbe?.matrix601 == true && a.modi.first { $0.art == .p010 }?.farbe == nil,
              "Farbraum aus Color Matching: NV12 \(nv?.farbe?.matrixText ?? "–"), P010 ohne Angabe (BT.709 angenommen)"))
    r.append((nv?.intervall == 166666, "genaues Intervall 166666 übernommen"))

    // Moduswahl an einer nachgebauten Liste (wie Live Gamer Ultra 2.1 an 10 Gbit/s)
    func md(_ art: DirektModus.Art, _ w: Int, _ h: Int, _ f: Int) -> DirektModus { DirektModus(art: art, formatIndex: 1, frameIndex: 1, w: w, h: h, fps: f) }
    let liste = [md(.nv12, 3840, 2160, 60), md(.nv12, 3840, 2160, 30), md(.p010, 3840, 2160, 30), md(.mjpeg, 3840, 2160, 60), md(.mjpeg, 3840, 2160, 144),
                 md(.nv12, 2560, 1440, 120), md(.nv12, 2560, 1440, 60), md(.p010, 2560, 1440, 60),
                 md(.nv12, 1920, 1080, 120), md(.nv12, 1920, 1080, 60), md(.yuy2, 1920, 1080, 60), md(.p010, 1920, 1080, 120)]
    func pruefe(_ e: (Int, Int)?, hdr: Bool, at: Bool = true, gbit: Double, _ soll: String, _ text: String, _ l: [DirektModus]? = nil) {
        let w = direktAutoWahl(l ?? liste, eingang: e, hdr: hdr, hatAT: at, gbit: gbit)
        r.append((w?.modus.schluessel == soll, "Wahl \(text): \(w?.modus.schluessel ?? "–") – \(w?.warum ?? "")"))
    }
    pruefe((3840, 2160), hdr: false, gbit: 10, "3840x2160@60/NV12", "4K-Eingang, SDR, 10 Gbit/s")
    pruefe((3840, 2160), hdr: true, gbit: 10, "3840x2160@30/P010", "4K-Eingang, HDR")
    // Latenz 1.12.: Option „HDR in 8 Bit mit voller Bildrate“ – nur mit AT-Befehlen
    do {
        let w = direktAutoWahl(liste, eingang: (3840, 2160), hdr: true, hatAT: true, gbit: 10, achtBitHDR: true)
        r.append((w?.modus.schluessel == "3840x2160@60/NV12", "Wahl 4K-Eingang, HDR, Option 8 Bit voll: \(w?.modus.schluessel ?? "–") – \(w?.warum ?? "")"))
        let o = direktAutoWahl(liste, eingang: (3840, 2160), hdr: true, hatAT: false, gbit: 10, achtBitHDR: true)
        r.append((o?.modus.schluessel == "3840x2160@30/P010", "Wahl 4K, HDR, Option an aber ohne AT: \(o?.modus.schluessel ?? "–") (8 Bit wäre SDR-umgerechnet)"))
        let q = direktAutoWahl(liste, eingang: (2560, 1440), hdr: true, hatAT: true, gbit: 10, achtBitHDR: true)
        r.append((q?.modus.schluessel == "2560x1440@60/P010", "Wahl 1440p, HDR, Option: \(q?.modus.schluessel ?? "–") (10 Bit hat schon 60 Hz)"))
        // 30-fps-Spiele: ohne HDR nimmt Auto bei 4K immer 60 Hz (halbe Übertragungszeit), nie 30
        let s30 = direktAutoWahl(liste, eingang: (3840, 2160), hdr: false, hatAT: true, gbit: 10)
        r.append((s30?.modus.fps == 60, "Auto ohne HDR wählt 60 Hz statt 30 Hz: \(s30?.modus.schluessel ?? "–")"))
    }
    // AT 0x37 deuten (Antworten aus dem Protokoll 29./30.11.)
    do {
        func hex(_ t: String) -> [UInt8] { t.split(separator: " ").compactMap { UInt8($0, radix: 16) } }
        let sdr = KartenEingangInfo.deuten(hex("03 00 00 00 30 00 ca 08 30 11 70 08 00 0f 52 00 80 01 d4 2e 5d 69 10 0a 00 58 00 01 01 01 01 09 06 00 40 1f"))
        let hdr = KartenEingangInfo.deuten(hex("03 00 00 00 30 01 ca 08 30 11 70 08 00 0f 52 00 80 01 69 17 bc 34 10 0a 00 58 00 01 02 00 02 09 06 00 40 1f"))
        let leer = KartenEingangInfo.deuten(hex("03 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00"))
        r.append((abs((sdr.hz ?? 0) - 119.88) < 0.001 && sdr.hdrVermutet == false && abs((hdr.hz ?? 0) - 59.93) < 0.001 && hdr.hdrVermutet == true && leer == KartenEingangInfo(),
                  "AT 0x37 gedeutet: „\(sdr.text)“ / „\(hdr.text)“ / kein Signal leer"))
    }
    pruefe((3840, 2160), hdr: false, gbit: 5, "3840x2160@60/MJPEG", "4K-Eingang, SDR, 5 Gbit/s")
    pruefe((2560, 1440), hdr: true, gbit: 10, "2560x1440@60/P010", "1440p-Eingang, HDR")
    pruefe(nil, hdr: false, gbit: 10, "1920x1080@60/NV12", "Eingang unbekannt")
    pruefe((1920, 1200), hdr: false, gbit: 10, "1920x1080@60/NV12", "Eingang 1920×1200 (nicht in der Liste)")
    pruefe((1920, 1080), hdr: false, gbit: 0.48, "1280x720@30/NV12", "USB 2 ohne MJPEG: 1080p60 passt nicht → größter passender Modus",
           [md(.nv12, 1920, 1080, 60), md(.nv12, 1280, 720, 30)].map { $0 })
    pruefe((1920, 1080), hdr: true, at: false, gbit: 10, "3840x2160@30/P010", "ohne AT, HDR, 10 Bit nur in 4K",
           [md(.nv12, 1920, 1080, 60), md(.p010, 3840, 2160, 30), md(.nv12, 3840, 2160, 30)])
    // dreiwertiges Eingangssignal, USB-Fehler „Gerät weg“
    r.append((KartenEingang.signal(1920, 1080).masse! == (1920, 1080) && KartenEingang.keinSignal.masse == nil && KartenEingang.unbekannt != .keinSignal,
              "Eingang dreiwertig: Signal / kein Signal / unbekannt getrennt"))
    r.append((geraetIstWeg(IOReturn(bitPattern: 0xe00002c0)) && geraetIstWeg(IOReturn(bitPattern: 0xe00002d9)) && !geraetIstWeg(kIOReturnAborted),
              "kIOReturnNoDevice/NotAttached gelten als „Interface ungültig“"))
    r.append((DirektZiel.ultra21.istUltra21 && DirektZiel.ultra21.erprobt && !DirektZiel(vid: 0x0fd9, pid: 0x009b, name: "4K X").erprobt,
              "Fähigkeiten-Tabelle: \(KartenFaehigkeiten.tabelle.map(\.name).joined(separator: ", ")) erprobt, andere Karten Versuch"))
    return r
}
