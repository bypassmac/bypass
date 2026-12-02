// SPDX-License-Identifier: AGPL-3.0-only
// PlayStation Remote Play in Bypass (über libchiaki aus chiaki-ng, AGPL-3.0).
// Bild: HEVC/H.264 vom Netz → VideoToolbox → CVPixelBuffer → derselbe Weg wie die Capture Card
// (Zwischenbilder, HDR, Overlay). Ton: Opus → PCM → Tonweg. Controller: GameController → Konsole.
import AppKit
import AVFoundation
import VideoToolbox
import CoreMedia
import GameController
import CoreHaptics
import WebKit
import Security
import Synchronization

// MARK: - Schlüsselbund (Kopplungsschlüssel und PSN-Anmeldung, nie in den Einstellungen)

enum Schluesselbund {
    // Früher im macOS-Schlüsselbund. Weil Bypass nur ad hoc signiert ist, fragte macOS nach jedem Neubau
    // nach dem Passwort. Jetzt: private Dateien (nur für dich lesbar) in ~/Library/Application Support/Bypass/tresor.
    // Alte Einträge werden beim ersten Lesen einmal übernommen und dann aus dem Schlüsselbund gelöscht.
    private static let dienst = "local.zockfenster.fernspiel"
    private static let ordner: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bypass/tresor", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return u
    }()
    private static var zwischen: [String: Data?] = [:]
    private static let sperre = NSLock()
    private static func datei(_ konto: String) -> URL { ordner.appendingPathComponent(konto + ".dat") }
    static func lies(_ konto: String) -> Data? {
        sperre.lock(); defer { sperre.unlock() }
        if let z = zwischen[konto] { return z }
        if let d = try? Data(contentsOf: datei(konto)) { zwischen[konto] = d; return d }
        // einmalige Übernahme aus dem alten Schlüsselbund (nur wenn die Datei noch nie geschrieben wurde)
        let merker = "tresorUebernommen:" + konto
        var gefunden: Data? = nil
        if !UserDefaults.standard.bool(forKey: merker) {
            UserDefaults.standard.set(true, forKey: merker)
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: dienst,
                                    kSecAttrAccount as String: konto, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
            var r: CFTypeRef?
            if SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data {
                gefunden = d
                schreibeDatei(konto, d)
                let del: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: dienst, kSecAttrAccount as String: konto]
                SecItemDelete(del as CFDictionary)
            }
        }
        zwischen[konto] = .some(gefunden)
        return gefunden
    }
    private static func schreibeDatei(_ konto: String, _ d: Data?) {
        let u = datei(konto)
        guard let d else { try? FileManager.default.removeItem(at: u); return }
        try? d.write(to: u, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
    }
    @discardableResult
    static func schreibe(_ konto: String, _ d: Data?) -> Bool {
        sperre.lock(); defer { sperre.unlock() }
        UserDefaults.standard.set(true, forKey: "tresorUebernommen:" + konto)
        schreibeDatei(konto, d)
        zwischen[konto] = .some(d)
        return true
    }
}

/// gekoppelte Konsole (Schlüssel aus der Kopplung; psnDuid für unterwegs)
struct PSKonsole: Codable, Equatable {
    var name: String
    var adresse: String
    var hostID: String
    var ps5: Bool
    var registKey: Data      // 16 Bytes
    var rpKey: Data          // 16 Bytes („morning“)
    var psnDuid: String?
}

struct PSNKonto: Codable {
    var kontoID: Data        // 8 Bytes, little endian
    var refresh: String
    var zugang: String
    var ablauf: Date
    var duid: String         // Kennung dieses Macs (beim Login mitgegeben, nötig für unterwegs)
}

// MARK: - PSN-Anmeldung (Sonys Anmeldeseite in einem eigenen Fenster – der Nutzer meldet sich selbst an)

final class PSNAnmeldung: NSObject, WKNavigationDelegate, NSWindowDelegate {
    // Öffentliche Kennung der Remote-Play-App (dieselben Werte stehen in chiaki-ng gui/include/psnaccountid.h) –
    // kein Geheimnis eines Nutzers, nur die feste Client-Kennung, mit der Sonys Anmeldeseite Remote Play erkennt.
    static let clientID = "ba495a24-818c-472b-b12d-ff231c1b5745"
    static let geheim = "mvaiZkRsAsI1IBkY"
    static let umleitung = "https://remoteplay.dl.playstation.net/remoteplay/redirect"
    static let bereiche = "psn:clientapp referenceDataService:countryConfig.read pushNotification:webSocket.desktop.connect sessionManager:remotePlaySession.system.update"
    static let tokenURL = "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/token"

    private var fenster: NSWindow?
    private var fertig: ((Result<PSNKonto, Error>) -> Void)?
    private var duid = ""

    /// abgelaufen = PSN lehnt das (Refresh-)Token ab → neu anmelden
    struct Fehler: LocalizedError { let text: String; var abgelaufen = false; var errorDescription: String? { text } }

    func zeige(duid: String, fertig: @escaping (Result<PSNKonto, Error>) -> Void) {
        self.duid = duid; self.fertig = fertig
        var k = URLComponents(string: "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/authorize")!
        k.queryItems = [
            .init(name: "service_entity", value: "urn:service-entity:psn"), .init(name: "response_type", value: "code"),
            .init(name: "client_id", value: Self.clientID), .init(name: "redirect_uri", value: Self.umleitung),
            .init(name: "scope", value: Self.bereiche), .init(name: "request_locale", value: "en_US"),
            .init(name: "ui", value: "pr"), .init(name: "service_logo", value: "ps"), .init(name: "layout_type", value: "popup"),
            .init(name: "smcid", value: "remoteplay"), .init(name: "prompt", value: "always"),
            .init(name: "PlatformPrivacyWs1", value: "minimal"), .init(name: "duid", value: duid),
        ]
        let konf = WKWebViewConfiguration()
        konf.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 500, height: 720), configuration: konf)
        web.navigationDelegate = self
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 720), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Sign in to PlayStation Network"
        w.contentView = web
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.level = .floating
        w.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        fenster = w
        if let u = k.url { web.load(URLRequest(url: u)) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let u = a.request.url, u.absoluteString.hasPrefix(Self.umleitung) else { decisionHandler(.allow); return }
        decisionHandler(.cancel)
        let code = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "code" }?.value
        schliessen()
        guard let code, !code.isEmpty else { melde(.failure(Fehler(text: "Sign-in canceled"))); return }
        let d = duid
        Task {
            do { let k = try await Self.tausche(code: code, duid: d); await MainActor.run { self.melde(.success(k)) } }
            catch { await MainActor.run { self.melde(.failure(error)) } }
        }
    }
    func windowWillClose(_ notification: Notification) {
        if fertig != nil { fenster = nil; melde(.failure(Fehler(text: "Sign-in canceled"))) }
    }
    private func schliessen() { let w = fenster; fenster = nil; w?.delegate = nil; w?.close() }
    private func melde(_ r: Result<PSNKonto, Error>) { let f = fertig; fertig = nil; f?(r) }

    private static var basis: String { "Basic " + Data("\(clientID):\(geheim)".utf8).base64EncodedString() }

    private static func anfrage(_ koerper: String) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: tokenURL)!)
        r.httpMethod = "POST"
        r.setValue(basis, forHTTPHeaderField: "Authorization")
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(koerper.utf8)
        let (d, antwort) = try await URLSession.shared.data(for: r)
        let status = (antwort as? HTTPURLResponse)?.statusCode ?? 0
        let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        guard status == 200, let j else {
            // OAuth-Fehler aus dem Antwortkörper: ungültiges/abgelaufenes Token → verständliche Meldung
            let code = j?["error"] as? String ?? ""
            if (status == 400 || status == 401) && ["invalid_grant", "invalid_token"].contains(code) {
                throw Fehler(text: "PSN sign-in expired – please sign in again", abgelaufen: true)
            }
            let beschreibung = (j?["error_description"] as? String).map { " – " + $0 } ?? ""
            throw Fehler(text: "PSN didn’t respond as expected (\(status)\(code.isEmpty ? "" : ", " + code))" + beschreibung)
        }
        return j
    }
    private static func kodiert(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }

    static func tausche(code: String, duid: String) async throws -> PSNKonto {
        let j = try await anfrage("grant_type=authorization_code&code=\(kodiert(code))&scope=\(kodiert(bereiche))&redirect_uri=\(kodiert(umleitung))&")
        guard let zugang = j["access_token"] as? String, let refresh = j["refresh_token"] as? String else { throw Fehler(text: "PSN didn’t grant access") }
        let dauer = (j["expires_in"] as? Double) ?? Double(j["expires_in"] as? Int ?? 3600)
        // Konto-ID: Benutzernummer des Tokens als 8 Bytes little endian
        var r = URLRequest(url: URL(string: tokenURL + "/" + zugang)!)
        r.setValue(basis, forHTTPHeaderField: "Authorization")
        let (d, _) = try await URLSession.shared.data(for: r)
        guard let info = try JSONSerialization.jsonObject(with: d) as? [String: Any],
              let nutzer = (info["user_id"] as? String).flatMap({ UInt64($0) }) ?? (info["user_id"] as? NSNumber)?.uint64Value else {
            throw Fehler(text: "Didn’t receive the PSN account ID")
        }
        var le = nutzer.littleEndian
        let id = withUnsafeBytes(of: &le) { Data($0) }
        return PSNKonto(kontoID: id, refresh: refresh, zugang: zugang, ablauf: Date().addingTimeInterval(dauer), duid: duid)
    }

    static func erneuere(_ k: PSNKonto) async throws -> PSNKonto {
        let j = try await anfrage("grant_type=refresh_token&refresh_token=\(kodiert(k.refresh))&scope=\(kodiert(bereiche))&redirect_uri=\(kodiert(umleitung))&")
        guard let zugang = j["access_token"] as? String else { throw Fehler(text: "PSN sign-in expired – please sign in again", abgelaufen: true) }
        var n = k
        n.zugang = zugang
        if let r = j["refresh_token"] as? String { n.refresh = r }
        n.ablauf = Date().addingTimeInterval((j["expires_in"] as? Double) ?? Double(j["expires_in"] as? Int ?? 3600))
        return n
    }
}

// MARK: - Bild entschlüsseln (Annex-B → VideoToolbox, hardwarebeschleunigt)

