//  xboxdekoder.swift – Bypass
//  2.12.: eigener H.264-Decoder für Xbox Remote Play (WebRTC).
//  Anlass: auf einem fremden Mac (M5 Pro) lief Xbox Remote Play mit Ton, aber ohne Bild. WebRTCs eigener H.264-Decoder
//  (VideoToolbox intern) ist eine Blackbox ohne Protokoll und ohne Rückfall – hier dekodiert Bypass selbst:
//  Annex B → SPS/PPS sammeln → CMVideoFormatDescription → VTDecompressionSession (Hardware Pflicht → Hardware bevorzugt →
//  Software → ohne Vorgabe), Ausgabe 420v mit IOSurface (Metal-tauglich), jeder Schritt mit Zeile im Protokoll.
//  Abschaltbar: defaults write local.zockfenster xboxWebRTCDekoder -bool true → wieder WebRTC-Standard.
//  Geprüft mit --xbox-dekoder-test (ohne Netz, ohne Oberfläche).

import Foundation
import CoreMedia
import CoreVideo
import VideoToolbox
import WebRTC

/// Wahl des Xbox-Video-Decoders (für beide Xbox-Fabriken)
enum XboxDekoderWahl {
    /// true = WebRTC-Standard-Decoder (Notweg, nur per defaults write)
    static var webrtcStandard: Bool { UserDefaults.standard.bool(forKey: "xboxWebRTCDekoder") }
    static func fabrik() -> RTCVideoDecoderFactory {
        if webrtcStandard {
            protokoll("Xbox-Bild: Decoder = WebRTC-Standard (Schalter xboxWebRTCDekoder)")
            return RTCDefaultVideoDecoderFactory()
        }
        protokoll("Xbox-Bild: Decoder = eigener H.264-Decoder (VideoToolbox, Bypass); andere Codecs WebRTC-Standard")
        return XboxDekoderFabrik()
    }
}

/// H.264 → eigener Decoder, alles andere wie RTCDefaultVideoDecoderFactory
final class XboxDekoderFabrik: NSObject, RTCVideoDecoderFactory {
    private let standard = RTCDefaultVideoDecoderFactory()
    func createDecoder(_ info: RTCVideoCodecInfo) -> RTCVideoDecoder? {
        if info.name.caseInsensitiveCompare(kRTCVideoCodecH264Name) == .orderedSame { return XboxH264Dekoder() }
        return standard.createDecoder(info)
    }
    /// 2.12. (Abgleich mit play.xbox.com): der offizielle Client bietet auf dem Mac zuerst H.264 Main (4d…) an. WebRTCs
    /// Standard-Fabrik kennt auf macOS nur 640c1f/42e01f – unser VideoToolbox-Decoder kann Main, also hier ergänzen.
    func supportedCodecs() -> [RTCVideoCodecInfo] {
        var liste = standard.supportedCodecs()
        let hatMain = liste.contains { $0.name == kRTCVideoCodecH264Name && ($0.parameters["profile-level-id"] ?? "").lowercased().hasPrefix("4d") }
        if !hatMain {
            let main = RTCVideoCodecInfo(name: kRTCVideoCodecH264Name,
                                         parameters: ["profile-level-id": "4d001f", "level-asymmetry-allowed": "1", "packetization-mode": "1"])
            liste.insert(main, at: 0)
        }
        return liste
    }
}

/// Eigener H.264-Decoder (RTCVideoDecoder). WebRTC ruft decode auf seinem Decoder-Faden; alles hinter `sperre`.
/// Der VideoToolbox-Rückruf nimmt `sperre` NICHT (er kann während DecodeFrame laufen), nur `zaehlSperre`.
final class XboxH264Dekoder: NSObject, RTCVideoDecoder {
    // Rückgabecodes wie WebRTC (modules/video_coding/include/video_error_codes.h)
    static let codeOK = 0
    /// WEBRTC_VIDEO_CODEC_ERROR: WebRTC fordert daraufhin einen Keyframe an
    static let codeFehler = -1
    static let codeNichtBereit = -7

    /// nur für --xbox-dekoder-test: Startstufe (2 = Software erzwingen) und „Hardware liefert kein Bild“ nachstellen
    static var testStartStufe = 0
    static var testHardwareStumm = false
    /// nur für den Test: Protokollzeilen zusätzlich ausgeben
    static var testMeldung: ((String) -> Void)?

