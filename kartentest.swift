// Kartentest: erkennt die Capture Card (Hersteller, Modell, USB-Anschluss) und prüft beim ersten Anschließen,
// welche Bildmodi an diesem Mac wirklich laufen. Die Einstellungen zeigen danach nur noch, was geht.
import Foundation
import IOKit
import AVFoundation
import QuartzCore

// MARK: - USB

/// eine USB-Karte, wie IOKit sie sieht
struct USBKarte { let name: String; let vid: Int; let pid: Int; let gbit: Double }

/// alle USB-Geräte mit Link-Geschwindigkeit (UsbLinkSpeed in Bit/s)
func usbGeraete() -> [USBKarte] {
    var it: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &it) == KERN_SUCCESS else { return [] }
    defer { IOObjectRelease(it) }
    var r: [USBKarte] = []
    while case let s = IOIteratorNext(it), s != 0 {
        defer { IOObjectRelease(s) }
        func wert(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
        guard let v = (wert("idVendor") as? NSNumber)?.intValue, let p = (wert("idProduct") as? NSNumber)?.intValue else { continue }
        let name = wert("USB Product Name") as? String ?? ""
        let bit = (wert("UsbLinkSpeed") as? NSNumber)?.doubleValue ?? 0
        r.append(USBKarte(name: name, vid: v, pid: p, gbit: bit / 1e9))
    }
    return r
}

/// USB-Liste für Anzeigen (Einstellungen „Quelle“/„Mac“, Zelle „Fig. 04“): gemerkt statt bei jedem Neuaufbau/Neuzeichnen
/// die IORegistry auf dem Hauptfaden zu durchsuchen. Älter als 2 s → im Hintergrund neu lesen, bis dahin gilt die alte
/// Liste. Nur die Registry wird gelesen, kein Gerät angesprochen. Ab-/Anstecken (AVCaptureDevice-Meldungen) → vergiss().
enum USBMerker {   // nur vom Hauptfaden benutzen
    private static var liste: [USBKarte]?
    private static var zeit = 0.0
    private static var liest = false
    private static var generation = 0
    static func jetzt() -> [USBKarte] {
        let t = CACurrentMediaTime()
        guard let l = liste else {
            let neu = usbGeraete(); liste = neu; zeit = t; return neu   // erstes Mal: einmal direkt (ein paar ms)
        }
        if t - zeit > 2, !liest {
            liest = true
            let gen = generation
            DispatchQueue.global(qos: .utility).async {
                let neu = usbGeraete()
                DispatchQueue.main.async {
                    liest = false
                    guard gen == generation else { return }
                    liste = neu; zeit = CACurrentMediaTime()
                }
            }
        }
        return l
    }
    static func vergiss() { liste = nil; generation += 1; DirektPruefung.vergiss() }
    /// Live Gamer Ultra 2.1 (oder ein anderes Direktweg-Ziel) am USB? – aus der gemerkten Liste
    static func da(_ z: DirektZiel = .ultra21) -> Bool { jetzt().contains { $0.vid == z.vid && $0.pid == z.pid } }
    /// irgendeine Karte der Fähigkeiten-Tabelle oder die gerade von Bypass gehaltene am USB? – aus der gemerkten Liste
    static func direktKarteDa() -> Bool {
        let g = Karte10.gehalten
        return jetzt().contains { u in DirektZiel.bekannte.contains { $0.vid == u.vid && $0.pid == u.pid } || (g.map { $0.vid == u.vid && $0.pid == u.pid } ?? false) }
    }
    /// USB-Liste: auf dem Hauptfaden die gemerkte, sonst frisch gelesen
    static func aktuell() -> [USBKarte] { Thread.isMainThread ? jetzt() : usbGeraete() }
}

/// Kann eine Karte den Direktweg (Bulk-Bildstrom mit lesbaren Modi)? Je Karte und USB-Geschwindigkeit gemerkt, damit die
/// Einstellungen (0,5-s-Abgleich) nicht jede Sekunde IOCreatePlugIn + Beschreibungen lesen. An-/Abstecken leert (vergiss).
enum DirektPruefung {
    private static let sperre = NSLock()
    private static var gemerkt: [String: Bool] = [:]
    static func kannDirekt(_ z: DirektZiel, gbit: Double) -> Bool {
        let k = z.kennung + String(format: "@%.1f", gbit)
        sperre.lock(); let alt = gemerkt[k]; sperre.unlock()
        if let alt { return alt }
        let a = karteAufbau(z)
        let ok = a.map { $0.bulk && !$0.modi.isEmpty } ?? false
        // nur gültige Antworten merken (nil = Karte gerade nicht lesbar, z. B. beim Neuanmelden)
        if a != nil { sperre.lock(); gemerkt[k] = ok; sperre.unlock() }
        return ok
    }
    static func vergiss() { sperre.lock(); gemerkt.removeAll(); sperre.unlock() }
}

/// Hersteller- und Gerätenummer aus der macOS-Kennung („UVC Camera VendorID_1994 ProductID_9555“)
func usbKennung(_ g: AVCaptureDevice) -> (vid: Int, pid: Int)? {
    let s = g.modelID
    guard let v = s.range(of: "VendorID_"), let p = s.range(of: "ProductID_"),
          let vid = Int(s[v.upperBound...].prefix { $0.isNumber }), let pid = Int(s[p.upperBound...].prefix { $0.isNumber }) else { return nil }
    return (vid, pid)
}

func gbitText(_ g: Double) -> String {
    if g <= 0 { return "unbekannt" }
    if g < 0.1 { return "USB 2 (12 Mbit/s)" }
    if g < 1 { return "USB 2 (480 Mbit/s)" }
    return "USB \(g.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(g)) : String(format: "%.1f", g)) Gbit/s"
}

// MARK: - Kartenwissen (Herstellerangaben, recherchiert 26.11.2026)

