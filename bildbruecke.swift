// Bildbrücke Bypass → Bypass Studio (29.11.2026) – gemeinsamer Swift-Teil beider Apps (C-Teil: bildbruecke.h).
//
//   Bildweitergabe       Haken im Bildweg von `Aufnahme` (nach dem Anzeigen). Ohne Abnehmer kostet er je Bild eine atomare
//                        Abfrage. Bypass hängt dort den Anbieter an, Studio (eigene Quelle) seinen Kopierer.
//   BildbrueckeAnbieter  Bypass-Seite: sucht Studios Dienst, schickt hallo (Antwortport + Ton-Ring), Bilder als IOSurface-
//                        Mach-Port (nur beim ersten Auftreten), hält jeden Puffer bis „zurück“ (höchstens 50 ms, höchstens 2
//                        unterwegs), füllt alle 5 ms den Ton-Ring aus dem Mitschnitt. Kartenbesitz: freigeben/frei.
//   BrueckenAbsender     Kennungs-Prüfung des Absenders über das Audit-Token (beide Seiten).
//
// Nichts hier blockiert den Bildweg: der Haken legt nur eine Referenz ab und gibt an `q` weiter.
import Foundation
import CoreVideo
import CoreMedia
import IOSurface
import Security
import Synchronization

/// Haken in `Aufnahme.bildEmpfangen` – wird auf der Video-Warteschlange gerufen, direkt nach `video.bild(pb)`.
final class Bildweitergabe: @unchecked Sendable {
    private let aktiv = Atomic<Bool>(false)
    private let sperre = NSLock()
    /// Platz 0: Bypass Studio (bzw. Studios eigene Quelle), Platz 1: OBS-Erweiterung (30.11.)
    private var senken: [((CVPixelBuffer, CMTime) -> Void)?] = [nil, nil]
    /// Abnehmer setzen (nil = aus). Die Senke läuft auf der Video-Warteschlange: nur Referenz nehmen und weitergeben.
    func setzeSenke(_ s: ((CVPixelBuffer, CMTime) -> Void)?, platz: Int = 0) {
        sperre.lock(); senken[platz] = s; let an = senken.contains { $0 != nil }; sperre.unlock()
        aktiv.store(an, ordering: .releasing)
    }
    var istAktiv: Bool { aktiv.load(ordering: .relaxed) }
    @inline(__always) func bild(_ pb: CVPixelBuffer, _ pts: CMTime) {
        guard aktiv.load(ordering: .relaxed) else { return }
        sperre.lock(); let a = senken[0], b = senken[1]; sperre.unlock()
        a?(pb, pts); b?(pb, pts)
    }
}

/// Farbe eines Kartenpuffers aus Format und Anhängen (für bb_bild_info)
func brueckenFarbe(_ pb: CVPixelBuffer) -> (kurve: UInt8, primaer: UInt8, matrix: UInt8, begrenzt: UInt8) {
    let f = CVPixelBufferGetPixelFormatType(pb)
    let voll = [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange, kCVPixelFormatType_32BGRA].contains(f)
    func anh(_ k: CFString) -> String? { CVBufferCopyAttachment(pb, k, nil) as? String }
    let tf = anh(kCVImageBufferTransferFunctionKey), pr = anh(kCVImageBufferColorPrimariesKey), mx = anh(kCVImageBufferYCbCrMatrixKey)
    let kurve: Int = tf == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) ? BB_KURVE_PQ : (tf == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) ? BB_KURVE_HLG : BB_KURVE_SDR)
    let prim: Int = pr == (kCVImageBufferColorPrimaries_ITU_R_2020 as String) || kurve != BB_KURVE_SDR ? BB_PRIM_2020 : BB_PRIM_709
    let matrix: Int = mx == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) || (mx == nil && kurve != BB_KURVE_SDR) ? BB_MATRIX_2020
        : (mx == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) ? BB_MATRIX_601 : BB_MATRIX_709)
    return (UInt8(kurve), UInt8(prim), UInt8(matrix), voll ? 0 : 1)
}