    private static let stufenName = ["Hardware Pflicht", "Hardware bevorzugt", "Software", "ohne Vorgabe"]

    private let sperre = NSLock()
    private var rueckruf: RTCVideoDecoderCallback?
    private var sps: Data?, pps: Data?
    private var beschreibung: CMVideoFormatDescription?
    private var sitzung: VTDecompressionSession?
    private var stufe = XboxH264Dekoder.testStartStufe
    private var eingang = 0, eingangSeitSitzung = 0, fehler = 0, fehlerSeitSitzung = 0
    private var ohneFormatGemeldet = false
    /// nutzt die laufende Sitzung Hardware? (nil = unbekannt)
    private(set) var hardware: Bool?

    // vom VideoToolbox-Rückruf geschrieben
    private let zaehlSperre = NSLock()
    private var _bilder = 0, _bilderSeitSitzung = 0, _rueckFehler = 0
    private var erstesBildGemeldet = false

    var bilder: Int { zaehlSperre.lock(); defer { zaehlSperre.unlock() }; return _bilder }
    var aktuelleStufe: Int { sperre.lock(); defer { sperre.unlock() }; return stufe }

    /// Begleiter je Bild (über frameRefcon): Zeitstempel + Callback
    private final class Kontext {
        let rtp: UInt32
        let rueckruf: RTCVideoDecoderCallback
        var erledigt = false
        init(rtp: UInt32, rueckruf: @escaping RTCVideoDecoderCallback) { self.rtp = rtp; self.rueckruf = rueckruf }
    }

    private static func meld(_ t: String) { protokoll(t); testMeldung?(t) }

    /// 2.12. Prüfung: erst ausstehende Bilder abwarten – der Rückruf hält `self` nur unretained
    deinit { if let s = sitzung { VTDecompressionSessionWaitForAsynchronousFrames(s); VTDecompressionSessionInvalidate(s) } }

    // MARK: RTCVideoDecoder

    func setCallback(_ callback: @escaping RTCVideoDecoderCallback) {
        sperre.lock(); rueckruf = callback; sperre.unlock()
    }

    func startDecode(withNumberOfCores numberOfCores: Int32) -> Int {
        XboxH264Dekoder.meld("Xbox-Bild: eigener H.264-Decoder gestartet (Stufe \(XboxH264Dekoder.stufenName[aktuelleStufe]))")
        return XboxH264Dekoder.codeOK
    }

    func release() -> Int {
        sperre.lock()
        if let s = sitzung { VTDecompressionSessionWaitForAsynchronousFrames(s); VTDecompressionSessionInvalidate(s) }
        sitzung = nil; beschreibung = nil; sps = nil; pps = nil
        let e = eingang, f = fehler
        sperre.unlock()
        XboxH264Dekoder.meld("Xbox-Bild: eigener Decoder beendet – \(bilder) Bilder aus \(e) Eingängen, \(f) Fehler")
        return XboxH264Dekoder.codeOK
    }

    func implementationName() -> String { "Bypass-VideoToolbox-H264" }

    func decode(_ encodedImage: RTCEncodedImage, missingFrames: Bool, codecSpecificInfo info: RTCCodecSpecificInfo?, renderTimeMs: Int64) -> Int {
        sperre.lock(); defer { sperre.unlock() }
        guard let rueckruf else { return XboxH264Dekoder.codeNichtBereit }
        eingang += 1
        let daten = encodedImage.buffer
        let rtp = encodedImage.timeStamp
        return daten.withUnsafeBytes { roh -> Int in
            guard let p = roh.bindMemory(to: UInt8.self).baseAddress, roh.count > 4 else { return zaehleFehler("leeres Bild") }
            return dekodiere(p, roh.count, rtp: rtp, rueckruf: rueckruf)
        }
    }

    /// testet nur: auf ausstehende Bilder warten
    func warten() {
        sperre.lock(); if let s = sitzung { VTDecompressionSessionWaitForAsynchronousFrames(s) }; sperre.unlock()
    }

    // MARK: Entschlüsseln (unter sperre)