struct KartenModell {
    let hersteller: String
    let name: String
    let nummer: String
    let vid: Int
    /// bekannte USB-Gerätenummern (viele sind nirgends veröffentlicht → dann über den Namen)
    let pids: [Int]
    /// Namensteile, unter denen macOS sie zeigt (genauere zuerst in der Liste, z. B. „HD60 S+“ vor „HD60 S“)
    let namensteile: [String]
    /// USB-Geschwindigkeit, die die Karte für ihre vollen Modi braucht (0,48 = USB 2 reicht)
    let brauchtGbit: Double
    /// Aufnahme am Mac laut Hersteller
    let kann: String
    /// HDR laut Hersteller
    let hdr: String
    /// läuft am Mac mit Apple-Chip ohne Treiber (UVC)
    let mac: Bool
    let hinweis: String?
    /// kurzer Anzeigename (2.12.): ohne „Live Gamer “ / „Game Capture “ – „Ultra 2.1“, „HD60 X“, „Neo“
    var kurzname: String { Kartenwissen.kappen(Kartenwissen.ohneVorsilbe(name)) }
}

enum Kartenwissen {
    static let avermedia = 0x07CA, elgato = 0x0FD9
    private static let nurSDR = "the Mac only gets SDR (no HDR capture on macOS, per the manufacturer)"

    /// Quellen: Hilfeseiten und Datenblätter von Elgato und AVerMedia, Linux-Kernel (USB-Nummern), Stand 26.11.2026
    static let modelle: [KartenModell] = [
        // AVerMedia
        KartenModell(hersteller: "AVerMedia", name: "Live Gamer Ultra 2.1", nummer: "GC553G2", vid: avermedia, pids: [0x2553], namensteile: ["Live Gamer Ultra 2.1"],
                     brauchtGbit: 10, kann: "on Mac per AVerMedia 4K60 · 1440p60 · 1080p120 – in Bypass Direct mode also 4K144 (MJPEG) · 1440p144 · 1080p240",
                     hdr: "passes HDR through up to 4K144 · true 10-bit HDR on Mac only in Bypass Direct mode (P010 up to 4K30 · 1440p60 · 1080p120)", mac: true,
                     hinweis: "10 Gbit/s needs macOS 14.4 or later and a USB-C/Thunderbolt port directly on the Mac"),
        KartenModell(hersteller: "AVerMedia", name: "Live Gamer Ultra S", nummer: "GC553Pro", vid: avermedia, pids: [0x1553], namensteile: ["Live Gamer Ultra S"],
                     brauchtGbit: 5, kann: "4K30 · 1440p60 · 1080p60 uncompressed, 4K60 · 1440p144 · 1080p240 as MJPEG",
                     hdr: "passes HDR through up to 4K60 · " + nurSDR, mac: true, hinweis: "4K60 as MJPEG needs an Ultra chip, per AVerMedia"),
        KartenModell(hersteller: "AVerMedia", name: "Live Gamer Ultra", nummer: "GC553", vid: avermedia, pids: [], namensteile: ["Live Gamer Ultra"],
                     brauchtGbit: 5, kann: "on Mac per AVerMedia only 1080p60 (on Windows 4K30 · 1440p60 · 1080p120)",
                     hdr: "passes HDR through up to 4K60 · " + nurSDR, mac: true, hinweis: nil),
        KartenModell(hersteller: "AVerMedia", name: "Live Gamer Extreme 3", nummer: "GC551G2", vid: avermedia, pids: [], namensteile: ["Live Gamer Extreme 3"],
                     brauchtGbit: 5, kann: "on Mac per AVerMedia only 1080p60 (on Windows 4K30 · 1440p60)",
                     hdr: "passes HDR through up to 4K60 · " + nurSDR, mac: true, hinweis: nil),
        KartenModell(hersteller: "AVerMedia", name: "Live Gamer Extreme 2", nummer: "GC551", vid: avermedia, pids: [], namensteile: ["Live Gamer Extreme 2"],
                     brauchtGbit: 5, kann: "1080p60", hdr: "has no HDR", mac: true, hinweis: nil),
        KartenModell(hersteller: "AVerMedia", name: "StreamLine Mini+", nummer: "GC311G2", vid: avermedia, pids: [], namensteile: ["StreamLine Mini"],
                     brauchtGbit: 5, kann: "1080p60", hdr: "passes HDR through up to 4K60 · captures SDR only", mac: true, hinweis: nil),
        KartenModell(hersteller: "AVerMedia", name: "Live Gamer Mini", nummer: "GC311", vid: avermedia, pids: [], namensteile: ["Live Gamer Mini"],
                     brauchtGbit: 0.48, kann: "1080p60 (over USB 2, compressed)", hdr: "has no HDR", mac: true, hinweis: nil),
        KartenModell(hersteller: "AVerMedia", name: "Live Gamer Portable 2 Plus", nummer: "GC513", vid: avermedia, pids: [], namensteile: ["Live Gamer Portable 2"],
                     brauchtGbit: 0.48, kann: "1080p60 (over USB 2, compressed)", hdr: "has no HDR", mac: true, hinweis: nil),
        KartenModell(hersteller: "AVerMedia", name: "Live Streamer CAP 4K", nummer: "BU113", vid: avermedia, pids: [0x1113], namensteile: ["Live Streamer CAP 4K"],
                     brauchtGbit: 5, kann: "on Mac per AVerMedia only 1080p60 (on Windows 4K30)", hdr: "accepts HDR signals · " + nurSDR, mac: true, hinweis: nil),
        KartenModell(hersteller: "AVerMedia", name: "CamStream 4K", nummer: "BU113G2", vid: avermedia, pids: [], namensteile: ["CamStream 4K"],
                     brauchtGbit: 5, kann: "4K30 · 1440p60 · 1080p120 uncompressed, 4K60 · 1440p144 as MJPEG", hdr: "accepts HDR signals · " + nurSDR, mac: true, hinweis: nil),
        KartenModell(hersteller: "AVerMedia", name: "Streamer Ultra 2.1", nummer: "GC535", vid: avermedia, pids: [], namensteile: ["Streamer Ultra 2.1"],
                     brauchtGbit: 10, kann: "on Mac per AVerMedia up to 4K30 (on Windows 4K60)",
                     hdr: "passes HDR through (HDMI 2.1 only after switching in Assist Central) · SDR only on Mac (?)", mac: true, hinweis: nil),
        KartenModell(hersteller: "AVerMedia", name: "Streamer Ultra", nummer: "GC531", vid: avermedia, pids: [], namensteile: ["Streamer Ultra"],
                     brauchtGbit: 5, kann: "4K60 · 1440p144 · 1080p240", hdr: "passes HDR through up to 4K60 · 10-bit only on Windows (1080p60)", mac: true, hinweis: nil),
        KartenModell(hersteller: "AVerMedia", name: "X'TRA GO", nummer: "GC515", vid: avermedia, pids: [0x1515], namensteile: ["X'TRA GO", "XTRA GO"],
                     brauchtGbit: 5, kann: "mainly records to microSD – the card test shows what works over USB", hdr: "has no stated HDR support", mac: true, hinweis: nil),
        // Elgato
        KartenModell(hersteller: "Elgato", name: "Game Capture 4K X", nummer: "4K X", vid: elgato, pids: [0x009B], namensteile: ["4K X"],
                     brauchtGbit: 10, kann: "4K60 · 1440p144 · 1080p240 uncompressed, 4K144 as MJPEG – at 5 Gbit/s only 4K30 · 1440p60 · 1080p120",
                     hdr: "passes HDR through up to 4K144 · on Mac the card converts HDR to SDR", mac: true,
                     hinweis: "You need to turn on 10 Gbit/s mode once in Elgato’s software"),
        KartenModell(hersteller: "Elgato", name: "Game Capture 4K S", nummer: "4K S", vid: elgato, pids: [], namensteile: ["4K S"],
                     brauchtGbit: 5, kann: "4K30 · 1440p60 · 1080p120 uncompressed, 4K60 · 1440p144 · 1080p240 as MJPEG",
                     hdr: "passes HDR through up to 4K60 · " + nurSDR, mac: true, hinweis: nil),
        KartenModell(hersteller: "Elgato", name: "Game Capture HD60 X", nummer: "HD60 X", vid: elgato, pids: [0x0082], namensteile: ["HD60 X"],
                     brauchtGbit: 5, kann: "4K30 · 1440p60 · 1080p120", hdr: "passes HDR through up to 4K60 · " + nurSDR, mac: true,
                     hinweis: "Only offers 720p on weak USB ports (not enough power)"),
        KartenModell(hersteller: "Elgato", name: "Game Capture Neo", nummer: "Neo", vid: elgato, pids: [], namensteile: ["Game Capture Neo", "Elgato Neo"],
                     brauchtGbit: 5, kann: "1080p60", hdr: "passes HDR through up to 4K60 · the card converts to SDR for capture", mac: true, hinweis: nil),
        KartenModell(hersteller: "Elgato", name: "Game Capture HD60 S+", nummer: "HD60 S+", vid: elgato, pids: [0x006A], namensteile: ["HD60 S+"],
                     brauchtGbit: 5, kann: "4K30 · 1080p60 (no 1440p, nothing above 60 Hz)", hdr: "passes HDR through up to 4K60 · " + nurSDR, mac: true, hinweis: nil),
        KartenModell(hersteller: "Elgato", name: "Game Capture HD60 S", nummer: "HD60 S", vid: elgato, pids: [0x004F], namensteile: ["HD60 S"],
                     brauchtGbit: 5, kann: "1080p60 – needs Elgato’s old driver", hdr: "has no HDR", mac: false,
                     hinweis: "Doesn’t work on Macs with Apple silicon (no UVC, only the old Elgato driver)"),
        KartenModell(hersteller: "Elgato", name: "Game Capture 4K60 S+", nummer: "4K60 S+", vid: elgato, pids: [0x0068, 0x0075], namensteile: ["4K60 S+"],
                     brauchtGbit: 5, kann: "records to SD card only", hdr: "records 4K60 HDR to SD card", mac: false,
                     hinweis: "Doesn’t work as a capture card on Mac – the Mac can only read its SD card"),
        KartenModell(hersteller: "Elgato", name: "Cam Link 4K", nummer: "Cam Link 4K", vid: elgato, pids: [0x0066], namensteile: ["Cam Link 4K"],
                     brauchtGbit: 5, kann: "4K30 · 1080p60 (latest revision also 4K60)", hdr: "has no HDR", mac: true,
                     hinweis: "Sometimes freezes when the console changes resolution at startup – unplug it and plug it back in"),
        KartenModell(hersteller: "Elgato", name: "Cam Link", nummer: "Cam Link", vid: elgato, pids: [], namensteile: ["Cam Link"],
                     brauchtGbit: 5, kann: "1080p60", hdr: "has no HDR", mac: true, hinweis: nil),
    ]

