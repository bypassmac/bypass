// SPDX-License-Identifier: GPL-3.0-or-later
// Portions ported from PushFPS (github.com/DosukaSOL/PushFPS, portable/app/src/TestPattern.cpp),
// © 2026 DosukaSOL and the PushFPS contributors, GPL-3.0-or-later; modified for Bypass (Metal/Swift),
// 2026 (own landscape scene, YUY2 output). See docs/PROVENANCE.md.
//
// Testbild – ein künstliches „Konsolenspiel“ ohne Capture Card (Idee aus PushFPS „Test picture“):
// 30-FPS-Spiel im 60-Hz-Signal (jedes Bild doppelt, auf Wunsch ungleichmäßig 1/3 Takte),
// schwenkende Landschaft, schnelle Objekte und ein stehendes HUD. Liefert YUY2 wie die Karte bei 4K.
import Foundation
import CoreMedia
import CoreVideo
import QuartzCore
import ImageIO
import VideoToolbox

final class Testbild {
    let breite: Int, hoehe: Int
    let signalHz: Double, inhaltFps: Double
    let ungleich: Bool
    /// Menü-Modus: Bild steht und springt nur alle n Signaltakte (wie Blättern in einem Menü)
    var sprungAlle = 0
    /// Schwenk in Pixel je Sekunde (bei 1920 Breite; skaliert mit der Breite)
    let schwenk: Double
    private let senke: (CMSampleBuffer) -> Void
    private var faden: Thread?
    private var stopp = false
    private var panorama: [UInt8] = []      // YUY2, doppelte Breite
    private var pool: CVPixelBufferPool?
    private var format: CMVideoFormatDescription?
    /// Prüfwerkzeug: echte Spielbilder (echt_###.png) aus dem Ordner in TESTBILD_ORDNER statt der Landschaft
    private var ordnerBilder: [CVPixelBuffer] = []

    init(breite: Int = 3840, hoehe: Int = 2160, signalHz: Double = 60, inhaltFps: Double = 30, ungleich: Bool = false,
         schwenk: Double = 720, senke: @escaping (CMSampleBuffer) -> Void) {
        self.breite = breite & ~1; self.hoehe = hoehe
        self.signalHz = signalHz; self.inhaltFps = inhaltFps; self.ungleich = ungleich
        self.schwenk = schwenk * Double(breite) / 1920
        self.senke = senke
        baueLandschaft()
        let attr: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_422YpCbCr8_yuvs,
                                   kCVPixelBufferWidthKey as String: self.breite, kCVPixelBufferHeightKey as String: hoehe,
                                   kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
        CVPixelBufferPoolCreate(nil, nil, attr as CFDictionary, &pool)
        if let ordner = ProcessInfo.processInfo.environment["TESTBILD_ORDNER"] { ladeOrdner(ordner, attr: attr) }
    }