    private func dekodiere(_ p: UnsafePointer<UInt8>, _ n: Int, rtp: UInt32, rueckruf: @escaping RTCVideoDecoderCallback) -> Int {
        // Annex B zerlegen (Startcodes 00 00 01 / 00 00 00 01)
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
        if nals.isEmpty { return zaehleFehler("kein Annex-B-Startcode") }
        var nutz: [(Int, Int)] = []
        var neueParameter = false
        for (s, l) in nals where l > 0 {
            let typ = Int(p[s] & 0x1f)
            switch typ {
            case 7: let d = Data(bytes: p + s, count: l); if sps != d { sps = d; neueParameter = true }
            case 8: let d = Data(bytes: p + s, count: l); if pps != d { pps = d; neueParameter = true }
            case 9, 12: break   // Zugriffseinheit-Trenner, Füllbytes: VideoToolbox braucht sie nicht
            default: nutz.append((s, l))
            }
        }
        if neueParameter || beschreibung == nil || sitzung == nil { baueSitzung() }
        guard let fd = beschreibung, let vt = sitzung else {
            if !ohneFormatGemeldet { ohneFormatGemeldet = true; XboxH264Dekoder.meld("Xbox-Bild: noch kein Bildformat (SPS/PPS fehlt) – Keyframe angefordert") }
            fehler += 1
            return XboxH264Dekoder.codeFehler
        }
        if nutz.isEmpty { return XboxH264Dekoder.codeOK }   // nur Parameter
        // AVCC: je NAL 4 Byte Länge (big endian) + Daten
        let gesamt = nutz.reduce(0) { $0 + 4 + $1.1 }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: gesamt, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: gesamt, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block else { return zaehleFehler("kein Speicher") }
        var ort = 0
        for (s, l) in nutz {
            var laenge = UInt32(l).bigEndian
            _ = withUnsafeBytes(of: &laenge) { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: ort, dataLength: 4) }
            CMBlockBufferReplaceDataBytes(with: p + s, blockBuffer: block, offsetIntoDestination: ort + 4, dataLength: l)
            ort += 4 + l
        }
        var sb: CMSampleBuffer?
        var groesse = gesamt
        var zeit = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: CMTimeValue(rtp), timescale: 90_000), decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: fd, sampleCount: 1, sampleTimingEntryCount: 1,
                                        sampleTimingArray: &zeit, sampleSizeEntryCount: 1, sampleSizeArray: &groesse, sampleBufferOut: &sb) == noErr,
              let sb else { return zaehleFehler("Sample nicht gebaut") }
        eingangSeitSitzung += 1
        zaehlSperre.lock(); let rueckVorher = _rueckFehler; zaehlSperre.unlock()
        let k = Kontext(rtp: rtp, rueckruf: rueckruf)
        let ref = Unmanaged.passRetained(k).toOpaque()
        let st = VTDecompressionSessionDecodeFrame(vt, sampleBuffer: sb, flags: [], frameRefcon: ref, infoFlagsOut: nil)
        if st != noErr {
            // Kontext bleibt absichtlich liegen, falls der Rückruf nicht kam (sicher statt doppelt freigegeben; winzig)
            if st == kVTInvalidSessionErr || st == kVTVideoDecoderMalfunctionErr {
                VTDecompressionSessionInvalidate(vt); sitzung = nil
            }
            let r = zaehleFehler("DecodeFrame \(st)")
            _ = pruefeRueckfall()
            return r
        }
        zaehlSperre.lock(); let rueckNeu = _rueckFehler > rueckVorher; zaehlSperre.unlock()
        if rueckNeu {
            fehler += 1; fehlerSeitSitzung += 1
            _ = pruefeRueckfall()
            return XboxH264Dekoder.codeFehler
        }
        // nach einem Rückfall braucht die neue Sitzung einen Keyframe
        return pruefeRueckfall() ? XboxH264Dekoder.codeFehler : XboxH264Dekoder.codeOK
    }

    private func zaehleFehler(_ grund: String) -> Int {
        fehler += 1; fehlerSeitSitzung += 1
        if fehler <= 3 || fehler % 100 == 0 { XboxH264Dekoder.meld("Xbox-Bild: Fehler Nr. \(fehler): \(grund) (Stufe \(XboxH264Dekoder.stufenName[stufe]), \(bilder) Bilder bisher)") }
        return XboxH264Dekoder.codeFehler
    }

    /// kommt mit dieser Stufe kein Bild (Fehler oder Stille), direkt auf Software wechseln (danach: ohne Vorgabe)
    @discardableResult
    private func pruefeRueckfall() -> Bool {
        guard stufe < 3 else { return false }
        zaehlSperre.lock(); let bilderHier = _bilderSeitSitzung; zaehlSperre.unlock()
        guard bilderHier == 0, fehlerSeitSitzung >= 8 || eingangSeitSitzung >= 90 else { return false }
        let alt = stufe
        stufe = max(stufe + 1, 2)
        XboxH264Dekoder.meld("Xbox-Bild: Rückfall \(XboxH264Dekoder.stufenName[alt]) → \(XboxH264Dekoder.stufenName[stufe]) (kein Bild nach \(eingangSeitSitzung) Eingängen, \(fehlerSeitSitzung) Fehlern) – Keyframe angefordert")
        if let s = sitzung { VTDecompressionSessionWaitForAsynchronousFrames(s); VTDecompressionSessionInvalidate(s) }
        sitzung = nil
        baueSitzung()
        return true
    }

    private func baueSitzung() {
        guard let sps, let pps else { return }
        var fd: CMVideoFormatDescription?
        var st: OSStatus = -1
        sps.withUnsafeBytes { a in
            pps.withUnsafeBytes { b in
                let zeiger: [UnsafePointer<UInt8>] = [a.bindMemory(to: UInt8.self).baseAddress!, b.bindMemory(to: UInt8.self).baseAddress!]
                let groessen = [sps.count, pps.count]
                st = CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2, parameterSetPointers: zeiger,
                                                                         parameterSetSizes: groessen, nalUnitHeaderLength: 4, formatDescriptionOut: &fd)
            }
        }
        guard st == noErr, let fd else { _ = zaehleFehler("SPS/PPS nicht lesbar (\(st))"); return }
        if let alt = beschreibung, let s = sitzung {
            if CMFormatDescriptionEqual(alt, otherFormatDescription: fd) { return }
            if VTDecompressionSessionCanAcceptFormatDescription(s, formatDescription: fd) { beschreibung = fd; return }
        }
        beschreibung = fd
        if let s = sitzung { VTDecompressionSessionWaitForAsynchronousFrames(s); VTDecompressionSessionInvalidate(s); sitzung = nil }
        let attr: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                   kCVPixelBufferMetalCompatibilityKey as String: true,
                                   kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        var rueck = VTDecompressionOutputCallbackRecord(decompressionOutputCallback: { selbst, kref, status, _, bild, _, _ in
            guard let selbst, let kref else { return }
            let d = Unmanaged<XboxH264Dekoder>.fromOpaque(selbst).takeUnretainedValue()
            let k = Unmanaged<Kontext>.fromOpaque(kref).takeRetainedValue()
            k.erledigt = true
            d.ausgabe(status: status, bild: bild, k)
        }, decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque())
        let dim = CMVideoFormatDescriptionGetDimensions(fd)
        var s: VTDecompressionSession?
        var e: OSStatus = -1
        while stufe <= 3 {
            let spez: CFDictionary?
            switch stufe {
            case 0: spez = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder as String: true] as CFDictionary
            case 1: spez = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder as String: true] as CFDictionary
            case 2: spez = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder as String: false,
                            kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder as String: false] as CFDictionary
            default: spez = nil
            }
            e = VTDecompressionSessionCreate(allocator: nil, formatDescription: fd, decoderSpecification: spez,
                                             imageBufferAttributes: attr as CFDictionary, outputCallback: &rueck, decompressionSessionOut: &s)
            if e == noErr, s != nil { break }
            XboxH264Dekoder.meld("Xbox-Bild: Decoder startet nicht mit \(XboxH264Dekoder.stufenName[stufe]) (\(e))" + (stufe < 3 ? " – nächste Stufe" : ""))
            s = nil
            stufe += 1
        }
        guard let s else { stufe = 3; _ = zaehleFehler("keine Decoder-Sitzung (\(e))"); return }
        VTSessionSetProperty(s, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        var hw: Unmanaged<CFTypeRef>?
        let hwSt = withUnsafeMutablePointer(to: &hw) {
            VTSessionCopyProperty(s, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder, allocator: nil, valueOut: UnsafeMutableRawPointer($0))
        }
        if hwSt == noErr, let b = hw?.takeRetainedValue() as? Bool { hardware = b }
        else { hardware = stufe == 2 ? false : nil }   // Software-Decoder kennen die Eigenschaft nicht
        sitzung = s
        eingangSeitSitzung = 0; fehlerSeitSitzung = 0
        zaehlSperre.lock(); _bilderSeitSitzung = 0; zaehlSperre.unlock()
        let hwText = hardware.map { $0 ? "Hardware" : "Software" } ?? "unbekannt"
        XboxH264Dekoder.meld("Xbox-Bild: H.264 \(dim.width)×\(dim.height), Sitzung \(XboxH264Dekoder.stufenName[stufe]) → \(hwText), Ausgabe 420v/IOSurface")
    }

    /// VideoToolbox-Rückruf (ohne `sperre`)
    private func ausgabe(status: OSStatus, bild: CVImageBuffer?, _ k: Kontext) {
        // 2.12. Prüfung: noErr ohne Bild = von VideoToolbox verworfen (kein Defekt) → kein Fehler, keine Keyframe-Flut
        if status == noErr && bild == nil { return }
        guard status == noErr, let bild else {
            zaehlSperre.lock(); _rueckFehler += 1; let n = _rueckFehler; zaehlSperre.unlock()
            if n <= 3 || n % 100 == 0 { XboxH264Dekoder.meld("Xbox-Bild: Bild nicht entschlüsselt (\(status)), Rückruf-Fehler Nr. \(n)") }
            return
        }
        if XboxH264Dekoder.testHardwareStumm && hardware != false && stufe < 2 { return }   // nur Test: „Hardware liefert nichts“
        zaehlSperre.lock()
        _bilder += 1; _bilderSeitSitzung += 1
        let erstes = !erstesBildGemeldet; erstesBildGemeldet = true
        zaehlSperre.unlock()
        if erstes {
            let w = CVPixelBufferGetWidth(bild), h = CVPixelBufferGetHeight(bild)
            let f = CVPixelBufferGetPixelFormatType(bild)
            let fText = String(bytes: [24, 16, 8, 0].map { UInt8((f >> $0) & 0xff) }, encoding: .ascii) ?? "\(f)"
            XboxH264Dekoder.meld("Xbox-Bild: erstes Bild \(w)×\(h) \(fText)" + (CVPixelBufferGetIOSurface(bild) != nil ? " IOSurface" : " ohne IOSurface")
                                 + " (" + (hardware.map { $0 ? "Hardware" : "Software" } ?? "?") + ")")
        }
        let rahmen = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: bild), rotation: ._0,
                                   timeStampNs: Int64(k.rtp) * 1_000_000_000 / 90_000)
        rahmen.timeStamp = Int32(bitPattern: k.rtp)
        k.rueckruf(rahmen)
    }
}