enum BrueckenAbsender {
    /// gehört der Absender (Audit-Token aus dem Trailer) zu einer App mit dieser Kennung? (Code-Signatur geprüft, nicht nur die PID)
    static func pruefe(_ token: audit_token_t, kennung: String) -> Bool {
        var t = token
        let d = Data(bytes: &t, count: MemoryLayout<audit_token_t>.size)
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: d] as CFDictionary, [], &code) == errSecSuccess, let code else { return false }
        var req: SecRequirement?
        guard SecRequirementCreateWithString("identifier \"\(kennung)\"" as CFString, [], &req) == errSecSuccess, let req else { return false }
        return SecCodeCheckValidity(code, [], req) == errSecSuccess
    }
    /// eigene Signatur-Kennung (Selbsttest: Anbieter und Empfänger im selben Prozess)
    static var eigeneKennung: String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var st: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &st) == errSecSuccess, let st else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(st, [], &info) == errSecSuccess, let d = info as? [String: Any] else { return nil }
        return d[kSecCodeInfoIdentifier as String] as? String
    }
}

/// Bypass-Seite der Brücke. Alles läuft auf `q` (unter dem Bildweg), Empfang auf einem eigenen Faden.
final class BildbrueckeAnbieter: @unchecked Sendable {
    let q = DispatchQueue(label: "bypass.zuspiel", qos: .userInitiated)
    let weitergabe: Bildweitergabe
    /// Mitschnitt des Tonwegs (eigener Zeiger, der Tonweg merkt nichts) – auf `q` gerufen
    var tonLesen: ((inout (ring: ObjectIdentifier?, pos: Int)) -> (daten: [Float], rate: Double))?
    /// Kennung des Gegenübers (Studio); Selbsttest: eigene Kennung
    var partnerKennung = "local.bypass.studio"
    var dienstName = BB_DIENST
    /// Platz in der Bildweitergabe (0 Studio, 1 OBS-Erweiterung)
    var platz = 0
    /// Studio hat die Karte freigegeben (Antwort auf freigeben) – Hauptfaden
    var freiGemeldet: (() -> Void)?
    /// Verbindung endete (Studio beendet oder nicht mehr erreichbar) – Hauptfaden
    var getrennt: (() -> Void)?
    var protokolliere: (String) -> Void = { _ in }

    /// Quellart, Bildrate, Modus-Text für die Info (setzt Bypass vom Hauptfaden)
    private let infoSperre = NSLock()
    private var _quelle: UInt8 = UInt8(BB_QUELLE_MAC), _fps: Float = 60, _modus = ""
    func setzeQuelle(_ art: Int32, fps: Double, modus: String) {
        infoSperre.lock(); _quelle = UInt8(art); _fps = Float(fps); _modus = modus; infoSperre.unlock()
    }

    private let unterwegsZahl = Atomic<Int>(0)
    private var ziel: mach_port_t = 0
    private var antwort: mach_port_t = 0
    private var ringAdresse: mach_vm_address_t = 0
    private var ringEintrag: mach_port_t = 0
    private var ring: UnsafeMutablePointer<bb_ton_kopf>?
    private static let ringKapazitaet: UInt32 = 65536
    private var gesendet = Set<UInt32>()
    private var unterwegs: [UInt64: (pb: CVPixelBuffer, um: Double)] = [:]
    private var folge: UInt64 = 0
    private var tonZeiger: (ring: ObjectIdentifier?, pos: Int) = (nil, 0)
    private var takt: DispatchSourceTimer?
    private var empfangsFaden: Thread?
    /// je Verbindung eine eigene Nummer: ein alter Empfangsfaden endet auch, wenn sofort neu verbunden wird
    private let verbindung = Atomic<Int>(0)
    private(set) var verbunden = false
    private(set) var bilderGesendet = 0, bilderVerworfen = 0, zeitUeberschreitungen = 0