final class FernDekoder {
    /// fertiges Bild (CMSampleBuffer mit Host-Zeit), läuft auf Chiakis Videofaden
    var senke: ((CMSampleBuffer) -> Void)?
    /// erstes Bild bzw. Wechsel: hdr (PQ), zehnBit, Breite, Höhe
    var formatNeu: ((Bool, Bool, Int, Int) -> Void)?
    var hevc = true
    private(set) var bilder = 0
    private(set) var fehler = 0
    /// 2.12.: abgegebene Zugriffseinheiten (für die HEVC-Prüfung) und ob der Callback schon einen Fehler gemeldet hat
    private var eingang = 0, rueckFehlerGemeldet = false
    /// 2.12.: kann dieser Mac HEVC vom PS5-Strom nicht entschlüsseln (kein Bild, aber Ton), merkt sich Bypass das
    /// und fragt ab der nächsten Verbindung H.264 an – das kann jeder Mac
    static var nurH264: Bool { UserDefaults.standard.bool(forKey: "fernNurH264") }
    private func hevcGehtNicht(_ grund: String) {
        guard hevc, !FernDekoder.nurH264 else { return }
        UserDefaults.standard.set(true, forKey: "fernNurH264")
        let modell: String = { var n = 0; sysctlbyname("hw.model", nil, &n, nil, 0); var b = [CChar](repeating: 0, count: max(1, n)); sysctlbyname("hw.model", &b, &n, nil, 0); return String(cString: b) }()
        DispatchQueue.main.async { protokoll("Fernspiel: HEVC geht auf diesem Mac nicht (\(grund), \(modell)) – ab der nächsten Verbindung H.264") }
    }
    private var beschreibung: CMVideoFormatDescription?
    private var sitzung: VTDecompressionSession?
    private var ausgabeFormat: CMVideoFormatDescription?
    private var parameter: [Int: Data] = [:]
    private var gemeldet: (Bool, Bool, Int, Int)?
    private let sperre = NSLock()
    // Messung für die Anzeige bei Remote Play (1.12.): Dekodierzeit (VideoToolbox, Abgabe → fertiges Bild) und
    // Ankunfts-Jitter der Bilder (wie RFC 3550: mittlere Abweichung des Abstands vom gleitenden Mittel), je 1/16 geglättet
    private let messSperre = NSLock()
    private var dekodierMittel = 0.0, abstandMittel = 0.0, jitterMittel = 0.0, letzteAnkunft = 0.0
    private static let takt: Double = { var t = mach_timebase_info_data_t(); mach_timebase_info(&t); return Double(t.numer) / Double(t.denom) / 1_000_000 }()
    /// Dekodierzeit (ms) und Ankunfts-Jitter (ms), nil = noch keine Messung
    var messung: (dekodierMs: Double?, jitterMs: Double?) {
        messSperre.lock(); defer { messSperre.unlock() }
        return (dekodierMittel > 0 ? dekodierMittel : nil, abstandMittel > 0 ? jitterMittel : nil)
    }
    private func ankunft() {
        let t = CACurrentMediaTime()
        messSperre.lock(); defer { messSperre.unlock() }
        if letzteAnkunft > 0, t - letzteAnkunft < 0.5 {
            let d = (t - letzteAnkunft) * 1000
            abstandMittel = abstandMittel == 0 ? d : abstandMittel + (d - abstandMittel) / 16
            jitterMittel += (abs(d - abstandMittel) - jitterMittel) / 16
        }
        letzteAnkunft = t
    }

    deinit { if let s = sitzung { VTDecompressionSessionInvalidate(s) } }

    /// neue Sitzung: Codec setzen, alte Parameter/Entschlüsselung verwerfen (PS4 = H.264, PS5 = HEVC)
    func zuruecksetzen(hevc: Bool) {
        sperre.lock(); defer { sperre.unlock() }
        self.hevc = hevc; eingang = 0; rueckFehlerGemeldet = false
        parameter = [:]; beschreibung = nil; ausgabeFormat = nil; gemeldet = nil
        messSperre.lock(); dekodierMittel = 0; abstandMittel = 0; jitterMittel = 0; letzteAnkunft = 0; messSperre.unlock()
        if let s = sitzung { VTDecompressionSessionInvalidate(s); sitzung = nil }
    }

    /// Zugriffseinheit annehmen; true = Entschlüsseln klappt nicht (IDR anfordern)
    func empfange(_ p: UnsafePointer<UInt8>, _ n: Int) -> Bool {
        sperre.lock(); defer { sperre.unlock() }
        var nals: [(Int, Int)] = []
        var i = 0, start = -1
        while i + 2 < n {
            if p[i] == 0 && p[i + 1] == 0 && (p[i + 2] == 1 || (i + 3 < n && p[i + 2] == 0 && p[i + 3] == 1)) {
                let sc = p[i + 2] == 1 ? 3 : 4
                if start >= 0 { nals.append((start, i - start)) }
                i += sc; start = i
                continue
            }
            i += 1
        }
        if start >= 0 && start < n { nals.append((start, n - start)) }
        if nals.isEmpty { return false }
        var nutz: [(Int, Int)] = []
        var neueParameter = false
        for (s, l) in nals where l > 0 {
            let typ = hevc ? Int((p[s] >> 1) & 0x3f) : Int(p[s] & 0x1f)
            let istParameter = hevc ? (typ == 32 || typ == 33 || typ == 34) : (typ == 7 || typ == 8)
            if istParameter {
                let d = Data(bytes: p + s, count: l)
                if parameter[typ] != d { parameter[typ] = d; neueParameter = true }
            } else { nutz.append((s, l)) }
        }
        if neueParameter || beschreibung == nil { baueBeschreibung() }
        guard let fd = beschreibung, let vt = sitzung, !nutz.isEmpty else { return false }
        // AVCC: je NAL 4 Byte Länge (big endian) + Daten
        let gesamt = nutz.reduce(0) { $0 + 4 + $1.1 }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: gesamt, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: gesamt, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block else { return false }
        var ort = 0
        for (s, l) in nutz {
            var laenge = UInt32(l).bigEndian
            _ = withUnsafeBytes(of: &laenge) { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: ort, dataLength: 4) }
            CMBlockBufferReplaceDataBytes(with: p + s, blockBuffer: block, offsetIntoDestination: ort + 4, dataLength: l)
            ort += 4 + l
        }
        var sb: CMSampleBuffer?
        var groesse = gesamt
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: fd, sampleCount: 1, sampleTimingEntryCount: 0,
                                        sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &groesse, sampleBufferOut: &sb) == noErr,
              let sb else { return false }
        ankunft()
        var info = VTDecodeInfoFlags()
        let st = VTDecompressionSessionDecodeFrame(vt, sampleBuffer: sb, flags: [], frameRefcon: UnsafeMutableRawPointer(bitPattern: UInt(mach_absolute_time())), infoFlagsOut: &info)
        if st != noErr {
            fehler += 1
            if st == kVTInvalidSessionErr { beschreibung = nil }
            if fehler == 1 { DispatchQueue.main.async { protokoll("Fernspiel: Entschlüsseln meldet Fehler \(st)") } }
            if bilder == 0 && fehler >= 30 { hevcGehtNicht("Fehler \(st)") }
            return true
        }
        eingang += 1
        if bilder == 0 && eingang >= 120 { hevcGehtNicht("nach 2 s kein Bild") }
        return false
    }

    private func baueBeschreibung() {
        let noetig = hevc ? [32, 33, 34] : [7, 8]
        guard noetig.allSatisfy({ parameter[$0] != nil }) else { return }
        let liste = noetig.map { parameter[$0]! }
        var fd: CMVideoFormatDescription?
        var st: OSStatus = -1
        // Zeiger in einen gemeinsamen Speicher (die Daten bleiben während des Aufrufs bestehen)
        var alle = Data(); var orte: [Int] = []
        for d in liste { orte.append(alle.count); alle.append(d) }
        alle.withUnsafeBytes { roh in
            let b = roh.bindMemory(to: UInt8.self).baseAddress!
            let zeiger = orte.map { b + $0 }
            let groessen = liste.map { $0.count }
            zeiger.withUnsafeBufferPointer { zp in
                groessen.withUnsafeBufferPointer { gp in
                    if hevc {
                        st = CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: liste.count, parameterSetPointers: zp.baseAddress!,
                                                                                parameterSetSizes: gp.baseAddress!, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &fd)
                    } else {
                        st = CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: liste.count, parameterSetPointers: zp.baseAddress!,
                                                                                parameterSetSizes: gp.baseAddress!, nalUnitHeaderLength: 4, formatDescriptionOut: &fd)
                    }
                }
            }
        }
        guard st == noErr, let fd else { protokoll("Fernspiel: Bildformat nicht lesbar (\(st))"); return }
        if let alt = beschreibung, sitzung != nil, CMFormatDescriptionEqual(alt, otherFormatDescription: fd) { return }
        beschreibung = fd
        if let s = sitzung { VTDecompressionSessionInvalidate(s); sitzung = nil }
        // HDR = PQ-Kurve im Strom → 10 Bit ausgeben; sonst 8 Bit (Bypass deutet jedes 10-Bit-Bild als HDR)
        let kurve = CMFormatDescriptionGetExtension(fd, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        let hdr = kurve == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
        let pixel = hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let attr: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: pixel, kCVPixelBufferMetalCompatibilityKey as String: true,
                                   kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        let spez: [String: Any] = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder as String: true]
        var rueck = VTDecompressionOutputCallbackRecord(decompressionOutputCallback: { ref, quelle, status, _, bild, _, _ in
            guard let ref else { return }
            let d = Unmanaged<FernDekoder>.fromOpaque(ref).takeUnretainedValue()
            guard status == noErr, let bild else {
                if status != noErr, !d.rueckFehlerGemeldet { d.rueckFehlerGemeldet = true; DispatchQueue.main.async { protokoll("Fernspiel: Bild nicht entschlüsselt (\(status))") } }
                return
            }
            if let quelle { d.dekodiert(seit: UInt64(UInt(bitPattern: quelle))) }
            d.ausgabe(bild)
        }, decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque())
        // 2.12.: erst Hardware zwingend; klappt das nicht (ältere/Intel-Macs, HEVC 10 Bit), Hardware bevorzugt bzw. Software
        var s: VTDecompressionSession?
        var e = VTDecompressionSessionCreate(allocator: nil, formatDescription: fd, decoderSpecification: spez as CFDictionary,
                                             imageBufferAttributes: attr as CFDictionary, outputCallback: &rueck, decompressionSessionOut: &s)
        if e != noErr || s == nil {
            protokoll("Fernspiel: Hardware-Entschlüsseln startet nicht (\(e)) – versuche ohne Zwang")
            let weich: [String: Any] = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder as String: true]
            e = VTDecompressionSessionCreate(allocator: nil, formatDescription: fd, decoderSpecification: weich as CFDictionary,
                                             imageBufferAttributes: attr as CFDictionary, outputCallback: &rueck, decompressionSessionOut: &s)
        }
        guard e == noErr, let s else { protokoll("Fernspiel: Entschlüsseln startet nicht (\(e))"); hevcGehtNicht("Start \(e)"); return }
        VTSessionSetProperty(s, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        sitzung = s
        let dim = CMVideoFormatDescriptionGetDimensions(fd)
        protokoll("Fernspiel: \(hevc ? "HEVC" : "H.264") \(dim.width)×\(dim.height)" + (hdr ? " HDR (PQ, 10 Bit)" : " SDR"))
    }

    private func dekodiert(seit start: UInt64) {
        let jetzt = mach_absolute_time()
        guard jetzt > start else { return }
        let ms = Double(jetzt - start) * FernDekoder.takt
        guard ms < 500 else { return }
        messSperre.lock(); dekodierMittel = dekodierMittel == 0 ? ms : dekodierMittel + (ms - dekodierMittel) / 16; messSperre.unlock()
    }

    private func ausgabe(_ bild: CVImageBuffer) {
        bilder += 1
        let w = CVPixelBufferGetWidth(bild), h = CVPixelBufferGetHeight(bild)
        let zehn = CVPixelBufferGetPixelFormatType(bild) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        let kurve = CVBufferCopyAttachment(bild, kCVImageBufferTransferFunctionKey, nil) as? String
        let hdr = zehn && (kurve == nil || kurve == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String))
        if gemeldet == nil || gemeldet! != (hdr, zehn, w, h) { gemeldet = (hdr, zehn, w, h); formatNeu?(hdr, zehn, w, h) }
        if ausgabeFormat == nil || !CMVideoFormatDescriptionMatchesImageBuffer(ausgabeFormat!, imageBuffer: bild) {
            var f: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: bild, formatDescriptionOut: &f)
            ausgabeFormat = f
        }
        guard let fmt = ausgabeFormat else { return }
        var zeit = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60), presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: bild, formatDescription: fmt, sampleTiming: &zeit, sampleBufferOut: &sb) == noErr,
              let sb else { return }
        senke?(sb)
    }
}

