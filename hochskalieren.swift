// SPDX-License-Identifier: GPL-3.0-or-later
// Portions ported from PushFPS (github.com/DosukaSOL/PushFPS), © 2026 DosukaSOL and the PushFPS
// contributors, GPL-3.0-or-later; modified for Bypass (Metal/Swift), 2026. See docs/PROVENANCE.md.
//
// Hochskalierer: bringt das Capture-Bild (z. B. 1080p) auf die Fenster-/Bildschirmgröße.
// - normal:        tut nichts, der Aufrufer zieht bilinear auf (billigster Weg).
// - metalfx:       MetalFX-Raumskalierer (Apple, kantenbewusst).
// - metalfxScharf: MetalFX + RCAS-Nachschärfung.
//
// RCAS = "Robust Contrast Adaptive Sharpening" aus AMD FidelityFX Super Resolution 1
// (MIT-Lizenz, https://github.com/GPUOpen-Effects/FidelityFX-FSR, ffx_fsr1.h, FsrRcasF).
// Hier eine eigene, kurze Umsetzung derselben Formel (ohne Rauschdämpfung).
//
// Skalierfaktoren: Der SDK-Header MTLFXSpatialScaler.h (macOS 27 SDK) nennt für den
// Raumskalierer KEINE Faktor-Grenzen (supportedInputContentMin/MaxScale gibt es nur
// für den Zeitskalierer). Wir versuchen deshalb zuerst genau die Zielgröße; liefert
// MetalFX dafür keinen Skalierer, nehmen wir den größten Faktor ≤ Ziel, der klappt
// (2×, 1,5× …). Die gelieferte Textur ist dann kleiner als das Ziel – der Aufrufer
// skaliert den Rest bilinear (er muss ohnehin mit .normal bilinear zeichnen können).

import Foundation
import Metal
import MetalFX

/// Zielauflösung für MetalFX (28.11.): „Auto“ = Fenster-/Bildschirmgröße wie bisher, sonst feste Größe.
/// Angeboten wird nur, was WIRKLICH über der Quelle liegt (Karte auf 4K → nur 5K, 6K, 8K).
enum HochZiel {
    struct Eintrag { let schluessel: String; let titel: String; let breite: Int; let hoehe: Int }
    static let alle: [Eintrag] = [
        Eintrag(schluessel: "1440p", titel: "1440p", breite: 2560, hoehe: 1440),
        Eintrag(schluessel: "4k", titel: "4K", breite: 3840, hoehe: 2160),
        Eintrag(schluessel: "5k", titel: "5K", breite: 5120, hoehe: 2880),
        Eintrag(schluessel: "6k", titel: "6K", breite: 6144, hoehe: 3456),
        Eintrag(schluessel: "8k", titel: "8K", breite: 7680, hoehe: 4320),
    ]
    /// 8K braucht je Stufe ~265 MB (rgba16Float, MetalFX + Schärfen doppelt) – nur mit viel gemeinsamem Speicher
    static let achtKErlaubt = ProcessInfo.processInfo.physicalMemory >= 32 << 30
    static func eintrag(_ s: String) -> Eintrag? { alle.first { $0.schluessel == s } }
    /// Ziele, die strikt über der Quellhöhe liegen (0 = unbekannt → alle)
    static func angeboten(quellHoehe: Int) -> [Eintrag] {
        alle.filter { ($0.schluessel != "8k" || achtKErlaubt) && (quellHoehe <= 0 || $0.hoehe > quellHoehe) }
    }
    /// gespeicherter Wunsch → was gerade gilt (liegt das Ziel nicht über der Quelle: Auto; der Wunsch bleibt gespeichert)
    static func wirksam(_ s: String, quellHoehe: Int) -> Eintrag? {
        guard let e = eintrag(s), quellHoehe > 0, e.hoehe > quellHoehe, e.schluessel != "8k" || achtKErlaubt else { return nil }
        return e
    }
}

final class Hochskalierer {
    enum Art: String { case normal, metalfx, metalfxScharf }

    var art: Art = .normal
    /// 0…1, nur für metalfxScharf. 1 = volle RCAS-Stärke (0 Blenden), 0 = aus.
    var schaerfe: Float = 0.35

    /// Letzte GPU-Zeit des Command-Buffers, in dem skaliert wurde (ganzer Buffer,
    /// nicht nur unser Anteil – einfacher geht es ohne Zähler-Sampling nicht).
    var letzteGPUZeitMs: Double {
        zeitSperre.lock(); defer { zeitSperre.unlock() }
        return _gpuZeitMs
    }

    private let device: MTLDevice
    private let rcasPipeline: MTLComputePipelineState
    private let metalFXGeht: Bool