// MARK: - Selbsttest --xbox-dekoder-test (ohne Netz, ohne Oberfläche)

/// erzeugt mit VTCompressionSession einen H.264-Strom (Testmuster), verpackt ihn als Annex B in RTCEncodedImage und
/// schickt ihn durch XboxH264Dekoder: normal (Hardware), mit erzwungener Software und mit „Hardware stumm“ (Rückfall)
func xboxDekoderTestLaufen() -> Bool {
    setvbuf(stdout, nil, _IOLBF, 0)
    var ok = true
    func pruefe(_ b: Bool, _ t: String) { print((b ? "OK    " : "FEHLER ") + t); if !b { ok = false } }
    XboxH264Dekoder.testMeldung = { print("  · " + $0) }
    let w = 1280, h = 720, anzahl = 120
    let hell: UInt8 = 200, dunkel: UInt8 = 40

    // Testmuster: linke Hälfte hell, rechte dunkel, wandernder Balken in der Mitte (damit sich jedes Bild ändert)
    func muster(_ i: Int) -> CVPixelBuffer {
        var neu: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]] as CFDictionary, &neu)
        let pb = neu!
        CVPixelBufferLockBaseAddress(pb, [])
        let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self), ys = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let uv = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.assumingMemoryBound(to: UInt8.self), uvs = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        let balken = 520 + (i * 4) % 220
        for z in 0..<h { for s in 0..<w { y[z * ys + s] = (s >= balken && s < balken + 16) ? 128 : (s < w / 2 ? hell : dunkel) } }
        for z in 0..<h / 2 { memset(uv + z * uvs, 128, w) }
        CVPixelBufferUnlockBaseAddress(pb, [])
        return pb
    }

    // H.264 erzeugen → [(Annex B, Keyframe?)]
    func strom(keyframeAlle: Int?) -> [(Data, Bool)] {
        var enc: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
                                         imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
                                         compressionSessionOut: &enc) == noErr, let enc else { return [] }
        VTSessionSetProperty(enc, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(enc, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(enc, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        VTSessionSetProperty(enc, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 10_000 as CFNumber)
        VTSessionSetProperty(enc, key: kVTCompressionPropertyKey_AverageBitRate, value: 8_000_000 as CFNumber)
        VTCompressionSessionPrepareToEncodeFrames(enc)
        var aus: [(Data, Bool)] = []
        let s = NSLock()
        for i in 0..<anzahl {
            let key = i == 0 || (keyframeAlle.map { i % $0 == 0 } ?? false)
            let eig: CFDictionary? = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary : nil
            VTCompressionSessionEncodeFrame(enc, imageBuffer: muster(i), presentationTimeStamp: CMTime(value: CMTimeValue(i), timescale: 60), duration: .invalid,
                                            frameProperties: eig, infoFlagsOut: nil) { st, _, sb in
                guard st == noErr, let sb, let bb = CMSampleBufferGetDataBuffer(sb), let fd = CMSampleBufferGetFormatDescription(sb) else { return }
                var istKey = true
                if let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]], let e = a.first,
                   (e[kCMSampleAttachmentKey_NotSync] as? Bool) == true { istKey = false }
                var annexB = Data()
                let start: [UInt8] = [0, 0, 0, 1]
                if istKey {
                    for idx in 0..<2 {
                        var ptr: UnsafePointer<UInt8>?; var len = 0
                        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: idx, parameterSetPointerOut: &ptr, parameterSetSizeOut: &len,
                                                                           parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                        if let ptr { annexB.append(contentsOf: start); annexB.append(ptr, count: len) }
                    }
                }
                let n = CMBlockBufferGetDataLength(bb)
                var roh = [UInt8](repeating: 0, count: n)
                CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: n, destination: &roh)
                var o = 0
                while o + 4 <= n {
                    let l = Int(roh[o]) << 24 | Int(roh[o + 1]) << 16 | Int(roh[o + 2]) << 8 | Int(roh[o + 3])
                    o += 4
                    guard l > 0, o + l <= n else { break }
                    annexB.append(contentsOf: start); annexB.append(contentsOf: roh[o..<o + l]); o += l
                }
                s.lock(); aus.append((annexB, istKey)); s.unlock()
            }
        }
        VTCompressionSessionCompleteFrames(enc, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(enc)
        return aus
    }

    func bild(_ d: Data, key: Bool, nr: Int) -> RTCEncodedImage {
        let e = RTCEncodedImage()
        e.buffer = d
        e.encodedWidth = Int32(w); e.encodedHeight = Int32(h)
        e.timeStamp = UInt32(nr * 1500)   // 90 kHz bei 60 fps
        e.frameType = key ? .videoFrameKey : .videoFrameDelta
        return e
    }

    func mittel(_ pb: CVPixelBuffer, x0: Int, x1: Int, y0: Int, y1: Int) -> Double {
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let b = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self), bpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        var s = 0
        for z in y0..<y1 { for x in x0..<x1 { s += Int(b[z * bpr + x]) } }
        return Double(s) / Double((x1 - x0) * (y1 - y0))
    }

    let a = strom(keyframeAlle: nil)
    pruefe(a.count == anzahl && a.first?.1 == true && a.dropFirst().allSatisfy { !$0.1 }, "H.264-Strom erzeugt: \(a.count) Bilder, Keyframe nur am Anfang, \(a.reduce(0) { $0 + $1.0.count } / 1024) KB")
    guard a.count == anzahl else { print("XBOX-DEKODER FEHLER – kein Teststrom"); return false }

    // Fabrik
    let fab = XboxDekoderFabrik()
    pruefe(fab.createDecoder(RTCVideoCodecInfo(name: kRTCVideoCodecH264Name)) is XboxH264Dekoder, "Fabrik: H264 → eigener Decoder")
    let vp8 = fab.createDecoder(RTCVideoCodecInfo(name: "VP8"))
    pruefe(vp8 != nil && !(vp8 is XboxH264Dekoder), "Fabrik: VP8 → WebRTC-Standard (\(vp8?.implementationName() ?? "nil"))")
    let std = RTCDefaultVideoDecoderFactory().supportedCodecs().map { $0.name + "/" + ($0.parameters["profile-level-id"] ?? "") }
    let eig = fab.supportedCodecs().map { $0.name + "/" + ($0.parameters["profile-level-id"] ?? "") }
    pruefe(Set(std).isSubset(of: Set(eig)) && eig.first?.lowercased().hasPrefix("h264/4d") == true,
           "Fabrik: Standard-Codecs + H.264 Main zuerst (\(eig.joined(separator: ", ")))")

    var zusammenfassung: [String] = []
    /// ein Durchgang: (Bilder, hardware?)
    func durchgang(_ name: String, startStufe: Int, stumm: Bool, strom s: [(Data, Bool)], wartenAufKey: Bool) {
        print("— \(name)")
        XboxH264Dekoder.testStartStufe = startStufe
        XboxH264Dekoder.testHardwareStumm = stumm
        defer { XboxH264Dekoder.testStartStufe = 0; XboxH264Dekoder.testHardwareStumm = false }
        let d = XboxH264Dekoder()
        let sperre = NSLock()
        var raus: [RTCVideoFrame] = []
        pruefe(d.decode(bild(s[1].0, key: false, nr: 1), missingFrames: false, codecSpecificInfo: nil, renderTimeMs: 0) == XboxH264Dekoder.codeNichtBereit,
               "\(name): ohne Callback → nicht bereit (-7)")
        d.setCallback { f in sperre.lock(); raus.append(f); sperre.unlock() }
        _ = d.startDecode(withNumberOfCores: 4)
        pruefe(d.decode(bild(s[1].0, key: false, nr: 1), missingFrames: false, codecSpecificInfo: nil, renderTimeMs: 0) == XboxH264Dekoder.codeFehler,
               "\(name): Delta vor dem Keyframe → Fehler (-1, Keyframe-Anforderung)")
        var codes: [Int] = []
        var gesendet: [UInt32] = []
        var warte = false
        for (nr, (daten, key)) in s.enumerated() {
            if warte && !key { continue }      // wie WebRTC: nach Keyframe-Anforderung bis zum nächsten Keyframe
            warte = false
            let e = bild(daten, key: key, nr: nr)
            let c = d.decode(e, missingFrames: false, codecSpecificInfo: nil, renderTimeMs: 0)
            codes.append(c)
            if c == XboxH264Dekoder.codeOK { gesendet.append(e.timeStamp) } else if wartenAufKey { warte = true }
        }
        d.warten()
        sperre.lock(); let fertig = raus; sperre.unlock()
        let hwText = d.hardware.map { $0 ? "Hardware" : "Software" } ?? "?"
        if stumm {
            pruefe(d.aktuelleStufe >= 2, "\(name): Rückfall auf Software ausgelöst (Stufe \(d.aktuelleStufe))")
            pruefe(fertig.count >= 20 && d.hardware != true, "\(name): danach kommen Bilder (\(fertig.count), \(hwText))")
        } else {
            pruefe(codes.allSatisfy { $0 == XboxH264Dekoder.codeOK }, "\(name): alle \(codes.count) decode-Aufrufe OK (0)")
            pruefe(fertig.count == anzahl, "\(name): \(fertig.count)/\(anzahl) Bilder heraus (\(hwText))")
        }
        guard let erst = fertig.first, let letzt = fertig.last,
              let pe = (erst.buffer as? RTCCVPixelBuffer)?.pixelBuffer, let pl = (letzt.buffer as? RTCCVPixelBuffer)?.pixelBuffer else {
            pruefe(false, "\(name): keine RTCCVPixelBuffer-Bilder"); return
        }
        pruefe(fertig.allSatisfy { $0.width == Int32(w) && $0.height == Int32(h) && $0.rotation == ._0 }, "\(name): Größe \(w)×\(h), Drehung 0")
        let formate = Set(fertig.compactMap { ($0.buffer as? RTCCVPixelBuffer).map { CVPixelBufferGetPixelFormatType($0.pixelBuffer) } })
        pruefe(formate == [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange], "\(name): Format 420v (8 Bit video range)")
        pruefe(CVPixelBufferGetIOSurface(pe) != nil && CVPixelBufferGetIOSurface(pl) != nil, "\(name): mit IOSurface")
        if !stumm {
            pruefe(fertig.map { UInt32(bitPattern: $0.timeStamp) } == gesendet, "\(name): RTP-Zeitstempel in Reihenfolge übernommen")
            pruefe(fertig.allSatisfy { $0.timeStampNs == Int64(UInt32(bitPattern: $0.timeStamp)) * 1_000_000_000 / 90_000 }, "\(name): timeStampNs passt")
        }
        for (pb, wo) in [(pe, "erstes"), (pl, "letztes")] {
            let l = mittel(pb, x0: 80, x1: 400, y0: 200, y1: 520), r = mittel(pb, x0: 880, x1: 1200, y0: 200, y1: 520)
            pruefe(abs(l - Double(hell)) < 20 && abs(r - Double(dunkel)) < 20,
                   "\(name): Inhalt plausibel (\(wo) Bild: links Y \(String(format: "%.1f", l)) ≈ \(hell), rechts Y \(String(format: "%.1f", r)) ≈ \(dunkel))")
        }
        _ = d.release()
        zusammenfassung.append("\(name) \(fertig.count) Bilder (\(hwText))")
    }

    durchgang("Normal", startStufe: 0, stumm: false, strom: a, wartenAufKey: false)
    durchgang("Software erzwungen", startStufe: 2, stumm: false, strom: a, wartenAufKey: false)
    let b = strom(keyframeAlle: 30)
    pruefe(b.filter(\.1).count == 4, "Strom mit Keyframe alle 30 Bilder: \(b.filter(\.1).count) Keyframes")
    durchgang("Hardware stumm → Rückfall", startStufe: 0, stumm: true, strom: b, wartenAufKey: true)

    // Schalter xboxWebRTCDekoder wirklich prüfen (2.12. Prüfung): flüchtige Vorgabe im Argument-Bereich, nichts wird gespeichert
    let argBereich = UserDefaults.argumentDomain
    let vorher = UserDefaults.standard.volatileDomain(forName: argBereich)
    var mitSchalter = vorher; mitSchalter["xboxWebRTCDekoder"] = true
    UserDefaults.standard.setVolatileDomain(mitSchalter, forName: argBereich)
    let fAn = XboxDekoderWahl.fabrik()
    var ohneSchalter = vorher; ohneSchalter["xboxWebRTCDekoder"] = false
    UserDefaults.standard.setVolatileDomain(ohneSchalter, forName: argBereich)
    let fAus = XboxDekoderWahl.fabrik()
    UserDefaults.standard.setVolatileDomain(vorher, forName: argBereich)
    pruefe(fAn is RTCDefaultVideoDecoderFactory && !(fAn is XboxDekoderFabrik), "Schalter xboxWebRTCDekoder = true → WebRTC-Standard-Fabrik")
    pruefe(fAus is XboxDekoderFabrik, "Schalter xboxWebRTCDekoder = false → eigene Fabrik")
    let h264An = fAn.createDecoder(RTCVideoCodecInfo(name: kRTCVideoCodecH264Name))
    pruefe(h264An != nil && !(h264An is XboxH264Dekoder), "Schalter an: H264 → WebRTC-Decoder (\(h264An?.implementationName() ?? "nil"))")
    // Selektor-Namen, die WebRTC über ObjC aufruft
    let probe = XboxH264Dekoder()
    pruefe(["releaseDecoder", "startDecodeWithNumberOfCores:", "decode:missingFrames:codecSpecificInfo:renderTimeMs:", "setCallback:", "implementationName"]
            .allSatisfy { probe.responds(to: NSSelectorFromString($0)) }, "ObjC-Selektoren vorhanden (releaseDecoder …)")

    print(ok ? "XBOX-DEKODER OK – " + zusammenfassung.joined(separator: "; ") : "XBOX-DEKODER FEHLER")
    return ok
}