// MARK: - Controller am Mac → Konsole (GameController; DualSense mit Touchpad, Bewegung, Licht, Rumble, adaptiven Triggern)

/// Einstellung eines adaptiven DualSense-Triggers (aus den 10 Rohbytes der PS5 übersetzt, nur angenähert)
enum TriggerModus: Equatable {
    case aus
    case feedback(start: Float, staerke: Float)
    case feedbackZonen([Float])
    case waffe(start: Float, ende: Float, staerke: Float)
    case vibration(start: Float, amplitude: Float, frequenz: Float)
    case vibrationZonen([Float], frequenz: Float)

    /// Typ + 10 Bytes wie im DualSense-Ausgabebericht (Formate „Feedback/Weapon/Vibration“ und die alten „Simple/Limited“)
    static func aus(typ: UInt8, daten d: [UInt8]) -> TriggerModus {
        guard d.count >= 10 else { return .aus }
        func u16(_ i: Int) -> Int { Int(d[i]) | Int(d[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        // je Zone (0…9) ein Bit „aktiv“ und 3 Bit Stärke−1
        func zonen(_ aktiv: Int, _ werte: Int) -> [Float] {
            (0..<10).map { z in aktiv & (1 << z) != 0 ? Float(((werte >> (3 * z)) & 7) + 1) / 8 : 0 }
        }
        func spanne(_ m: Int) -> (Float, Float) {
            let a = m.trailingZeroBitCount, e = Int.bitWidth - 1 - m.leadingZeroBitCount
            return (Float(min(a, 9)) / 9, Float(min(max(a, e), 9)) / 9)
        }
        func teil(_ b: UInt8, _ max: Float = 255) -> Float { min(1, Float(b) / max) }
        switch typ {
        case 0x01: return d[1] == 0 ? .aus : .feedback(start: teil(d[0]), staerke: teil(d[1]))                      // Simple_Feedback
        case 0x02: return d[2] == 0 ? .aus : .waffe(start: teil(d[0]), ende: teil(max(d[0], d[1])), staerke: teil(d[2]))  // Simple_Weapon
        case 0x06: return d[0] == 0 || d[1] == 0 ? .aus : .vibration(start: teil(d[2]), amplitude: teil(d[1]), frequenz: teil(d[0]))  // Simple_Vibration
        case 0x11: return d[1] == 0 ? .aus : .feedback(start: teil(d[0]), staerke: teil(d[1], 10))                  // Limited_Feedback
        case 0x12: return d[2] == 0 ? .aus : .waffe(start: teil(d[0]), ende: teil(max(d[0], d[1])), staerke: teil(d[2], 10))  // Limited_Weapon
        case 0x21:                                                                                                  // Feedback (Zonen)
            let z = zonen(u16(0), u32(2))
            return z.allSatisfy { $0 == 0 } ? .aus : .feedbackZonen(z)
        case 0x22, 0x25:                                                                                            // Bow / Weapon
            let m = u16(0)
            guard m != 0 else { return .aus }
            let (a, e) = spanne(m)
            return .waffe(start: a, ende: e, staerke: Float((u16(2) & 7) + 1) / 8)
        case 0x26:                                                                                                  // Vibration (Zonen), Frequenz in Byte 8
            let z = zonen(u16(0), u32(2))
            return z.allSatisfy { $0 == 0 } || d[8] == 0 ? .aus : .vibrationZonen(z, frequenz: teil(d[8]))
        case 0x23:                                                                                                  // Galloping → Vibration
            let m = u16(0)
            guard m != 0, d[3] != 0 else { return .aus }
            return .vibration(start: spanne(m).0, amplitude: 0.5, frequenz: teil(d[3]))
        case 0x27:                                                                                                  // Machine → Vibration
            let m = u16(0)
            guard m != 0, d[3] != 0 else { return .aus }
            return .vibration(start: spanne(m).0, amplitude: Float(max(d[2] & 7, (d[2] >> 3) & 7) + 1) / 8, frequenz: teil(d[3]))
        default: return .aus                                                                                        // 0x00, 0x05 Off, unbekannt
        }
    }

    func anwenden(_ t: GCDualSenseAdaptiveTrigger) {
        func zehn(_ z: [Float]) -> (Float, Float, Float, Float, Float, Float, Float, Float, Float, Float) {
            let v = z + Array(repeating: 0, count: max(0, 10 - z.count))
            return (v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], v[9])
        }
        switch self {
        case .aus: t.setModeOff()
        case .feedback(let s, let k): t.setModeFeedbackWithStartPosition(s, resistiveStrength: k)
        case .feedbackZonen(let z): t.setModeFeedback(resistiveStrengths: GCDualSenseAdaptiveTrigger.PositionalResistiveStrengths(values: zehn(z)))
        case .waffe(let s, let e, let k): t.setModeWeaponWithStartPosition(s, endPosition: e, resistiveStrength: k)
        case .vibration(let s, let a, let f): t.setModeVibrationWithStartPosition(s, amplitude: a, frequency: f)
        case .vibrationZonen(let z, let f): t.setModeVibration(amplitudes: GCDualSenseAdaptiveTrigger.PositionalAmplitudes(values: zehn(z)), frequency: f)
        }
    }
}

final class FernController {
    /// neuer Zustand (auf der Controller-Warteschlange)
    var zustand: ((PRController) -> Void)?
    var bewegung: ((Float, Float, Float, Float, Float, Float, UInt32) -> Void)?
    /// Höhe des Touchpads der Konsole (PS5 1080, PS4 942)
    var touchHoehe = 1080
    private let schlange = DispatchQueue(label: "bypass.fern.controller", qos: .userInteractive)
    private var aktiv: GCController?
    /// fest an einen Controller gebunden (zweiter Spieler bei Xbox); sonst folgt er dem gerade benutzten Controller
    private let fest: Bool
    private var beobachter: [NSObjectProtocol] = []
    /// ein Rumble-Motor (CoreHaptics-Engine + laufender Spieler)
    private final class Motor {
        let engine: CHHapticEngine
        var spieler: CHHapticAdvancedPatternPlayer?
        var wert: Float = 0
        init(_ e: CHHapticEngine) { engine = e }
    }
    private var motoren: [Motor] = []
    private var triggerMotoren: [Motor] = []      // Xbox-Controller: Impulse-Trigger (links, rechts)
    private var triggerMotorenGeprueft = false
    private var startZeit = CACurrentMediaTime()
    private var klassisch = (0, 0), haptik = (0, 0), triggerWerte = (0, 0)
    private var triggerGesetzt = false            // adaptive Trigger wurden verstellt → beim Abgeben zurücksetzen
    private var letzteTriggerVibration = (-1, -1)

    /// Controller → Besitzer (nur Hauptfaden): zwei FernController teilen sich nie einen Controller
    nonisolated(unsafe) private static var belegt: [ObjectIdentifier: ObjectIdentifier] = [:]
    static func istBelegt(_ c: GCController) -> Bool { belegt[ObjectIdentifier(c)] != nil }

    init(fest c: GCController? = nil) {
        fest = c != nil
        GCController.shouldMonitorBackgroundEvents = true
        let nc = NotificationCenter.default
        if !fest {
            beobachter.append(nc.addObserver(forName: .GCControllerDidBecomeCurrent, object: nil, queue: .main) { [weak self] n in self?.nimm(n.object as? GCController) })
            beobachter.append(nc.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] n in
                if self?.aktiv == nil { self?.nimm(n.object as? GCController) }
            })
        }
        beobachter.append(nc.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] n in
            guard let self, (n.object as? GCController) === self.aktiv else { return }
            self.loslassen()
            if !self.fest { self.nimm(self.naechsterFreier()) }
        })
        nimm(c ?? naechsterFreier())
    }
    deinit { stoppe() }

    func stoppe() {
        beobachter.forEach { NotificationCenter.default.removeObserver($0) }; beobachter = []
        loslassen()
    }

    var name: String? { aktiv?.vendorName }
    /// gerade ein Controller zugeordnet (mit Gamepad)
    var hatController: Bool { aktiv?.extendedGamepad != nil }

    private func frei(_ c: GCController) -> Bool {
        let o = FernController.belegt[ObjectIdentifier(c)]
        return o == nil || o == ObjectIdentifier(self)
    }
    private func naechsterFreier() -> GCController? {
        if let c = GCController.current, c.extendedGamepad != nil, frei(c) { return c }
        return GCController.controllers().first { $0.extendedGamepad != nil && frei($0) }
    }

    /// macOS-Gesten (Home → Launchpad/Spiele-Übersicht, Teilen → Bildschirmfoto) abschalten, solange die Konsole den Controller hat
    private func systemGesten(_ c: GCController, an: Bool) {
        guard let gp = c.extendedGamepad else { return }
        let st: GCControllerElement.SystemGestureState = an ? .enabled : .disabled
        gp.buttonHome?.preferredSystemGestureState = st
        gp.buttonOptions?.preferredSystemGestureState = st
        gp.buttonMenu.preferredSystemGestureState = st
    }

    private func loslassen() {
        guard let a = aktiv else { return }
        a.extendedGamepad?.valueChangedHandler = nil
        a.motion?.valueChangedHandler = nil
        systemGesten(a, an: true)
        if let ds = a.extendedGamepad as? GCDualSenseGamepad, triggerGesetzt || letzteTriggerVibration != (-1, -1) {
            ds.leftTrigger.setModeOff(); ds.rightTrigger.setModeOff()
        }
        triggerGesetzt = false; letzteTriggerVibration = (-1, -1)
        for m in motoren + triggerMotoren { m.engine.stop() }
        motoren = []; triggerMotoren = []; triggerMotorenGeprueft = false
        klassisch = (0, 0); haptik = (0, 0); triggerWerte = (0, 0)
        if FernController.belegt[ObjectIdentifier(a)] == ObjectIdentifier(self) { FernController.belegt[ObjectIdentifier(a)] = nil }
        aktiv = nil
    }

    private func neuerMotor(_ h: GCDeviceHaptics, _ ort: GCHapticsLocality) -> Motor? {
        guard let e = h.createEngine(withLocality: ort) else { return nil }
        e.isAutoShutdownEnabled = false
        let m = Motor(e)
        e.resetHandler = { [weak m] in try? m?.engine.start(); DispatchQueue.main.async { m?.spieler = nil } }
        try? e.start()
        return m
    }

    private func nimm(_ c: GCController?) {
        guard c !== aktiv else { return }
        if let c, !frei(c) { return }
        loslassen()
        aktiv = c
        guard let c, let gp = c.extendedGamepad else { return }
        FernController.belegt[ObjectIdentifier(c)] = ObjectIdentifier(self)
        c.handlerQueue = schlange
        systemGesten(c, an: false)
        protokoll("Fernspiel: Controller \(c.vendorName ?? "?")" + (c.extendedGamepad is GCDualSenseGamepad ? " (DualSense)" : "") + (fest ? " (zweiter Spieler)" : ""))
        gp.valueChangedHandler = { [weak self] g, _ in self?.melde(g) }
        if let m = c.motion {
            if m.sensorsRequireManualActivation { m.sensorsActive = true }
            m.valueChangedHandler = { [weak self] mo in
                guard let self else { return }
                let a = mo.hasGravityAndUserAcceleration
                    ? GCAcceleration(x: mo.gravity.x + mo.userAcceleration.x, y: mo.gravity.y + mo.userAcceleration.y, z: mo.gravity.z + mo.userAcceleration.z)
                    : mo.acceleration
                let us = UInt32(truncatingIfNeeded: Int64((CACurrentMediaTime() - self.startZeit) * 1_000_000))
                self.bewegung?(Float(mo.rotationRate.x), Float(mo.rotationRate.y), Float(mo.rotationRate.z), Float(a.x), Float(a.y), Float(a.z), us)
                if let g = c.extendedGamepad { self.melde(g) }
            }
        }
        // Rumble: tiefer Motor links, hoher rechts
        if let h = c.haptics {
            for ort in [GCHapticsLocality.leftHandle, GCHapticsLocality.rightHandle] where h.supportedLocalities.contains(ort) {
                if let m = neuerMotor(h, ort) { motoren.append(m) }
            }
            if motoren.isEmpty, let m = neuerMotor(h, .default) { motoren.append(m) }
        }
        melde(gp)
    }

    // Tab-Menü-Kombination: Options + Share (Menü + Ansicht) zusammen. Beide Tasten werden dabei nie an die Konsole
    // geschickt. Damit ein einzelnes Options/Share nicht vor der zweiten Taste durchrutscht, wartet ein einzelner Druck
    // kurz (`kombiFenster`); danach oder beim Loslassen geht er ganz normal an das Spiel.
    private static let kombiFenster = 0.12
    private var kombi = false
    private var soloSeit: Double?
    private var soloFrei = false
    private var soloBits: UInt32 = 0
    private var tippBits: UInt32 = 0
    private var tippNr = 0

    /// true = Options/Share in diesem Zustand nicht an die Konsole schicken
    private func kombiFilter(_ g: GCExtendedGamepad) -> UInt32 {
        let menue = g.buttonMenu.isPressed, teilen = g.buttonOptions?.isPressed ?? false
        let beide = UInt32(PR_KNOPF_OPTIONS) | UInt32(PR_KNOPF_SHARE)
        if kombi {
            if !menue && !teilen { kombi = false }
            return beide
        }
        if menue && teilen {
            kombi = true; soloSeit = nil; soloFrei = false
            DispatchQueue.main.async { ControllerMenue.geteilt?.kombination() }
            return beide
        }
        if menue || teilen {
            soloBits = (menue ? UInt32(PR_KNOPF_OPTIONS) : 0) | (teilen ? UInt32(PR_KNOPF_SHARE) : 0)
            if soloFrei { return 0 }
            let jetzt = CACurrentMediaTime()
            guard let s = soloSeit else {
                soloSeit = jetzt
                schlange.asyncAfter(deadline: .now() + FernController.kombiFenster + 0.005) { [weak self] in
                    guard let self, let gp = self.aktiv?.extendedGamepad else { return }
                    self.melde(gp)
                }
                return beide
            }
            if jetzt - s >= FernController.kombiFenster { soloFrei = true; return 0 }
            return beide
        }
        // losgelassen: kurzer Tipp innerhalb des Fensters → jetzt einmal kurz drücken
        if soloSeit != nil && !soloFrei && soloBits != 0 {
            tippBits = soloBits; tippNr += 1
            let nr = tippNr
            schlange.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                guard let self, self.tippNr == nr else { return }
                self.tippBits = 0
                if let gp = self.aktiv?.extendedGamepad { self.melde(gp) }
            }
        }
        soloSeit = nil; soloFrei = false; soloBits = 0
        return 0
    }

    private func melde(_ g: GCExtendedGamepad) {
        let gesperrt = kombiFilter(g)
        // Bypass-Menü offen (controllermenue.swift): der Controller bedient das Menü, die Konsole bekommt Ruhe
        if ControllerMenue.menueOffen { var ruhe = PRController(); ruhe.or_w = 1; ruhe.touch_id = (-1, -1); zustand?(ruhe); return }
        var c = PRController()
        var k: UInt32 = 0
        func setze(_ an: Bool, _ bit: Int32) { if an { k |= UInt32(bit) } }
        setze(g.buttonA.isPressed, Int32(PR_KNOPF_KREUZ)); setze(g.buttonB.isPressed, Int32(PR_KNOPF_KREIS))
        setze(g.buttonX.isPressed, Int32(PR_KNOPF_QUADRAT)); setze(g.buttonY.isPressed, Int32(PR_KNOPF_DREIECK))
        setze(g.dpad.left.isPressed, Int32(PR_KNOPF_LINKS)); setze(g.dpad.right.isPressed, Int32(PR_KNOPF_RECHTS))
        setze(g.dpad.up.isPressed, Int32(PR_KNOPF_HOCH)); setze(g.dpad.down.isPressed, Int32(PR_KNOPF_RUNTER))
        setze(g.leftShoulder.isPressed, Int32(PR_KNOPF_L1)); setze(g.rightShoulder.isPressed, Int32(PR_KNOPF_R1))
        setze(g.leftThumbstickButton?.isPressed ?? false, Int32(PR_KNOPF_L3)); setze(g.rightThumbstickButton?.isPressed ?? false, Int32(PR_KNOPF_R3))
        setze(g.buttonMenu.isPressed, Int32(PR_KNOPF_OPTIONS)); setze(g.buttonOptions?.isPressed ?? false, Int32(PR_KNOPF_SHARE))
        setze(g.buttonHome?.isPressed ?? false, Int32(PR_KNOPF_PS))
        c.l2 = UInt8(max(0, min(255, (g.leftTrigger.value * 255).rounded())))
        c.r2 = UInt8(max(0, min(255, (g.rightTrigger.value * 255).rounded())))
        func achse(_ v: Float) -> Int16 { Int16(max(-32768, min(32767, (v * 32767).rounded()))) }
        c.lx = achse(g.leftThumbstick.xAxis.value); c.ly = achse(-g.leftThumbstick.yAxis.value)
        c.rx = achse(g.rightThumbstick.xAxis.value); c.ry = achse(-g.rightThumbstick.yAxis.value)
        c.or_w = 1
        c.touch_id = (-1, -1)
        if let ds = g as? GCDualSenseGamepad {
            setze(ds.touchpadButton.isPressed, Int32(PR_KNOPF_TOUCHPAD))
            // Touchpad −1…1 → 0…1919 / 0…(Höhe−1) (0,0 = nicht berührt)
            let hMax = Float(max(1, touchHoehe - 1))
            func punkt(_ d: GCControllerDirectionPad) -> (UInt16, UInt16)? {
                let x = d.xAxis.value, y = d.yAxis.value
                if x == 0 && y == 0 { return nil }
                return (UInt16(max(0, min(1919, ((x + 1) / 2 * 1919).rounded()))), UInt16(max(0, min(hMax, ((1 - y) / 2 * hMax).rounded()))))
            }
            if let p = punkt(ds.touchpadPrimary) { c.touch_id.0 = 0; c.touch_x.0 = p.0; c.touch_y.0 = p.1 }
            if let p = punkt(ds.touchpadSecondary) { c.touch_id.1 = 1; c.touch_x.1 = p.0; c.touch_y.1 = p.1 }
        } else if let ds4 = g as? GCDualShockGamepad {
            setze(ds4.touchpadButton.isPressed, Int32(PR_KNOPF_TOUCHPAD))
        }
        c.knoepfe = (k & ~gesperrt) | tippBits
        zustand?(c)
    }

    // MARK: Rumble (Hauptfaden)

    /// klassisches Rumble der Konsole 0…255 (links tief, rechts hoch)
    func rumble(_ links: Int, _ rechts: Int) { klassisch = (links, rechts); motorenSetzen() }
    /// aus der PS5-Haptik umgerechnet 0…255 – wird mit dem klassischen Rumble zusammengelegt (das Stärkere gewinnt)
    func haptikRumble(_ links: Int, _ rechts: Int) {
        guard haptik != (links, rechts) else { return }
        haptik = (links, rechts); motorenSetzen()
    }
    /// Trigger-Motoren 0…255 (Xbox Impulse Trigger): Xbox-Controller über dessen Trigger-Motoren, DualSense über eine
    /// Vibration der adaptiven Trigger, sonst in den hohen Griff-Motor gemischt (wie Greenlight)
    func triggerRumble(_ links: Int, _ rechts: Int) {
        guard let c = aktiv else { return }
        triggerWerte = (links, rechts)
        if !triggerMotorenGeprueft {
            triggerMotorenGeprueft = true
            if let h = c.haptics, !(c.extendedGamepad is GCDualSenseGamepad),
               h.supportedLocalities.contains(.leftTrigger), h.supportedLocalities.contains(.rightTrigger),
               let l = neuerMotor(h, .leftTrigger), let r = neuerMotor(h, .rightTrigger) {
                triggerMotoren = [l, r]
                protokoll("Fernspiel: Trigger-Motoren am Controller \(c.vendorName ?? "?")")
            }
        }
        if triggerMotoren.count == 2 {
            setze(triggerMotoren[0], Float(links) / 255); setze(triggerMotoren[1], Float(rechts) / 255)
        } else if let ds = c.extendedGamepad as? GCDualSenseGamepad {
            func v(_ t: GCDualSenseAdaptiveTrigger, _ w: Int) {
                if w <= 2 { t.setModeOff() } else { t.setModeVibrationWithStartPosition(0, amplitude: min(1, Float(w) / 255), frequency: 0.35) }
            }
            // nur bei Änderung (in 8 Stufen), sonst flutet jedes Xbox-Paket den Controller
            let stufe = (links / 32, rechts / 32)
            if stufe != letzteTriggerVibration {
                letzteTriggerVibration = stufe
                v(ds.leftTrigger, links); v(ds.rightTrigger, rechts)
            }
        } else {
            motorenSetzen()
        }
    }

    /// adaptive Trigger der PS5 (nur DualSense; über USB und Bluetooth über das GameController-Framework)
    func adaptiveTrigger(_ links: TriggerModus, _ rechts: TriggerModus) {
        guard let ds = aktiv?.extendedGamepad as? GCDualSenseGamepad else { return }
        links.anwenden(ds.leftTrigger); rechts.anwenden(ds.rightTrigger)
        triggerGesetzt = links != .aus || rechts != .aus || triggerGesetzt
    }

    private func motorenSetzen() {
        var l = max(klassisch.0, haptik.0), r = max(klassisch.1, haptik.1)
        // Trigger-Vibration ohne eigene Motoren (und ohne DualSense): in den hohen Motor mischen
        if triggerMotoren.isEmpty, !(aktiv?.extendedGamepad is GCDualSenseGamepad), triggerWerte != (0, 0) {
            let zusatz = min(r < 153 ? (153 - r) / 2 : 0, (triggerWerte.0 + triggerWerte.1) / 4)
            r = min(255, r + zusatz)
        }
        l = min(255, l); r = min(255, r)
        let werte = [Float(l) / 255, Float(r) / 255]
        for (i, m) in motoren.enumerated() {
            setze(m, motoren.count == 1 ? max(werte[0], werte[1]) : werte[min(i, 1)])
        }
    }

    private func setze(_ m: Motor, _ staerke: Float) {
        if staerke <= 0.01 {
            if m.spieler != nil { try? m.spieler?.stop(atTime: CHHapticTimeImmediate); m.spieler = nil }
            m.wert = 0
            return
        }
        if m.spieler == nil {
            let ev = CHHapticEvent(eventType: .hapticContinuous, parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: 1)], relativeTime: 0, duration: 30)
            if let muster = try? CHHapticPattern(events: [ev], parameters: []), let p = try? m.engine.makeAdvancedPlayer(with: muster) {
                p.loopEnabled = true
                try? p.start(atTime: CHHapticTimeImmediate)
                m.spieler = p
                m.wert = -1
            }
        }
        guard abs(m.wert - staerke) > 0.004 else { return }
        m.wert = staerke
        try? m.spieler?.sendParameters([CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: staerke, relativeTime: 0)], atTime: CHHapticTimeImmediate)
    }

    func licht(_ rgb: Int) {
        let c = GCColor(red: Float((rgb >> 16) & 0xff) / 255, green: Float((rgb >> 8) & 0xff) / 255, blue: Float(rgb & 0xff) / 255)
        DispatchQueue.main.async { self.aktiv?.light?.color = c }
    }
}