    static func modell(vid: Int, pid: Int) -> KartenModell? { modelle.first { $0.vid == vid && $0.pids.contains(pid) } }

    // MARK: Anzeigename (2.12., Nutzer: „Capture Card zu lang“) – NUR für die Oberfläche, nie zum Erkennen/Vergleichen/Speichern
    /// Vorsilben, die in der Oberfläche wegfallen: Hersteller und Produktreihe („Live Gamer “, „Game Capture “)
    private static let vorsilben = ["AVerMedia ", "Elgato ", "Live Gamer ", "Game Capture "]
    /// längster Anzeigename für unbekannte Geräte (Zeichen); gekürzt wird an Wortgrenzen, nie mit „…“
    static let anzeigeMax = 10   // 2.12.: Nutzer will nur ein paar Buchstaben
    static func ohneVorsilbe(_ n: String) -> String {
        var s = n.trimmingCharacters(in: .whitespaces)
        var weiter = true
        while weiter {
            weiter = false
            for v in vorsilben where s.count > v.count && s.lowercased().hasPrefix(v.lowercased()) {
                s = String(s.dropFirst(v.count)).trimmingCharacters(in: .whitespaces); weiter = true
            }
        }
        return s
    }
    /// kurzer Name für jeden Kartennamen (localizedName, USB-Name, gemerkter Name): „Live Gamer Ultra 2.1“ → „Ultra 2.1“,
    /// „Game Capture HD60 X“ → „HD60 X“; Unbekanntes ohne Hersteller, „-Video“ und Klammerzusatz, notfalls an Wortgrenzen gekürzt
    static func anzeigeName(_ roh: String) -> String {
        if let m = modell(name: roh) { return m.kurzname }
        var s = roh.replacingOccurrences(of: "-Video", with: "").replacingOccurrences(of: " Video", with: "")
        if let r = s.range(of: " (") { s = String(s[..<r.lowerBound]) }
        s = kappen(ohneVorsilbe(s))
        return s.isEmpty ? "Card" : s
    }
    /// auf höchstens anzeigeMax Zeichen: ganze Wörter, sonst hart abschneiden (ohne „…“)
    static func kappen(_ e: String) -> String {
        var s = e
        if s.count > anzeigeMax {
            var teile = s.split(separator: " ").map(String.init)
            while teile.count > 1 && teile.joined(separator: " ").count > anzeigeMax { teile.removeLast() }
            s = teile.joined(separator: " ")
            if s.count > anzeigeMax { s = String(s.prefix(anzeigeMax)).trimmingCharacters(in: .whitespaces) }
        }
        return s
    }
    /// über den Namen (bei bekanntem Hersteller nur unter dessen Karten)
    static func modell(name: String, vid: Int? = nil) -> KartenModell? {
        for m in modelle where vid == nil || m.vid == vid {
            for t in m.namensteile where name.localizedCaseInsensitiveContains(t) { return m }
        }
        return nil
    }
    static func modell(_ g: AVCaptureDevice) -> KartenModell? {
        let k = usbKennung(g)
        if let k, let m = modell(vid: k.vid, pid: k.pid) { return m }
        return modell(name: g.localizedName, vid: k.map(\.vid))
    }
    /// ist das eine Capture Card (und keine Webcam/iPhone-Kamera)?
    static func istKarte(_ g: AVCaptureDevice) -> Bool {
        if modell(g) != nil { return true }
        if let k = usbKennung(g), [avermedia, elgato].contains(k.vid) { return true }
        let n = g.localizedName.lowercased()
        return ["live gamer", "elgato", "game capture", "cam link", "capture", "hdmi"].contains { n.contains($0) }
    }
    /// steckt eine Karte am USB, die am Mac nicht als Kamera erscheint (z. B. HD60 S)?
    static func nichtMacKarte() -> KartenModell? {
        for u in USBMerker.aktuell() where [avermedia, elgato].contains(u.vid) {
            if let m = modell(vid: u.vid, pid: u.pid) ?? modell(name: u.name, vid: u.vid), !m.mac { return m }
        }
        return nil
    }
}