    // Skalierer und Ausgabetexturen je (Eingang, Ziel) merken – anlegen ist teuer.
    private struct Schluessel: Hashable { let ew, eh, zw, zh: Int }
    private struct Stufe {
        let scaler: MTLFXSpatialScaler
        let ausgabe: MTLTexture        // MetalFX-Ergebnis
        var geschaerft: MTLTexture?    // RCAS-Ergebnis, erst bei Bedarf
    }
    private var stufen: [Schluessel: Stufe] = [:]
    private var fehlgeschlagen: Set<Schluessel> = []

    private let zeitSperre = NSLock()
    private var _gpuZeitMs: Double = 0

    /// Größe der zuletzt gelieferten Textur (für das Protokoll), 0 = nichts
    private(set) var letzteAusgabe = (breite: 0, hoehe: 0)

    /// Hochskalieren aus: Skalierer und Texturen sofort freigeben (bei 8K mehrere hundert MB). Nur vom Render-Faden.
    func freigeben() {
        guard !stufen.isEmpty || !fehlgeschlagen.isEmpty else { return }
        stufen.removeAll(); fehlgeschlagen.removeAll(); letzteAusgabe = (0, 0)
    }

    init?(device: MTLDevice) {
        self.device = device
        metalFXGeht = MTLFXSpatialScalerDescriptor.supportsDevice(device)
        guard let lib = try? device.makeLibrary(source: Hochskalierer.shaderQuelle, options: nil),
              let fn = lib.makeFunction(name: "rcas"),
              let pso = try? device.makeComputePipelineState(function: fn) else { return nil }
        rcasPipeline = pso
    }

    /// quelle: rgba16Float in Quellauflösung (usage .shaderRead). Liefert eine Textur in Zielgröße
    /// (rgba16Float, .shaderRead) oder nil bei .normal/Fehler. Kodiert alles in cb.
    func skaliere(_ quelle: MTLTexture, zielBreite: Int, zielHoehe: Int, in cb: MTLCommandBuffer) -> MTLTexture? {
        guard art != .normal, metalFXGeht, zielBreite > 0, zielHoehe > 0 else { return nil }
        // Verkleinern kann MetalFX nicht sinnvoll – dann bilinear lassen.
        guard zielBreite >= quelle.width, zielHoehe >= quelle.height else { return nil }
        // Skalierer ist fest auf rgba16Float angelegt – anderes Format würde MetalFX abbrechen lassen.
        guard quelle.pixelFormat == .rgba16Float else { return nil }
        guard var stufe = stufe(fuer: quelle, zielBreite: zielBreite, zielHoehe: zielHoehe) else { return nil }

        stufe.scaler.colorTexture = quelle
        stufe.scaler.inputContentWidth = quelle.width
        stufe.scaler.inputContentHeight = quelle.height
        stufe.scaler.outputTexture = stufe.ausgabe
        stufe.scaler.encode(commandBuffer: cb)
        var ergebnis = stufe.ausgabe

        if art == .metalfxScharf, schaerfe > 0.001 {
            if stufe.geschaerft == nil {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                    width: stufe.ausgabe.width, height: stufe.ausgabe.height, mipmapped: false)
                d.usage = [.shaderRead, .shaderWrite]
                d.storageMode = .private
                stufe.geschaerft = device.makeTexture(descriptor: d)
                stufen[Schluessel(ew: quelle.width, eh: quelle.height, zw: zielBreite, zh: zielHoehe)] = stufe
            }
            if let ziel = stufe.geschaerft, let enc = cb.makeComputeCommandEncoder() {
                enc.label = "RCAS"
                enc.setComputePipelineState(rcasPipeline)
                enc.setTexture(stufe.ausgabe, index: 0)
                enc.setTexture(ziel, index: 1)
                var s = min(max(schaerfe, 0), 1)
                enc.setBytes(&s, length: 4, index: 0)
                let tg = MTLSize(width: 16, height: 16, depth: 1)
                enc.dispatchThreads(MTLSize(width: ziel.width, height: ziel.height, depth: 1),
                                    threadsPerThreadgroup: tg)
                enc.endEncoding()
                ergebnis = ziel
            }
        }