    init(weitergabe: Bildweitergabe) { self.weitergabe = weitergabe }

    /// Studios Dienst suchen und verbinden (auf `q`). fertig(true) = verbunden.
    func verbinde(versuche: Int = 10, _ fertig: @escaping (Bool) -> Void = { _ in }) {
        q.async {
            if self.verbunden { DispatchQueue.main.async { fertig(true) }; return }
            var z: mach_port_t = 0
            var k = kern_return_t(1)
            for i in 0..<max(1, versuche) {
                k = bb_suchen(self.dienstName, &z)
                if k == KERN_SUCCESS { break }
                if i < versuche - 1 { usleep(300_000) }
            }
            guard k == KERN_SUCCESS else {
                self.protokolliere("Studio-Brücke: Dienst nicht gefunden (\(k))")
                DispatchQueue.main.async { fertig(false) }; return
            }
            var a: mach_port_t = 0
            _ = bb_port_anlegen(&a)
            if self.ring == nil {
                let groesse = bb_ton_bytes(Self.ringKapazitaet)
                if bb_speicher_anlegen(groesse, &self.ringAdresse, &self.ringEintrag) == KERN_SUCCESS {
                    self.ring = UnsafeMutablePointer(bitPattern: UInt(self.ringAdresse))
                    bb_ton_kopf_anlegen(self.ring, 48000, Self.ringKapazitaet)
                }
            }
            let h = bb_senden(z, UInt32(BB_HALLO), bb_ton_bytes(Self.ringKapazitaet), a, mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND),
                              self.ringEintrag, mach_msg_type_name_t(MACH_MSG_TYPE_COPY_SEND), nil, 200)
            guard h == KERN_SUCCESS else {
                self.protokolliere("Studio-Brücke: hallo scheiterte (\(h))")
                bb_recht_freigeben(z); bb_port_freigeben(a)
                DispatchQueue.main.async { fertig(false) }; return
            }
            self.ziel = z; self.antwort = a
            self.gesendet.removeAll(); self.unterwegs.removeAll(); self.unterwegsZahl.store(0, ordering: .relaxed)
            self.verbunden = true
            let nr = self.verbindung.add(1, ordering: .relaxed).newValue
            self.starteEmpfang(port: a, nr: nr)
            self.starteTonTakt()
            self.weitergabe.setzeSenke({ [weak self] pb, pts in self?.bildAusDemBildweg(pb, pts) }, platz: self.platz)
            self.protokolliere("Studio-Brücke: verbunden")
            DispatchQueue.main.async { fertig(true) }
        }
    }

    /// Bypass endet oder Teilen aus: „ende“ senden (wenn `melden`) und alles lösen
    func trenne(melden: Bool, warten: Bool = false) {
        let arbeit = {
            guard self.verbunden else { return }
            self.weitergabe.setzeSenke(nil, platz: self.platz)
            if melden { _ = bb_senden(self.ziel, UInt32(BB_ENDE), 0, 0, 0, 0, 0, nil, 50) }
            self.aufraeumen()
        }
        if warten { q.sync(execute: arbeit) } else { q.async(execute: arbeit) }
    }

    /// Studio um die Karte bitten; fertig(true) = Studio hat „frei“ gemeldet, false = Frist abgelaufen / nicht verbunden (Hauptfaden)
    func freigebenAnfordern(frist: Double, _ fertig: @escaping (Bool) -> Void) {
        var erledigt = false
        let einmal: (Bool) -> Void = { ok in if !erledigt { erledigt = true; fertig(ok) } }
        freiGemeldet = { einmal(true) }
        q.async {
            guard self.verbunden, bb_senden(self.ziel, UInt32(BB_FREIGEBEN), 0, 0, 0, 0, 0, nil, 100) == KERN_SUCCESS else {
                DispatchQueue.main.async { einmal(false) }; return
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + frist) { einmal(false) }
    }

    // MARK: intern (alles auf q, außer bildAusDemBildweg)

    /// Video-Warteschlange: höchstens 2 unterwegs, sonst verwerfen (nur für Studio – Bypass zeigt das Bild ja schon)
    private func bildAusDemBildweg(_ pb: CVPixelBuffer, _ pts: CMTime) {
        if unterwegsZahl.load(ordering: .relaxed) >= 2 { bilderVerworfen &+= 1; return }
        unterwegsZahl.add(1, ordering: .relaxed)
        q.async { self.sende(pb, pts) }
    }

    private func sende(_ pb: CVPixelBuffer, _ pts: CMTime) {
        guard verbunden, let s = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { unterwegsZahl.subtract(1, ordering: .relaxed); return }
        alteFreigeben()
        let id = IOSurfaceGetID(s)
        folge &+= 1
        var info = bb_bild_info()
        info.folge = folge; info.surfaceID = id
        info.breite = UInt32(CVPixelBufferGetWidth(pb)); info.hoehe = UInt32(CVPixelBufferGetHeight(pb))
        info.format = CVPixelBufferGetPixelFormatType(pb)
        info.ptsWert = pts.value; info.ptsSkala = pts.timescale
        let farbe = brueckenFarbe(pb)
        info.kurve = farbe.kurve; info.primaer = farbe.primaer; info.matrix = farbe.matrix; info.begrenzt = farbe.begrenzt
        infoSperre.lock(); info.quelle = _quelle; info.fps = _fps; let modus = _modus; infoSperre.unlock()
        withUnsafeMutableBytes(of: &info.modus) { b in
            let u = Array(modus.utf8.prefix(31)); for (i, c) in u.enumerated() { b[i] = c }
        }
        if let m = CVBufferCopyAttachment(pb, kCVImageBufferMasteringDisplayColorVolumeKey, nil) as? Data, m.count == 24 {
            info.hatMastering = 1; _ = withUnsafeMutableBytes(of: &info.mastering) { b in m.copyBytes(to: b.bindMemory(to: UInt8.self)) }
        }
        if let c = CVBufferCopyAttachment(pb, kCVImageBufferContentLightLevelInfoKey, nil) as? Data, c.count == 4 {
            info.hatCLL = 1; _ = withUnsafeMutableBytes(of: &info.cll) { b in c.copyBytes(to: b.bindMemory(to: UInt8.self)) }
        }
        var port: mach_port_t = 0
        let neu = !gesendet.contains(id)
        if neu { port = IOSurfaceCreateMachPort(s) }
        let r = bb_senden(ziel, UInt32(BB_BILD), 0, port, mach_msg_type_name_t(MACH_MSG_TYPE_MOVE_SEND), 0, 0, &info, 0)
        if r == KERN_SUCCESS {
            if neu { gesendet.insert(id); if gesendet.count > 64 { gesendet.removeAll(); gesendet.insert(id) } }
            unterwegs[folge] = (pb, CACurrentMediaTime())
            bilderGesendet += 1
        } else {
            if neu && port != 0 { bb_recht_freigeben(port) }
            unterwegsZahl.subtract(1, ordering: .relaxed)
            bilderVerworfen += 1
            if r == MACH_SEND_INVALID_DEST { protokolliere("Studio-Brücke: Studio nicht mehr erreichbar"); aufraeumen() }
        }
    }

    /// Puffer, deren „zurück“ länger als 50 ms ausbleibt, trotzdem freigeben (Pool-Schutz)
    private func alteFreigeben() {
        guard !unterwegs.isEmpty else { return }
        let grenze = CACurrentMediaTime() - 0.05
        for (k, v) in unterwegs where v.um < grenze {
            unterwegs[k] = nil; unterwegsZahl.subtract(1, ordering: .relaxed); zeitUeberschreitungen += 1
        }
    }

    private func zurueck(_ f: UInt64) {
        if unterwegs.removeValue(forKey: f) != nil { unterwegsZahl.subtract(1, ordering: .relaxed) }
    }

    private func starteTonTakt() {
        takt?.cancel()
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 0.005, repeating: 0.005, leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.tonFuellen() }
        t.resume()
        takt = t
    }

    private func tonFuellen() {
        alteFreigeben()
        guard let ring, let lesen = tonLesen else { return }
        let (daten, rate) = lesen(&tonZeiger)
        if rate > 0 && abs(ring.pointee.rate - rate) > 0.5 { bb_ton_rate_setzen(ring, rate) }
        let n = daten.count / 2
        guard n > 0 else { return }
        daten.withUnsafeBufferPointer { b in
            var ab = 0
            let kap = Int(Self.ringKapazitaet)
            while ab < n {
                let st = min(n - ab, kap / 2)
                bb_ton_schreiben(ring, b.baseAddress! + ab * 2, UInt32(st), mach_absolute_time())
                ab += st
            }
        }
    }

    private func starteEmpfang(port: mach_port_t, nr: Int) {
        let t = Thread { [weak self] in
            let e = UnsafeMutablePointer<bb_empfang>.allocate(capacity: 1)
            defer { e.deallocate(); bb_port_freigeben(port) }
            while let s = self, s.verbindung.load(ordering: .relaxed) == nr {
                let r = bb_empfangen(port, e, 250)
                guard r == KERN_SUCCESS else { continue }
                let n = e.pointee.n
                // nur Nachrichten von Studio (Audit-Token + Signatur-Kennung); zurück/neu sind harmlos und häufig
                if n.art != UInt32(BB_ZURUECK), n.art != UInt32(BB_NEU), !BrueckenAbsender.pruefe(bb_absender_token(e), kennung: s.partnerKennung) {
                    s.protokolliere("\(s.dienstName): Nachricht von fremdem Absender (PID \(bb_absender_pid(e))) verworfen"); continue
                }
                switch Int(n.art) {
                case BB_ZURUECK: let f = n.wert; s.q.async { s.zurueck(f) }
                case BB_NEU: let id = UInt32(truncatingIfNeeded: n.wert); s.q.async { s.gesendet.remove(id) }
                case BB_FREI: DispatchQueue.main.async { s.freiGemeldet?(); s.freiGemeldet = nil }
                case BB_WILLKOMMEN: s.protokolliere("Studio-Brücke: Studio hat angenommen" + (n.wert == 1 ? " (hielt eigene Quelle)" : ""))
                case BB_TSCHUESS:
                    s.protokolliere("Studio-Brücke: Studio beendet")
                    s.q.async { s.aufraeumen() }
                default: break
                }
            }
        }
        t.name = "Studio-Brücke Empfang"; t.qualityOfService = QualityOfService.userInitiated
        empfangsFaden = t
        t.start()
    }

    /// auf q
    private func aufraeumen() {
        guard verbunden else { return }
        verbunden = false
        weitergabe.setzeSenke(nil, platz: platz)
        takt?.cancel(); takt = nil
        verbindung.add(1, ordering: .relaxed)
        empfangsFaden = nil   // gibt beim Ende seinen Port selbst frei
        bb_recht_freigeben(ziel); ziel = 0; antwort = 0
        unterwegs.removeAll(); unterwegsZahl.store(0, ordering: .relaxed); gesendet.removeAll()
        tonZeiger = (nil, 0)
        protokolliere("Studio-Brücke: getrennt (gesendet \(bilderGesendet), verworfen \(bilderVerworfen), Zeitgrenze \(zeitUeberschreitungen))")
        DispatchQueue.main.async { self.getrennt?() }
    }

    deinit {
        if ringAdresse != 0 { bb_speicher_freigeben(ringAdresse, bb_ton_bytes(Self.ringKapazitaet)) }
        bb_recht_freigeben(ringEintrag)
    }
}