// MARK: - Befund (gespeichertes Testergebnis je Karte und Weg)

struct ModusErgebnis: Codable {
    /// gemessene Bilder/s, Karte→Bildschirm in ms (0 = unbekannt), größte Lücke in ms
    var fps: Double, ms: Double, luecke: Double
    /// "ok", "wenig" (kommen weniger Bilder als eingestellt), "aus" (kein Bild), "usb" (Anschluss zu langsam, nicht getestet)
    var status: String
}

struct Kartenbefund: Codable {
    var datum: Date
    var weg: String
    var gbit: Double
    var eingang: String?
    var modi: [String: ModusErgebnis]
    var vollstaendig: Bool
}

enum Kartenbefunde {
    private static func schluessel(_ karte: String, _ weg: String) -> String { "kartentest:\(karte):\(weg)" }
    /// im Speicher gemerkt (die Einstellungen fragen es im 0,5-s-Takt ab – nicht jedes Mal JSON aus UserDefaults)
    private static let sperre = NSLock()
    private static var gemerkt: [String: Kartenbefund?] = [:]
    static func lade(karte: String, weg: String) -> Kartenbefund? {
        let k = schluessel(karte, weg)
        sperre.lock(); if let b = gemerkt[k] { sperre.unlock(); return b }; sperre.unlock()
        let b = ud.data(forKey: k).flatMap { try? JSONDecoder().decode(Kartenbefund.self, from: $0) }
        sperre.lock(); gemerkt[k] = .some(b); sperre.unlock()
        return b
    }
    static func sichere(_ b: Kartenbefund, karte: String) {
        let k = schluessel(karte, b.weg)
        if let d = try? JSONEncoder().encode(b) { ud.set(d, forKey: k) }
        sperre.lock(); gemerkt[k] = nil; sperre.unlock()
    }
}

/// Testschlüssel unabhängig vom Weg: „1920×1080@120/NV12“
func testSchluessel(_ m: OverlayModus) -> String { "\(m.aufloesung)@\(m.fps)/\(m.format.split(separator: " ").first ?? "")" }

private func masse(_ a: String) -> (w: Int, h: Int) {
    let t = a.split(separator: "×")
    return (Int(t.first ?? "") ?? 0, t.count > 1 ? Int(t[1]) ?? 0 : 0)
}

/// Datenrate eines unkomprimierten Modus in Gbit/s (MJPEG = komprimiert → 0)
func datenrateGbit(_ m: OverlayModus) -> Double {
    let (w, h) = masse(m.aufloesung)
    let bpp: Double = m.format.hasPrefix("NV12") ? 1.5 : m.format.hasPrefix("YUY2") ? 2 : m.format.hasPrefix("P010") ? 3 : 0
    return Double(w * h * m.fps) * bpp * 8 / 1e9
}

// MARK: - Testlauf