// MARK: - PlayStation Remote Play (Suche, Koppeln, Verbinden – Heimnetz und unterwegs über PSN)

final class PSFernspiel {
    /// gefundene Konsole im Heimnetz
    struct Fund: Equatable { var adresse: String; var name: String; var hostID: String; var zustand: Int; var ps5: Bool; var spiel: String }
    enum Weg: Int { case automatisch = 0, heimnetz = 1, internet = 2 }

    // An die App
    var bildSenke: ((CMSampleBuffer) -> Void)?
    var tonFormat: ((Int, Int) -> Void)?
    var tonSenke: ((UnsafePointer<Int16>, Int) -> Void)?
    var formatNeu: ((Bool, Bool, Int, Int) -> Void)?
    var meldung: ((String) -> Void)?
    var geaendert: (() -> Void)?
    var verbundenGeaendert: ((Bool) -> Void)?

    private(set) var funde: [Fund] = []
    private(set) var konsolen: [PSKonsole] = []
    private(set) var konto: PSNKonto?
    private(set) var status = "Ready"
    private(set) var verbunden = false
    private(set) var verbindet = false
    private(set) var pinGefragt = false
    /// Ablauf für den Verbinden-Bildschirm (statusbilder.swift): Wecken → Verbinden → Bild
    private(set) var phase: FernPhase = .bereit(nil)
    /// Beginn des laufenden Verbindungsversuchs (für „seit 8 Sekunden“)
    private(set) var verbindungsStart = CACurrentMediaTime()
    private(set) var ueberInternet = false
    /// Konsole musste geweckt werden (sonst „war wach“)
    private(set) var weckenNoetig = false
    /// true nach stoppeUndWarte(): verspätete Aufrufe (Neu-verbinden-Timer, Weckschleife) tun nichts mehr
    private(set) var beendet = false
    /// verlorene und reparierte Bilder seit Beginn der Sitzung (aus dem Video-Rückruf von Chiaki)
    var verlorenGesamt: Int { kasten?.verloren.load(ordering: .relaxed) ?? verlorenAlt }
    var repariertGesamt: Int { kasten?.repariert.load(ordering: .relaxed) ?? repariertAlt }
    private var verlorenAlt = 0, repariertAlt = 0
    var gewaehlt: String? { didSet { ud.set(gewaehlt, forKey: "fernKonsole"); geaendert?() } }
    var weg: Weg = Weg(rawValue: ud.integer(forKey: "fernWeg")) ?? .automatisch { didSet { ud.set(weg.rawValue, forKey: "fernWeg") } }
    /// 0 = 720p, 1 = 1080p
    var aufloesung = ud.object(forKey: "fernAufloesung") as? Int ?? 1 { didSet { ud.set(aufloesung, forKey: "fernAufloesung") } }
    var hdr = ud.object(forKey: "fernHDR") as? Bool ?? true { didSet { ud.set(hdr, forKey: "fernHDR") } }
    var bitrateMbit = ud.object(forKey: "fernBitrate") as? Int ?? 30 { didSet { ud.set(bitrateMbit, forKey: "fernBitrate") } }
    /// PS5-Haptik als Rumble (für jeden Controller): 0 aus, 1 schwach, 2 normal, 3 stark – wirkt sofort
    var haptikRumble = ud.object(forKey: "fernHaptik") as? Int ?? 2 {
        didSet { haptikRumble = max(0, min(3, haptikRumble)); ud.set(haptikRumble, forKey: "fernHaptik"); if haptikRumble == 0 { controller?.haptikRumble(0, 0) } }
    }
    static let haptikStufen = ["Off", "Weak", "Normal", "Strong"]
    /// adaptive Trigger der PS5 an einen DualSense weitergeben – wirkt sofort
    var adaptiveTrigger = ud.object(forKey: "fernTrigger") as? Bool ?? true {
        didSet { ud.set(adaptiveTrigger, forKey: "fernTrigger"); if !adaptiveTrigger { controller?.adaptiveTrigger(.aus, .aus) } }
    }
    var bilder: Int { dekoder.bilder }
    /// „PS5“ / „PS4“ der gewählten Konsole (für Texte)
    var konsolenTyp: String { (gewaehlteKonsole?.ps5 ?? gewaehlterFund?.ps5).map { $0 ? "PS5" : "PS4" } ?? "PlayStation" }