        letzteAusgabe = (ergebnis.width, ergebnis.height)
        cb.addCompletedHandler { [weak self] puffer in
            let ms = (puffer.gpuEndTime - puffer.gpuStartTime) * 1000
            guard let self, ms > 0 else { return }
            self.zeitSperre.lock(); self._gpuZeitMs = ms; self.zeitSperre.unlock()
        }
        return ergebnis
    }

    // MARK: - Skalierer anlegen

    private func stufe(fuer quelle: MTLTexture, zielBreite: Int, zielHoehe: Int) -> Stufe? {
        let k = Schluessel(ew: quelle.width, eh: quelle.height, zw: zielBreite, zh: zielHoehe)
        if let s = stufen[k] { return s }
        if fehlgeschlagen.contains(k) { return nil }

        // Erst genau das Ziel, dann kleinere Faktoren (gleiches Seitenverhältnis wie das Ziel).
        let fx = Double(zielBreite) / Double(quelle.width)
        let fy = Double(zielHoehe) / Double(quelle.height)
        var versuche: [(Int, Int)] = [(zielBreite, zielHoehe)]
        for f in [3.0, 2.0, 1.5] where f < max(fx, fy) {
            let t = f / max(fx, fy)
            versuche.append((Int((Double(zielBreite) * t).rounded()), Int((Double(zielHoehe) * t).rounded())))
        }
        // Beim Fenster-Ziehen entstehen laufend neue Größen; jede Stufe hält bis zu
        // 2 × ~118 MB (5K, rgba16Float). Darum nur die aktuelle Stufe behalten.
        stufen.removeAll()
        for (aw, ah) in versuche where aw >= quelle.width && ah >= quelle.height {
            let d = MTLFXSpatialScalerDescriptor()
            d.inputWidth = quelle.width
            d.inputHeight = quelle.height
            d.outputWidth = aw
            d.outputHeight = ah
            d.colorTextureFormat = .rgba16Float
            d.outputTextureFormat = .rgba16Float
            // Werte sind gamma-kodiert (sRGB-artig) → perceptual.
            d.colorProcessingMode = .perceptual
            guard let scaler = d.makeSpatialScaler(device: device) else { continue }
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                width: aw, height: ah, mipmapped: false)
            // RCAS liest das Ergebnis, der Aufrufer auch → shaderRead immer dazu.
            td.usage = scaler.outputTextureUsage.union(.shaderRead)
            td.storageMode = .private
            guard let aus = device.makeTexture(descriptor: td) else { continue }
            let s = Stufe(scaler: scaler, ausgabe: aus, geschaerft: nil)
            stufen[k] = s
            if aw != zielBreite || ah != zielHoehe {
                protokoll("MetalFX: \(quelle.width)×\(quelle.height) → \(zielBreite)×\(zielHoehe) geht nicht, nehme \(aw)×\(ah) (Rest bilinear)")
            }
            return s
        }
        protokoll("MetalFX: kein Skalierer für \(quelle.width)×\(quelle.height) → \(zielBreite)×\(zielHoehe)")
        fehlgeschlagen.insert(k)
        return nil
    }

    // MARK: - RCAS-Shader

    private static let shaderQuelle = """
    #include <metal_stdlib>
    using namespace metal;

    // FSR1 RCAS: Kreuz-Nachbarn b(oben) d(links) e(Mitte) f(rechts) h(unten).
    // Der negative Nachbar-Lappen wird so begrenzt, dass das Ergebnis nicht über
    // min/max der Nachbarn hinausschießt (darum keine Lichthöfe an Kanten).
    kernel void rcas(texture2d<half, access::read>  ein  [[texture(0)]],
                     texture2d<half, access::write> aus  [[texture(1)]],
                     constant float &staerke [[buffer(0)]],
                     uint2 p [[thread_position_in_grid]])
    {
        uint w = aus.get_width(), h = aus.get_height();
        if (p.x >= w || p.y >= h) return;
        uint2 mx2 = uint2(w - 1, h - 1);
        float3 b  = float3(ein.read(uint2(p.x, p.y > 0 ? p.y - 1 : 0)).rgb);
        float3 d  = float3(ein.read(uint2(p.x > 0 ? p.x - 1 : 0, p.y)).rgb);
        float4 e4 = float4(ein.read(p));
        float3 e  = e4.rgb;
        float3 f  = float3(ein.read(uint2(min(p.x + 1, mx2.x), p.y)).rgb);
        float3 hh = float3(ein.read(uint2(p.x, min(p.y + 1, mx2.y))).rgb);

        float3 mn4 = min(min(b, d), min(f, hh));
        float3 mx4 = max(max(b, d), max(f, hh));
        // peakC = (1, -4) wie im Original; Mitte e gehört mit in min/max (FsrRcasF),
        // sonst ist die Begrenzung bei hellen/dunklen Einzelpixeln zu locker.
        float3 hitMin = min(mn4, e) / (4.0 * mx4 + 1e-5);
        float3 hitMax = (1.0 - max(mx4, e)) / (4.0 * mn4 - 4.0 - 1e-5);
        float3 lobeRGB = max(-hitMin, hitMax);
        // FSR_RCAS_LIMIT = 0.25 - 1/16
        float lobe = max(-0.1875, min(max(lobeRGB.r, max(lobeRGB.g, lobeRGB.b)), 0.0)) * staerke;
        float3 o = (lobe * (b + d + f + hh) + e) / (4.0 * lobe + 1.0);
        aus.write(half4(half3(saturate(o)), half(e4.a)), p);
    }
    """
}