final class Kartentester {
    /// Welche Modi getestet werden: je Auflösung ab 720p alle Bildraten ab 60 Hz (sonst die höchste),
    /// jeweils im besten 8-Bit-Format (NV12 vor YUY2 vor MJPEG), dazu 10 Bit (P010) für 1080p, 1440p und 4K.
    static func kandidaten(_ liste: [OverlayModus]) -> [OverlayModus] {
        func rang(_ f: String) -> Int { f.hasPrefix("NV12") ? 0 : f.hasPrefix("YUY2") ? 1 : f.hasPrefix("MJPEG") ? 2 : 9 }
        var acht: [String: OverlayModus] = [:], zehn: [String: OverlayModus] = [:], hoechste: [String: Int] = [:]
        for m in liste where masse(m.aufloesung).h >= 720 {
            if m.format.hasPrefix("P010") {
                if ["1920×1080", "2560×1440", "3840×2160"].contains(m.aufloesung), (zehn[m.aufloesung]?.fps ?? 0) < m.fps { zehn[m.aufloesung] = m }
                continue
            }
            hoechste[m.aufloesung] = max(hoechste[m.aufloesung] ?? 0, m.fps)
            let k = "\(m.aufloesung)@\(m.fps)"
            if let alt = acht[k], rang(alt.format) <= rang(m.format) { continue }
            acht[k] = m
        }
        func ordnung(_ a: OverlayModus, _ b: OverlayModus) -> Bool {
            let x = masse(a.aufloesung), y = masse(b.aufloesung)
            return (x.h, x.w, -a.fps) < (y.h, y.w, -b.fps)
        }
        let a = acht.values.filter { $0.fps >= 60 || $0.fps == hoechste[$0.aufloesung] }.sorted(by: ordnung)
        return a + zehn.values.sorted(by: ordnung)
    }

    let kandidaten: [OverlayModus]
    private let gbit: Double
    private let setze: (String) -> Void
    private let aufnahme: Aufnahme
    private let zurueck: String?
    /// Fortschritt: (Nummer ab 1, Anzahl, Modus)
    var schritt: ((Int, Int, OverlayModus) -> Void)?
    /// fertig: Ergebnisse, vollständig
    var fertig: (([String: ModusErgebnis], Bool) -> Void)?
    /// läuft noch dieselbe Karte im selben Weg? Sonst abbrechen, ohne etwas zu speichern
    var gueltig: (() -> Bool)?
    /// so lange wird höchstens auf die ersten Bilder eines Modus gewartet (Direktweg: länger, siehe kartentestStarten)
    var maxWarten = 3.5
    /// Direktweg: der neue Modus ist noch nicht ausgehandelt bzw. sein erstes Bild fehlt noch (die Karte setzt dann
    /// ggf. den Endpunkt zurück und handelt neu aus) – so lange zählt die Wartezeit nicht als „kein Bild“
    var umstellungOffen: (() -> Bool)?
    private var abbruch = false
    private var ergebnisse: [String: ModusErgebnis] = [:]
    private var index = 0

    init(liste: [OverlayModus], aktuell: String?, gbit: Double, aufnahme: Aufnahme, setze: @escaping (String) -> Void) {
        kandidaten = Kartentester.kandidaten(liste)
        self.gbit = gbit; self.aufnahme = aufnahme; self.setze = setze; zurueck = aktuell
    }

    func starte() { naechster() }
    func abbrechen() { abbruch = true }

    private func ende(_ vollstaendig: Bool) {
        if let z = zurueck, gueltig?() ?? true { setze(z) }
        fertig?(ergebnisse, vollstaendig)
        fertig = nil
    }

    private func naechster() {
        if !(gueltig?() ?? true) { abbruch = true }
        if abbruch { ende(false); return }
        guard index < kandidaten.count else { ende(true); return }
        let m = kandidaten[index]
        schritt?(index + 1, kandidaten.count, m)
        // reicht der USB-Anschluss nicht (≈ 70 % der Link-Geschwindigkeit nutzbar), gar nicht erst probieren
        let rate = datenrateGbit(m)
        if gbit >= 1 && rate > gbit * 0.7 {
            ergebnisse[testSchluessel(m)] = ModusErgebnis(fps: 0, ms: 0, luecke: 0, status: "usb")
            protokoll("Kartentest: \(testSchluessel(m)) braucht \(String(format: "%.1f", rate)) Gbit/s – Anschluss \(gbitText(gbit)) reicht nicht")
            index += 1
            DispatchQueue.main.async { self.naechster() }
            return
        }
        var vorher = aufnahme.testBilder
        setze(m.schluessel)
        let gesetztUm = CACurrentMediaTime()
        var start = gesetztUm
        // Modus wird auf der Sitzungs-Warteschlange umgestellt (nicht mehr auf dem Hauptfaden): erst zählen, wenn die
        // Umstellung durch ist – sonst zählten noch Bilder des alten Modus (höchstens 6 s, dann wie bisher weiter)
        var umgestellt = aufnahme.umstellungSeit == 0
        // warten, bis Bilder des neuen Modus kommen (höchstens 3,5 s), dann kurz einschwingen und 1 s messen
        func warte() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
                if abbruch { ende(false); return }
                if !umgestellt {
                    if aufnahme.umstellungSeit != 0 && CACurrentMediaTime() - start < 6 { warte(); return }
                    umgestellt = true; vorher = aufnahme.testBilder; start = CACurrentMediaTime()
                }
                let t = CACurrentMediaTime() - start
                // Direktweg: erst messen, wenn der neue Modus sein erstes Bild geliefert hat (höchstens maxWarten), dann
                // die Bilder ab da zählen – sonst zählten Bilder des alten Stroms oder die Neuverhandlung fiel in die Frist
                if let offen = umstellungOffen, offen(), CACurrentMediaTime() - gesetztUm < maxWarten {
                    vorher = aufnahme.testBilder; start = CACurrentMediaTime(); warte(); return
                }
                if t < 0.6 || (aufnahme.testBilder - vorher < 3 && t < 3.5 && (umstellungOffen == nil || CACurrentMediaTime() - gesetztUm < maxWarten + 3.5)) { warte(); return }
                if aufnahme.testBilder - vorher < 3 {
                    ergebnisse[testSchluessel(m)] = ModusErgebnis(fps: 0, ms: 0, luecke: 0, status: "aus")
                    protokoll("Kartentest: \(testSchluessel(m)) – kein Bild")
                    index += 1; naechster(); return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [self] in messe(m) }
            }
        }
        warte()
    }

    private func messe(_ m: OverlayModus) {
        if abbruch { ende(false); return }
        aufnahme.testLueckeZuruecksetzen()
        let a = aufnahme.testBilder, t0 = CACurrentMediaTime()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [self] in
            if abbruch { ende(false); return }
            let dt = CACurrentMediaTime() - t0
            let fps = Double(aufnahme.testBilder - a) / dt
            let soll = Double(m.fps)
            let status = fps >= soll * 0.9 ? "ok" : (fps >= 5 ? "wenig" : "aus")
            let e = ModusErgebnis(fps: fps, ms: aufnahme.bildschirmMs, luecke: aufnahme.testLuecke * 1000, status: status)
            ergebnisse[testSchluessel(m)] = e
            protokoll(String(format: "Kartentest: %@ → %.1f Bilder/s, Karte→Bildschirm %.1f ms, größte Lücke %.1f ms – %@", testSchluessel(m), fps, e.ms, e.luecke, status))
            index += 1
            naechster()
        }
    }
}