    private func ladeOrdner(_ ordner: String, attr: [String: Any]) {
        let namen = ((try? FileManager.default.contentsOfDirectory(atPath: ordner)) ?? []).filter { $0.hasPrefix("echt_") && $0.hasSuffix(".png") }.sorted()
        var umw: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &umw)
        for n in namen.prefix(Int(ProcessInfo.processInfo.environment["TESTBILD_ANZAHL"] ?? "") ?? 60) {
            guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: ordner + "/" + n) as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
            var rgb: CVPixelBuffer?, yuv: CVPixelBuffer?
            CVPixelBufferCreate(nil, breite, hoehe, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &rgb)
            CVPixelBufferCreate(nil, breite, hoehe, kCVPixelFormatType_422YpCbCr8_yuvs, attr as CFDictionary, &yuv)
            guard let rgb, let yuv, let umw else { continue }
            CVPixelBufferLockBaseAddress(rgb, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(rgb), width: breite, height: hoehe, bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(rgb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: breite, height: hoehe))
            }
            CVPixelBufferUnlockBaseAddress(rgb, [])
            VTPixelTransferSessionTransferImage(umw, from: rgb, to: yuv)
            ordnerBilder.append(yuv)
        }
        protokoll("Testbild: \(ordnerBilder.count) echte Spielbilder aus \(ordner)")
    }

    func starte() {
        let t = Thread { [weak self] in self?.lauf() }
        t.qualityOfService = .userInteractive
        t.name = "Testbild"
        faden = t; t.start()
    }
    func stoppe() { stopp = true }

    // MARK: - Landschaft (einmal gerechnet): Himmel, Hügel, Bäume, feine Textur
    private func baueLandschaft() {
        let w = breite * 2, h = hoehe
        panorama = [UInt8](repeating: 0, count: w * h * 2)
        var zufall: UInt64 = 0x9E3779B97F4A7C15
        func rnd() -> Double { zufall ^= zufall << 13; zufall ^= zufall >> 7; zufall ^= zufall << 17; return Double(zufall % 10_000) / 10_000 }
        let s = Double(h) / 1080
        // Bäume: Position, Breite, Höhe, Helligkeit
        var baeume: [(Double, Double, Double, Double)] = []
        for _ in 0..<Int(Double(w) / (60 * s)) { baeume.append((rnd() * Double(w), (8 + rnd() * 30) * s, (120 + rnd() * 360) * s, 40 + rnd() * 70)) }
        let boden = Double(h) * 0.62
        // je Spalte: Baum-Oberkante und Helligkeit (−1 = kein Baum)
        var baumOben = [Double](repeating: -1, count: w), baumHell = [Double](repeating: 0, count: w), baumMitte = [Double](repeating: 0, count: w)
        for (bx, bb, bh, bl) in baeume {
            for dx in Int(-bb)...Int(bb) { let x = ((Int(bx) + dx) % w + w) % w; baumOben[x] = boden - bh; baumHell[x] = bl; baumMitte[x] = bx }
        }
        // Wert-Rauschen (glatt interpoliert, mehrere Oktaven) – natürliche Textur statt periodischer Streifen
        let gn = 257
        var gitter = [Double](repeating: 0, count: gn * gn)
        for i in 0..<gitter.count { gitter[i] = rnd() }
        func rauschen(_ x: Double, _ y: Double) -> Double {
            let xi = Int(floor(x)), yi = Int(floor(y)), fx = x - floor(x), fy = y - floor(y)
            func g(_ a: Int, _ b: Int) -> Double { gitter[((b % gn + gn) % gn) * gn + ((a % gn + gn) % gn)] }
            let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
            let o = g(xi, yi) + (g(xi + 1, yi) - g(xi, yi)) * sx
            let u = g(xi, yi + 1) + (g(xi + 1, yi + 1) - g(xi, yi + 1)) * sx
            return o + (u - o) * sy
        }
        // periodisch in x über die doppelte Breite: Gitterperiode muss aufgehen → Frequenzen als Teiler von gn
        func fbm(_ x: Double, _ y: Double) -> Double {
            var a = 0.0, f = 1.0, amp = 0.5
            for _ in 0..<4 { a += amp * rauschen(x * f, y * f); f *= 2; amp *= 0.5 }
            return a
        }
        let px = Double(gn - 1) / Double(w)   // eine Gitterperiode über die Panoramabreite → nahtlos
        panorama.withUnsafeMutableBufferPointer { p in
            for y in 0..<h {
                let fy = Double(y)
                for x in stride(from: 0, to: w, by: 2) {
                    var yy = [0.0, 0.0]; var u = 128.0, v = 128.0
                    for k in 0..<2 {
                        let fx = Double(x + k)
                        // periodisch über die doppelte Breite (nahtlos)
                        let ph = fx / Double(w) * 2 * .pi
                        let huegel = boden - (60 * sin(ph * 3) + 35 * sin(ph * 7 + 1) + 18 * sin(ph * 17)) * s
                        var l: Double
                        if fy < huegel {
                            l = 140 + 50 * fy / Double(h)                    // Himmel
                            l += 40 * (fbm(fx * px * 0.3, fy * px * 0.3) - 0.5)  // Wolken
                            u = 150; v = 115
                        } else {
                            l = 80 + 90 * (fbm(fx * px * 1.5, fy * px * 1.5) - 0.5) + 30 * (fbm(fx * px * 0.4, fy * px * 0.4) - 0.5)  // Boden
                            u = 110; v = 120
                        }
                        yy[k] = l
                    }
                    // Bäume (vor dem Himmel und dem Boden)
                    if baumOben[x] >= 0 && fy > baumOben[x] && fy < boden + 40 * s {
                        let streifen = 25 * (fbm(Double(x) * px * 2, fy * px * 2) - 0.5)
                        yy = [baumHell[x] + streifen, baumHell[x] - streifen]; u = 112; v = 124
                    }
                    let i = (y * w + x) * 2
                    p[i] = UInt8(max(16, min(235, yy[0]))); p[i + 1] = UInt8(u)
                    p[i + 2] = UInt8(max(16, min(235, yy[1]))); p[i + 3] = UInt8(v)
                }
            }
        }
    }

    // MARK: - Bild zur Inhaltszeit t
    func zeichne(_ t: Double, in pb: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let basis = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { return }
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let w = breite, h = hoehe, pw = breite * 2
        var versatz = Int((t * schwenk).truncatingRemainder(dividingBy: Double(pw)))
        versatz &= ~1
        panorama.withUnsafeBufferPointer { p in
            for y in 0..<h {
                let ziel = basis + y * bpr
                let quelle = p.baseAddress! + y * pw * 2
                let rest = min(w, pw - versatz)
                memcpy(ziel, quelle + versatz * 2, rest * 2)
                if rest < w { memcpy(ziel + rest * 2, quelle, (w - rest) * 2) }
            }
        }
        let s = Double(h) / 1080
        func rechteck(_ x0: Int, _ y0: Int, _ rw: Int, _ rh: Int, _ l: UInt8, _ u: UInt8 = 128, _ v: UInt8 = 128) {
            let xa = max(0, x0) & ~1, xb = min(w, x0 + rw) & ~1, ya = max(0, y0), yb = min(h, y0 + rh)
            guard xa < xb, ya < yb else { return }
            for y in ya..<yb {
                let z = basis + y * bpr
                for x in stride(from: xa, to: xb, by: 2) { z[x * 2] = l; z[x * 2 + 1] = u; z[x * 2 + 2] = l; z[x * 2 + 3] = v }
            }
        }
        // schnelles Objekt (Auto) quer durchs Bild, gegen den Schwenk
        let autoX = Int((Double(w) * 1.2 - (t * 1500 * s).truncatingRemainder(dividingBy: Double(w) * 1.4)))
        rechteck(autoX, Int(Double(h) * 0.66), Int(220 * s), Int(70 * s), 200, 90, 200)
        rechteck(autoX + Int(30 * s), Int(Double(h) * 0.66 + 70 * s), Int(40 * s), Int(40 * s), 30)
        rechteck(autoX + Int(150 * s), Int(Double(h) * 0.66 + 70 * s), Int(40 * s), Int(40 * s), 30)
        // Ball auf Kreisbahn
        let bx = Double(w) * 0.5 + cos(t * 2.4) * 500 * s, by = Double(h) * 0.35 + sin(t * 2.4) * 200 * s
        rechteck(Int(bx), Int(by), Int(60 * s), Int(60 * s), 230, 60, 170)
        // stehendes HUD: Balken + „Text“ + Minikarte
        rechteck(Int(60 * s), Int(60 * s), Int(420 * s), Int(26 * s), 220, 128, 128)
        rechteck(Int(60 * s), Int(60 * s), Int(300 * s), Int(26 * s), 120, 90, 200)
        for k in 0..<8 { rechteck(Int((60 + Double(k) * 34) * s), Int(110 * s), Int(22 * s), Int(30 * s), 235) }
        rechteck(Int(40 * s), Int(Double(h) - 300 * s), Int(360 * s), Int(260 * s), 60, 140, 110)
        rechteck(Int(210 * s), Int(Double(h) - 180 * s), Int(16 * s), Int(16 * s), 235, 128, 200)
    }

    private func probe(_ pb: CVPixelBuffer, pts: CMTime) -> CMSampleBuffer? {
        if format == nil { CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb, formatDescriptionOut: &format) }
        guard let f = format else { return nil }
        var zeit = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(signalHz)), presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb, formatDescription: f, sampleTiming: &zeit, sampleBufferOut: &sb)
        return sb
    }

    private func lauf() {
        let takt = 1 / signalHz
        var naechster = CACurrentMediaTime()
        var signalNr = 0, inhaltNr = 0
        var aktuell: CVPixelBuffer?
        // ungleichmäßig: Inhalt wechselt nach 1, 3, 1, 3 … Takten (17/50 ms), im Mittel trotzdem 30 FPS
        var bisWechsel = 0
        var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
        while !stopp {
            if bisWechsel <= 0 || aktuell == nil {
                var pb: CVPixelBuffer?
                if !ordnerBilder.isEmpty {
                    // vor und zurück abspielen (kein Schnitt am Ende)
                    let n = ordnerBilder.count, k = inhaltNr % (2 * n - 2)
                    aktuell = ordnerBilder[k < n ? k : 2 * n - 2 - k]
                } else {
                    if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) }
                    if let pb { zeichne(Double(inhaltNr) / inhaltFps, in: pb); aktuell = pb }
                }
                inhaltNr += 1
                let gleich = Int((signalHz / inhaltFps).rounded())
                bisWechsel = sprungAlle > 0 ? sprungAlle : (ungleich ? (inhaltNr % 2 == 0 ? 1 : 3) : gleich)
            }
            // auf den Takt warten (genau, ohne Drift)
            naechster += takt
            let warten = naechster - CACurrentMediaTime()
            if warten > 0 { mach_wait_until(mach_absolute_time() + UInt64(warten * 1e9) * UInt64(tb.denom) / UInt64(tb.numer)) }
            else if warten < -0.1 { naechster = CACurrentMediaTime() }
            // Zeitstempel wie bei einer echten Karte: exakt im Signaltakt (nicht die schwankende Weckzeit)
            let pts = CMTime(seconds: naechster, preferredTimescale: 1_000_000_000)
            if let pb = aktuell, let sb = probe(pb, pts: pts) { senke(sb) }
            signalNr += 1; bisWechsel -= 1
        }
    }
}