    /// schwacher Verweis für C-Rückrufe (Suche): lebt per passRetained, bis die Suche gestoppt ist
    private final class Schwach { weak var fern: PSFernspiel?; init(_ f: PSFernspiel) { fern = f } }
    /// Kopplung: Ziel wird beim Start festgehalten (nicht beim Ergebnis neu nachgeschlagen)
    private final class KoppelKasten { weak var fern: PSFernspiel?; let ziel: Fund; init(_ f: PSFernspiel, _ z: Fund) { fern = f; ziel = z } }
    /// gehört zu genau einer Chiaki-Sitzung (ctx der Rückrufe); lebt per passRetained, bis pr_sitzung_ende fertig ist
    private final class SitzungsKasten {
        weak var fern: PSFernspiel?
        let nr: Int
        let dekoder: FernDekoder
        /// vor pr_sitzung_start gesetzt, danach unverändert (Chiakis Fäden lesen es)
        var zeiger: OpaquePointer?
        /// nur Chiakis Videofaden
        var idrSperreBis = 0.0
        let verloren = Atomic<Int>(0), repariert = Atomic<Int>(0)
        /// Haptik-Hüllkurve (Tonfaden schreibt, Hauptfaden-Takt liest und leert)
        let haptikL = Atomic<Int>(0), haptikR = Atomic<Int>(0), haptikN = Atomic<Int>(0)
        init(_ f: PSFernspiel, nr: Int, dekoder: FernDekoder) { fern = f; self.nr = nr; self.dekoder = dekoder }
    }

    private var suche: UnsafeMutableRawPointer?
    private var sucheCtx: Unmanaged<Schwach>?
    private var leereRunden = 0
    private var koppelLauf: (griff: UnsafeMutableRawPointer, ctx: Unmanaged<KoppelKasten>)?
    private var sitzung: OpaquePointer?
    private var kasten: SitzungsKasten?
    private var kastenCtx: Unmanaged<SitzungsKasten>?
    private var sitzungsNr = 0
    /// laufender PSN-Holepunch (gehört dem Lauf-Faden; hier nur zum Abbrechen)
    private var holepunchLaufend: UnsafeMutableRawPointer?
    private var erneuerung: Task<PSNKonto, Error>?
    private var haptikTakt: Timer?
    private var weckWiederholungen = 0
    private let dekoder = FernDekoder()
    private var controller: FernController?
    /// Mikrofon an die Konsole (mikrofon.swift); gehört zur laufenden Sitzung
    private var mikro: PSMikrofon?
    private(set) var mikrofonAn = false
    private func mikroEnde() { mikro?.ende(); mikro = nil; mikrofonAn = false }
    /// Mikrofon an/aus (nur verbunden); Antwort: nil = geklappt, sonst Hinweistext
    func setzeMikrofon(_ an: Bool, fertig: @escaping (String?) -> Void) {
        guard verbunden, let s = sitzung else { fertig(an ? "The microphone only works once the console is connected" : nil); return }
        if !an { _ = mikro?.setze(false); mikrofonAn = false; fertig(nil); return }
        MikrofonRecht.pruefe { [weak self] ok in
            guard let self, self.sitzung == s else { return }
            guard ok else { fertig(MikrofonRecht.abgelehnt); return }
            if self.mikro == nil { self.mikro = PSMikrofon(sitzung: s) }
            let geklappt = self.mikro?.setze(true) ?? false
            self.mikrofonAn = geklappt
            fertig(geklappt ? nil : "Microphone won’t start")
        }
    }
    private var anmeldung: PSNAnmeldung?
    private let arbeit = DispatchQueue(label: "bypass.fern.arbeit", qos: .userInitiated)
    private let tonKanaele = Atomic<Int>(2)
    var tonKanaeleOeffentlich: Int { tonKanaele.load(ordering: .relaxed) }
    private var verbindungsZaehler = 0

    init() {
        _ = pr_init()
        if let d = Schluesselbund.lies("psn-konto") { konto = try? JSONDecoder().decode(PSNKonto.self, from: d) }
        if let d = Schluesselbund.lies("ps-konsolen") { konsolen = (try? JSONDecoder().decode([PSKonsole].self, from: d)) ?? [] }
        gewaehlt = ud.string(forKey: "fernKonsole") ?? konsolen.first?.hostID
        dekoder.senke = { [weak self] sb in self?.bildSenke?(sb) }
        dekoder.formatNeu = { [weak self] hdr, zehn, w, h in DispatchQueue.main.async { self?.formatNeu?(hdr, zehn, w, h) } }
    }

    deinit { stoppeUndWarte() }

    private static func kasten(_ p: UnsafeMutableRawPointer?) -> SitzungsKasten? { p.map { Unmanaged<SitzungsKasten>.fromOpaque($0).takeUnretainedValue() } }

    private static let logCb: PRLogCb = { stufe, text, _ in
        guard let text else { return }
        let t = String(cString: text)
        // Chiaki ist gesprächig: nur Warnungen und Fehler ins Protokoll
        // Suche: einzelne fehlgeschlagene Rundrufe sind harmlos (die PS5 wird trotzdem gefunden) – nicht das Protokoll fluten
        if t.hasPrefix("Discovery failed to send") || t.hasPrefix("Discovery Service failed to send extra") { return }
        if stufe <= 2 { DispatchQueue.main.async { protokoll("Fernspiel (Chiaki): \(t)") } }
    }

    private func setzeStatus(_ s: String) {
        DispatchQueue.main.async { self.status = s; self.geaendert?() }
    }

    // MARK: Start/Stop