// MARK: - Auswahl der Karte

/// Welche Karte Bypass von selbst nimmt: die gemerkte, sonst eine Karte der Fähigkeiten-Tabelle (bzw. „Live Gamer“), sonst –
/// nur wenn die gemerkte gar nicht am USB hängt – eine andere erkannte Capture Card (z. B. Elgato). Nie still auf eine Webcam ausweichen.
func waehleKarte(_ alle: [AVCaptureDevice], gemerkt: String?) -> AVCaptureDevice? {
    if let g = alle.first(where: { $0.localizedName == gemerkt }) { return g }
    if let g = alle.first(where: { g in usbKennung(g).map { k in DirektZiel.bekannte.contains { $0.vid == k.vid && $0.pid == k.pid } } ?? false })
        ?? alle.first(where: { $0.localizedName.contains("Live Gamer") }) { return g }
    // eine erprobte (oder gerade von Bypass gehaltene) Karte hängt am USB, meldet sich nur gerade neu → warten
    if Thread.isMainThread ? USBMerker.direktKarteDa() : direktKarteDa() { return nil }
    if let gemerkt, USBMerker.aktuell().contains(where: { !$0.name.isEmpty && (gemerkt.hasPrefix($0.name) || $0.name.hasPrefix(gemerkt)) }) { return nil }
    return alle.first { Kartenwissen.modell($0) != nil } ?? alle.first { Kartenwissen.istKarte($0) }
}

// MARK: - Anzeige in den Einstellungen

struct KartentestAnzeige {
    /// „AVerMedia GC553G2 · USB 10 Gbit/s · laut Hersteller …“
    var info: String?
    var warnung: String?
    /// HDR laut Hersteller (für Karten ohne Direktweg)
    var hdr: String?
    /// Fortschritt, solange der Test läuft
    var laeuft: String?
    var befund: Kartenbefund?
    var anzahl = 0

    /// Ergebnis für einen Modus der Liste
    func ergebnis(_ m: OverlayModus) -> ModusErgebnis? { befund?.modi[testSchluessel(m)] }
    /// darf der Befund Modi ausblenden? Nur wenn überhaupt ein Modus lief – ein Test mit „0 von N“ war kaputt
    /// (29.11.: Direktweg maß zu früh), nicht die Karte
    var blendetAus: Bool { befund?.modi.values.contains { $0.status == "ok" || $0.status == "wenig" } ?? false }

    var kurz: String? {
        guard let b = befund else { return nil }
        let f = DateFormatter(); f.dateFormat = "MMM d"; f.locale = Locale(identifier: "en_US")
        let ok = b.modi.values.filter { $0.status == "ok" }.count
        var t = "\(ok)/\(b.modi.count) modes OK · \(f.string(from: b.datum))"
        if !b.vollstaendig { t += " · canceled" }
        return t
    }

    /// je Auflösung eine Zeile: „2560×1440 · 144 ✓ · 120 ✓ · 60 ✓“, 10 Bit extra
    var details: String? {
        guard let b = befund, !b.modi.isEmpty else { return nil }
        struct E { let a: String; let w: Int; let h: Int; let fps: Int; let zehn: Bool; let e: ModusErgebnis }
        let liste: [E] = b.modi.compactMap { k, e in
            let t = k.split(separator: "@"); guard t.count == 2 else { return nil }
            let r = t[1].split(separator: "/"); guard let fps = Int(r.first ?? "") else { return nil }
            let wh = t[0].split(separator: "×")
            return E(a: String(t[0]), w: Int(wh.first ?? "") ?? 0, h: wh.count > 1 ? Int(wh[1]) ?? 0 : 0, fps: fps, zehn: r.count > 1 && r[1] == "P010", e: e)
        }
        func zeichen(_ x: E) -> String {
            switch x.e.status {
            case "ok": return "\(x.fps) ✓"
            case "wenig": return "\(x.fps) → \(Int(x.e.fps.rounded()))"
            case "usb": return "\(x.fps) ✗ USB too slow"
            default: return "\(x.fps) ✗"
            }
        }
        var zeilen: [String] = []
        for zehn in [false, true] {
            let teil = liste.filter { $0.zehn == zehn }
            var reihen: [String] = []
            for x in teil.sorted(by: { ($0.h, $0.w) < ($1.h, $1.w) }) where !reihen.contains(x.a) { reihen.append(x.a) }
            if zehn && !reihen.isEmpty { zeilen.append("10-bit (HDR):") }
            for a in reihen {
                let r = teil.filter { $0.a == a }.sorted { $0.fps > $1.fps }
                zeilen.append("\(a)   " + r.map(zeichen).joined(separator: " · "))
            }
        }
        return zeilen.joined(separator: "\n")
    }
}

// MARK: - Ablauf in der App

extension App {
    /// Für welche Karte der Direktweg gilt: die gewählte Karte, wenn sie am USB hängt und ihr Bild per Bulk schickt.
    /// Live Gamer Ultra 2.1 ist erprobt, andere UVC-Karten (z. B. Elgato) laufen als Versuch. nil = kein Direktweg möglich.
    func direktZiel() -> DirektZiel? {
        if let k = karte10 { return k.ziel }
        // Einstellungen fragen es beim Aufbau oft ab (direktweg, hdrAn, direktWartet …) – jedes Mal USB + AVFoundation lesen
        // kostete den Hauptfaden spürbar. 1 s merken; An-/Abstecken und Start/Ende des Direktwegs leeren den Speicher.
        if let c = direktZielCache, CACurrentMediaTime() - c.um < 1 { return c.wert }
        let w = direktZielLesen()
        direktZielCache = (w, CACurrentMediaTime())
        return w
    }
    private func direktZielLesen() -> DirektZiel? {
        let gemerkt = ud.string(forKey: "geraet")
        let alle = videoGeraeteRuhig()
        // gemerkte USB-Liste (wird im Hintergrund nachgelesen) statt die IORegistry auf dem Hauptfaden zu durchsuchen
        let usb = USBMerker.aktuell()
        var kandidat: USBKarte?
        if let g = waehleKarte(alle, gemerkt: gemerkt), let k = usbKennung(g) { kandidat = usb.first { $0.vid == k.vid && $0.pid == k.pid } }
        // Karte, die Bypass gerade hält (Neustart mit „behalten“): ist bei AVFoundation nicht angemeldet, gilt aber weiter –
        // vorher scheiterte der Neustart für jede Karte außer der Live Gamer Ultra 2.1
        if kandidat == nil, let h = Karte10.gehalten, let u = usb.first(where: { $0.vid == h.vid && $0.pid == h.pid }) {
            return DirektZiel(vid: u.vid, pid: u.pid, name: h.name)
        }
        // eine Karte der Fähigkeiten-Tabelle hängt am USB, ist aber gerade nicht bei macOS (meldet sich neu): sie gilt, wenn
        // keine andere Karte gewählt ist, die gerade da ist
        if kandidat == nil {
            for z in DirektZiel.bekannte {
                if let u = usb.first(where: { $0.vid == z.vid && $0.pid == z.pid }),
                   gemerkt == nil || gemerkt!.contains(z.name) || !alle.contains(where: { $0.localizedName == gemerkt }) { kandidat = u; break }
            }
        }
        // gemerkte Versuchskarte hängt am USB, ist aber nicht bei AVFoundation (z. B. gerade neu angemeldet): über den Namen
        if kandidat == nil, let gemerkt, !alle.contains(where: { $0.localizedName == gemerkt }),
           let u = usb.first(where: { !$0.name.isEmpty && (gemerkt.hasPrefix($0.name) || $0.name.hasPrefix(gemerkt)) }) { kandidat = u }
        guard let c = kandidat else { return nil }
        if let f = KartenFaehigkeiten.fuer(vid: c.vid, pid: c.pid), f.erprobt { return DirektZiel(vid: f.vid, pid: f.pid, name: f.name) }
        let z = DirektZiel(vid: c.vid, pid: c.pid, name: c.name.isEmpty ? "Capture Card" : c.name)
        return DirektPruefung.kannDirekt(z, gbit: c.gbit) ? z : nil
    }

    /// die laufende Karte: Kennung zum Speichern („07ca:2553“), Weg, Modell, USB-Geschwindigkeit, Name
    func aktiveKarte(usb gelesen: [USBKarte]? = nil) -> (id: String, weg: String, modell: KartenModell?, gbit: Double, name: String)? {
        if fern != nil || xbox != nil || testbild != nil { return nil }
        let usb = gelesen ?? usbGeraete()
        if let z = karte10?.ziel {
            let u = usb.first { $0.vid == z.vid && $0.pid == z.pid }
            return (z.kennung, "direkt", Kartenwissen.modell(vid: z.vid, pid: z.pid) ?? Kartenwissen.modell(name: z.name, vid: z.vid), u?.gbit ?? 0, z.name)
        }
        guard let g = aufnahme.geraet else { return nil }
        let k = usbKennung(g)
        let u = k.flatMap { k in usb.first { $0.vid == k.vid && $0.pid == k.pid } }
        let id = k.map { String(format: "%04x:%04x", $0.vid, $0.pid) } ?? g.localizedName
        return (id, "macos", Kartenwissen.modell(g), u?.gbit ?? 0, g.localizedName)
    }