    func starte() {
        guard !beendet else { return }
        sucheStart()
        // gekoppelte Konsole gewählt → gleich verbinden (wie die Capture Card, die von selbst startet)
        if gewaehlt != nil, konsolen.contains(where: { $0.hostID == gewaehlt }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self, !self.beendet, !self.verbunden, !self.verbindet else { return }
                self.verbinde()
            }
        }
    }

    /// alles beenden und warten, bis Chiakis Fäden fertig sind (auch schon eingereihte Abbauten)
    func stoppeUndWarte() {
        beendet = true
        verbindungsZaehler += 1
        if let hp = holepunchLaufend { holepunchLaufend = nil; pr_holepunch_abbrechen(hp) }
        sucheStop()
        koppelnStop()
        sitzungAbbauen()
        controller?.stoppe(); controller = nil
        verbunden = false; verbindet = false
        arbeit.sync {}
    }

    /// laufende Sitzung abbauen: Rückrufe sofort stumm, Anhalten + Freigeben auf `arbeit` (der Kasten lebt bis danach)
    private func sitzungAbbauen() {
        haptikTakt?.invalidate(); haptikTakt = nil
        guard let s = sitzung else { return }
        mikroEnde()
        sitzung = nil
        if let k = kasten { verlorenAlt = k.verloren.load(ordering: .relaxed); repariertAlt = k.repariert.load(ordering: .relaxed) }
        kasten = nil
        let ctx = kastenCtx; kastenCtx = nil
        pr_sitzung_stumm(s)
        arbeit.async { pr_sitzung_ende(s); ctx?.release() }
    }

    // MARK: Suche

    func sucheStart() {
        guard suche == nil else { return }
        let fund: PRFundCb = { adr, name, id, zustand, ps5, app, _, ctx in
            guard let ctx else { return }
            let r = Unmanaged<Schwach>.fromOpaque(ctx).takeUnretainedValue()
            let f = Fund(adresse: String(cString: adr!), name: String(cString: name!), hostID: String(cString: id!), zustand: Int(zustand), ps5: ps5, spiel: String(cString: app!))
            DispatchQueue.main.async { r.fern?.neuerFund(f) }
        }
        let fertig: PRFundeFertigCb = { anzahl, ctx in
            guard let ctx else { return }
            let r = Unmanaged<Schwach>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { r.fern?.rundeFertig(Int(anzahl)) }
        }
        let r = Unmanaged.passRetained(Schwach(self))
        suche = pr_suche_start(fund, fertig, r.toOpaque(), PSFernspiel.logCb, nil)
        if suche == nil { r.release(); protokoll("Fernspiel: Suche im Heimnetz startet nicht (lokales Netzwerk erlaubt?)") } else { sucheCtx = r }
    }
    func sucheStop() {
        if let s = suche { suche = nil; pr_suche_stop(s) }
        sucheCtx?.release(); sucheCtx = nil
    }

    /// leere Runde: erst nach mehreren in Folge leeren (eine PS5 fällt beim Hochfahren kurz aus der Suche)
    private func rundeFertig(_ anzahl: Int) {
        if anzahl > 0 { leereRunden = 0; return }
        leereRunden += 1
        if leereRunden >= 4, !funde.isEmpty { funde = []; geaendert?() }
    }

    private func neuerFund(_ f: Fund) {
        leereRunden = 0
        if let i = funde.firstIndex(where: { $0.hostID == f.hostID }) {
            if funde[i] == f { return }
            funde[i] = f
        } else {
            funde.append(f)
            protokoll("Fernspiel: \(f.ps5 ? "PS5" : "PS4") „\(f.name)“ unter \(f.adresse) (\(f.zustand == 1 ? "an" : f.zustand == 2 ? "Ruhemodus" : "?"))")
        }
        // Adresse einer gekoppelten Konsole nachführen (Router vergibt neu)
        if let i = konsolen.firstIndex(where: { $0.hostID == f.hostID }), konsolen[i].adresse != f.adresse {
            konsolen[i].adresse = f.adresse; speichereKonsolen()
        }
        if gewaehlt == nil { gewaehlt = f.hostID }
        geaendert?()
    }

    /// Auswahlliste fürs Menü: gekoppelte und gefundene Konsolen
    var auswahl: [(id: String, name: String)] {
        var l: [(id: String, name: String)] = konsolen.map { k in
            let f = funde.first { $0.hostID == k.hostID }
            let z = f.map { $0.zustand == 1 ? "on" : ($0.zustand == 2 ? "rest mode" : "") } ?? (k.psnDuid != nil ? "remote" : "not on network")
            return (id: k.hostID, name: "\(k.name) · \(z)")
        }
        for f in funde where !konsolen.contains(where: { $0.hostID == f.hostID }) {
            l.append((id: f.hostID, name: "\(f.name) · \(f.zustand == 1 ? "on" : "rest mode") · not paired"))
        }
        return l
    }
    var gewaehlteKonsole: PSKonsole? { konsolen.first { $0.hostID == gewaehlt } }
    var gewaehlterFund: Fund? { funde.first { $0.hostID == gewaehlt } }

    // MARK: PSN-Konto

    var kontoName: String? { konto.map { _ in "signed in" } }

    func anmelden() {
        var puffer = [CChar](repeating: 0, count: 64)
        _ = pr_client_duid(&puffer, 64)
        let duid = String(cString: puffer)
        let a = PSNAnmeldung()
        anmeldung = a
        setzeStatus("Signing in to PlayStation Network …")
        a.zeige(duid: duid) { [weak self] r in
            guard let self else { return }
            self.anmeldung = nil
            switch r {
            case .success(let k):
                self.konto = k
                self.erneuerung = nil
                self.speichereKonto()
                self.setzeStatus("Signed in to PSN")
                protokoll("Fernspiel: PSN-Anmeldung erfolgreich")
                self.psnGeraeteHolen()
            case .failure(let e):
                self.setzeStatus(e.localizedDescription)
            }
        }
    }
    func abmelden() {
        konto = nil
        erneuerung = nil
        Schluesselbund.schreibe("psn-konto", nil)
        setzeStatus("Signed out")
    }
    private func speichereKonto() {
        if let k = konto, let d = try? JSONEncoder().encode(k) { Schluesselbund.schreibe("psn-konto", d) }
    }
    private func speichereKonsolen() {
        if let d = try? JSONEncoder().encode(konsolen) { Schluesselbund.schreibe("ps-konsolen", d) }
    }

    /// gültiger PSN-Zugang (bei Bedarf erneuert). Gleichzeitige Aufrufe teilen sich eine Erneuerung (das Refresh-Token
    /// wird nie doppelt benutzt). Abgelaufene Anmeldung → Konto wird verworfen (Einstellungen zeigen wieder „Sign in“).
    private func zugang() async throws -> String {
        let (k0, laufend): (PSNKonto?, Task<PSNKonto, Error>?) = await MainActor.run { (self.konto, self.erneuerung) }
        guard let k = k0 else { throw PSNAnmeldung.Fehler(text: "Sign in to PSN first") }
        if laufend == nil && k.ablauf.timeIntervalSinceNow >= 300 { return k.zugang }
        let t: Task<PSNKonto, Error> = await MainActor.run {
            if let e = self.erneuerung { return e }
            let neu = Task { try await PSNAnmeldung.erneuere(k) }
            self.erneuerung = neu
            return neu
        }
        do {
            let n = try await t.value
            await MainActor.run {
                if self.erneuerung == t { self.erneuerung = nil }
                // nur übernehmen, wenn inzwischen nicht ab- oder neu angemeldet wurde
                if self.konto?.kontoID == n.kontoID, self.konto?.refresh == k.refresh { self.konto = n; self.speichereKonto() }
            }
            return n.zugang
        } catch {
            let abgelaufen = (error as? PSNAnmeldung.Fehler)?.abgelaufen == true
            await MainActor.run {
                if self.erneuerung == t { self.erneuerung = nil }
                if abgelaufen, self.konto?.refresh == k.refresh {
                    self.konto = nil
                    Schluesselbund.schreibe("psn-konto", nil)
                    protokoll("Fernspiel: PSN-Anmeldung abgelaufen – Konto verworfen")
                    self.status = error.localizedDescription
                    self.geaendert?()
                }
            }
            throw error
        }
    }

    /// Konsolen des PSN-Kontos (für unterwegs, PS5 und PS4): Kennung der gekoppelten Konsolen zuordnen (nach Namen)
    func psnGeraeteHolen() {
        Task { [weak self] in
            guard let self else { return }
            let token: String
            do { token = try await self.zugang() } catch {
                protokoll("Fernspiel: PSN-Geräteliste nicht möglich (\(error.localizedDescription))")
                if (error as? PSNAnmeldung.Fehler)?.abgelaufen == true { self.setzeStatus(error.localizedDescription) }
                return
            }
            var liste: [(String, String, Bool)] = []
            var fehler: [Int32] = []
            let cb: PRPsnGeraetCb = { duid, name, ps5, rp, ctx in
                guard let duid, let name, let ctx else { return }
                Unmanaged<Kasten<[(String, String, Bool)]>>.fromOpaque(ctx).takeUnretainedValue().wert.append((String(cString: duid), String(cString: name), rp))
            }
            for ps5 in [true, false] {
                let box = Unmanaged.passRetained(Kasten([(String, String, Bool)]())).toOpaque()
                let e = token.withCString { pr_psn_geraete($0, ps5, cb, box, PSFernspiel.logCb, nil) }
                liste += Unmanaged<Kasten<[(String, String, Bool)]>>.fromOpaque(box).takeRetainedValue().wert
                if e != 0 { fehler.append(e) }
            }
            let gefunden = liste, fehlgeschlagen = fehler
            await MainActor.run {
                if fehlgeschlagen.count == 2 { protokoll("Fernspiel: PSN-Geräteliste fehlgeschlagen (\(String(cString: pr_fehlertext(fehlgeschlagen[0]))))"); return }
                protokoll("Fernspiel: PSN kennt \(gefunden.count) Konsole(n): " + gefunden.map { "„\($0.1)“" + ($0.2 ? "" : " (Remote Play aus)") }.joined(separator: ", "))
                var neu = false
                for i in self.konsolen.indices where self.konsolen[i].psnDuid == nil {
                    if let t = gefunden.first(where: { $0.1 == self.konsolen[i].name }) ?? (gefunden.count == 1 && self.konsolen.count == 1 ? gefunden.first : nil) {
                        self.konsolen[i].psnDuid = t.0; neu = true
                    }
                }
                if neu { self.speichereKonsolen(); self.geaendert?() }
            }
        }
    }

    // MARK: Koppeln (PIN von der Konsole: Einstellungen → System → Remote Play → Gerät verknüpfen)

    func koppeln(pin: String) {
        guard let k = konto else { setzeStatus("Sign in to PSN first – the console needs your account ID"); return }
        guard let f = gewaehlterFund else { setzeStatus("Console not found on your home network – is Remote Play on at the console?"); return }
        let ziffern = pin.filter(\.isNumber)
        guard ziffern.count == 8, let p = UInt32(ziffern) else { setzeStatus("The PIN has 8 digits"); return }
        koppelnStop()
        setzeStatus("Pairing with \(f.name) …")
        let cb: PRKoppelCb = { ergebnis, rk, rp, _, _, name, _, ctx in
            guard let ctx else { return }
            let kk = Unmanaged<KoppelKasten>.fromOpaque(ctx).takeUnretainedValue()
            let regist = rk.map { Data(bytes: $0, count: 16) }, morning = rp.map { Data(bytes: $0, count: 16) }
            let spitz = name.map { String(cString: $0) } ?? ""
            DispatchQueue.main.async { kk.fern?.koppelnFertig(kk, ergebnis: Int(ergebnis), regist: regist, morning: morning, spitzname: spitz) }
        }
        let ctx = Unmanaged.passRetained(KoppelKasten(self, f))
        let griff = k.kontoID.withUnsafeBytes { konto8 in
            f.adresse.withCString { pr_koppeln_start($0, false, konto8.bindMemory(to: UInt8.self).baseAddress, p, f.ps5, cb, ctx.toOpaque(), PSFernspiel.logCb, nil) }
        }
        if let griff { koppelLauf = (griff, ctx) } else { ctx.release(); setzeStatus("Pairing won’t start") }
    }

    private func koppelnStop() {
        guard let l = koppelLauf else { return }
        koppelLauf = nil
        pr_koppeln_ende(l.griff)
        l.ctx.release()
    }

    /// PIN-Dialog (eigenes Fenster, damit kein Neuaufbau des Menüs und keine Tastenkürzel dazwischenfunken)
    func koppelnDialog() {
        let ps4 = gewaehlterFund.map { !$0.ps5 } ?? false
        let a = NSAlert()
        a.messageText = ps4 ? "Pair with PS4" : "Pair with PS5"
        a.informativeText = ps4
            ? "On the PS4: Settings → Remote Play Connection Settings → Add Device. Enter the 8-digit PIN while it’s shown."
            : "On the PS5: Settings → System → Remote Play → Link Device. Enter the 8-digit PIN while it’s shown."
        let feld = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        feld.placeholderString = "8-digit PIN"
        feld.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        a.accessoryView = feld
        a.addButton(withTitle: "Pair"); a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = feld
        a.window.level = .floating
        a.window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        if a.runModal() == .alertFirstButtonReturn { koppeln(pin: feld.stringValue) }
    }

    private func koppelnFertig(_ kk: KoppelKasten, ergebnis: Int, regist: Data?, morning: Data?, spitzname: String) {
        // nur die laufende Kopplung (eine abgebrochene/ersetzte meldet sich hier verspätet)
        guard let l = koppelLauf, l.ctx.takeUnretainedValue() === kk else { return }
        koppelLauf = nil
        arbeit.async { pr_koppeln_ende(l.griff); l.ctx.release() }
        let f = kk.ziel
        guard ergebnis == 0, let regist, let morning else {
            setzeStatus(ergebnis == 2 ? "Pairing canceled" : "Pairing failed – is the PIN correct and still valid?")
            return
        }
        let neu = PSKonsole(name: spitzname.isEmpty ? f.name : spitzname, adresse: f.adresse, hostID: f.hostID, ps5: f.ps5, registKey: regist, rpKey: morning, psnDuid: nil)
        konsolen.removeAll { $0.hostID == f.hostID }
        konsolen.append(neu)
        speichereKonsolen()
        if gewaehlt != f.hostID { gewaehlt = f.hostID }
        protokoll("Fernspiel: mit „\(neu.name)“ gekoppelt")
        setzeStatus("Paired with \(neu.name)")
        psnGeraeteHolen()
    }

    func entkoppeln() {
        konsolen.removeAll { $0.hostID == gewaehlt }
        speichereKonsolen()
        setzeStatus("Pairing removed")
    }

    // MARK: Verbinden

    /// Wecksignal schicken (nur Heimnetz); true = abgeschickt
    @discardableResult
    func wecken() -> Bool {
        guard let k = gewaehlteKonsole else { return false }
        let adr = gewaehlterFund?.adresse ?? k.adresse
        let e = k.registKey.withUnsafeBytes { rk in adr.withCString { pr_wecken($0, rk.bindMemory(to: UInt8.self).baseAddress, k.ps5, PSFernspiel.logCb, nil) } }
        setzeStatus(e == 0 ? "Waking \(k.name) …" : "Wake failed (\(String(cString: pr_fehlertext(e))))")
        if e != 0 { phase = .fehler("Wake failed (\(String(cString: pr_fehlertext(e)))) – is the console on your home network?", schritt: 0) }
        return e == 0
    }

    private func verbindenFehler(_ nr: Int, _ text: String) {
        guard verbindungsZaehler == nr, !beendet else { return }
        verbindet = false
        setzeStatus(text)
        phase = .fehler(text, schritt: 1)
        geaendert?()
    }

    func verbinde() {
        guard !beendet, sitzung == nil, !verbindet else { return }
        // neuer Versuch (nach dem Wecken bzw. bei einer automatischen Wiederholung geht derselbe weiter)
        if phase != .vorbereiten { verbindungsStart = CACurrentMediaTime(); weckenNoetig = false; weckWiederholungen = 0 }
        guard let k = gewaehlteKonsole else {
            setzeStatus("Pair a console first")
            phase = .fehler("Pair a console first – Settings (E) → Source", schritt: 1)
            return
        }
        let imNetz = gewaehlterFund
        let internet: Bool
        switch weg {
        case .heimnetz: internet = false
        case .internet: internet = true
        case .automatisch: internet = imNetz == nil
        }
        ueberInternet = internet
        if internet && (konto == nil || k.psnDuid == nil) {
            let t = konto == nil ? "Sign in to PSN to play away from home" : "Console not linked to PSN yet – connect once on your home network while signed in"
            setzeStatus(t)
            phase = .fehler(t + (konto == nil ? " – Settings (E) → Source" : ""), schritt: 1)
            if konto != nil { psnGeraeteHolen() }
            return
        }
        verbindungsZaehler += 1
        let nr = verbindungsZaehler
        // Konsole im Ruhemodus → erst wecken, dann warten, bis die Suche sie als „an“ meldet
        if !internet, let f = imNetz, f.zustand == 2 {
            weckenNoetig = true
            phase = .vorbereiten
            verbindet = true
            guard wecken() else { verbindungsZaehler += 1; verbindet = false; geaendert?(); return }
            geaendert?()
            let jetzt = CACurrentMediaTime()
            weckSchleife(nr: nr, start: jetzt, signale: 1, letztesSignal: jetzt, anSeit: nil)
            return
        }
        verbindet = true
        phase = .verbinden
        setzeStatus(internet ? "Connecting via PSN (remote) …" : "Connecting to \(k.name) …")
        // PS4 sendet nur H.264 (ohne HDR); PS5 HEVC (HDR wahlweise)
        let video = PRVideo(breite: aufloesung == 1 ? 1920 : 1280, hoehe: aufloesung == 1 ? 1080 : 720, fps: 60,
                            bitrate_kbps: UInt32(max(5, min(50, bitrateMbit)) * 1000), codec: k.ps5 ? (FernDekoder.nurH264 ? 0 : (hdr ? 2 : 1)) : 0)
        let adresse = imNetz?.adresse ?? k.adresse
        let kontoID = konto?.kontoID ?? Data(count: 8)
        guard internet, let duid = k.psnDuid else {
            starteSitzung(nr: nr, adresse: adresse, konsole: k, konto8: kontoID, video: video, holepunch: nil)
            return
        }
        // unterwegs: Token holen, dann Holepunch auf einem eigenen Faden (abbrechbar über trenne/stoppeUndWarte)
        Task { [weak self] in
            guard let self else { return }
            let token: String
            do { token = try await self.zugang() } catch {
                let t = error.localizedDescription
                await MainActor.run { self.verbindenFehler(nr, t) }
                return
            }
            await MainActor.run {
                guard self.verbindungsZaehler == nr, !self.beendet, self.sitzung == nil else { return }
                var e: Int32 = 0
                guard let hp = token.withCString({ pr_holepunch_neu($0, &e, PSFernspiel.logCb, nil) }) else {
                    self.verbindenFehler(nr, "Can’t connect over the internet (\(String(cString: pr_fehlertext(e))))"); return
                }
                self.holepunchLaufend = hp
                let ps5 = k.ps5
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let e = duid.withCString { pr_holepunch_lauf(hp, $0, ps5) }
                    DispatchQueue.main.async {
                        // abgebrochen, ersetzt oder schon weg → Griff hier freigeben
                        guard let self, self.holepunchLaufend == hp, self.verbindungsZaehler == nr, !self.beendet else { pr_holepunch_ende(hp); return }
                        self.holepunchLaufend = nil
                        if e != 0 {
                            pr_holepunch_ende(hp)
                            self.verbindenFehler(nr, "Can’t connect over the internet (\(String(cString: pr_fehlertext(e))))")
                            return
                        }
                        self.starteSitzung(nr: nr, adresse: adresse, konsole: k, konto8: kontoID, video: video, holepunch: hp)
                    }
                }
            }
        }
    }

    /// Weckschleife: jede Sekunde den Zustand aus der Suche prüfen; erst verbinden, wenn die Konsole „an“ meldet
    /// (plus 2,5 s Puffer). Wecksignal höchstens alle 10 s neu, höchstens 4-mal; nach 45 s bleibende Fehlermeldung.
    private func weckSchleife(nr: Int, start: Double, signale: Int, letztesSignal: Double, anSeit: Double?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !self.beendet, self.verbindungsZaehler == nr, self.sitzung == nil else { return }
            let jetzt = CACurrentMediaTime()
            let zustand = self.gewaehlterFund?.zustand
            if zustand == 1 {
                let seit = anSeit ?? jetzt
                if jetzt - seit >= 2.5 {
                    protokoll("Fernspiel: Konsole nach \(Int(jetzt - start)) s wach – verbinde")
                    self.verbindet = false
                    self.verbinde()
                } else {
                    self.weckSchleife(nr: nr, start: start, signale: signale, letztesSignal: letztesSignal, anSeit: seit)
                }
                return
            }
            if jetzt - start > 45 {
                self.verbindungsZaehler += 1
                self.verbindet = false
                let einstellung = self.konsolenTyp == "PS4"
                    ? "Settings → Power Save Settings → Features Available in Rest Mode"
                    : "Settings → System → Power Saving → Features Available in Rest Mode"
                let t = "Console didn’t wake up – is “Enable turning on from network” on? (\(einstellung))"
                protokoll("Fernspiel: Konsole nach 45 s nicht wach (\(signale) Wecksignal(e))")
                self.setzeStatus("Console didn’t wake up")
                self.phase = .fehler(t, schritt: 0)
                self.geaendert?()
                return
            }
            var s = signale, l = letztesSignal
            if jetzt - letztesSignal >= 10 && signale < 4 {
                guard self.wecken() else { self.verbindungsZaehler += 1; self.verbindet = false; self.geaendert?(); return }
                s += 1; l = jetzt
            }
            self.weckSchleife(nr: nr, start: start, signale: s, letztesSignal: l, anSeit: nil)
        }
    }

    private func starteSitzung(nr: Int, adresse: String, konsole k: PSKonsole, konto8: Data, video: PRVideo, holepunch: UnsafeMutableRawPointer?) {
        guard verbindungsZaehler == nr, !beendet, sitzung == nil else { if let hp = holepunch { pr_holepunch_ende(hp) }; return }
        let vcb: PRVideoCb = { daten, laenge, verloren, repariert, ctx in
            guard let s = PSFernspiel.kasten(ctx), let daten else { return }
            if verloren > 0 { s.verloren.add(Int(verloren), ordering: .relaxed) }
            if repariert { s.repariert.add(1, ordering: .relaxed) }
            if s.dekoder.empfange(daten, laenge) {
                let t = CACurrentMediaTime()
                if t > s.idrSperreBis, let ss = s.zeiger { s.idrSperreBis = t + 1; _ = pr_sitzung_idr(ss) }
            }
        }
        let tfcb: PRTonFormatCb = { kanaele, rate, ctx in
            guard let s = PSFernspiel.kasten(ctx), let f = s.fern else { return }
            f.tonKanaele.store(Int(kanaele), ordering: .relaxed)
            DispatchQueue.main.async { [weak f] in f?.tonFormat?(Int(kanaele), Int(rate)) }
        }
        let tcb: PRTonCb = { pcm, frames, ctx in
            guard let s = PSFernspiel.kasten(ctx), let pcm, let f = s.fern else { return }
            f.tonSenke?(pcm, Int(frames))
        }
        // Haptik (PCM int16 Stereo, 3 kHz): nur die Hüllkurve je Seite sammeln – der 30-ms-Takt macht daraus Rumble
        let hcb: PRHaptikCb = { daten, laenge, ctx in
            guard let s = PSFernspiel.kasten(ctx), let daten, laenge >= 4 else { return }
            let n = laenge / 4
            let roh = UnsafeRawPointer(daten)
            var sl = 0, sr = 0
            for i in 0..<n {
                sl += abs(Int(roh.loadUnaligned(fromByteOffset: i * 4, as: Int16.self)))
                sr += abs(Int(roh.loadUnaligned(fromByteOffset: i * 4 + 2, as: Int16.self)))
            }
            s.haptikL.add(sl / n, ordering: .relaxed); s.haptikR.add(sr / n, ordering: .relaxed); s.haptikN.add(1, ordering: .relaxed)
        }
        let ecb: PREreignisCb = { art, a, b, text, ctx in
            guard let s = PSFernspiel.kasten(ctx) else { return }
            let t = text.map { String(cString: $0) } ?? ""
            let nr = s.nr
            if Int(art) == Int(PR_EREIGNIS_TRIGGER) {
                // Rohdaten gleich hier lesen (der nächste Trigger-Wechsel überschreibt sie)
                var l = [UInt8](repeating: 0, count: 10), r = [UInt8](repeating: 0, count: 10)
                if let z = s.zeiger { pr_trigger_daten(z, &l, &r) }
                let ml = TriggerModus.aus(typ: UInt8(truncatingIfNeeded: a), daten: l), mr = TriggerModus.aus(typ: UInt8(truncatingIfNeeded: b), daten: r)
                DispatchQueue.main.async { s.fern?.trigger(nr: nr, ml, mr) }
                return
            }
            DispatchQueue.main.async { s.fern?.ereignis(nr: nr, Int(art), Int(a), Int(b), t) }
        }
        sitzungsNr += 1
        dekoder.zuruecksetzen(hevc: video.codec != 0)
        let kk = SitzungsKasten(self, nr: sitzungsNr, dekoder: dekoder)
        let ctx = Unmanaged.passRetained(kk)
        var e: Int32 = 0
        let s = k.registKey.withUnsafeBytes { rk in k.rpKey.withUnsafeBytes { mo in konto8.withUnsafeBytes { ko in
            adresse.withCString { adr in
                pr_sitzung_neu(adr, rk.bindMemory(to: UInt8.self).baseAddress, mo.bindMemory(to: UInt8.self).baseAddress, ko.bindMemory(to: UInt8.self).baseAddress,
                               k.ps5, video, holepunch, vcb, tfcb, tcb, hcb, ecb, ctx.toOpaque(), PSFernspiel.logCb, nil, &e)
            }
        } } }
        guard let s else {
            ctx.release()
            verbindet = false
            if let hp = holepunch { pr_holepunch_ende(hp) }
            setzeStatus("Connection not possible (\(String(cString: pr_fehlertext(e))))")
            phase = .fehler("Connection not possible (\(String(cString: pr_fehlertext(e))))", schritt: 1)
            return
        }
        kk.zeiger = s
        sitzung = s; kasten = kk; kastenCtx = ctx
        verlorenAlt = 0; repariertAlt = 0
        let c = FernController()
        c.touchHoehe = k.ps5 ? 1080 : 942
        c.zustand = { [weak self] z in
            guard let self, let ss = self.sitzung else { return }
            var z = z
            _ = pr_sitzung_controller(ss, &z)
        }
        c.bewegung = { [weak self] gx, gy, gz, ax, ay, az, us in
            guard let self, let ss = self.sitzung else { return }
            pr_sitzung_bewegung(ss, gx, gy, gz, ax, ay, az, us)
        }
        controller = c
        let st = pr_sitzung_start(s)
        if st != 0 {
            verbindet = false
            sitzungAbbauen()
            controller?.stoppe(); controller = nil
            setzeStatus("Connection won’t start (\(String(cString: pr_fehlertext(st))))")
            phase = .fehler("Connection won’t start (\(String(cString: pr_fehlertext(st))))", schritt: 1)
        }
        geaendert?()
    }

    /// 30-ms-Takt: gesammelte Haptik-Hüllkurve → Rumble (wie chiaki-ng: Mittel |a|·2 als 16 Bit, Schwelle 100)
    private func haptikTaktStarten() {
        haptikTakt?.invalidate()
        var aus = 0
        haptikTakt = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            guard let self, let k = self.kasten else { return }
            let n = k.haptikN.exchange(0, ordering: .relaxed)
            let sl = k.haptikL.exchange(0, ordering: .relaxed), sr = k.haptikR.exchange(0, ordering: .relaxed)
            guard self.haptikRumble > 0 else { return }
            guard n > 0 else {
                // kein Haptik-Paket mehr: nach ~60 ms ausklingen lassen
                aus += 1
                if aus == 2 { self.controller?.haptikRumble(0, 0) }
                return
            }
            aus = 0
            let faktor = [0.0, 0.5, 1.0, 2.0][self.haptikRumble]
            func stufe(_ summe: Int) -> Int {
                let staerke16 = summe / n * 2
                guard staerke16 > 100 else { return 0 }
                return max(2, min(255, Int(Double(staerke16) * faktor / 256)))
            }
            self.controller?.haptikRumble(stufe(sl), stufe(sr))
        }
    }

    private func trigger(nr: Int, _ links: TriggerModus, _ rechts: TriggerModus) {
        guard nr == kasten?.nr, adaptiveTrigger else { return }
        controller?.adaptiveTrigger(links, rechts)
    }

    private func ereignis(nr: Int, _ art: Int, _ a: Int, _ b: Int, _ text: String) {
        // Ereignisse einer alten (abgebauten oder ersetzten) Sitzung ignorieren
        guard nr == kasten?.nr else { return }
        if art == PR_EREIGNIS_RUMBLE { controller?.rumble(a, b); return }
        switch art {
        case PR_EREIGNIS_VERBUNDEN:
            verbunden = true; verbindet = false
            phase = .bild
            setzeStatus("Connected to \(gewaehlteKonsole?.name ?? konsolenTyp)")
            protokoll("Fernspiel: verbunden")
            meldung?("\(konsolenTyp) connected" + (controller?.name.map { " · Controller: \($0)" } ?? " · no controller on Mac"))
            haptikTaktStarten()
            verbundenGeaendert?(true)
        case PR_EREIGNIS_PIN:
            pinGefragt = true
            fragePIN(falsch: a == 1)
        case PR_EREIGNIS_ENDE:
            let warVerbunden = verbunden
            verbunden = false; verbindet = false; pinGefragt = false
            let grund = text.isEmpty ? "Connection ended" : text
            protokoll("Fernspiel: Ende – \(grund)\(b == 1 ? " (Fehler)" : "")")
            sitzungAbbauen()
            controller?.stoppe(); controller = nil
            // gerade geweckt: die Konsole nimmt Sitzungen oft erst ein paar Sekunden später an → bis zu 2× nach 5 s neu
            if !warVerbunden && weckenNoetig && b == 1 && weckWiederholungen < 2 && !beendet {
                weckWiederholungen += 1
                phase = .vorbereiten
                verbindet = true
                verbindungsZaehler += 1
                let n = verbindungsZaehler
                setzeStatus("Console is still starting up – trying again …")
                protokoll("Fernspiel: nach dem Wecken abgelehnt – neuer Versuch \(weckWiederholungen) in 5 s")
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self, !self.beendet, self.verbindungsZaehler == n, self.sitzung == nil else { return }
                    self.verbindet = false
                    self.verbinde()
                }
                break
            }
            if b == 1 || !warVerbunden { phase = .fehler(grund, schritt: warVerbunden ? 2 : 1) } else { phase = .bereit("Disconnected") }
            setzeStatus(b == 1 ? "Disconnected: \(grund)" : "Disconnected")
            if warVerbunden { verbundenGeaendert?(false) }
        case PR_EREIGNIS_LED:
            controller?.licht(a)
        case PR_EREIGNIS_GEKOPPELT:
            // unterwegs automatisch neu gekoppelt → Schlüssel übernehmen
            if let s = sitzung, var k = gewaehlteKonsole {
                var rk = [UInt8](repeating: 0, count: 16), rp = [UInt8](repeating: 0, count: 16)
                if pr_letzte_kopplung(s, &rk, &rp) {
                    k.registKey = Data(rk); k.rpKey = Data(rp)
                    konsolen.removeAll { $0.hostID == k.hostID }; konsolen.append(k); speichereKonsolen()
                }
            }
        case PR_EREIGNIS_SPITZNAME:
            protokoll("Fernspiel: Konsole heißt „\(text)“")
        default: break
        }
        geaendert?()
    }

    private func fragePIN(falsch: Bool) {
        let s0 = sitzung
        let a = NSAlert()
        a.messageText = falsch ? "Wrong PIN – please try again" : "Console Remote Play PIN"
        a.informativeText = "The \(konsolenTyp) is protected with a login PIN."
        let feld = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        a.accessoryView = feld
        a.window.initialFirstResponder = feld
        a.window.level = .floating
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        let ok = a.runModal() == .alertFirstButtonReturn
        // während des Dialogs getrennt oder neu verbunden → nichts mehr tun
        guard let s = sitzung, s == s0 else { return }
        if ok { _ = feld.stringValue.withCString { pr_sitzung_pin(s, $0) } } else { trenne() }
    }

    func trenne() {
        verbindungsZaehler += 1
        if let hp = holepunchLaufend { holepunchLaufend = nil; pr_holepunch_abbrechen(hp) }
        sitzungAbbauen()
        controller?.stoppe(); controller = nil
        let war = verbunden
        verbunden = false; verbindet = false; pinGefragt = false
        phase = .bereit(war ? "Disconnected" : nil)
        setzeStatus("Disconnected")
        if war { verbundenGeaendert?(false) }
    }

    func schlafenLegen() {
        if let s = sitzung { _ = pr_sitzung_schlafen(s) }
    }

    var bitrateGemessen: Double { sitzung.map { pr_sitzung_bitrate($0) } ?? 0 }
    /// Paketverlust in Prozent (Staukontrolle von Chiaki, 200-ms-Fenster, hier geglättet); nil = keine Sitzung
    private(set) var verlustProzent: Double?
    /// einmal je Sekunde (merkeMessung): Verlust nachführen
    func messeNetz() {
        guard let s = sitzung, verbunden else { verlustProzent = nil; return }
        let v = pr_sitzung_verlust(s)
        guard v >= 0 else { return }
        let p = min(100, v * 100)
        verlustProzent = verlustProzent.map { $0 + (p - $0) * 0.5 } ?? p
    }
    /// Dekodierzeit und Ankunfts-Jitter des eigenen Dekoders, Codec des Stroms
    var dekoderMessung: (dekodierMs: Double?, jitterMs: Double?) { dekoder.messung }
    var codecName: String { dekoder.hevc ? "HEVC" : "H.264" }
}

/// Hülle, um Swift-Werte durch C-Rückrufe zu reichen
final class Kasten<T> { var wert: T; init(_ w: T) { wert = w } }