    /// Kartentest starten. Das Eingangssignal (AT-Befehl, bis ~1,5 s USB) wird NICHT auf dem Hauptfaden gelesen: erst im
    /// Hintergrund (bzw. der Wert, den der Lesefaden schon kennt), dann geht es auf dem Hauptfaden weiter.
    func kartentestStarten(automatisch: Bool = false) {
        guard kartentester == nil, let k = aktiveKarte(usb: USBMerker.jetzt()) else { return }
        guard let k10 = karte10, k.weg == "direkt", k10.hatAT else { kartentestWirklichStarten(eingang: nil, automatisch: automatisch, karte: k.id); return }
        k10.eingangAbfragen { [weak self] e in
            self?.kartentestWirklichStarten(eingang: e.masse.map { "\($0.0)×\($0.1)" }, automatisch: automatisch, karte: k.id)
        }
    }
    private func kartentestWirklichStarten(eingang: String?, automatisch: Bool, karte: String) {
        // inzwischen könnte sich etwas geändert haben: Test läuft schon, andere Karte, beim automatischen Start kein Bild mehr
        guard kartentester == nil, let k = aktiveKarte(usb: USBMerker.jetzt()), k.id == karte else { return }
        if automatisch && aufnahme.sekundenOhneBild >= 0.5 { return }
        let d = overlay.daten
        let liste = d.modusListe
        let t = Kartentester(liste: liste, aktuell: d.modusSchluessel, gbit: k.gbit, aufnahme: aufnahme) { [weak self] s in self?.overlay.daten.setzeModus(s) }
        guard !t.kandidaten.isEmpty else { return }
        if k.weg == "direkt", let k10 = karte10 {
            // 29.11.: im Direktweg dauert ein Wechsel bis zu ~5 s (stummer Strom → Endpunkt zurücksetzen → neu aushandeln);
            // mit 3,5 s Frist maß der Test „0 von 16 Modi“, obwohl die Modi danach liefen
            t.maxWarten = 9
            t.umstellungOffen = { [weak k10] in (k10?.wechselSeit ?? 0) > 0 }
        }
        t.gueltig = { [weak self] in
            guard let self, let j = self.aktiveKarte(usb: USBMerker.jetzt()) else { return false }
            return j.id == k.id && j.weg == k.weg
        }
        kartentester = t
        aufnahme.testLaeuft = true
        // gemerkte Modi sichern: bricht der Test ab (Quelle gewechselt), soll beim nächsten Start nicht der letzte Testmodus kommen
        // Direktweg: je Karte eigener Schlüssel (Live Gamer Ultra 2.1 behält den alten „direktModus“)
        let direktSchluessel = karte10.map { direktModusSchluessel($0.ziel) } ?? "direktModus"
        let gemerktDirekt = ud.string(forKey: direktSchluessel), gemerktMac = ud.string(forKey: "modus:" + k.name)
        protokoll("Kartentest: \(k.name) (\(k.id), \(k.weg), \(gbitText(k.gbit))) – \(t.kandidaten.count) Modi" + (eingang.map { ", Eingang \($0)" } ?? ""))
        if automatisch { hinweis("Testing new card … (\(t.kandidaten.count * 2) s)", sekunden: 5) }
        t.schritt = { [weak self] n, von, m in
            guard let self else { return }
            self.kartentestText = "\(n)/\(von) · \(EinstellungsFenster.kurzeQuelle(m.aufloesung)) · \(m.fps) Hz"
            if n > 1 || !automatisch { self.hinweis("Card test \(n)/\(von) · \(m.aufloesung) @ \(m.fps) Hz", sekunden: 3) }
            if self.overlay.istOffen { self.overlay.aktualisiere() }
        }
        t.fertig = { [weak self] erg, voll in
            guard let self else { return }
            let gilt = t.gueltig?() ?? false
            if !gilt {
                if k.weg == "direkt" { ud.set(gemerktDirekt, forKey: direktSchluessel) } else { ud.set(gemerktMac, forKey: "modus:" + k.name) }
            }
            self.kartentester = nil; self.kartentestText = nil
            self.aufnahme.testLaeuft = false
            let ok = erg.values.filter { $0.status == "ok" }.count
            if ok == 0 && !erg.isEmpty { protokoll("Kartentest: kein einziger Modus lief – Ergebnis gilt als unzuverlässig, es wird nichts ausgeblendet") }
            // auch Teilergebnisse merken: bricht z. B. der Direktweg bei einem Modus weg, nicht bei jedem Start von vorn testen
            Kartenbefunde.sichere(Kartenbefund(datum: Date(), weg: k.weg, gbit: k.gbit, eingang: eingang, modi: erg, vollstaendig: voll && gilt), karte: k.id)
            // erfolgreicher Test (Direktweg oder vom Nutzer gestartet): gemerkten Direktweg-Fehler vergessen
            if gilt && ok > 0 && (k.weg == "direkt" || !automatisch), let z = self.direktZiel() { self.direktFehlVergessen(z) }
            if gilt {
                self.hinweis(voll ? "Card test: \(ok)/\(erg.count) modes OK" : "Card test canceled", sekunden: 5)
            }
            protokoll("Kartentest \(voll ? "fertig" : (gilt ? "abgebrochen" : "abgebrochen (Quelle gewechselt)")): \(ok) von \(erg.count) Modi laufen")
            if self.overlay.istOffen { self.overlay.aktualisiere() }
        }
        t.starte()
    }
    func kartentestAbbrechen() { kartentester?.abbrechen() }

    /// nach dem Verbinden: neue Karte (oder anderer USB-Anschluss) → einmal von selbst testen
    func kartentestAutomatisch() {
        // nie von selbst ohne Signal: ohne Bild misst der Test nur „aus“ und schaltet die Karte sinnlos durch alle Modi
        guard kartentester == nil, startwahl == nil, aufnahme.sekundenOhneBild < 0.5, let k = aktiveKarte(usb: USBMerker.jetzt()) else { return }
        if let b = Kartenbefunde.lade(karte: k.id, weg: k.weg) {
            // anderer Anschluss (z. B. jetzt 5 statt 10 Gbit/s) → neu testen, sonst nichts zu tun
            guard k.gbit >= 1, b.gbit >= 1, abs(b.gbit - k.gbit) > 0.5 else { return }
            protokoll("Kartentest: Anschluss jetzt \(gbitText(k.gbit)) statt \(gbitText(b.gbit)) – teste neu")
        }
        // nur, wenn wirklich laufend Bilder kommen (mindestens ~10 Bilder/s)
        let n = aufnahme.testBilder
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.kartentester == nil, self.aufnahme.testBilder >= n + 5, self.aufnahme.sekundenOhneBild < 0.5 else { return }
            self.kartentestStarten(automatisch: true)
        }
    }

    func kartentestAnzeige() -> KartentestAnzeige {
        var a = KartentestAnzeige()
        guard let k = aktiveKarte(usb: fern == nil && xbox == nil && testbild == nil ? USBMerker.jetzt() : []) else { return a }
        var teile: [String] = []
        if let m = k.modell { teile.append("\(m.hersteller) \(m.nummer)") }
        if k.gbit > 0 { teile.append(gbitText(k.gbit)) }
        if let m = k.modell { teile.append("manufacturer: " + m.kann) }
        a.info = teile.isEmpty ? nil : teile.joined(separator: " · ")
        if let m = k.modell, k.gbit > 0, k.gbit + 0.4 < m.brauchtGbit {
            a.warnung = "Only \(gbitText(k.gbit)) – needs \(m.brauchtGbit >= 1 ? "\(Int(m.brauchtGbit)) Gbit/s" : "USB 2"), no hub"
        } else if k.modell == nil && k.gbit > 0 && k.gbit < 1 {
            a.warnung = "Only USB 2 – check cable, no hub"
        }
        a.hdr = k.modell?.hdr
        a.laeuft = kartentestText
        a.befund = Kartenbefunde.lade(karte: k.id, weg: k.weg)
        a.anzahl = kartentester?.kandidaten.count ?? Kartentester.kandidaten(overlay.daten.modusListe).count
        return a
    }
}
