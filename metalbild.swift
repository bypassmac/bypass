// SPDX-License-Identifier: GPL-3.0-or-later
// Portions ported from PushFPS (github.com/DosukaSOL/PushFPS): duplicate-frame check after portable/core
// Dedup.h and the frame pacing repair, © 2026 DosukaSOL and the PushFPS contributors, GPL-3.0-or-later;
// modified for Bypass (Metal/Swift), 2026. See docs/PROVENANCE.md.
//
// MetalBild – zeichnet die Kartenbilder selbst über Metal.
// Kartenpuffer (IOSurface) → Metal-Textur ohne Kopie → YUV→RGB (Rec.709) im Shader → sofort präsentieren.
import AVFoundation
import AppKit
import Metal
import QuartzCore
import ObjectiveC
import ImageIO
import MetalPerformanceShaders

private let shaderQuelle = """
#include <metal_stdlib>
using namespace metal;
struct V { float4 pos [[position]]; float2 uv; };

vertex V vs(uint vid [[vertex_id]], constant float2 &skala [[buffer(0)]]) {
    float2 ecke = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
    V o;
    o.pos = float4(ecke * skala, 0, 1);
    o.uv = float2((ecke.x + 1) * 0.5, 1 - (ecke.y + 1) * 0.5);
    return o;
}

// bild = Helligkeit, Kontrast, Sättigung, Gamma; farbe = Temperatur, Tönung, Dynamik; lift/mitte/gain/versatz = Farbräder
// teilung = Vorher/Nachher-Grenze in Pixeln (links davon Original), korr = Farbkorrektur an, linie = Breite der Trennlinie, scharf = Schärfe
// mat = YCbCr-Matrix der SDR-Zweige (0 = BT.709, 1 = BT.601, 2 = BT.2020), frei = Reserve (liegt im Füllraum vor `bild`)
struct P { float voll; float deband; float2 texel; float zeit; float exakt; float mat; float frei; float4 bild; float4 farbe; float4 lift; float4 mitte; float4 gain; float4 versatz;
           float teilung; float korr; float linie; float scharf; };

static float zufall(float2 p, float z) { return fract(sin(dot(p + z, float2(12.9898, 78.233))) * 43758.5453); }

// voll: 0 = 8 Bit begrenzt (16–235), 1 = 8 Bit voll (0–255), 2 = 10-Bit-HDR (P010, BT.2020, PQ/HLG bleibt kodiert),
//       3 = 8-Bit-HDR (NV12 mit PQ/BT.2020), 4 = 10 Bit SDR begrenzt (P010 ohne HDR, 64–940), 5 = 10 Bit SDR voll (xf20),
//       6 = 8-Bit-HDR voller Bereich (MJPEG als 420f mit PQ/BT.2020, 1.12.)
// mat (nur SDR): 0 = BT.709, 1 = BT.601, 2 = BT.2020 (nicht-konstante Leuchtdichte)
static float3 ausYCbCr(float y, float cb, float cr, float mat) {
    if (mat > 1.5) return float3(y + 1.4746 * cr, y - 0.16455 * cb - 0.57135 * cr, y + 1.8814 * cb);
    if (mat > 0.5) return float3(y + 1.402 * cr, y - 0.344136 * cb - 0.714136 * cr, y + 1.772 * cb);
    return float3(y + 1.5748 * cr, y - 0.1873 * cb - 0.4681 * cr, y + 1.8556 * cb);
}
static float3 rgb(float3 yuv, float voll, float mat) {
    if (voll > 5.5) {
        // 8-Bit-HDR im vollen Bereich (MJPEG der Karte als 420f entpackt, Umrechnung der Karte aus): 0–255
        float y = yuv.x, cb = yuv.y - 128.0/255.0, cr = yuv.z - 128.0/255.0;
        return saturate(ausYCbCr(y, cb, cr, 2.0));
    }
    if (voll > 2.5 && voll < 3.5) {
        // 8-Bit-HDR (NV12 mit PQ/BT.2020, Umrechnung der Karte aus): begrenzter Bereich 16–235 / 16–240
        float3 c = yuv * 255.0;
        float y = (c.x - 16.0) / 219.0, cb = (c.y - 128.0) / 224.0, cr = (c.z - 128.0) / 224.0;
        return saturate(ausYCbCr(y, cb, cr, 2.0));
    }
    if (voll > 1.5 && voll < 2.5) {
        // 10-Bit-HDR (P010, BT.2020, PQ): Werte bleiben PQ-kodiert, die Ebene ist als PQ markiert.
        // 16-Bit-Textur: Code = v · 65535 / 64, begrenzter Bereich 64–940 / 64–960
        float3 c = yuv * (65535.0 / 64.0);
        float y = (c.x - 64.0) / 876.0, cb = (c.y - 512.0) / 896.0, cr = (c.z - 512.0) / 896.0;
        return saturate(ausYCbCr(y, cb, cr, 2.0));
    }
    float y, cb, cr;
    if (voll > 3.5 && voll < 5.5) {
        // 10 Bit ohne HDR (P010/xf20 in einer SDR-Ebene): wie Zweig 2 dekodieren, dann wie SDR (Matrix, Schwarz-Bereinigung)
        float3 c = yuv * (65535.0 / 64.0);
        if (voll > 4.5) { y = c.x / 1023.0; cb = (c.y - 512.0) / 1023.0; cr = (c.z - 512.0) / 1023.0; }
        else { y = (c.x - 64.0) / 876.0; cb = (c.y - 512.0) / 896.0; cr = (c.z - 512.0) / 896.0; }
    } else {
        y = yuv.x; cb = yuv.y - 128.0/255.0; cr = yuv.z - 128.0/255.0;
        if (voll < 0.5) { y = (y - 16.0/255.0) * (255.0/219.0); cb *= 255.0/224.0; cr *= 255.0/224.0; }
    }
    // Schwarz sauber halten: Kartenrauschen 1–2 Stufen über Schwarz (einzelne Pixel, die jedes Bild
    // anders aufblitzen) wird weich auf 0 gezogen, Farbrauschen im fast Schwarzen ausgeblendet.
    const float k = 1.5/219.0;
    y = max(y - k, 0.0) * (1.0 / (1.0 - k));
    float f = smoothstep(0.0, 6.0/219.0, y);
    cb *= f; cr *= f;
    return saturate(ausYCbCr(y, cb, cr, mat));
}

// Debanding: in flachen Flächen (alle Nachbarn innerhalb einer winzigen Schwelle) wird über
// einen zufällig gedrehten Kreis gemittelt – Stufen aus der 8-Bit-Aufnahme verschwinden,
// Kanten und Details bleiben, weil dort die Schwelle überschritten wird.
static float3 entbaendern(float3 mitte, float3 a, float3 b, float3 c, float3 d) {
    float3 schnitt = (a + b + c + d) * 0.25;
    float3 diff = max(max(abs(a - mitte), abs(b - mitte)), max(abs(c - mitte), abs(d - mitte)));
    float3 schwelle = float3(2.5/255.0, 2.0/255.0, 2.0/255.0);
    return select(mitte, schnitt, diff < schwelle);
}

// Schärfe auf der Helligkeit: Abstand zum Mittel der 4 Nachbarn verstärken, begrenzt auf deren Spanne (keine Säume)
static float schaerfen(float y, float a, float b, float c, float d, float s) {
    float mn = min(min(min(a, b), min(c, d)), y), mx = max(max(max(a, b), max(c, d)), y);
    return clamp(y + 2.0 * s * (y - (a + b + c + d) * 0.25), mn, mx);
}

// Farbkorrektur: Temperatur/Tönung, Lichter (gain), Schatten (lift), Mitten (gamma), Gesamt (offset), Dynamik
static float3 farbkorrektur(float3 c, constant P &p) {
    float t = p.farbe.x, g = p.farbe.y;
    c *= float3(1.0 + 0.10 * t + 0.05 * g, 1.0 - 0.08 * g, 1.0 - 0.10 * t + 0.05 * g);
    c = c * (1.0 + p.gain.rgb + p.gain.w);
    c = c + (p.lift.rgb + p.lift.w) * (1.0 - c);
    c = pow(max(c, 0.0), 1.0 / max(1.0 + p.mitte.rgb + p.mitte.w, 0.2));
    c = c + p.versatz.rgb + p.versatz.w;
    float l = dot(c, float3(0.2126, 0.7152, 0.0722));
    float sat = max(max(c.r, c.g), c.b) - min(min(c.r, c.g), c.b);
    return mix(float3(l), c, 1.0 + p.farbe.z * (1.0 - saturate(sat)));
}

static float4 ausgabe(float3 c, float2 pos, constant P &p) {
    // Vorher/Nachher: links der Grenze bleibt das Original
    if (pos.x >= p.teilung) {
        // Bildeinstellungen (neutral: 0, 1, 1, 1): Helligkeit, Kontrast um die Mitte, Sättigung, Gamma
        float4 b = p.bild;
        if (any(b != float4(0, 1, 1, 1))) {
            c = (c - 0.5) * b.y + 0.5 + b.x;
            float l = dot(c, float3(0.2126, 0.7152, 0.0722));
            c = mix(float3(l), c, b.z);
            c = pow(saturate(c), float3(1.0 / max(b.w, 0.1)));
        }
        if (p.korr > 0.5) c = farbkorrektur(saturate(c), p);
    }
    if (p.linie > 0.0 && abs(pos.x - p.teilung) < p.linie) return ((p.voll > 1.5 && p.voll < 3.5) || p.voll > 5.5) ? float4(0.58, 0.58, 0.58, 1) : float4(1, 1, 1, 1);
    // feines Rauschen unter einer 10-Bit-Stufe gegen neue Stufen bei der Umrechnung
    // Im fast Schwarzen kein Rauschen: dort gibt es keine Stufen zu verstecken, und auf dem
    // Mini-LED-Display blitzen die einzelnen Pixel sonst als flackernde Punkte auf.
    float n = zufall(pos, p.zeit) + zufall(pos.yx, p.zeit + 1.7) - 1.0;
    float g = smoothstep(2.0/1023.0, 12.0/1023.0, max(max(c.r, c.g), c.b));
    return float4(saturate(c + g * n / 1023.0), 1);
}

fragment float4 fsNV12(V in [[stage_in]], texture2d<float> ty [[texture(0)]], texture2d<float> tc [[texture(1)]], constant P &p [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    constexpr sampler sn(filter::nearest, address::clamp_to_edge);
    // pixelgenau (z. B. 1440p → 5K = genau 2×): Helligkeit ohne Weichzeichnen, Farbe weiter weich (halbe Auflösung)
    float y0 = p.exakt > 0.5 ? ty.sample(sn, in.uv).r : ty.sample(s, in.uv).r;
    float3 m = float3(y0, tc.sample(s, in.uv).rg);
    if (p.deband > 0.5) {
        float w = zufall(in.pos.xy, p.zeit) * 6.2831853;
        float r = 4.0 + 10.0 * zufall(in.pos.yx, p.zeit + 3.1);
        float2 o1 = float2(cos(w), sin(w)) * r * p.texel, o2 = float2(-o1.y, o1.x);
        float3 a = float3(ty.sample(s, in.uv + o1).r, tc.sample(s, in.uv + o1).rg);
        float3 b = float3(ty.sample(s, in.uv - o1).r, tc.sample(s, in.uv - o1).rg);
        float3 c = float3(ty.sample(s, in.uv + o2).r, tc.sample(s, in.uv + o2).rg);
        float3 d = float3(ty.sample(s, in.uv - o2).r, tc.sample(s, in.uv - o2).rg);
        m = entbaendern(m, a, b, c, d);
    }
    if (p.scharf > 0.001 && in.pos.x >= p.teilung) {
        float2 tx = float2(1.0 / ty.get_width(), 1.0 / ty.get_height());
        m.x = schaerfen(m.x, ty.sample(s, in.uv + float2(tx.x, 0)).r, ty.sample(s, in.uv - float2(tx.x, 0)).r,
                             ty.sample(s, in.uv + float2(0, tx.y)).r, ty.sample(s, in.uv - float2(0, tx.y)).r, p.scharf);
    }
    return ausgabe(rgb(m, p.voll, p.mat), in.pos.xy, p);
}

// --- Verbesserter Weg (Zwischenbilder / Hochskalierung) ---
// Karte → RGB (rgba16Float) + Helligkeit (r8) in Quellauflösung, mit Debanding, ohne Dithering.
// yuy2: 0 = biplanar 4:2:0 (ty + tc), 1 = gepacktes 4:2:2 (yuvs/2vuy, .gbr = Y Cb Cr), 2 = fertiges RGB (BGRA); luma = Helligkeit schreiben
struct PR { float voll; float deband; float zeit; float yuy2; float mat; float luma; };
kernel void zuRGB(texture2d<float, access::sample> ty [[texture(0)]], texture2d<float, access::sample> tc [[texture(1)]],
                  texture2d<float, access::write> aus [[texture(2)]], texture2d<float, access::write> luma [[texture(3)]],
                  constant PR &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= aus.get_width() || gid.y >= aus.get_height()) return;
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 texel = 1.0 / float2(aus.get_width(), aus.get_height());
    float2 uv = (float2(gid) + 0.5) * texel;
    if (p.yuy2 > 1.5) {
        // fertiges RGB (BGRA-Karte): nur übernehmen, Helligkeit für die Bewegung aus BT.709
        float3 c = ty.sample(s, uv).rgb;
        aus.write(float4(c, 1), gid);
        if (p.luma > 0.5) luma.write(float4(dot(c, float3(0.2126, 0.7152, 0.0722))), gid);
        return;
    }
    float3 m = p.yuy2 > 0.5 ? ty.sample(s, uv).gbr : float3(ty.sample(s, uv).r, tc.sample(s, uv).rg);
    float yRoh = m.x;
    if (p.deband > 0.5) {
        float w = zufall(float2(gid), p.zeit) * 6.2831853;
        float r = 4.0 + 10.0 * zufall(float2(gid).yx, p.zeit + 3.1);
        float2 o1 = float2(cos(w), sin(w)) * r * texel, o2 = float2(-o1.y, o1.x);
        if (p.yuy2 > 0.5) {
            m = entbaendern(m, ty.sample(s, uv + o1).gbr, ty.sample(s, uv - o1).gbr, ty.sample(s, uv + o2).gbr, ty.sample(s, uv - o2).gbr);
        } else {
            m = entbaendern(m, float3(ty.sample(s, uv + o1).r, tc.sample(s, uv + o1).rg), float3(ty.sample(s, uv - o1).r, tc.sample(s, uv - o1).rg),
                               float3(ty.sample(s, uv + o2).r, tc.sample(s, uv + o2).rg), float3(ty.sample(s, uv - o2).r, tc.sample(s, uv - o2).rg));
        }
    }
    aus.write(float4(rgb(m, p.voll, p.mat), 1), gid);
    if (p.luma > 0.5) luma.write(float4(yRoh), gid);   // nur für Bypass’ eigene Bewegungsschätzung (Apple braucht sie nicht)   // Bewegungsschätzung auf der unbearbeiteten Helligkeit
}
// Ausgabe eines fertigen RGB-Bildes (Quell- oder Zielgröße) mit Dithering
fragment float4 fsRGB(V in [[stage_in]], texture2d<float> t [[texture(0)]], constant P &p [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    constexpr sampler sn(filter::nearest, address::clamp_to_edge);
    float3 c = p.exakt > 0.5 ? t.sample(sn, in.uv).rgb : t.sample(s, in.uv).rgb;
    // Bild größer als die Ausgabe (feste MetalFX-Zielauflösung über dem Fenster = Supersampling): über die Fläche
    // des Bildschirmpixels mitteln (4 bilineare Proben ≈ Box bis 2:1, darüber Zelt) statt einzelner Treffer (Flimmern)
    float2 fuss = fwidth(in.uv) * float2(t.get_width(), t.get_height());
    if (p.exakt < 0.5 && max(fuss.x, fuss.y) > 1.05) {
        float2 o = fwidth(in.uv) * 0.25;
        c = 0.25 * (t.sample(s, in.uv + float2(-o.x, -o.y)).rgb + t.sample(s, in.uv + float2(o.x, -o.y)).rgb
                  + t.sample(s, in.uv + float2(-o.x, o.y)).rgb + t.sample(s, in.uv + float2(o.x, o.y)).rgb);
    }
    if (p.scharf > 0.001 && in.pos.x >= p.teilung) {
        float2 tx = float2(1.0 / t.get_width(), 1.0 / t.get_height());
        float3 w = float3(0.2126, 0.7152, 0.0722);
        float y = dot(c, w);
        float y2 = schaerfen(y, dot(t.sample(s, in.uv + float2(tx.x, 0)).rgb, w), dot(t.sample(s, in.uv - float2(tx.x, 0)).rgb, w),
                                dot(t.sample(s, in.uv + float2(0, tx.y)).rgb, w), dot(t.sample(s, in.uv - float2(0, tx.y)).rgb, w), p.scharf);
        c += y2 - y;
    }
    return ausgabe(c, in.pos.xy, p);
}

// Info-Text: fertiges Bild (vormultipliertes Alpha) an fester Stelle
struct VT { float4 pos [[position]]; float2 uv; };
vertex VT vsText(uint vid [[vertex_id]], constant float4 &r [[buffer(0)]]) {
    float2 t = float2((vid & 1) ? 1.0 : 0.0, (vid & 2) ? 1.0 : 0.0);
    VT o; o.pos = float4(mix(r.x, r.z, t.x), mix(r.w, r.y, t.y), 0, 1); o.uv = float2(t.x, 1 - t.y); return o;
}
fragment float4 fsText(VT in [[stage_in]], texture2d<float> t [[texture(0)]]) {
    constexpr sampler s(filter::linear);
    return t.sample(s, in.uv);
}
static float3 pqKodiere(float3 l) {   // l in 1/10000 nits
    float3 lm = pow(max(l, 0.0), 0.1593017578125);
    return pow((0.8359375 + 18.8515625 * lm) / (1.0 + 18.6875 * lm), 78.84375);
}
fragment float4 fsTextHDR(VT in [[stage_in]], texture2d<float> t [[texture(0)]]) {
    constexpr sampler s(filter::linear);
    float4 c = t.sample(s, in.uv);
    if (c.a <= 0.0) return c;
    float3 lin = pow(saturate(c.rgb / c.a), 2.2);
    float3 b = float3(dot(lin, float3(0.6274, 0.3293, 0.0433)), dot(lin, float3(0.0691, 0.9195, 0.0114)), dot(lin, float3(0.0164, 0.0880, 0.8956)));
    return float4(pqKodiere(b * (203.0 / 10000.0)) * c.a, c.a);
}

// Unschärfe hinter den Einstellungen: fertiges (weiches) Bild auflegen bzw. 2:1 verkleinern.
// k = Deckkraft, Rauschstufe (1/255 bzw. 1/1023, 0 = ohne), Zeit. Vormultipliert, keine Farbänderung.
fragment float4 fsKopie(V in [[stage_in]], texture2d<float> t [[texture(0)]], constant float4 &k [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 c = t.sample(s, in.uv).rgb;
    if (k.y > 0.0) c = saturate(c + (zufall(in.pos.xy, k.z) + zufall(in.pos.yx, k.z + 1.7) - 1.0) * k.y);
    return float4(c * k.x, k.x);
}

// YUY2 als gbgr422: G = Y, B = Cb, R = Cr
fragment float4 fsYUY2(V in [[stage_in]], texture2d<float> t [[texture(0)]], constant P &p [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    constexpr sampler sn(filter::nearest, address::clamp_to_edge);
    float3 m = p.exakt > 0.5 ? t.sample(sn, in.uv).gbr : t.sample(s, in.uv).gbr;
    if (p.deband > 0.5) {
        float w = zufall(in.pos.xy, p.zeit) * 6.2831853;
        float r = 4.0 + 10.0 * zufall(in.pos.yx, p.zeit + 3.1);
        float2 o1 = float2(cos(w), sin(w)) * r * p.texel, o2 = float2(-o1.y, o1.x);
        m = entbaendern(m, t.sample(s, in.uv + o1).gbr, t.sample(s, in.uv - o1).gbr, t.sample(s, in.uv + o2).gbr, t.sample(s, in.uv - o2).gbr);
    }
    if (p.scharf > 0.001 && in.pos.x >= p.teilung) {
        float2 tx = float2(1.0 / t.get_width(), 1.0 / t.get_height());
        m.x = schaerfen(m.x, t.sample(s, in.uv + float2(tx.x, 0)).g, t.sample(s, in.uv - float2(tx.x, 0)).g,
                             t.sample(s, in.uv + float2(0, tx.y)).g, t.sample(s, in.uv - float2(0, tx.y)).g, p.scharf);
    }
    return ausgabe(rgb(m, p.voll, p.mat), in.pos.xy, p);
}
"""

/// muss genau zu `struct P` im Shader passen (144 Byte, float4 auf 16 ausgerichtet)
struct ShaderP {
    var voll: Float = 0, deband: Float = 0
    var texel = SIMD2<Float>(0, 0)
    var zeit: Float = 0, exakt: Float = 0
    var mat: Float = 0, frei: Float = 0          // im Füllraum vor `bild` (Größe bleibt 144 Byte)
    var bild = SIMD4<Float>(0, 1, 1, 1)
    var farbe = SIMD4<Float>(0, 0, 0, 0)
    var lift = SIMD4<Float>(0, 0, 0, 0), mitte = SIMD4<Float>(0, 0, 0, 0), gain = SIMD4<Float>(0, 0, 0, 0), versatz = SIMD4<Float>(0, 0, 0, 0)
    var teilung: Float = 0, korr: Float = 0, linie: Float = 0, scharf: Float = 0
}

final class MetalBild: @unchecked Sendable {
    let device: MTLDevice
    /// 4K-Zwischenbilder nur, wo die Grafik sicher reicht (Nutzerwunsch 25.11.: was knapp ist, kann kein 4K).
    /// Erlaubt: jeder Max/Ultra-Chip, Pro ab M4. Basis-Chips und M1–M3 Pro rechnen 4K nur ohne Zwischenbilder (30 FPS).
    /// Zum Testen überschreibbar: defaults write local.zockfenster vierKZwischenbilder -bool true/false
    let vierKErlaubt: Bool
    let chipName: String
    /// gerade gesperrt, weil das Kartenbild 4K ist und der Chip es nicht sicher schafft (für Menü und Protokoll)
    private(set) var vierKGesperrt = false
    static func vierKChip(_ name: String) -> Bool {
        guard let r = name.range(of: #"M(\d+)\s*(Pro|Max|Ultra)?"#, options: .regularExpression) else { return false }
        let teil = name[r]
        let gen = Int(teil.dropFirst().prefix { $0.isNumber }) ?? 0
        if teil.hasSuffix("Max") || teil.hasSuffix("Ultra") { return true }
        if teil.hasSuffix("Pro") { return gen >= 4 }
        return false
    }
    let schicht = CAMetalLayer()
    private let warteschlange: MTLCommandQueue
    /// Queue-Prüfung 30.11.: eigene Warteschlange für Bewegung + Zwischenbild-Phasen (Built-in-Frame-Gen). Anzeige-Puffer warten
    /// darin nie auf Drawables; die Anzeige wartet GPU-seitig per `fgEreignis` nur auf die Bewegung des Bildes, das sie zeigt.
    /// `defaults write local.zockfenster fgEigeneQueue -bool false` = alles wieder in einer Warteschlange
    private let fgSchlange: MTLCommandQueue?
    private let fgEreignis: MTLEvent?
    /// zuletzt in `fgSchlange` abgeschickte Bewegung (= bNr), 0 = keine (unter zwSperre geschrieben, Zeichen-Faden liest)
    private var fgLetzte: UInt64 = 0
    private var cache: CVMetalTextureCache?
    private let nv12: MTLRenderPipelineState, nv12_8: MTLRenderPipelineState
    private let yuy2: MTLRenderPipelineState, yuy2_8: MTLRenderPipelineState
    private let text10: MTLRenderPipelineState, text8: MTLRenderPipelineState, textHDR: MTLRenderPipelineState
    private let rgbAus: MTLRenderPipelineState, rgbAus8: MTLRenderPipelineState
    private let zuRGB: MTLComputePipelineState
    var skalierung: AVLayerVideoGravity = .resizeAspect
    /// voller Farbbereich (0–255) statt begrenzt (16–235)
    var vollerBereich = false
    var debanding = true
    /// Bildeinstellungen: Helligkeit (−0,5…0,5), Kontrast (0,5…1,5), Sättigung (0…2), Gamma (0,5…2); neutral 0/1/1/1
    var bildAnpassung = SIMD4<Float>(ud.object(forKey: "bildHell") as? Float ?? 0, ud.object(forKey: "bildKontrast") as? Float ?? 1,
                                     ud.object(forKey: "bildSaett") as? Float ?? 1, ud.object(forKey: "bildGamma") as? Float ?? 1)
    /// Farbkorrektur (Temperatur, Tönung, Dynamik, Schärfe, Farbräder); neutral = keine Rechenkosten
    var farbe = Farbkorrektur.lade()
    /// Vorher/Nachher geteilt (links Original) und „O halten“ (ganz Original)
    var vergleich = false
    var original = false
    private(set) var letzteExakt = false
    /// letzte Aufschlüsselung (für das Protokoll)
    private(set) var aufteilung = ""
    // VRR-Versuchsschalter (Messung 12.11.): Late-Latch, Zahl der Puffer, Mindestdauer je Bild
    var vrrLatch = ud.object(forKey: "vrrLatch") as? Bool ?? true
    var vrrPuffer = ud.object(forKey: "vrrPuffer") as? Int ?? 2
    /// Drawables im Vollbild mit Apple-Zeitplan (Frame Gen, present(atTime:)) – Queue-Prüfung 30.11.
    private let azDrawables = max(2, min(3, ud.object(forKey: "azDrawables") as? Int ?? 3))
    var vrrMindest = ud.bool(forKey: "vrrMindest")
    var vrrZeitplan = ud.object(forKey: "vrrZeitplan") as? Bool ?? false   // gemessen ohne Vorteil, kann nur verzögern
    private var bereitMax = 0.0
    /// Bildrate der Quelle (für die Mindestdauer bei VRR)
    var quelleHz = 60.0
    /// Bildkurve: "2.2" (sRGB, Standard), "2.4" (BT.1886, dunkle Räume), "709" (Rec.709-Kamerakurve, alt)
    var bildkurve = "2.2" { didSet { farbraumAnwenden() } }
    /// Farbraum der Ausgabe: "srgb" (sRGB/Rec.709, farbtreu), "p3" (Display P3, kräftiger), "adobe" (Adobe RGB, noch kräftiger)
    var farbraum = "srgb" { didSet { farbraumAnwenden() } }
    private func farbraumAnwenden() {
        guard !hdr else { return }
        let primaer: [String: [CGFloat]] = [
            "srgb": [0.4124, 0.2126, 0.0193, 0.3576, 0.7152, 0.1192, 0.1805, 0.0722, 0.9505],
            "p3": [0.4866, 0.2290, 0.0000, 0.2657, 0.6917, 0.0451, 0.1982, 0.0793, 1.0439],
            "adobe": [0.5767, 0.2974, 0.0270, 0.1856, 0.6273, 0.0707, 0.1882, 0.0753, 0.9911]]
        // Standardfälle mit den genauen Systemprofilen
        if farbraum == "srgb" && bildkurve == "2.2" { schicht.colorspace = CGColorSpace(name: CGColorSpace.sRGB); return }
        if farbraum == "srgb" && bildkurve == "709" { schicht.colorspace = CGColorSpace(name: CGColorSpace.itur_709); return }
        if farbraum == "p3" && bildkurve == "2.2" { schicht.colorspace = CGColorSpace(name: CGColorSpace.displayP3); return }
        if farbraum == "adobe" && bildkurve == "2.2" { schicht.colorspace = CGColorSpace(name: CGColorSpace.adobeRGB1998); return }
        let g: CGFloat = bildkurve == "2.4" ? 2.4 : 2.2
        let weiss: [CGFloat] = [0.9505, 1.0, 1.0890], schwarz: [CGFloat] = [0, 0, 0], gamma: [CGFloat] = [g, g, g]
        let matrix = primaer[farbraum] ?? primaer["srgb"]!
        schicht.colorspace = CGColorSpace(calibratedRGBWhitePoint: weiss, blackPoint: schwarz, gamma: gamma, matrix: matrix)
    }
    /// 10-Bit-Ausgabe an/aus (wird zwischen Bildern umgeschaltet)
    var zehnBit = true {
        didSet { if zehnBit != oldValue && !hdr { schicht.pixelFormat = zehnBit ? .bgr10a2Unorm : .bgra8Unorm } }
    }
    /// 10-Bit-HDR von der Karte (P010, BT.2020, PQ): Werte bleiben PQ-kodiert, die Ebene wird als HDR10 (PQ) markiert
    /// HDR kommt als 8 Bit (NV12, 4K60) statt P010
    var hdrAcht = false
    /// Option „HDR in 8 Bit mit voller Bildrate“ (1.12., defaults hdrAchtBitVoll, Standard aus): bei 8-Bit-HDR immer entbändern –
    /// PQ in 8 Bit hat ≈ 4× gröbere Stufen als SDR, sonst sieht man Ringe im Himmel
    let hdrAchtEntbaendern = ud.object(forKey: "hdrAchtBitVoll") as? Bool ?? false
    private var debandJetzt: Bool { debanding || (hdr && hdrAcht && hdrAchtEntbaendern) }
    var hdr = false {
        didSet {
            guard hdr != oldValue else { return }
            if hdr {
                schicht.pixelFormat = .bgr10a2Unorm
                schicht.colorspace = CGColorSpace(name: hdrHLG ? CGColorSpace.itur_2100_HLG : CGColorSpace.itur_2100_PQ)
                schicht.wantsExtendedDynamicRangeContent = true
                edrAnwenden()
            } else {
                schicht.edrMetadata = nil
                schicht.wantsExtendedDynamicRangeContent = false
                schicht.pixelFormat = zehnBit ? .bgr10a2Unorm : .bgra8Unorm
                farbraumAnwenden()
            }
            viertelZuruecksetzen = true
        }
    }
    private var bildNr: Float = 0
    /// HDR-Weiß in Nit: so hell wird das normale Weiß des Bildschirms (SDR-Weiß). 203 = Weiß nach HDR-Norm (BT.2408),
    /// kleiner = heller. Ohne HDR-Metadaten rechnet macOS PQ 1:1 um (Spiel-Weiß ~200 Nit = doppelt so hell wie das
    /// Bildschirm-Weiß) und schneidet alles über dem Spielraum ab – das sah überbelichtet aus (24.11.).
    var hdrWeiss: Float = ud.object(forKey: "hdrWeiss") as? Float ?? 203 { didSet { if hdr { edrAnwenden() } } }
    private func edrAnwenden() {
        if hdrHLG { schicht.edrMetadata = CAEDRMetadata.hlg; return }
        // HDR10 mit 1000 Nit Spitze (PS5-Standard): macOS mappt Spitzlichter weich in den Spielraum des Bildschirms
        schicht.edrMetadata = CAEDRMetadata.hdr10(minLuminance: 0.005, maxLuminance: 1000, opticalOutputScale: hdrWeiss)
    }
    /// HDR-Kurve HLG statt PQ (Kennzeichnung des Bildes; die Werte bleiben kodiert, nur die Ebene wird anders markiert)
    var hdrHLG = false {
        didSet {
            guard hdrHLG != oldValue, hdr else { return }
            schicht.colorspace = CGColorSpace(name: hdrHLG ? CGColorSpace.itur_2100_HLG : CGColorSpace.itur_2100_PQ)
            edrAnwenden()
        }
    }
    /// HDR je Bild aus der Kennzeichnung (kCVImageBufferTransferFunctionKey: PQ/HLG = HDR, sonst SDR) statt festem Schalter.
    /// Für Karten mit AT-Befehlen (Direktweg): Bilder, deren Kennzeichnung nicht zur Ebene passt, werden zurückgehalten, bis die
    /// Ebene (auf dem Hauptfaden) umgestellt ist – so erscheinen die SDR-Bilder direkt nach einem Moduswechsel nicht als PQ.
    /// Voraussetzung: die Quelle kennzeichnet JEDES Bild (karte10.ausgeben). Ohne Kennzeichnung gilt das Bild als SDR.
    var hdrAusBild = false
    private var hdrUmstellung = false            // unter `sperre`
    private var hdrZurueck = 0                   // zurückgehaltene Bilder seit der letzten Umstellung (Protokoll)
    /// passt die Kennzeichnung von `pb` zur Ebene? Sonst Umstellung anstoßen (einmal) und false (Bild nicht zeigen)
    private func hdrPasst(_ pb: CVPixelBuffer) -> Bool {
        let tf = CVBufferCopyAttachment(pb, kCVImageBufferTransferFunctionKey, nil) as? String
        let hlg = tf == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
        let soll = hlg || tf == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        if soll == hdr && (!soll || hlg == hdrHLG) { return true }
        sperre.lock(); let laeuft = hdrUmstellung; hdrUmstellung = true; hdrZurueck += 1; sperre.unlock()
        if !laeuft {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.hdrHLG = hlg
                self.hdr = soll
                self.sperre.lock(); self.hdrUmstellung = false; let n = self.hdrZurueck; self.hdrZurueck = 0; self.sperre.unlock()
                protokoll("Metal: Ebene nach Bildkennzeichnung auf \(soll ? (hlg ? "HDR (HLG)" : "HDR (PQ)") : "SDR") umgestellt, \(n) Bild(er) zurückgehalten")
            }
        }
        return false
    }

    // --- automatische Farberkennung (29.11.) ---
    /// Erkennung (Bereich/Matrix/Kurve) – läuft in `zeichne` mit; main.swift kann sie bei Moduswechseln zurücksetzen
    let farbErkennung = FarbErkennung()
    private var _farbErkannt = FarbInfo()
    /// zuletzt erkannte Farbwerte (für die Oberfläche: `farbErkannt.text`, z. B. "Full · BT.709 · SDR · 8-bit (measured)")
    var farbErkannt: FarbInfo { sperre.lock(); defer { sperre.unlock() }; return _farbErkannt }
    /// wird auf dem Hauptfaden gerufen, wenn sich ein erkannter Wert ändert
    var farbGeaendert: ((FarbInfo) -> Void)?

    /// Bildwiederholrate des Bildschirms hat sich geändert (gleicher Bildschirm, z. B. ProMotion → 60 Hz, 144 → 60 Hz):
    /// Zwischenbilder, Display-Link und Apple-Zeitplan rasten beim nächsten Bild auf die neue Rate ein.
    func bildschirmGeaendert(hz: Double) {
        guard hz > 1, abs(hz - bildschirmHz) > 0.5 else { return }
        let alt = bildschirmHz
        bildschirmHz = hz
        anzeigeNeu = true
        protokoll(String(format: "Metal: Bildschirm-Rate %.0f → %.0f Hz – Takt rastet neu ein", alt, hz))
        // Display-Link: verarbeite() vergleicht je echtem Bild die Soll-Rate (aus bildschirmHz) mit linkHz und startet ihn neu;
        // die Takt-Statistik des Links beginnt von vorn (alte Abstände hatten ein anderes Soll)
        zwSperre.lock(); linkFensterNeu = true; zwSperre.unlock()
    }

    // --- Zwischenbilder (Port von PushFPS, GPL-3.0-or-later, see docs/PROVENANCE.md) und Hochskalierung ---
    private var zwischen: ZwischenVerfahren?   // Built-in v1 (Zwischenbild) oder v2 (Zwischenbild2), siehe Zwischenbild2.gewaehlt
    private var hoch: Hochskalierer?
    /// Zwischenbilder an: echte Bilder der Quelle werden auf die Bildwiederholrate des Bildschirms aufgefüllt
    var zwischenbilderAn = ud.bool(forKey: "zwischenbilder") { didSet { if zwischenbilderAn { zwischenAnlegen() }; if zwischenbilderAn != oldValue { fgNeuerModus() } } }
    /// Zwischenbild (Shader-Übersetzung ≈1 s kalt) erst bei Bedarf anlegen – im Hintergrund; bis es fertig ist, läuft
    /// alles wie ohne Zwischenbilder (alle Stellen behandeln `zwischen == nil`). Leistung 29.11.: kalter Start −1 s
    private var zwischenWirdGebaut = false
    private func zwischenAnlegen() {
        zwSperre.lock()
        guard zwischen == nil, !zwischenWirdGebaut else { zwSperre.unlock(); return }
        zwischenWirdGebaut = true
        zwSperre.unlock()
        let d = device
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let t0 = CACurrentMediaTime()
            let z: ZwischenVerfahren? = Zwischenbild2.gewaehlt ? Zwischenbild2(device: d) : Zwischenbild(device: d)
            guard let self else { return }
            z?.hudSchutz = self.hudSchutz
            z?.qualitaet = ud.object(forKey: "zwischenQualitaet") as? Int ?? 1
            Zwischenbild.setzeSchmierSchutz(ud.object(forKey: "schmierSchutz") as? Int ?? 0)   // wie bisher: Einstellung vor Messstand
            self.zwSperre.lock(); self.zwischen = z; self.zwischenWirdGebaut = false; self.zwSperre.unlock()
            protokoll(String(format: "Zwischenbilder: %@ (angelegt in %.0f ms)", z != nil ? "bereit" : "nicht verfügbar", (CACurrentMediaTime() - t0) * 1000))
        }
    }
    /// höchstens so viele Bilder je echtem Bild (2 = verdoppeln, 4 = 30 → 120)
    var hoechstFaktor = ud.object(forKey: "zwischenFaktor") as? Int ?? 4
    var hochArt: String = ud.string(forKey: "hochskalierung") ?? "normal" { didSet { hoch?.art = Hochskalierer.Art(rawValue: hochArt) ?? .normal } }
    /// Zielauflösung für MetalFX: "auto" (Fenster/Bildschirm) oder HochZiel-Schlüssel ("1440p", "4k", "5k", "6k", "8k").
    /// Gilt nur, solange das Ziel über der Quelle liegt – sonst wie Auto (der Wunsch bleibt gespeichert).
    var hochZiel: String {
        get { sperre.lock(); defer { sperre.unlock() }; return _hochZiel }
        set { sperre.lock(); _hochZiel = newValue; sperre.unlock() }
    }
    private var _hochZiel: String = ud.string(forKey: "hochZiel") ?? "auto"
    /// für das Protokoll: was der Hochskalierer zuletzt gemacht hat ("" = nichts)
    private var hochInfo = ""          // unter `sperre` (liest messwert)
    private var hochInfoRoh = ""       // nur Render-Faden
    var hudSchutz = ud.object(forKey: "hudSchutz") as? Bool ?? true { didSet { zwischen?.hudSchutz = hudSchutz } }
    var bildschirmHz = 120.0
    /// Minikarte unten links (GTA u. ä.) nicht berechnen, sondern aus dem echten Bild nehmen
    /// Minikarte: 0 = flüssig (normal berechnet), 1 = echtes Bild (30 FPS), 2 = überblendet
    var minikarteArt = ud.object(forKey: "minikarteArt") as? Int ?? 0
    /// Zwischenbilder füllen höchstens bis zu dieser Bildrate auf (Nutzerwunsch: immer 60)
    var zielHz = ud.object(forKey: "zwischenZielHz") as? Double ?? 60
    func setzeQualitaet(_ q: Int) { zwischen?.qualitaet = q }
    // Zweites Verfahren: Apple rechnet das Zwischenbild in 1080p (VideoToolbox VTFrameRateConversion), Bypass
    // vergrößert es (appleZwischen.swift). Mit Puffer: Zwischenbilder kommen aus dem vorigen Paar.
    private var apple: AppleBild?
    /// fertige Apple-Zwischenbilder je Paar (Nummer des zweiten Bilds) → Ergebnis-Satz + Phasen; nur unter zwSperre
    private var appleErgebnis: [Int: (satz: Int, phasen: [Float], platzA: Int, platzB: Int)] = [:]
    /// Platz im Apple-Ring je echtem Bild (Nummer) – dort liegt das Bild in voller Größe für die Anzeige
    private var applePlaetze: [Int: Int] = [:]
    private var appleTreffer = 0, appleFehlt = 0
    private var applePlatz: Int?
    private lazy var appleEreignis: MTLSharedEvent? = device.makeSharedEvent()
    private lazy var appleHoerer = MTLSharedEventListener(dispatchQueue: appleFaden)
    /// Puffer für Apple: so viel später zeigen, dass Apples Zwischenbilder fertig sind (quality: normal ~25–30 ms,
    /// hoch ~31–43 ms; low latency: gemessenes p95 + 4 ms, 12–34 ms, Prüfstand ~18 ms Ø / 26 ms p95)
    private var appleVerzug: Double {
        if let v = Double(ProcessInfo.processInfo.environment["APPLE_VERZUG"] ?? "") { return v / 1000 }
        if let v = apple?.empfohlenerPuffer { return v }
        return appleHoch ? 0.048 : 0.034
    }
    private var appleNr = 0                    // nur unter zwSperre (verarbeite läuft unter zwSperre)
    private var appleAufbau = -1               // zuletzt gesehener AppleBild.aufbau (unter zwSperre)
    /// letzter Display-Link-Aufruf (unter `sperre`): ruft er nicht mehr (Fenster verdeckt, anderer Space, minimiert),
    /// zeigt der Link-Weg gar nichts – im Log „gezeigt 0 … 0 gezeichnet“. Einmal melden, statt still zu schweigen.
    private var linkLetzterTakt = 0.0, linkStummGemeldet = false
    /// Apple (low latency) mit eigenem Zeitplan statt Display-Link (29.11., Standard an; `-appleZeitplan NO` = alter Link-Weg)
    private let appleZeitplanErlaubt = ud.object(forKey: "appleZeitplan") as? Bool ?? true
    /// Zeitplan-Zustand: unter zwSperre (Zeichen-Faden und Rechen-Fäden)
    private var appleTakt = AppleTakt()
    /// Frame-Gen-Automatik (Dez. 2026, appletakt.swift): Ziel 60/120 aus dem Spieltakt, Pause bei 40 fps im 60-Hz-Signal,
    /// Fluss-Stufe bei Überlast (Zeichen-Faden, unter zwSperre)
    private var fgAuto = FgAuto()
    private var fgAutoZeit = 0.0, fgAutoStand = (zwischen: 0, gehalten: 0, verworfen: 0)
    /// Pixel des Bilds, für das der 120-Deckel der Automatik gilt (andere Auflösung → Deckel weg)
    private var fgAutoPixel = 0
    /// läuft der Zeitplan (nur im Zeichen-Faden geschrieben), nächste Weckzeit des Fadens
    private var azAn = false
    /// Vollbild (von der Aufnahme gesetzt): im Fenster rechnet der Apple-Zeitplan die Fenster-Reserve dazu (30.11.)
    var vollbild = false { didSet { if vollbild != oldValue { anzeigeNeu = true; anzeigeWechselZeit = CACurrentMediaTime() } } }
    /// letzter Anzeige-Wechsel (Vollbild ↔ Fenster, sichtbar ↔ verdeckt) für die Frame-Gen-Automatik (3060-Takt 30.11.)
    private var anzeigeWechselZeit = 0.0
    /// Fenster sichtbar (NSWindow.occlusionState, vom Hauptfaden gesetzt) – verdeckt zeigt macOS keine Bilder
    var fensterSichtbar = true { didSet { if fensterSichtbar != oldValue { anzeigeNeu = true; anzeigeWechselZeit = CACurrentMediaTime(); if fensterSichtbar { neuZeichnen() } } } }
    /// Vollbild-Wechsel läuft (vom Hauptfaden zwischen windowWill… und windowDid…/Fail gesetzt): keine Verdeckt-Sparlogik
    var vollbildWechsel = false
    /// verdeckt übersprungene Ausgaben (nur Render-Faden): jede 30. läuft als Probe trotzdem durch
    private var verdecktUebersprungen = 0
    /// Vollbild-Wechsel oder Sichtbarkeit geändert: Apple-Zeitplan beim nächsten Bild neu einrasten (Zeichen-Faden liest)
    private var anzeigeNeu = false
    /// Fenster-Reserve des Apple-Zeitplans (Flow): WindowServer zeigt ein Bild frühestens ~16 ms nach GPU-Ende; mit < 7 ms
    /// Reserve vor dem Ziel kommt es einen Takt später (Takt 25/8,5 ms statt 16,7). `defaults write … appleFensterReserveMs 0` = alt
    private let fensterReserve = (ud.object(forKey: "appleFensterReserveMs") as? Double ?? 7) / 1000
    /// Vollbild: kleine Reserve, damit die 5 % GPU-Bedarf über dem p95 nicht einen Takt später kommen (25/8,5 ms)
    private let vollbildReserve = (ud.object(forKey: "appleVollbildReserveMs") as? Double ?? 2) / 1000
    /// GPU-Bedarf je gezeigtem Bild (p95, Ausreißer verworfen) für den Apple-Zeitplan (unter `sperre`)
    private var gpuBedarf = GpuBedarf()
    /// derselbe Bedarf über ~4 s (480 Ausgabebilder) – nur für den 120-Deckel der Automatik (Fortnite-120: 0,5 s waren zu kurz)
    private var gpuBedarfLang: GpuBedarf = { var g = GpuBedarf(); g.kapazitaet = 480; return g }()
    /// Moduswechsel / Karten-Neustart / Frame-Gen-Schalter: 120-Deckel beim nächsten Durchlauf aufheben (unter `sperre`)
    private var fgDeckelAufhebenWunsch = false
    /// vom Kartenweg (neuer Modus, Neustart) – hebt den 120-Deckel der Frame-Gen-Automatik auf und vergisst den alten GPU-Bedarf
    func fgNeuerModus() { sperre.lock(); fgDeckelAufhebenWunsch = true; gpuBedarfLang.zuruecksetzen(); sperre.unlock() }
    /// Reserve nach gemessener Pünktlichkeit nachregeln (Flow; unter `sperre`) – Vollbild/VRR zeigt nicht sofort nach GPU-Ende
    private var nachregler = AnzeigeNachregler()
    /// Zeitplan läuft mit Built-in (sonst Low latency) – Zeichen-Faden
    private var azEigen = false
    /// Built-in im Zeitplan: Zwischenbilder werden direkt nach der Bewegung vorgerechnet (gleiche GPU-Warteschlange), weil
    /// Zwischenbild nur das jeweils neueste Paar kennt – bei 60 → 120 kommt das nächste Spielbild oft, bevor das Mittelbild des
    /// vorigen gezeigt ist. Ring aus 6 Texturen (volle Größe), je Spielbild-Nummer die Phasen (fertig je Phase). Alles unter zwSperre.
    private var vorRing: [MTLTexture] = [], vorPos = 0
    private var vorBilder: [Int: [(phase: Float, tex: MTLTexture, fertig: Bool)]] = [:]
    /// Phasenpuffer (Dez. 2026): je Phase ein eigener Befehlspuffer, fertig kodiert, aber erst abgeschickt, wenn die vorige Phase
    /// fertig ist UND ihr Anzeigebild schon in der GPU-Warteschlange liegt (oder erst nach dieser Phase drankommt) – sonst stünde
    /// das Anzeigebild des ersten Zwischenbilds hinter allen weiteren Phasen (eine Warteschlange, Messung 4K: 23 statt 10 ms).
    /// Vor der nächsten Bewegung wird alles Offene abgeschickt (Zwischenbild kennt nur das neueste Paar). Unter zwSperre.
    private var vorWarte: [(nr: Int, phase: Float, vorPhase: Float, cb: MTLCommandBuffer)] = []
    private var vorImFlug = 0
    /// Zeichen-Faden hat einen Schritt aus dem Zeitplan genommen, sein Anzeigebild aber noch nicht abgeschickt
    private var vorAnzeigeOffen = false
    /// GPU-Zeit einer Phase (langsam sinkender Höchstwert), für das Tor oben
    private var vorKosten = 0.007
    /// Stufen-Zeitstempel (3060-Takt 30.11., unter `sperre`): Bewegung GPU-Start/-Ende ab verarbeite-Beginn; Phase GPU-Start/-Ende
    /// ab Ankunft, Rückmeldung (Handler − GPU-Ende), Rasterabstand zum ersten Zwischenbild
    private var stufeBew: [(Double, Double)] = []
    private var stufePh: [(Double, Double, Double, Double)] = []
    private var letzterVorlauf = 0.0
    /// Drawables, die macOS nicht gezeigt hat (presentedTime 0): je Messung und in Folge (unter `sperre`)
    private var nichtGezeigt = 0, nichtGezeigtFolge = 0
    private var nichtGezeigtGemeldet = false
    private var azWeck: Double?
    private let appleFaden = DispatchQueue(label: "bypass.apple", qos: .userInteractive)
    private let appleRechenFaeden = [DispatchQueue(label: "bypass.apple.1", qos: .userInteractive),
                                     DispatchQueue(label: "bypass.apple.2", qos: .userInteractive)]
    private var warApple = false
    /// Verfahren aus den Einstellungen (zwischenVerfahren 2 = Apple, 0 = Bypass’ eigenes); Apple wird erst beim Einschalten angelegt.
    /// 29.11.: Standard ist Apple (low latency) – nie gewählt (kein Wert) oder früher LSFG (1, entfernt) → Apple (low latency)
    static func verfahrenUmstellen() -> Int {
        // Dez. 2026: Apple (quality) entfernt – alte Rückwege still aufräumen (appleArt 1 heißt jetzt Flow)
        for k in ["appleHdrQualitaet", "appleFluss4K"] where ud.object(forKey: k) != nil { ud.removeObject(forKey: k) }
        var v = ud.object(forKey: "zwischenVerfahren") as? Int
        // Dez. 2026: Flow entfernt (Nutzer) – wer Flow gewählt hatte (Apple + appleArt 1), bekommt still Built-in
        if v == 2, ud.integer(forKey: "appleArt") == 1 {
            ud.set(0, forKey: "zwischenVerfahren"); ud.set(0, forKey: "appleArt"); v = 0
            protokoll("Zwischenbilder: Flow entfernt → Built-in")
        }
        for k in ["appleVorhersage"] where ud.object(forKey: k) != nil { ud.removeObject(forKey: k) }
        if v == nil || v == 1 {
            ud.set(2, forKey: "zwischenVerfahren"); AppleBild.art = 0
            protokoll(v == nil ? "Zwischenbilder: Verfahren nie gewählt → Apple (low latency)" : "Zwischenbilder: LSFG entfernt → Apple (low latency)")
            return 2
        }
        return v ?? 2
    }
    var appleAn = MetalBild.verfahrenUmstellen() == 2 {
        didSet {
            if appleAn != oldValue { apple?.zuruecksetzen() }
            if appleAn && apple == nil { apple = AppleBild(device: device); apple?.hoch = appleHoch }
        }
    }
    /// Apple-Qualität: hoch = VideoToolbox „quality“ (langsamer, ~31 statt ~25 ms je Paar), sonst „normal“
    var appleHoch = ud.object(forKey: "appleHoch") as? Bool ?? false { didSet { apple?.hoch = appleHoch } }
    /// Bypass-Verfahren: Bewegungsfeld glätten, Fehler werden zu Wellen statt Flecken (25.11.)
    var passthruWellig = ud.object(forKey: "passthruWellig") as? Bool ?? false
    var appleStatus: String {
        guard let a = apple else { return appleAn ? "not available (needs macOS 15.4)" : "off" }
        return a.status + (a.rechenMs > 0 ? String(format: " · %.1f ms je Bildpaar", a.rechenMs) : "")
    }
    /// Low latency gewählt UND die Quelle passt (1080p oder kleiner, SDR, 8 Bit) – sonst läuft Built-in (Dez. 2026, Flow entfernt)
    private var appleAktiv: Bool { appleAn && apple != nil && appleQuelleOk }
    private var appleQuelleOk = true
    /// Automatik (FgAuto) meldet Überlast: sparsamer rechnen (LL 720p-Eingang, Built-in Sparstufe 1)
    private var fgSpar = false
    private var verbessertAktiv: Bool { zwischenbilderAn && (zwischen != nil || appleAktiv) || (hoch != nil && hochArt != "normal") || syphonAn }
    /// Zustand des verbesserten Wegs (nur im Zeichen-Faden benutzt)
    private var rgbRing: [MTLTexture] = []      // 3 Bilder: A, B und das gerade umgerechnete
    private var rgbIndex = 0
    private var lumaTex: MTLTexture?
    private var zwischenTex: MTLTexture?
    private var bTex: MTLTexture?                // neuestes echtes Bild (RGB)
    private var bPts = 0.0
    private var bAnkunft = 0.0
    private var letzteEchteAnkunft = 0.0
    /// letzte echte Bildabstände (pts) ohne Stand-Lücken; Paar nach einer Stand-Lücke = harter Wechsel
    private var spielTakte: [Double] = []
    private var paarSprung = false
    private var echtAbstand = 1.0 / 60          // geglätteter Abstand der echten Bilder
    private var vorigeViertel: [UInt8] = []      // für die Duplikat-Erkennung
    private struct Schritt { var phase: Float; var zeit: Double; var pts: Double; var zeigen: Double }
    private var plan: [Schritt] = []
    private var zuletztVerarbeitet: CMSampleBuffer?
    private var warZwischen = false
    /// vorigeViertel gehört der Karten-Warteschlange; der Faden fordert ein Zurücksetzen nur an
    private var viertelZuruecksetzen = false
    // Takt-Reparatur (nur auf der Karten-Warteschlange benutzt)
    private var letzteEchtePts = 0.0
    private var taktVerlauf: [Int] = [2]
    private var einzelneKurze = 0
    private var nachVerwurf = false              // voriges Bild wurde von der Takt-Reparatur verworfen
    private var reparierteTakte = 0
    private var letzterBp = 0.0
    /// Abstände echter Bilder in 60-Hz-Takten (1 = 16,7 ms, 2 = 33,3 ms, 3 = 50 ms …)
    private var abstandZaehler: [Int: Int] = [:]
    /// wie viel früher die GPU anfangen muss, damit das Bild zu seinem Zeitpunkt fertig ist (steigt sofort, sinkt langsam)
    private var gpuReserve = 0.004
    private var versatz = 0.0
    // Display-Link (Apple CAMetalDisplayLink, fest 60 Hz) für Zwischenbilder: der Bildschirm fragt je Takt nach
    // einem Bild und nennt den genauen Anzeigezeitpunkt; die Phase wird genau dafür gerechnet. Kein ProMotion-Kippen.
    private var taktLink: CAMetalDisplayLink?
    private let taktHelfer = TaktHelfer()
    private var taktFaden: Thread?
    private let zwSperre = NSLock()
    private var linkAn = false
    private var linkN = 2
    /// typischer Paar-Abstand (Median) zu linkN – für die Takt-Sperre m und die Raster-Prüfung (linkEa ist der rohe Abstand)
    private var linkEaN = 1.0 / 30
    private var linkEa = 1.0 / 30
    private var linkVersatz = 0.0
    private var linkLetztesZiel = 0.0, linkAbstaende: [Double] = [], linkVorlauf: [Double] = []
    private var linkErstPts = -1.0, linkErst: [Double] = [], linkErstSprung: [Int] = []
    private var linkGezeigt = (pts: -1.0, phase: -1.0)
    private var linkHz = 60.0
    private let linkVoll = ud.object(forKey: "displayLinkVoll") as? Bool ?? false
    private let linkSpaet = ud.object(forKey: "displayLinkSpaet") as? Bool ?? false
    private let displayLinkErlaubt = ud.object(forKey: "displayLink") as? Bool ?? true
    private var taktRunLoop: RunLoop?
    // --- Phasen-Raster (26.11.): feste Phasen k/n je Paar statt fortlaufender Phase (siehe rasterTakt) ---
    /// an (Standard): je Spielbild genau n−1 Zwischenbilder, B immer echt; aus = alter Weg (Phase für den genauen Zielzeitpunkt)
    private let phasenRaster = ud.object(forKey: "phasenRaster") as? Bool ?? true
    /// Reserve (s) zwischen geschätztem GPU-Ende eines Zwischenbilds und dem Zielzeitpunkt, sonst wird gehalten
    private let rasterReserve = (ud.object(forKey: "rasterReserveMs") as? Double ?? 3) / 1000
    /// Hysterese (s) fürs freiwillige Überspringen (muss so viel Luft über dem Halte-Punkt haben, 30 Paare in Folge)
    private let rasterHysterese = (ud.object(forKey: "rasterHystereseMs") as? Double ?? 4) / 1000
    private var messEcht: [Double] = []              // GPU-Dauer der Ausgabe echter Bilder (nur unter `sperre`)
    private var bNr = 0                              // laufende Nummer des neuesten echten Bilds (B); nur unter zwSperre
    private var ringNr = [-1, -1, -1]                // Bildnummer je Platz im rgbRing
    private var ringPts = [0.0, 0.0, 0.0]            // Kartenzeit je Platz
    private var ringN = [2, 2, 2]                    // Schritte des Paars, das mit diesem Bild endet (aus dem rohen Abstand)
    private var bBereitZeit = 0.0                    // wann der Puffer mit Umrechnung + Bewegung für B abgeschickt wurde
    private var rasterNr = -1, rasterK = 0, rasterN = 0   // zuletzt gezeigter Schritt: Paar (Nummer von B), Stufe k von n (k = n: echtes B)
    private var rasterLetzte: MTLTexture?            // zuletzt gezeigte Quelle (zum Halten eines Zwischenbilds bei n ≥ 3)
    private var rasterVorsprung = 0                  // Paare in Folge mit einem Takt unnötiger Verzögerung
    // Statistik je Link-Protokollzeile (300 Takte)
    private var rasterHalte = 0, rasterGpuHalte = 0, rasterSpruenge = 0, rasterFreiwillig = 0, rasterZwischen = 0
    // Messung für Raster und Lastregler (nur unter `sperre`): GPU-Dauer der Bewegungs-Puffer (je echtem Bild) und der
    // Zwischenbild-Puffer (ohne die Wartezeit auf die Bewegung)
    private var messBewegung: [Double] = []
    /// Zwischenbild-Dauer mit Zeitstempel: für die Halte-Entscheidung zählen nur die jüngsten (≤ 1,5 s). Sonst friert ein
    /// Lastspitzen-Wert ein – gehaltene Paare liefern keine neue Messung (Prüfung 25.11.: Zwischenbilder blieben dauerhaft aus)
    private var messZwischen: [Double] = [], messZwischenZeit: [Double] = []
    /// Reserve nur der Zwischenbilder (+ je GPU-Halten eine „zu spät“-Marke) für den Lastregler – echte Bilder verdünnen sonst
    private var messReserveZw: [Double] = []
    private var messGen = 0                          // Generation der Messreihen (nur unter `sperre`)
    private var rasterGpuFolge = 0                   // GPU-Halten in Folge
    private var rasterProbeZeit = 0.0                // letzte erzwungene Probe beim GPU-Halten (höchstens alle 0,3 s)
    private var letzterTaktRaster = false            // lief der vorige gezeichnete Takt über das Raster? (sonst neu einrasten)
    private var paarUnpassend: [Bool] = []           // letzte 15 Paare: Schritte passen nicht auf ganze Takte (25 fps, über der Kappe)
    private var rasterPaarOk = true                  // mit Hysterese: aus ab 6 von 15 unpassenden Paaren, an ab höchstens 3
    private var linkGpuEndeSchaetz = 0.0             // geschätztes GPU-Ende des zuletzt abgeschickten Link-Bilds (n ≥ 3)
    /// Raster nur bei sauberem Link-Takt (Wächter); bei ~50 Hz/unruhig die fortlaufende Phase (Inhalt nach Zielzeit)
    private var rasterTaktOk = true, rasterTaktGut = 0
    /// Wächter-Fenster nach Link-Start/Hz-Wechsel neu beginnen (vom Hauptfaden gesetzt, im Takt-Faden ausgewertet)
    private var linkFensterNeu = false
    private var taktLinkNeu = true                   // erster Start eines Links (Fenster dann ebenfalls neu)
    private var linkKurz: [Double] = [], linkUeberspringen = 0
    private var bewegungFertigNr = -1, bewegungGpuEnde = 0.0
    // Link-Wächter: im Vollbild (ProMotion/VRR) rastet der Link nach Störungen (Vollbild-Wechsel, verspätete Bilder) mal sauber
    // auf 16,67 ms ein, mal unruhig (12,5/20,8 ms, über 60 Bilder/s) oder auf ~50 Hz (Protokoll 25.11.). Erkennen (immer, ins
    // Protokoll) und auf Wunsch (linkWaechter) den Link kurz anhalten und neu starten.
    private let linkWaechter = ud.bool(forKey: "linkWaechter")
    private var linkFenster: [Double] = [], linkWaechterAb = 0.0, linkNeuVersuche = 0
    // --- Lastregler (26.11.): bevor Bilder zu spät kommen, teure Zwischenbild-Teile stufenweise ab-, mit Abstand wieder anschalten ---
    private let lastReglerAn = ud.object(forKey: "lastRegler") as? Bool ?? true
    /// höchste Sparstufe (Nutzerwunsch 25.11.: lieber kurz weniger als 60 FPS als Ziehen am Kopf). Stufe 1 = Vektoren aus der
    /// Viertelgröße kostet laut Prüfstand keine Qualität; Weich-Nachlauf, Splat und Halo (der Schutz bei Schwenks) bleiben an.
    /// Ist es trotzdem zu knapp, hält das Raster ein Bild statt es verspätet zu zeigen.
    private let lastHoechst = max(0, min(5, ud.object(forKey: "lastReglerHoechst") as? Int ?? 1))
    private var lastStufe = 0, lastWechsel = 0.0, lastGutAb = 0.0, lastHochWarte = 4.0, lastHochZuletzt = -100.0
    private static let lastNamen = ["alles an", "Vektoren aus Viertelgröße", "auch ohne Weich-Nachlauf", "auch ohne Splat", "auch ohne Halo", "auch ohne KGLATT"]
    private func linkStarten(hz: Double) {
        guard linkAn else { return }
        if taktFaden == nil {
            let bereit = DispatchSemaphore(value: 0)
            let t = Thread { [weak self] in
                echtzeitFaden(periodeMs: 16.6, rechenMs: 2.0, grenzeMs: 6.0)
                self?.taktRunLoop = RunLoop.current
                // Dauer-Quelle, damit die Schleife auch ohne Link läuft
                RunLoop.current.add(Port(), forMode: .default)
                bereit.signal()
                while true { RunLoop.current.run(mode: .default, before: .distantFuture) }
            }
            t.name = "Takt"; t.qualityOfService = .userInteractive
            taktFaden = t; t.start()
            bereit.wait()
        }
        if taktLink == nil {
            // 3 Puffer setzen, solange noch kein Link hängt (danach verbietet macOS Änderungen);
            // mit 2 kommt der Link nicht hinterher (gemessen 13/16,5/29,5 ms statt 16,7)
            schicht.maximumDrawableCount = 3
            schicht.displaySyncEnabled = true
            let l = CAMetalDisplayLink(metalLayer: schicht)
            taktHelfer.mb = self
            l.delegate = taktHelfer
            l.preferredFrameLatency = Float(ud.object(forKey: "linkLatenz") as? Int ?? 1)
            taktLink = l
            taktRunLoop?.perform { l.add(to: .current, forMode: .default) }
        }
        zwSperre.lock()
        if abs(hz - linkHz) > 0.5 || taktLinkNeu { linkFensterNeu = true }
        linkHz = hz; taktLinkNeu = false
        zwSperre.unlock()
        let f = Float(hz)
        taktLink?.preferredFrameRateRange = CAFrameRateRange(minimum: f, maximum: f, preferred: f)
        taktLink?.isPaused = false
        protokoll("Display-Link an: fest \(Int(hz)) Hz")
    }
    /// Link vom Layer lösen (danach gelten wieder VSync/Puffer des normalen Wegs)
    private func linkLoesen() {
        guard !linkAn, let l = taktLink else { return }
        l.invalidate()
        taktLink = nil
        zwSperre.lock(); taktLinkNeu = true; zwSperre.unlock()
        schicht.maximumDrawableCount = 2
        schicht.displaySyncEnabled = vsyncWunsch
        protokoll("Display-Link aus")
    }
    /// Takt-Raster des Bildschirms: letzte echte Anzeigezeit (immer ein Bildschirmtakt) und zuletzt belegter Takt
    private let taktRaster = ud.object(forKey: "taktRaster") as? Bool ?? true
    /// "raster" = Zeitpunkt auf dem Bildschirmraster, "dauer" = Mindestanzeigedauer (ProMotion)
    private let taktArt = ud.string(forKey: "taktArt") ?? "raster"
    private var rasterNull = 0.0
    private var phaseX = 0.0, phaseY = 0.0
    private var letzterTakt = 0.0
    /// Anzeigezeit auf das Bildschirmraster legen: Ziel ist ein bestimmter Takt, geschickt wird ein halber Takt
    /// davor – so kann Zittern (Fenster/WindowServer, Wecken) das Bild nicht mehr in den Nachbartakt schieben.
    /// Solange es passt, bleibt der Rhythmus fest (z. B. genau jeder 2. Takt bei 60 auf 120 Hz).
    private func aufRaster(_ z: Double, schritt: Double, fruehestens: Double) -> Double {
        sperre.lock(); let r0 = rasterNull; sperre.unlock()
        let T = 1.0 / max(30, bildschirmHz)
        guard taktRaster, r0 > 0, schritt >= T * 0.9 else { return z }
        var idx = ((z - r0) / T).rounded()
        if letzterTakt > 0 {
            let erwartet = ((letzterTakt + (schritt / T).rounded() * T - r0) / T).rounded()
            if abs(idx - erwartet) <= 1 { idx = erwartet }
        }
        // nie so früh, dass die GPU es nicht mehr schafft
        while r0 + idx * T - T * 0.5 < fruehestens { idx += 1 }
        let v = r0 + idx * T
        letzterTakt = v
        return v - T * 0.5
    }
    // Plan-Statistik: geplant / gezeichnet / beim nächsten echten Bild noch offen (verworfen) / verspätet (>2 ms)
    private var pGeplant = 0, pGezeichnet = 0, pVerworfen = 0, pSpaet = 0
    private(set) var planStatistik = ""
    private var diagAb: [Int: Int] = [:], diagRes: [Int: Int] = [:]
    private var ausgabeAbstandMs = 0.0
    private var summeEcht = 0.0, anzahlEcht = 0, tFadenAnzahl = 0
    // Statistik je Sekunde
    private var echteBilder = 0, doppelte = 0, erzeugte = 0
    private(set) var spielFPS = 0, ausgabeFPS = 0, zusatzMs = 0.0
    /// Karte → Bildschirm nur für echte Bilder (im verbesserten Weg)
    private(set) var echtMs = 0.0
    /// GPU-Zeit je echtem Bild für Umrechnen + Bewegung schätzen (ms, Mittel der letzten Sekunde)
    private(set) var bewegungMs = 0.0
    private var bewegungSumme = 0.0, bewegungAnzahl = 0
    /// Anteil der echten Bilder, die die Takt-Reparatur in der letzten Sekunde aussortiert hat (0…1)
    private(set) var reparaturAnteil = 0.0
    /// Anteil der GPU-Zeit für Bypass in der letzten Messung (0…1)
    private(set) var gpuLast = 0.0
    private var letzteMessung = CACurrentMediaTime()
    // --- GPU-Lastregler (29.11.): Ziel 80–90 % GPU-Belegung, gemessen über ALLE Bypass-Befehlspuffer + Apples Rechenzeit ---
    /// abschaltbar mit `defaults write local.zockfenster gpuRegler -bool false`
    /// mit Zwischenbildern MetalFX wie ohne (Ziel über dem Fenster erlaubt, schon ab 1,05×) – Standard aus (29.11.)
    private let fgMetalFXVoll = ud.bool(forKey: "fgMetalFXVoll")
    private let gpuReglerAn = ud.object(forKey: "gpuRegler") as? Bool ?? false   // Nutzer will keinen Qualitäts-Regler – nur Messung
    private var regler = GpuRegler()
    /// Stufe des Reglers (Zeichen-Faden liest, Messung schreibt; Int-Zugriff ohne Sperre unkritisch)
    private var reglerStufe = 0
    private var reglerMetalFXDa = false, reglerZielUeberFenster = false
    private var reglerBericht = 0.0
    /// GPU-Belegung (0…1) und Stufe für die volle Anzeige (stil.swift liest)
    static var reglerLive: (last: Double, eigen: Double, apple: Double, stufe: Int, msJeBild: Double) = (0, 0, 0, 0, 0)
    // --- Ankunfts-Glättung ohne Zwischenbilder (29.11., appletakt.swift) ---
    /// abschaltbar mit `defaults write local.zockfenster ankunftGlaetten -bool false`
    private let glaettenAn = ud.object(forKey: "ankunftGlaetten") as? Bool ?? true
    private var glaetter = AnkunftsGlaetter()
    /// Ankunft → GPU fertig (s), langsam sinkender Höchstwert: so liegt jedes gehaltene Bild im gleichen Abstand zum Raster
    private var glattBereit = 0.004
    private var glattBericht = 0.0
    /// Anzeigezeit des nächsten Plan-Schritts ohne Zwischenbilder (nur Zeichen-Faden)
    private var glattNaechstes: Double?
    /// feste Spiel-Bildrate (0 = automatisch erkennen). Bei fest 30 gilt ein Bild nach nur 1 Takt immer als Doppel.
    var spielFest = ud.integer(forKey: "spielBildrate")
    /// Bildschirmfoto: das nächste echte Bild (RGB) wird ausgelesen
    private var fotoWunsch: ((CGImage?) -> Void)?
    private var statistikAb = CACurrentMediaTime()

    // Messung Karte → Bildschirm
    private let sperre = NSLock()
    private var summe = 0.0, anzahl = 0, verworfen = 0

    init?() {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { return nil }
        device = d; warteschlange = q
        if ud.object(forKey: "fgEigeneQueue") as? Bool ?? true, let fq = d.makeCommandQueue(), let ev = d.makeEvent() {
            fq.label = "Bypass Frame Gen"; q.label = "Bypass Anzeige"; fgSchlange = fq; fgEreignis = ev
        } else { fgSchlange = nil; fgEreignis = nil }
        chipName = d.name
        vierKErlaubt = ud.object(forKey: "vierKZwischenbilder") as? Bool ?? MetalBild.vierKChip(d.name)
        guard let lib = try? d.makeLibrary(source: shaderQuelle, options: nil) else { return nil }
        func pipe(_ fs: String, _ fmt: MTLPixelFormat = .bgr10a2Unorm) -> MTLRenderPipelineState? {
            let p = MTLRenderPipelineDescriptor()
            p.vertexFunction = lib.makeFunction(name: "vs")
            p.fragmentFunction = lib.makeFunction(name: fs)
            p.colorAttachments[0].pixelFormat = fmt
            return try? d.makeRenderPipelineState(descriptor: p)
        }
        guard let a = pipe("fsNV12"), let b = pipe("fsYUY2"), let a8 = pipe("fsNV12", .bgra8Unorm), let b8 = pipe("fsYUY2", .bgra8Unorm) else { return nil }
        nv12 = a; yuy2 = b; nv12_8 = a8; yuy2_8 = b8
        guard let r10 = pipe("fsRGB"), let r8 = pipe("fsRGB", .bgra8Unorm), let fn = lib.makeFunction(name: "zuRGB"),
              let zp = try? d.makeComputePipelineState(function: fn) else { return nil }
        rgbAus = r10; rgbAus8 = r8; zuRGB = zp
        func textPipe(_ fmt: MTLPixelFormat, _ fs: String = "fsText") -> MTLRenderPipelineState? {
            let p = MTLRenderPipelineDescriptor()
            p.vertexFunction = lib.makeFunction(name: "vsText"); p.fragmentFunction = lib.makeFunction(name: fs)
            let c = p.colorAttachments[0]!
            c.pixelFormat = fmt; c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? d.makeRenderPipelineState(descriptor: p)
        }
        guard let t10 = textPipe(.bgr10a2Unorm), let t8 = textPipe(.bgra8Unorm), let th = textPipe(.bgr10a2Unorm, "fsTextHDR") else { return nil }
        text10 = t10; text8 = t8; textHDR = th
        CVMetalTextureCacheCreate(nil, nil, d, nil, &cache)
        schicht.device = d
        schicht.pixelFormat = .bgr10a2Unorm          // 10 Bit: keine neuen Stufen bei der Umrechnung
        schicht.framebufferOnly = true
        schicht.maximumDrawableCount = 2            // so wenig Vorrat wie möglich
        schicht.allowsNextDrawableTimeout = true
        schicht.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        schicht.backgroundColor = NSColor.black.cgColor
        schicht.isOpaque = true
        schicht.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        // Prüfwerkzeug: Metal-HUD zeigt u. a. ob direkt oder zusammengesetzt ausgegeben wird
        if ud.bool(forKey: "metalHUD") { schicht.developerHUDProperties = ["mode": "default", "logging": "default"] }
        // Zwischenbilder (Port von PushFPS) und MetalFX-Hochskalierer   // PushFPS, GPL-3.0-or-later, see docs/PROVENANCE.md
        // (Zwischenbild erst bei Bedarf, siehe zwischenAnlegen)
        hoch = Hochskalierer(device: d)
        Zwischenbild.setzeSchmierSchutz(ud.object(forKey: "schmierSchutz") as? Int ?? 0)
        Zwischenbild.setzeDetail(ud.object(forKey: "fgDetail") as? Int ?? 2)
        hoch?.art = Hochskalierer.Art(rawValue: hochArt) ?? .normal
        // Apple nur, wenn in den Einstellungen gewählt (29.11.: Standard Apple (low latency), LSFG entfernt)
        if appleAn { apple = AppleBild(device: d) }
        apple?.hoch = appleHoch
        // Unschärfe hinter den Einstellungen: Bild-Pipelines für die Float-Zwischentextur + Auflegen mit Deckkraft
        func kopiePipe(_ fmt: MTLPixelFormat) -> MTLRenderPipelineState? {
            let p = MTLRenderPipelineDescriptor()
            p.vertexFunction = lib.makeFunction(name: "vs"); p.fragmentFunction = lib.makeFunction(name: "fsKopie")
            let c = p.colorAttachments[0]!
            c.pixelFormat = fmt; c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? d.makeRenderPipelineState(descriptor: p)
        }
        var wp: [String: MTLRenderPipelineState] = [:]
        wp["nv12_16"] = pipe("fsNV12", .rgba16Float); wp["yuy2_16"] = pipe("fsYUY2", .rgba16Float); wp["rgb_16"] = pipe("fsRGB", .rgba16Float)
        wp["kopie16"] = kopiePipe(.rgba16Float); wp["kopie10"] = kopiePipe(.bgr10a2Unorm); wp["kopie8"] = kopiePipe(.bgra8Unorm)
        weichPipes = wp
        protokoll("Zwischenbilder: \(zwischenbilderAn ? "werden angelegt" : "erst bei Bedarf"), Hochskalierer: \(hoch != nil ? "bereit" : "nicht verfügbar")")
        if zwischenbilderAn { zwischenAnlegen() }
    }

    /// true = mit Bildschirm-Takt (kein Reißen), false = sofort (kann reißen)
    var vsync: Bool {
        get { vsyncWunsch }
        set {
            vsyncWunsch = newValue
            guard taktLink == nil else { return }   // mit Display-Link verwaltet macOS VSync und Puffer selbst
            schicht.displaySyncEnabled = newValue; schicht.maximumDrawableCount = newValue ? vrrPuffer : 2
        }
    }
    /// gewünschte Einstellung; im verbesserten Weg wird VSync abgeschaltet, wenn die Ausgabe die Obergrenze
    /// des Bildschirms erreicht (gemessen: Zwischenbilder 60 → 120 mit VSync 67 ms statt ca. 25 ms)
    private var vsyncWunsch = false
    /// tatsächlicher Zustand (im verbesserten Weg kann er vom Wunsch abweichen)
    var syncAktiv: Bool { schicht.displaySyncEnabled && !linkAn }

    // Info-Text wird ins Bild gezeichnet (keine eigene Ebene → macOS kann im Vollbild direkt ausgeben)
    private var textTextur: MTLTexture?
    private var textGroesse = CGSize.zero
    private var textRechts = false
    private var hinweisTextur: MTLTexture?
    private var hinweisGroesse = CGSize.zero
    private var hinweisBis = 0.0
    private var letztesSB: CMSampleBuffer?

    /// Werte für den Shader (Bildeinstellungen, Farbe, Vergleich); breite = Drawable-Breite in Pixeln
    // MARK: Syphon (Bild an OBS & Co. – OBS hat die Quelle „Syphon Client“ eingebaut)
    /// Fertiges Bild (Zwischenbilder, Farbe, Bildeinstellungen – ohne Statistik/Hinweise) in Quellauflösung über Syphon teilen.
    /// Geteilt wird über den Grafikspeicher (IOSurface), ohne Kopie zur CPU.
    var syphonAn = ud.bool(forKey: "syphon") { didSet { if !syphonAn { syphonStoppen() } } }
    private var syphonServer: AnyObject?
    private var syphonTex: MTLTexture?
    private var syphonFehler = false
    private typealias SyphonInit = @convention(c) (AnyObject, Selector, NSString, MTLDevice, NSDictionary?) -> Unmanaged<AnyObject>?
    private typealias SyphonSenden = @convention(c) (AnyObject, Selector, MTLTexture, MTLCommandBuffer, NSRect, ObjCBool) -> Void
    private typealias SyphonStop = @convention(c) (AnyObject, Selector) -> Void

    private func syphonBereit() -> AnyObject? {
        if let s = syphonServer { return s }
        if syphonFehler { return nil }
        // OBS bringt die Syphon-Bibliothek mit – dieselbe, mit der es Syphon-Quellen empfängt
        let pfade = [Bundle.main.privateFrameworksPath.map { $0 + "/Syphon.framework/Versions/A/Syphon" },
                     "/Applications/OBS.app/Contents/Frameworks/Syphon.framework/Versions/A/Syphon"].compactMap { $0 }
        guard pfade.contains(where: { dlopen($0, RTLD_NOW) != nil }), let cls = NSClassFromString("SyphonMetalServer") else {
            syphonFehler = true; protokoll("Syphon: Bibliothek nicht gefunden (OBS installiert?)"); return nil
        }
        let selInit = NSSelectorFromString("initWithName:device:options:")
        guard let roh = (cls as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let imp = class_getMethodImplementation(cls, selInit) else { syphonFehler = true; return nil }
        let f = unsafeBitCast(imp, to: SyphonInit.self)
        syphonServer = f(roh, selInit, "Bypass" as NSString, device, nil)?.takeRetainedValue()
        protokoll("Syphon: Server „Bypass“ \(syphonServer != nil ? "gestartet" : "fehlgeschlagen")")
        if syphonServer == nil { syphonFehler = true }
        return syphonServer
    }

    /// Syphon-Konvention (OpenGL-Erbe): Zeile 0 der geteilten IOSurface ist die UNTERE Bildzeile – OBS' „Syphon Client“ (OpenGL)
    /// zeichnet die Surface deshalb gespiegelt. Bis 1.12. ging das Metal-Bild (Zeile 0 = oben) mit `flipped:NO` hinaus: in OBS
    /// und in jeder OBS-Aufnahme stand das Bild kopfüber (Nutzer-Aufnahmen 1.12., OBS 32.1.2, Quelle „Syphon Client“; geprüft mit
    /// OBS' Syphon.framework: `flipped:NO` legt Zeile 0 = oben ab, `flipped:YES` Zeile 0 = unten).
    /// Jetzt: beim Kopieren in die Syphon-Textur selbst spiegeln (skala.y = −1, kostet nichts) und `flipped:NO` lassen – so kopiert
    /// Syphon per Blit statt mit einem eigenen Zeichendurchgang.
    /// `defaults write local.zockfenster syphonMetalZeilen -bool true` = alte Ausrichtung (nur für Empfänger, die Metal-Zeilen erwarten)
    var syphonMetalZeilen = ud.bool(forKey: "syphonMetalZeilen")
    /// Anzeigezeit des zuletzt geteilten Bilds: Syphon höchstens ~60 Bilder/s (OBS nimmt mit 60 auf – bei 120 Hz Ausgabe war
    /// jedes zweite 4K-Bild umsonst kopiert, zweimal 33 MB je Bild auf der GPU, während Frame Gen dieselbe GPU braucht)
    private var syphonLetzt = -1.0
    static let syphonMindestAbstand = 0.0155

    /// Teilen nötig? (gleichmäßig: bei 120 Hz jedes zweite Bild, bei 60 Hz jedes)
    private func syphonFaellig(_ zeit: Double) -> Bool {
        if syphonLetzt >= 0, zeit >= syphonLetzt, zeit - syphonLetzt < MetalBild.syphonMindestAbstand { return false }
        syphonLetzt = zeit
        return true
    }

    /// Kopie in die Syphon-Textur (gespiegelt, siehe oben) – im Anzeige-Puffer, weil `quelle` danach wiederverwendet wird
    @discardableResult
    func syphonKopie(_ quelle: MTLTexture, cb: MTLCommandBuffer, par: ShaderP) -> MTLTexture? {
        let w = quelle.width, h = quelle.height
        if syphonTex?.width != w || syphonTex?.height != h {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
            syphonTex = device.makeTexture(descriptor: d)
        }
        guard let ziel = syphonTex else { return nil }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = ziel; rp.colorAttachments[0].loadAction = .dontCare; rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return nil }
        var skala = SIMD2<Float>(1, syphonMetalZeilen ? 1 : -1)
        var p = par; p.exakt = 1   // gleiche Größe → pixelgenau
        enc.setRenderPipelineState(rgbAus8)
        enc.setVertexBytes(&skala, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
        enc.setFragmentTexture(quelle, index: 0)
        enc.setFragmentBytes(&p, length: MemoryLayout<ShaderP>.stride, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
        return ziel
    }

    /// Syphon-Textur an den Server geben (eigener Befehlspuffer NACH dem Anzeige-Puffer: das Anzeigebild wartet nicht auf
    /// Syphons Blit; dieselbe Warteschlange hält die Reihenfolge, die nächste Kopie kommt erst danach)
    @discardableResult
    func syphonVeroeffentlichen(_ ziel: MTLTexture, server: AnyObject? = nil) -> MTLCommandBuffer? {
        guard let server = server ?? syphonBereit(), let cb = warteschlange.makeCommandBuffer() else { return nil }
        cb.label = "Bypass Syphon"
        let sel = NSSelectorFromString("publishFrameTexture:onCommandBuffer:imageRegion:flipped:")
        guard let imp = class_getMethodImplementation(object_getClass(server), sel) else { return nil }
        unsafeBitCast(imp, to: SyphonSenden.self)(server, sel, ziel, cb, NSRect(x: 0, y: 0, width: ziel.width, height: ziel.height), ObjCBool(false))
        cb.commit()
        return cb
    }
    /// nur für den Selbsttest: Befehlspuffer der Anzeige-Warteschlange
    func testBefehl() -> MTLCommandBuffer? { warteschlange.makeCommandBuffer() }

    /// nur für den Selbsttest (--orientierung-test): Syphon-Server unter eigenem Namen, nil = Syphon fehlt
    func syphonTestServer(_ name: String) -> AnyObject? {
        let pfade = [Bundle.main.privateFrameworksPath.map { $0 + "/Syphon.framework/Versions/A/Syphon" },
                     "/Applications/OBS.app/Contents/Frameworks/Syphon.framework/Versions/A/Syphon"].compactMap { $0 }
        guard pfade.contains(where: { dlopen($0, RTLD_NOW) != nil }), let cls = NSClassFromString("SyphonMetalServer") else { return nil }
        let selInit = NSSelectorFromString("initWithName:device:options:")
        guard let roh = (cls as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let imp = class_getMethodImplementation(cls, selInit) else { return nil }
        return unsafeBitCast(imp, to: SyphonInit.self)(roh, selInit, name as NSString, device, nil)?.takeRetainedValue()
    }
    /// nur für den Selbsttest: Werte, wie sie der Ausgabe-Durchgang setzt (SDR bzw. HDR)
    func syphonTestWerte(hdr h: Bool) -> ShaderP {
        var p = ShaderP(); p.voll = h ? 2 : 0; p.exakt = 1
        return p
    }

    private func syphonStoppen() {
        guard let s = syphonServer else { return }
        let sel = NSSelectorFromString("stop")
        if let imp = class_getMethodImplementation(object_getClass(s), sel) { unsafeBitCast(imp, to: SyphonStop.self)(s, sel) }
        syphonServer = nil
        protokoll("Syphon: Server beendet")
    }

    private func shaderWerte(voll: Bool, deband: Bool, texel: SIMD2<Float>, exakt: Bool, breite: Float) -> ShaderP {
        var p = ShaderP()
        p.voll = voll ? 1 : 0; p.deband = deband ? 1 : 0; p.texel = texel; p.zeit = bildNr * 0.37; p.exakt = exakt ? 1 : 0
        if hdr { p.voll = hdrAcht ? 3 : 2; if !hdrAcht { p.deband = 0 } }
        p.bild = bildAnpassung
        let f = farbe
        if !f.aus {
            if !f.farbNeutral {
                p.korr = 1
                p.farbe = SIMD4(f.temperatur, f.toenung, f.dynamik, 0)
                p.lift = f.schatten.vektor(0.12, 0.12); p.mitte = f.mitten.vektor(0.30, 0.35)
                p.gain = f.lichter.vektor(0.30, 0.35); p.versatz = f.gesamt.vektor(0.08, 0.10)
            }
        }
        // Schärfe gehört zum Reiter Bild: wirkt auch, wenn die Farbkorrektur aus ist
        p.scharf = f.schaerfe
        if original { p.teilung = 1e9 }
        else if vergleich { p.teilung = (breite * 0.5).rounded(); p.linie = max(1, Float(schicht.contentsScale)) }
        return p
    }

    // MARK: Kartenformate (Fehlerliste 29.11.: vorher nur yuvs und 4:2:0 biplanar – 2vuy/BGRA blieben schwarz, 420f wurde ignoriert)

    enum KartenFormat: Equatable {
        case biplanar8(voll: Bool)       // 420v / 420f
        case biplanar10(voll: Bool)      // x420 (P010) / xf20
        case gepackt(MTLPixelFormat)     // yuvs (.gbgr422) / 2vuy (.bgrg422): Abtastung .gbr = Y, Cb, Cr
        case bgra                        // fertiges RGB
        case unbekannt
        var zehnBit: Bool { if case .biplanar10 = self { return true }; return false }
        /// Bereich steht im Format selbst (420f/xf20 voll, 420v/x420 begrenzt) – nil = muss gemessen werden
        var bereichAusFormat: Bool? {
            switch self {
            case .biplanar8(let v), .biplanar10(let v): return v
            case .bgra: return true
            default: return nil
            }
        }
    }
    static func kartenFormat(_ px: OSType) -> KartenFormat {
        switch px {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: return .biplanar8(voll: false)
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: return .biplanar8(voll: true)
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: return .biplanar10(voll: false)
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: return .biplanar10(voll: true)
        case kCVPixelFormatType_422YpCbCr8_yuvs: return .gepackt(.gbgr422)
        case kCVPixelFormatType_422YpCbCr8: return .gepackt(.bgrg422)
        case kCVPixelFormatType_32BGRA: return .bgra
        default: return .unbekannt
        }
    }
    /// Formate, die beide Zeichenwege können (für main.swift: sonst ein passendes Format bei der Karte bestellen)
    static let gezeichneteFormate: [OSType] = [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                                               kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
                                               kCVPixelFormatType_422YpCbCr8_yuvs, kCVPixelFormatType_422YpCbCr8, kCVPixelFormatType_32BGRA]
    /// Shader-Wert `voll` (siehe rgb() im Shader) aus Format und HDR-Stand
    private func vollWert(_ f: KartenFormat) -> Float {
        switch f {
        case .biplanar10(let v): return hdr ? 2 : (v ? 5 : 4)
        case .biplanar8(let v): return hdr ? (v ? 6 : 3) : ((v || vollerBereich) ? 1 : 0)   // 6: MJPEG als 420f (1.12.)
        case .gepackt: return hdr ? 3 : (vollerBereich ? 1 : 0)
        case .bgra, .unbekannt: return 0
        }
    }
    /// YCbCr-Matrix fürs SDR-Bild aus der Kennzeichnung des Puffers (0 = 709, 1 = 601, 2 = 2020); ohne Kennzeichnung:
    /// SD-Auflösungen (unter 720 Zeilen) BT.601, sonst BT.709
    static func matrixWert(_ pb: CVPixelBuffer) -> Float {
        if let m = CVBufferCopyAttachment(pb, kCVImageBufferYCbCrMatrixKey, nil) as? String {
            if m == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) || m == (kCVImageBufferYCbCrMatrix_SMPTE_240M_1995 as String) { return 1 }
            if m == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) { return 2 }
            return 0
        }
        return CVPixelBufferGetHeight(pb) < 720 ? 1 : 0
    }
    private var formatGemeldet: Set<OSType> = []
    /// unbekanntes Format / Textur fehlt: einmal je Format ins Protokoll statt still schwarz zu bleiben
    private func formatFehler(_ px: OSType, _ was: String) {
        sperre.lock(); let neu = formatGemeldet.insert(px).inserted; sperre.unlock()
        guard neu else { return }
        let fcc = String((0..<4).map { Character(UnicodeScalar(UInt8((px >> (24 - 8 * $0)) & 0xff))) })
        protokoll("Metal: Kartenformat '\(fcc)' – \(was), Bild bleibt leer (gezeichnet werden 420v, 420f, x420, xf20, yuvs, 2vuy, BGRA)")
    }

    /// Das letzte Bild noch einmal zeichnen (für Hinweise, wenn gerade kein neues Bild kommt)
    /// nach einer Bildeinstellung sofort sichtbar machen, auch wenn gerade kein neues Bild kommt
    func neuZeichnenOeffentlich() { neuZeichnen() }
    private func neuZeichnen() {
        sperre.lock()
        if neuestes == nil, let l = letztesSB { neuestes = l }
        let ok = neuestes != nil
        sperre.unlock()
        if ok { _ = faden; signal.signal() }
    }

    /// fertiges Bild (Statistik, Hinweis aus stil.swift) → BGRA-Textur, vormultipliertes Alpha
    /// Befehlspuffer, dessen echte GPU-Zeit (gpuStartTime … gpuEndTime) in die GPU-Last eingeht (GpuLast, GPU-Lastregler)
    /// warteAuf: Bewegung (bNr), auf die dieser Anzeige-Puffer GPU-seitig wartet; nil = auf die zuletzt abgeschickte (sicher),
    /// 0 = gar nicht (Quelle stammt nicht aus der Frame-Gen-Warteschlange oder ist schon fertig)
    private func befehl(warteAuf: UInt64? = nil) -> MTLCommandBuffer? {
        guard let cb = warteschlange.makeCommandBuffer() else { return nil }
        cb.addCompletedHandler { c in GpuLast.gemeinsam.melde(c.gpuStartTime, c.gpuEndTime) }
        if let ev = fgEreignis, fgLetzte > 0 {
            let w = min(warteAuf ?? fgLetzte, fgLetzte)
            if w > 0 { cb.encodeWaitForEvent(ev, value: w) }
        }
        return cb
    }
    /// Befehlspuffer in der Frame-Gen-Warteschlange (Bewegung, Phasen); ohne eigene Queue wie befehl()
    private func befehlFG() -> MTLCommandBuffer? {
        guard let fq = fgSchlange, let cb = fq.makeCommandBuffer() else { return befehl() }
        cb.addCompletedHandler { c in GpuLast.gemeinsam.melde(c.gpuStartTime, c.gpuEndTime) }
        return cb
    }

    private func textur(aus bild: CGImage) -> (MTLTexture, CGSize)? {
        let w = bild.width, h = bild.height
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(bild, in: CGRect(x: 0, y: 0, width: w, height: h))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: desc), let daten = ctx.data else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: daten, bytesPerRow: w * 4)
        return (tex, CGSize(width: w, height: h))
    }

    // MARK: Anzeige über dem Bild (29.11.): eigene Ebenen NACH Zwischenbildern und MetalFX
    // Vorher wurden Punktsignal, volle Tafel und Hinweis beim Präsentieren in jedes Drawable gezeichnet: sie liefen damit im Takt
    // der ausgegebenen Bilder (30 Hz ohne Zwischenbilder, Apple-Zeitplan/VRR mit schwankendem Abstand) und lagen unter der
    // Unschärfe. Jetzt sind es zwei CALayer über der Metal-Ebene: Core Animation setzt sie mit dem Bildschirmtakt zusammen,
    // Zwischenbilder, MetalFX und Takt des Bildes berühren sie nie. Sind beide verborgen (Normalfall – das Punktsignal zeigt
    // sich nur bei Problemen), bleibt im Vollbild allein die Metal-Ebene sichtbar und macOS gibt direkt aus.
    private lazy var statistikEbene: CALayer = neueAnzeigeEbene("bypass.statistik")
    private lazy var hinweisEbene: CALayer = neueAnzeigeEbene("bypass.hinweis")
    private var statistikBild: CGImage?, statistikRechtsEbene = false
    private var hinweisGen = 0
    /// Einstellungen offen (Unschärfe): Anzeige verbergen, wie vorher unter der Unschärfe
    private var anzeigeUnterUnschaerfe = false
    private func neueAnzeigeEbene(_ name: String) -> CALayer {
        let l = CALayer()
        l.name = name
        l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "hidden": NSNull(), "opacity": NSNull()]
        l.contentsGravity = .resize
        l.magnificationFilter = .nearest   // Pixel-Look (1-Bit-Spuren, Zerfall) bleibt scharf
        l.isHidden = true
        l.zPosition = 10
        schicht.addSublayer(l)
        return l
    }
    private func setzeEbene(_ l: CALayer, _ bild: CGImage?, skala: CGFloat? = nil, platz: (CGSize, CGRect) -> CGPoint) {
        // Skala des Bildes (so wurde es gezeichnet) – nicht die der Metal-Ebene, deren contentsScale AppKit bei
        // Unterebenen nicht immer nachführt (sonst doppelt so groß und der Punkt landete nicht unter dem roten Knopf)
        let sk = max(1, skala ?? schicht.contentsScale)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let bild {
            let g = CGSize(width: CGFloat(bild.width) / sk, height: CGFloat(bild.height) / sk)
            l.contents = bild; l.contentsScale = sk
            l.frame = CGRect(origin: platz(g, schicht.bounds), size: g)
            l.isHidden = anzeigeUnterUnschaerfe
        } else { l.contents = nil; l.isHidden = true }
        CATransaction.commit()
    }
    private func ausfuehrenHaupt(_ f: @escaping () -> Void) { if Thread.isMainThread { f() } else { DispatchQueue.main.async(execute: f) } }
    /// Statistik im Bild (Bild aus Tafeln / AnzeigeAblauf); nil = aus. rechts = obere rechte Ecke statt links
    func setzeStatistik(_ bild: CGImage?, rechts: Bool = false, punkt: Bool? = nil, skala: CGFloat? = nil) {
        ausfuehrenHaupt { [self] in
            statistikBild = bild; statistikRechtsEbene = rechts
            statistikEbene.autoresizingMask = rechts ? [.layerMinXMargin, .layerMinYMargin] : [.layerMaxXMargin, .layerMinYMargin]
            setzeEbene(statistikEbene, bild, skala: skala) { g, b in Tafeln.statistikUrsprung(g, b, rechts: rechts, punkt: punkt) }
        }
    }
    var skala: CGFloat { max(1, schicht.contentsScale) }

    /// Kurzer Hinweis unten in der Mitte (Lautstärke, Wächter, …) – eigene Ebene über dem Bild
    func setzeHinweis(_ text: String, sekunden: Double = 2.5, art: HinweisArt = .auto) {
        ausfuehrenHaupt { [self] in
            guard let bild = Tafeln.hinweis(text, art: art, skala: skala) else { return }
            hinweisGen += 1
            let gen = hinweisGen
            hinweisEbene.autoresizingMask = [.layerMinXMargin, .layerMaxXMargin, .layerMaxYMargin]
            setzeEbene(hinweisEbene, bild) { g, b in CGPoint(x: ((b.width - g.width) / 2).rounded(), y: 60) }
            DispatchQueue.main.asyncAfter(deadline: .now() + sekunden) { [weak self] in
                guard let self, self.hinweisGen == gen else { return }
                self.setzeEbene(self.hinweisEbene, nil) { _, _ in .zero }
            }
        }
    }

    /// Hinweis sofort weg (z. B. die Einstellungen gehen auf und der Hinweis läge über ihrer Fußzeile)
    func hinweisWeg() {
        ausfuehrenHaupt { [self] in hinweisGen += 1; setzeEbene(hinweisEbene, nil) { _, _ in .zero } }
    }

    // Briefkasten: die Karte legt nur das neueste Bild ab, ein eigener Thread zeichnet.
    // So wartet die Karte nie auf den Bildschirm, und ein altes Bild wird nie nachgereicht.
    private var neuestes: CMSampleBuffer?
    private var uebersprungen = 0
    private var neuestesAnkunft = 0.0
    // Aufschlüsselung der Zeit im Metal-Weg (Summen in Sekunden, je Sekunde ausgewertet)
    /// einfacher Weg (ohne Frame Gen): absichtliches Zurückhalten vor present (Zeitplan/Glättung), Summe/Anzahl unter `sperre`
    private var tHalt = 0.0, tHaltAnzahl = 0
    private var tFaden = 0.0, tDrawable = 0.0, tKodier = 0.0, tGpuStart = 0.0, tGpu = 0.0, tAnzeige = 0.0, tAnzahl = 0, tGpuAnzahl = 0
    private let signal = DispatchSemaphore(value: 0)
    private lazy var faden: Thread = {
        let t = Thread { [unowned self] in
            echtzeitFaden(periodeMs: 8.33, rechenMs: 1.0, grenzeMs: 4.0)
            while true {
                // Mit Zwischenbildern wartet der Faden höchstens bis zum nächsten geplanten Bild
                var bis = DispatchTime.distantFuture
                if self.verbessertAktiv, self.azAn {
                    // Apple-Zeitplan: bis zum nächsten Schritt bzw. zur Frist, auf die ein Mittelbild wartet (Apple weckt früher)
                    if let w = self.azWeck { bis = .now() + max(0, w - CACurrentMediaTime()) }
                } else if self.verbessertAktiv, let n = self.plan.first {
                    bis = .now() + max(0, n.zeit - CACurrentMediaTime())
                }
                let neu = self.signal.wait(timeout: bis) == .success
                if self.verbessertAktiv {
                    autoreleasepool {
                        if neu {
                            self.sperre.lock(); let sb = self.neuestes; let ank = self.neuestesAnkunft; self.neuestes = nil; if let sb { self.letztesSB = sb }; self.sperre.unlock()
                            if let sb {
                                // dasselbe Bild noch einmal (Hinweis neu zeichnen): nicht als Doppel verwerfen, einfach B zeigen
                                if sb === self.zuletztVerarbeitet {
                                    // läuft ein Plan, zeichnet der nächste Schritt den Hinweis ohnehin mit
                                    // Vollbild-Wechsel (1.12.): auch mit laufendem Zeitplan das letzte echte Bild zeigen – bei Standbild
                                    // der Quelle plant der Zeitplan nichts mehr, und der Wechsel bekam kein Drawable in der neuen Größe
                                    if (self.plan.isEmpty && !self.linkAn && !self.azAn) || self.vollbildWechsel, let b = self.bTex, let cb = self.befehl() {
                                        self.ausgeben(b, cb: cb, pts: self.bPts, tStart: CACurrentMediaTime(), ankunft: 0)
                                    }
                                } else {
                                    self.zuletztVerarbeitet = sb
                                    self.zwSperre.lock()
                                    self.verarbeite(sb, ankunft: ank)
                                    self.zwSperre.unlock()
                                }
                            }
                        } else if !self.azAn {
                            self.planSchritt()
                        }
                        if self.azAn { self.azSchritte() }
                    }
                    continue
                }
                self.plan.removeAll()
                if self.azAn { self.zwSperre.lock(); self.azAus(); self.zwSperre.unlock() }
                // Zwischenbilder gerade ausgeschaltet: der Takt der Zwischenbilder läuft noch → lösen (sonst bleibt das Bild stehen)
                if self.linkAn {
                    self.linkAn = false
                    protokoll("Display-Link: aus (Zwischenbilder aus)")
                    DispatchQueue.main.async { self.linkLoesen() }
                }
                if self.taktLink == nil && self.schicht.displaySyncEnabled != self.vsyncWunsch { self.schicht.displaySyncEnabled = self.vsyncWunsch }
                autoreleasepool {
                    // Late-Latch: mit VSync erst auf den freien Puffer warten und DANN das neueste Bild nehmen.
                    // Sonst wird ein Bild gezeichnet, das während des Wartens schon veraltet ist.
                    let mitSync = self.schicht.displaySyncEnabled && self.vrrLatch
                    if self.taktLink != nil { return }   // Link löst sich gerade – kurz nichts zeichnen
                    let vorab: CAMetalDrawable? = mitSync ? self.schicht.nextDrawable() : nil
                    // kein Puffer frei (z. B. Fenster verdeckt): nicht ein zweites Mal warten, Bild bleibt im Briefkasten
                    if mitSync && vorab == nil { self.sperre.lock(); self.verworfen += 1; self.sperre.unlock(); return }
                    self.sperre.lock(); let sb = self.neuestes; let ank = self.neuestesAnkunft; self.neuestes = nil; if let sb { self.letztesSB = sb }; self.sperre.unlock()
                    if let sb { self.render(sb, vorab: vorab, ankunft: ank) }
                }
            }
        }
        t.qualityOfService = .userInteractive
        t.name = "Bypass Metal"
        t.start()
        return t
    }()

    func zeichne(_ sb: CMSampleBuffer) {
        _ = faden
        if let pb = CMSampleBufferGetImageBuffer(sb) {
            // automatische Farberkennung (Bereich, Matrix, Kurve) – billig: Kennzeichnung je Bild, Inhalt jedes 30. Bild
            if let neu = farbErkennung.beobachte(pb) {
                sperre.lock(); _farbErkannt = neu; sperre.unlock()
                let f = farbGeaendert
                DispatchQueue.main.async { f?(neu) }
            }
            // HDR nach der Kennzeichnung des Bildes (Karten mit AT-Befehlen): die ersten Bilder nach einem Moduswechsel sind
            // oft noch SDR – nicht als PQ zeigen, sondern zurückhalten, bis die Ebene umgestellt ist (Fehlerliste 29.11.)
            if hdrAusBild, !hdrPasst(pb) { return }
        }
        if let f = CMGetAttachment(sb, key: MetalBild.fertigSchluessel, attachmentModeOut: nil) as? NSNumber {
            let u = f.doubleValue - CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
            if u >= 0 && u < 0.2 { sperre.lock(); uebertragSumme += u; uebertragAnzahl += 1; sperre.unlock() }
        }
        // Doppelte Bilder (30-FPS-Spiel im 60-Hz-Signal) schon hier aussortieren: sie sollen den
        // Zeichen-Faden nicht wecken – gemessen: 43 von 60 Planschritten kamen sonst zu spät.
        if zwischenbilderAn && zwischen != nil, let pb = CMSampleBufferGetImageBuffer(sb) {
            if viertelZuruecksetzen { vorigeViertel = []; viertelZuruecksetzen = false }
            if istDoppelt(pb) { sperre.lock(); doppelte += 1; sperre.unlock(); return }
            // Takt-Reparatur (wie PushFPS „Frame Pacing Repair“; PushFPS, GPL-3.0-or-later, see docs/PROVENANCE.md): läuft das Spiel stabil mit 30 FPS (Median der
            // letzten Abstände ≥ 2 Takte), ist ein einzelnes Bild nach nur 1 Takt fast immer ein Doppel, das durch
            // Rauschen nicht erkannt wurde – es würde den Takt brechen (gemessen 2× pro Sekunde = Mini-Ruckler).
            let p = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
            // feste Spiel-Bildrate: ein Bild, das deutlich früher als ein Spieltakt kommt, ist ein Doppel
            // nur wenn das Signal ein ganzes Vielfaches ist (30 in 60 Hz, 40/60 in 120 Hz) – 40 in 60 Hz kommt ungleichmäßig
            // (1-2-1-2 Takte) und würde sonst echte Bilder verwerfen
            let fest = spielFest
            let verhaeltnis = quelleHz / Double(max(1, fest))
            let festPasst = fest > 0 && verhaeltnis >= 1.9 && abs(verhaeltnis - verhaeltnis.rounded()) < 0.1
            if festPasst && letzteEchtePts > 0 && p - letzteEchtePts > 0 && p - letzteEchtePts < 0.75 / Double(fest) {
                sperre.lock(); doppelte += 1; reparierteTakte += 1; sperre.unlock()
                return
            }
            // Takte in der echten Signalrate (Fehlerliste 29.11.: vorher fest 60 Hz – bei 120 Hz falsch)
            let hz = quelleHz > 1 ? quelleHz : 60
            let takte = Int(((p - letzteEchtePts) * hz).rounded())
            if letzteEchtePts > 0 && takte >= 1 && takte <= 12 {
                let median = taktVerlauf.sorted()[taktVerlauf.count / 2 < taktVerlauf.count ? taktVerlauf.count / 2 : 0]
                // nur bei echtem festem Takt (höchstens ein 1-Takt-Abstand in 15): gemischte 1-2-Muster (35–50 FPS) sind echte Bilder
                let einer = taktVerlauf.filter { $0 == 1 }.count
                if taktVerlauf.count >= 8 && median >= 2 && takte == 1 && einer <= 1 && einzelneKurze < 3 {
                    einzelneKurze += 1
                    // verworfen: als 1 eintragen (sonst sieht der Verlauf das Muster nie) und beim nächsten Bild den Abstand ab hier zählen
                    taktVerlauf.append(1); if taktVerlauf.count > 15 { taktVerlauf.removeFirst() }
                    nachVerwurf = true
                    sperre.lock(); doppelte += 1; reparierteTakte += 1; sperre.unlock()
                    return
                }
                let eintrag = nachVerwurf ? max(1, takte - 1) : takte
                if takte >= 2 && !nachVerwurf { einzelneKurze = 0 }
                nachVerwurf = false
                taktVerlauf.append(eintrag); if taktVerlauf.count > 15 { taktVerlauf.removeFirst() }
            } else { nachVerwurf = false }
            letzteEchtePts = p
        }
        sperre.lock()
        if neuestes != nil { uebersprungen += 1 }
        neuestes = sb
        neuestesAnkunft = CACurrentMediaTime()
        sperre.unlock()
        signal.signal()
    }

    // Takt der tatsächlich gezeigten Bilder (für VRR-Prüfung)
    private var letzteAnzeige = 0.0
    private var abstaende: [Double] = []
    /// einfacher Weg: |Anzeige-Abstand − Kartenbild-Abstand| je gezeigtem Bild (ms, unter `sperre`)
    private var quellAbweichung: [Double] = []
    private var letzteAnzeigePts = 0.0
    /// Übertragungszeit der Karte (Direktweg: Anhang `MetalBild.fertigSchluessel` − pts), Summe/Anzahl unter `sperre`
    private var uebertragSumme = 0.0, uebertragAnzahl = 0
    /// Anhang am CMSampleBuffer (CFNumber, Sekunden der Host-Uhr): wann das Bild komplett angekommen/entpackt war.
    /// Der Direktweg setzt pts = erstes USB-Paket des Bildes und hängt die Fertig-Zeit hier an (karte10.swift)
    static let fertigSchluessel = "BypassBildFertig" as CFString

    private func render(_ sb: CMSampleBuffer, vorab: CAMetalDrawable? = nil, ankunft: Double = 0) {
        let tStart = CACurrentMediaTime()
        guard let pb = CMSampleBufferGetImageBuffer(sb), let cache else { return }
        let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
        let groesse = CGSize(width: schicht.bounds.width * schicht.contentsScale, height: schicht.bounds.height * schicht.contentsScale)
        guard groesse.width >= 1, groesse.height >= 1 else { return }
        if schicht.drawableSize != groesse { schicht.drawableSize = groesse }

        let px = CVPixelBufferGetPixelFormatType(pb)
        var texturen: [MTLTexture] = []
        var halter: [CVMetalTexture] = []
        func textur(_ fmt: MTLPixelFormat, _ ebene: Int) -> MTLTexture? {
            let w = CVPixelBufferIsPlanar(pb) ? CVPixelBufferGetWidthOfPlane(pb, ebene) : CVPixelBufferGetWidth(pb)
            let h = CVPixelBufferIsPlanar(pb) ? CVPixelBufferGetHeightOfPlane(pb, ebene) : CVPixelBufferGetHeight(pb)
            var t: CVMetalTexture?
            guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, fmt, w, h, ebene, &t) == kCVReturnSuccess, let t else { return nil }
            halter.append(t)
            return CVMetalTextureGetTexture(t)
        }
        var pipeline: MTLRenderPipelineState
        let format = MetalBild.kartenFormat(px)
        switch format {
        case .gepackt(let f):
            guard let t = textur(f, 0) else { formatFehler(px, "Textur"); return }
            texturen = [t]; pipeline = yuy2
        case .bgra:
            guard let t = textur(.bgra8Unorm, 0) else { formatFehler(px, "Textur"); return }
            texturen = [t]; pipeline = rgbAus
        case .biplanar8, .biplanar10:
            let zehn = format.zehnBit
            guard let y = textur(zehn ? .r16Unorm : .r8Unorm, 0), let c = textur(zehn ? .rg16Unorm : .rg8Unorm, 1) else { formatFehler(px, "Textur"); return }
            texturen = [y, c]; pipeline = nv12
        case .unbekannt:
            formatFehler(px, "Format wird nicht gezeichnet"); return
        }

        // Seitenverhältnis
        let bw = Float(CVPixelBufferGetWidth(pb)), bh = Float(CVPixelBufferGetHeight(pb))
        let fw = Float(groesse.width), fh = Float(groesse.height)
        let bild = bw / bh, fenster = fw / fh
        var skala = SIMD2<Float>(1, 1)
        switch skalierung {
        case .resizeAspectFill: skala = bild > fenster ? [bild / fenster, 1] : [1, fenster / bild]
        case .resize: break
        default: skala = bild > fenster ? [1, fenster / bild] : [bild / fenster, 1]
        }

        let tVorDrawable = CACurrentMediaTime()
        if vorab == nil && taktLink != nil { return }
        guard let ziel = vorab ?? schicht.nextDrawable() else { sperre.lock(); verworfen += 1; sperre.unlock(); return }
        // Fortnite-120 (Log 1.12. 15:08): Warten auf ein freies Drawable gehört nicht in die Bereitzeit der Glättung –
        // sonst schaukeln sich Halten → Drawable-Warten → Bereitzeit → späteres Halten gegenseitig hoch (12 → 40–50 ms)
        let drawableWarten = vorab == nil ? max(0, CACurrentMediaTime() - tVorDrawable) : 0
        // Pipeline passend zum echten Format des Drawables (8/10 Bit können zwischen zwei Bildern wechseln)
        let acht = ziel.texture.pixelFormat == .bgra8Unorm
        if acht { pipeline = pipeline === yuy2 ? yuy2_8 : (pipeline === rgbAus ? rgbAus8 : nv12_8) }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = ziel.texture
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rp.colorAttachments[0].storeAction = .store
        bildNr = bildNr > 1000 ? 0 : bildNr + 1
        // ganzzahlige Vergrößerung, die den Bildschirm genau füllt → pixelgenau
        let fx = fw / bw, fy = fh / bh
        let exakt = skala == SIMD2<Float>(1, 1) && fx >= 1.99 && abs(fx - fx.rounded()) < 0.001 && abs(fy - fx) < 0.001
        var par = shaderWerte(voll: vollerBereich, deband: debandJetzt && !format.zehnBit && format != .bgra, texel: [1 / bw, 1 / bh], exakt: exakt, breite: fw)
        // Bereich/Kodierung aus dem Format (Fehlerliste 29.11.: P010 ohne HDR lief vorher immer als BT.2020-HDR, 420f wurde ignoriert)
        par.voll = vollWert(format); par.mat = MetalBild.matrixWert(pb)
        letzteExakt = exakt
        guard let cb = befehl() else { return }
        // Einstellungen offen: Bild zusätzlich klein zeichnen und weichzeichnen (sonst keine Kosten)
        let weich = weichWert()
        var weichTex: MTLTexture?
        if weich > 0.001, let p16 = weichPipes[pipeline === yuy2 || pipeline === yuy2_8 ? "yuy2_16" : (pipeline === rgbAus || pipeline === rgbAus8 ? "rgb_16" : "nv12_16")] {
            var ph = par; ph.exakt = 0; ph.teilung *= 0.5; ph.linie *= 0.5
            weichTex = weichesBild(cb, fw: Int(fw), fh: Int(fh), staerke: weich) { e in
                e.setRenderPipelineState(p16)
                e.setVertexBytes(&skala, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
                for (i, t) in texturen.enumerated() { e.setFragmentTexture(t, index: i) }
                e.setFragmentBytes(&ph, length: MemoryLayout<ShaderP>.stride, index: 0)
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        if weichTex == nil || weich < 0.999 {
            enc.setRenderPipelineState(pipeline)
            enc.setVertexBytes(&skala, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
            for (i, t) in texturen.enumerated() { enc.setFragmentTexture(t, index: i) }
            enc.setFragmentBytes(&par, length: MemoryLayout<ShaderP>.stride, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            // (Anzeige und Hinweis: eigene Ebenen über dem Bild, siehe setzeStatistik)
        }
        if let weichTex { weichAuflegen(enc, weichTex, staerke: weich, acht: acht) }
        enc.endEncoding()
        let tNachDrawable = CACurrentMediaTime()
        var gpuEnde = 0.0
        var tCommit = 0.0
        ziel.addPresentedHandler { [weak self] d in
            guard let self, d.presentedTime > 0 else { return }
            if gpuEnde > 0 { self.sperre.lock(); self.tAnzeige += d.presentedTime - gpuEnde; self.sperre.unlock() }
            let ms = (d.presentedTime - pts) * 1000
            guard ms > 0, ms < 1000 else { return }
            self.sperre.lock(); self.summe += ms; self.anzahl += 1
            if self.letzteAnzeige > 0 {
                self.abstaende.append((d.presentedTime - self.letzteAnzeige) * 1000)
                // VRR richtig messen (Fehlerliste 29.11.): Abstand der Anzeige gegen den Abstand der Kartenbilder – bei echtem VRR
                // und schwankender Quelle folgt die Anzeige der Quelle, das ist kein Ruckel-Muster
                if self.letzteAnzeigePts > 0, pts > self.letzteAnzeigePts, pts - self.letzteAnzeigePts < 0.2 {
                    self.quellAbweichung.append(abs((d.presentedTime - self.letzteAnzeige) - (pts - self.letzteAnzeigePts)) * 1000)
                }
            }
            self.letzteAnzeige = d.presentedTime
            self.letzteAnzeigePts = pts
            self.sperre.unlock()
        }
        cb.addCompletedHandler { [weak self] c in
            _ = halter   // Kartenpuffer festhalten, bis die GPU fertig ist
            guard let self, c.gpuEndTime > 0 else { return }
            gpuEnde = c.gpuEndTime
            if ankunft > 0 { self.merkeBereit(c.gpuEndTime - ankunft - drawableWarten) }
            self.sperre.lock(); self.tGpu += c.gpuEndTime - c.gpuStartTime; self.tGpuStart += c.gpuStartTime - tCommit; self.tGpuAnzahl += 1; self.sperre.unlock()
        }
        tCommit = CACurrentMediaTime()
        sperre.lock()
        if ankunft > 0 { tFaden += tStart - ankunft; tFadenAnzahl += 1 }
        tDrawable += tNachDrawable - tVorDrawable
        tKodier += (tCommit - tStart) - (tNachDrawable - tVorDrawable)
        tAnzahl += 1
        sperre.unlock()
        // Latenz 1.12.: wie lange das fertige Bild absichtlich zurückgehalten wird (Zeitplan/Glättung) → Metal-Zeile „Halt“
        var zeigUm = 0.0
        if schicht.displaySyncEnabled && vrrZeitplan {
            // VRR mit Zeitplan: jedes Bild genau „Aufnahmezeit + feste Verzögerung“ zeigen.
            // Die Karte liefert gleichmäßige Zeitstempel → der Bildschirm zeigt exakt im Takt der Quelle.
            // Die Verzögerung passt sich an: größte Bereitzeit der letzten Sekunde + 1,5 ms Reserve.
            let bereit = CACurrentMediaTime() - pts
            if bereit > 0 && bereit < 0.2 { bereitMax = max(bereitMax * 0.995, bereit) }
            let ziel_t = pts + min(0.1, bereitMax + 0.0015)
            // pts ist hier die Host-Ankunftszeit (karte10) – die Schwankung der Ankunft ginge ungeglättet durch.
            // Ankunfts-Glättung (29.11.) auch hier: frühe Bilder auf den Rasterplatz der Karte legen (vrrZeitplan ist beim Nutzer an)
            let glatt = glattZeit(ankunft: ankunft, drawableWarten: drawableWarten) ?? 0
            zeigUm = max(ziel_t, glatt, CACurrentMediaTime())
            cb.present(ziel, atTime: zeigUm)
        } else if schicht.displaySyncEnabled && vrrMindest {
            // jedes Bild mindestens fast eine Quellbild-Dauer zeigen → gleichmäßiger VRR-Takt
            cb.present(ziel, afterMinimumDuration: 0.9 / quelleHz)
        } else if let um = glattZeit(ankunft: ankunft, drawableWarten: drawableWarten), um > CACurrentMediaTime() + 0.0003 {
            // Ankunfts-Glättung (29.11.): auf den Rasterplatz der Karte legen statt die Schwankung der Ankunft durchzureichen
            zeigUm = um
            cb.present(ziel, atTime: um)
        } else {
            cb.present(ziel)
        }
        let haltS = max(0, zeigUm - CACurrentMediaTime())
        sperre.lock(); tHalt += haltS; tHaltAnzahl += 1; sperre.unlock()
        cb.commit()
    }

    /// Ankunfts-Glättung ohne Zwischenbilder: Anzeigezeit für ein Bild, das um `ankunft` kam (nil = sofort zeigen).
    /// = Ankunft + Halten (Rasterplatz + Puffer, appletakt.swift) + Bereitzeit (Ankunft → GPU fertig, langsam sinkender Höchstwert)
    ///
    /// Fortnite-120 (Log 1.12. 15:06–15:16, 1080p120 ohne Frame Gen): bei 120 Hz und einer Quelle, die Bilder auslässt, hielt die
    /// Glättung bis 8 ms, das gehaltene Bild blockierte sein Drawable, das nächste nextDrawable wartete 14 ms, die Bereitzeit
    /// stieg auf 24–28 ms – Karte→Bildschirm 40–50 ms statt 12 ms, übersprungene Bilder (Takt 16,5/25/29,5 ms). Jetzt:
    ///   – ab 100 Hz Quelle keine Glättung (ein Takt ist nur 8,3 ms; sofort zeigen war in den ruhigen Phasen gemessen 12 ms)
    ///   – nicht halten, wenn für dieses Bild schon auf ein Drawable gewartet wurde (> 1 ms)
    ///   – Bereitzeit ohne Drawable-Warten gemessen und gedeckelt (merkeBereit)
    private func glattZeit(ankunft: Double, drawableWarten: Double = 0) -> Double? {
        guard glaettenAn, ankunft > 0, taktLink == nil, quelleHz < 100 else { return nil }
        sperre.lock(); let h = glaetter.halten(ankunft: ankunft); let b = glattBereit; sperre.unlock()
        guard h > 0, drawableWarten < 0.001 else { return nil }
        return ankunft + h + b
    }
    /// Obergrenze der Bereitzeit: halbe Quellperiode, höchstens 8 ms (30 Hz: 8 ms, 60 Hz: 8 ms, 120 Hz: 4,2 ms)
    static func glattBereitGrenze(quelleHz: Double) -> Double { min(0.008, 0.5 / max(1, quelleHz)) }
    private func merkeBereit(_ d: Double) {
        // Werte über einer ganzen Quellperiode sind Stau, keine Bereitzeit → nicht übernehmen
        let periode = 1 / max(1, quelleHz)
        guard d > 0, d < min(0.03, periode) else { return }
        let grenze = MetalBild.glattBereitGrenze(quelleHz: quelleHz)
        sperre.lock(); glattBereit = max(d + 0.0003, glattBereit * 0.995 + d * 0.005); if glattBereit > d + 0.006 { glattBereit = d + 0.006 }
        glattBereit = min(glattBereit, grenze); sperre.unlock()
    }

    // MARK: Verbesserter Weg

    // Prüfwerkzeug: die nächsten echten Bilder (RGB, Quellgröße) als PNG ablegen, um Zwischenbilder an echten Spielszenen zu testen
    private var mitschnittRest = ud.integer(forKey: "mitschnitt")
    /// von der Taste ⇧M: die nächsten n echten Bilder mitschneiden (wirkt im verbesserten Weg)
    func starteMitschnitt(_ n: Int) { mitschnittNr = 0; mitschnittRest = n; try? FileManager.default.removeItem(at: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Bypass-Mitschnitt")) }
    private var mitschnittNr = 0
    private func schneideMit(_ t: MTLTexture, cbNach: MTLCommandBuffer) {
        mitschnittRest -= 1; if mitschnittRest == 0 { ud.set(0, forKey: "mitschnitt") }
        mitschnittNr += 1
        let nr = mitschnittNr
        liesTextur(t) { bild in
            let ordner = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Bypass-Mitschnitt")
            try? FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
            guard let bild, let ziel = CGImageDestinationCreateWithURL(ordner.appendingPathComponent(String(format: "echt_%03d.png", nr)) as CFURL, "public.png" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(ziel, bild, nil); CGImageDestinationFinalize(ziel)
        }
    }
    /// RGB-Textur (rgba16Float, Quellgröße) auslesen → 8-Bit-Bild; fertig läuft im Hintergrund
    func liesTextur(_ t: MTLTexture, fertig: @escaping (CGImage?) -> Void) {
        let w = t.width, h = t.height
        guard let cb = befehl(), let bl = cb.makeBlitCommandEncoder(),
              let puf = device.makeBuffer(length: w * h * 8, options: .storageModeShared) else { fertig(nil); return }
        bl.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                to: puf, destinationOffset: 0, destinationBytesPerRow: w * 8, destinationBytesPerImage: w * h * 8)
        bl.endEncoding()
        cb.addCompletedHandler { _ in
            DispatchQueue.global(qos: .utility).async {
                let f = puf.contents().assumingMemoryBound(to: Float16.self)
                var px = [UInt8](repeating: 255, count: w * h * 4)
                for i in 0..<(w * h) { for c in 0..<3 { px[i * 4 + c] = UInt8(max(0, min(255, Float(f[i * 4 + c]) * 255 + 0.5))) } }
                let bild = px.withUnsafeMutableBytes { roh -> CGImage? in
                    CGContext(data: roh.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
                }
                fertig(bild)
            }
        }
        cb.commit()
    }
    /// Bildschirmfoto im verbesserten Weg (echtes RGB-Bild, wie es auf den Bildschirm geht).
    /// false = verbesserter Weg ist aus → der Aufrufer nimmt das Kartenbild direkt.
    func nimmBildschirmfoto(_ fertig: @escaping (CGImage?) -> Void) -> Bool {
        guard verbessertAktiv else { return false }
        sperre.lock(); fotoWunsch = fertig; sperre.unlock()
        return true
    }

    private func textur(_ fmt: MTLPixelFormat, _ w: Int, _ h: Int, _ usage: MTLTextureUsage) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: w, height: h, mipmapped: false)
        d.usage = usage; d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    /// Doppeltes Bild? Ein 30-FPS-Spiel schickt im 60-Hz-Signal jedes Bild zweimal (ported from PushFPS portable/core Dedup.h, © DosukaSOL and the PushFPS contributors, GPL-3.0-or-later; see docs/PROVENANCE.md):
    /// verglichen wird die Helligkeit in Viertelgröße in 4×4-Feldern; schon ein kleines bewegtes Feld zählt als neu.
    private func istDoppelt(_ pb: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let planar = CVPixelBufferIsPlanar(pb)
        guard let basis = (planar ? CVPixelBufferGetBaseAddressOfPlane(pb, 0) : CVPixelBufferGetBaseAddress(pb))?.assumingMemoryBound(to: UInt8.self) else { return false }
        let zeile = planar ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
        let w = CVPixelBufferGetWidth(pb) / 4, h = CVPixelBufferGetHeight(pb) / 4
        let format = MetalBild.kartenFormat(CVPixelBufferGetPixelFormatType(pb))
        let zehn = format.zehnBit
        // YUY2: jedes zweite Byte ist Y (2vuy: das ungerade); P010: oberes Byte jedes 16-Bit-Werts; BGRA: Grün als Helligkeit
        var schritt = zehn ? 8 : (planar ? 4 : 8), vers = zehn ? 1 : 0
        if case .gepackt(let pf) = format, pf == .bgrg422 { vers = 1 }
        if format == .bgra { schritt = 16; vers = 1 }
        if format == .unbekannt { return false }
        var neu = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { let z = basis + (y * 4) * zeile; for x in 0..<w { neu[y * w + x] = z[x * schritt + vers] } }
        // Bezug ist immer das zuletzt ANGENOMMENE Bild – sonst summieren sich langsame Änderungen unbemerkt
        guard vorigeViertel.count == neu.count else { vorigeViertel = neu; return false }
        var summe = 0, schlimmste = 0
        let bw = w / 4, bh = h / 4
        for by in 0..<bh { for bx in 0..<bw {
            var s = 0
            for y in (by * 4)..<(by * 4 + 4) { let o = y * w + bx * 4; for x in 0..<4 { s += abs(Int(neu[o + x]) - Int(vorigeViertel[o + x])) } }
            summe += s; schlimmste = max(schlimmste, s)
        } }
        let mittel = Double(summe) / Double(max(1, bw * bh * 16))
        let doppelt = Double(schlimmste) / 16 < 3.0 && mittel < 0.8
        if !doppelt { vorigeViertel = neu }
        return doppelt
    }

    /// Neues Kartenbild im verbesserten Weg: umrechnen, Bewegung schätzen, Ausgabeplan bis zum nächsten echten Bild
    private func verarbeite(_ sb: CMSampleBuffer, ankunft: Double) {
        guard let pb = CMSampleBufferGetImageBuffer(sb), let cache else { return }
        let jetzt = CACurrentMediaTime()
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        if rgbRing.first?.width != w || rgbRing.first?.height != h {
            rgbRing = (0..<3).compactMap { _ in textur(.rgba16Float, w, h, [.shaderRead, .shaderWrite]) }
            lumaTex = textur(.r8Unorm, w, h, [.shaderRead, .shaderWrite])
            zwischenTex = textur(.rgba16Float, w, h, [.shaderRead, .shaderWrite])
            zwischen?.zuruecksetzen(); viertelZuruecksetzen = true; plan.removeAll(); bTex = nil; appleTakt.zuruecksetzen()
            ringNr = [-1, -1, -1]; rasterNr = -1; messungenZuruecksetzen()
        }
        // Low latency nur bei 1080p SDR 8 Bit – sonst Built-in (Dez. 2026: Flow entfernt)
        let llTauglich = w * h <= 1920 * 1080 && !hdr && !MetalBild.kartenFormat(CVPixelBufferGetPixelFormatType(pb)).zehnBit
        if llTauglich != appleQuelleOk {
            appleQuelleOk = llTauglich
            if appleAn { protokoll(llTauglich ? "Zwischenbilder: Quelle 1080p SDR → Low latency" : "Zwischenbilder: Quelle nicht 1080p SDR 8 Bit → Built-in") }
        }
        let mitApple = appleAktiv
        // 4K (mehr Pixel als 2560×1440) nur mit genug Grafik: sonst das echte Bild mit 30 FPS, kein knappes 60
        let gesperrt = zwischenbilderAn && w * h > 2560 * 1440 && !vierKErlaubt
        if gesperrt != vierKGesperrt {
            vierKGesperrt = gesperrt
            if gesperrt { protokoll("Zwischenbilder: in 4K gesperrt – \(chipName) reicht dafür nicht sicher (ab M1 Max, M2 Max, M3 Max oder M4 Pro); 1080p geht") }
        }
        let fg = zwischenbilderAn && !gesperrt && (mitApple || zwischen != nil)
        // beim Einschalten, Verfahrenswechsel oder nach einer Pause kein uraltes Bild A untermischen
        if fg != warZwischen || mitApple != warApple || ankunft - letzteEchteAnkunft > 0.25 {
            zwischen?.zuruecksetzen(); apple?.zuruecksetzen(); appleErgebnis.removeAll(); applePlaetze.removeAll(); appleTakt.zuruecksetzen()
            if fg != warZwischen { viertelZuruecksetzen = true }
            if fg != warZwischen { messungenZuruecksetzen() }
            warZwischen = fg; warApple = mitApple
            rasterNr = -1
        }
        // (Doppelte Bilder wurden schon in zeichne() aussortiert)
        sperre.lock(); echteBilder += 1; sperre.unlock()
        // Stand-Lücke: Menüs und Standbilder liefern lauter gleiche Bilder (werden verworfen). Kommt danach ein
        // geändertes Bild, liegt es 100–500 ms nach dem letzten echten. Das ist ein Sprung (Menüauswahl), keine
        // Bewegung über diese Zeit – darüber zu interpolieren lässt den Balken sichtbar rutschen und macht das Menü träge.
        let rohAbstand = bp0(sb) - letzterBp
        let typisch = spielTakte.count >= 5 ? spielTakte.sorted()[spielTakte.count / 2] : 1.0 / 30
        paarSprung = letzterBp > 0 && rohAbstand > max(0.05, 1.8 * typisch)
        if rohAbstand > 0.005 && rohAbstand < 1.0 && !paarSprung { spielTakte.append(rohAbstand); if spielTakte.count > 21 { spielTakte.removeFirst() } }
        if !paarSprung { fgAuto.spielbild(abstand: rohAbstand) }
        // Automatik einmal je Sekunde: Ziel (60/120/aus) und Fluss-Stufe aus Spieltakt und verspäteten Zwischenbildern
        if jetzt - fgAutoZeit >= 1 {
            fgAutoZeit = jetzt
            let st = (zwischen: appleTakt.zwischen, gehalten: appleTakt.gehalten, verworfen: appleTakt.verworfen)
            let dz = max(0, st.zwischen - fgAutoStand.zwischen), dg = max(0, st.gehalten - fgAutoStand.gehalten), dv = max(0, st.verworfen - fgAutoStand.verworfen)
            fgAutoStand = st
            // Anzeige-Wechsel, verdeckt oder Einstellungen offen (Unschärfe kostet GPU, Hauptfaden blockiert): keine Überlast werten
            if jetzt - anzeigeWechselZeit < 3 || !fensterSichtbar || weichWert() > 0.001 { fgAuto.anzeigeWechsel(jetzt: jetzt) }
            sperre.lock(); let aufheben = fgDeckelAufhebenWunsch; fgDeckelAufhebenWunsch = false; sperre.unlock()
            if w * h != fgAutoPixel || aufheben {
                if fgAuto.deckel60Bis > jetzt { protokoll("Frame Gen Auto: 120-Deckel aufgehoben (" + (aufheben ? "Modus/Neustart/Schalter" : "andere Auflösung") + ")") }
                fgAutoPixel = w * h; fgAuto.deckelAufheben()
            }
            // 120 zu teuer? GPU-Bedarf je Ausgabebild (Faden-Start → GPU fertig, p95) über 90 % des 120-Hz-Takts (Log 1.12.: 4K
            // 58 → 120 mit OBS-Aufnahme 8,4 ms bei 8,33 ms Takt → „100 % später als geplant“, Takt 25/8 ms).
            // Fortnite-120: p95 über ~4 s statt 0,5 s, und nur, wenn in dieser Sekunde wirklich Zwischenbilder zu spät kamen
            // oder verworfen wurden (> 8 %) – ein hoher Wert allein ist kein Beleg (Spiel-Einbruch, Fensterwechsel)
            sperre.lock(); let bedarf120 = gpuBedarfLang.anzahl >= 240 ? gpuBedarfLang.p95(start: 0) : 0; sperre.unlock()
            let spaetAnteil = Double(dg + dv) / Double(max(1, dz + dg + dv))
            let teuer = fgAuto.zielHz == 120 && bedarf120 > 0.9 / 120 && dz + dg + dv >= 10 && spaetAnteil > 0.08
            if let m = fgAuto.auswerten(jetzt: jetzt, signalHz: quelleHz, bildschirmHz: bildschirmHz, obergrenze: zielHz, spaet: dg + dv, gesamt: dz + dg + dv,
                                        teuer120: teuer) {
                protokoll("Frame Gen " + m)
            }
            fgSpar = fgAuto.flussStufe >= 1
            let spar = reglerStufe >= 4 || fgSpar
            if AppleBild.sparEingang != spar { AppleBild.sparEingang = spar }
        }
        // Zeitplan (AppleTakt) für Low latency UND Built-in (Dez. 2026): n kommt von der Automatik – 2 (30 → 60, 60 → 120),
        // 3 (40 → 120, nur Built-in), 40 → 60 (Drittel-Schritte), 1 = Pause
        let appleAuto = fg && appleZeitplanErlaubt && (mitApple ? (apple?.nurMitte ?? false) : zwischen != nil)
        let nAuto = mitApple ? (fgAuto.n == 2 ? 2 : 1) : fgAuto.n
        // 40 → 60 (40 fps im 60-Hz-Signal, Dez. 2026): Schritte dieses Spielbilds aus seinem Abstand (1 oder 2 Signaltakte)
        let drittel: [Float]? = appleAuto && fgAuto.drittel && !paarSprung
            ? FgAuto.drittelSchritte(abstand: rohAbstand, signalT: 1 / (quelleHz > 1 ? quelleHz : 60)) : nil
        let abstand = ankunft - letzteEchteAnkunft
        if abstand > 0.004 && abstand < 0.2 && !paarSprung { echtAbstand = echtAbstand * 0.8 + abstand * 0.2 }
        letzteEchteAnkunft = ankunft

        var halter: [CVMetalTexture] = []
        func karte(_ fmt: MTLPixelFormat, _ ebene: Int) -> MTLTexture? {
            let pw = CVPixelBufferIsPlanar(pb) ? CVPixelBufferGetWidthOfPlane(pb, ebene) : w
            let ph = CVPixelBufferIsPlanar(pb) ? CVPixelBufferGetHeightOfPlane(pb, ebene) : h
            var t: CVMetalTexture?
            guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, fmt, pw, ph, ebene, &t) == kCVReturnSuccess, let t else { return nil }
            halter.append(t); return CVMetalTextureGetTexture(t)
        }
        let px = CVPixelBufferGetPixelFormatType(pb)
        let format = MetalBild.kartenFormat(px)
        let zehn = format.zehnBit
        var packArt: Float = 0
        let tyOpt: MTLTexture?
        switch format {
        case .gepackt(let f): tyOpt = karte(f, 0); packArt = 1
        case .bgra: tyOpt = karte(.bgra8Unorm, 0); packArt = 2
        case .biplanar8, .biplanar10: tyOpt = karte(zehn ? .r16Unorm : .r8Unorm, 0)
        case .unbekannt: formatFehler(px, "Format wird nicht gezeichnet"); return
        }
        guard let ty = tyOpt else { formatFehler(px, "Textur"); return }
        let tc = packArt > 0 ? ty : karte(zehn ? .rg16Unorm : .rg8Unorm, 1)
        let fgEigen = fg && !mitApple && fgSchlange != nil
        guard let tc, rgbRing.count == 3, let luma = lumaTex, let cb = fgEigen ? befehlFG() : befehl(), let enc = cb.makeComputeCommandEncoder() else { return }
        rgbIndex = (rgbIndex + 1) % 3
        // Apple: direkt in Apples Ring umrechnen (spart je echtem Bild eine Kopie in voller Größe – 4K: 2 × 66 MB, ~1 ms GPU)
        if fg && mitApple { apple?.hdr10 = zehn && hdr; apple?.hdrSignal = hdr; apple?.zehnBit = zehn }
        AppleBild.merkeQuelle(w, h, hdr: hdr, zehnBit: zehn)
        let appleZiel = fg && mitApple ? apple?.naechsterPlatz(w, h) : nil
        let ziel = appleZiel ?? rgbRing[rgbIndex]
        bNr += 1; ringNr[rgbIndex] = bNr; ringPts[rgbIndex] = bp0(sb)
        let nrJetzt = bNr
        bildNr = bildNr > 1000 ? 0 : bildNr + 1
        struct PR { var voll: Float; var deband: Float; var zeit: Float; var yuy2: Float; var mat: Float; var luma: Float }
        // Helligkeit nur für Bypass’ eigene Bewegungsschätzung (Apple rechnet seine eigene)
        var pr = PR(voll: vollWert(format), deband: debandJetzt && !zehn && packArt < 2 ? 1 : 0, zeit: bildNr * 0.37, yuy2: packArt,
                    mat: MetalBild.matrixWert(pb), luma: fg && mitApple ? 0 : 1)
        enc.setComputePipelineState(zuRGB)
        enc.setTexture(ty, index: 0); enc.setTexture(tc, index: 1); enc.setTexture(ziel, index: 2); enc.setTexture(luma, index: 3)
        enc.setBytes(&pr, length: MemoryLayout<PR>.stride, index: 0)
        enc.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        enc.endEncoding()
        if fg {
            applePlatz = nil
            if mitApple {
                // nur die 1080p-Kopie + Signal: Apple startet, sobald sie fertig ist (Bypass’ Bewegungssuche ruht);
                // dazu Bypass’ HUD-Erkennung (Fadenkreuz, Text) für den HUD-Schutz beim Zeigen
                // schlicht (Nutzerwunsch 24.11.): nur Apple, ohne HUD-/Schmier-/Minikarten-Schutz
                applePlatz = apple?.verkleinere(rgb: ziel, maske: nil, vorher: nil, zonen: false, in: cb)
                // Apple hat seine Ringe neu angelegt (Größe, HDR↔SDR, Verfahren): alte Plätze/Ergebnisse zeigen in die neuen,
                // noch leeren Puffer → verwerfen (erstes Paar danach ohne Zwischenbild)
                if let ap = apple, ap.aufbau != appleAufbau {
                    appleAufbau = ap.aufbau; applePlaetze.removeAll(); appleErgebnis.removeAll()
                }
                appleNr += 1
                if let p = applePlatz { applePlaetze[appleNr] = p; applePlaetze = applePlaetze.filter { $0.key >= appleNr - 4 } }
                if applePlatz != nil, let ev = appleEreignis { cb.encodeSignalEvent(ev, value: UInt64(appleNr)) }
            } else {
                // Bypass: „wellig“ = geglättetes Feld + eine Bewegung je Pixel (wie Apple), sonst die genaue Wahl
                Zwischenbild.eineBewegung = passthruWellig
                // Lastregler: Sparstufe für dieses Paar festlegen (hier sicher: unter zwSperre, vor der Bewegungsschätzung)
                if linkAn { lastRegeln(jetzt: jetzt) }
                // GPU-Lastregler Stufe 3 (29.11.): mindestens Sparstufe 2 des Bypass-Verfahrens (Viertelgröße, ohne Weich-Nachlauf)
                if let z = zwischen { let soll = max(reglerStufe >= 3 ? max(lastStufe, 2) : lastStufe, fgSpar ? 1 : 0); if z.laufStufe != soll { z.laufStufe = soll } }
                zwischen?.neuesBild(luma: luma, rgb: ziel, in: cb)
            }
        }
        cb.addCompletedHandler { _ in _ = halter }
        if fg {
            cb.addCompletedHandler { [weak self] b in
                let ms = (b.gpuEndTime - b.gpuStartTime) * 1000
                guard let self, ms > 0, ms < 100 else { return }
                self.sperre.lock(); self.bewegungSumme += ms; self.bewegungAnzahl += 1; self.sperre.unlock()
            }
        }
        // Raster/Lastregler: wann ist die Bewegung für Bild nrJetzt fertig, wie lange hat sie gedauert (nur Bypass-Verfahren)
        let bewegungMessen = fg && !mitApple
        sperre.lock(); let gen = messGen; sperre.unlock()
        let tVerarbeite = jetzt
        cb.addCompletedHandler { [weak self] b in
            guard let self else { return }
            let d = b.gpuEndTime - b.gpuStartTime
            self.sperre.lock()
            if bewegungMessen && b.gpuEndTime > 0 { self.stufeBew.append((b.gpuStartTime - tVerarbeite, b.gpuEndTime - tVerarbeite)); if self.stufeBew.count > 300 { self.stufeBew.removeFirst() } }
            self.bewegungFertigNr = max(self.bewegungFertigNr, nrJetzt)
            if b.gpuEndTime > 0 { self.bewegungGpuEnde = b.gpuEndTime }
            if bewegungMessen && gen == self.messGen && d > 0 && d < 0.1 { merke(&self.messBewegung, d) }
            self.sperre.unlock()
        }
        // offene Phasen des vorigen Paars vor der neuen Bewegung abschicken (sie überschreibt dessen Zwischenbild-Daten)
        vorAbschicken()
        if fgEigen, let ev = fgEreignis { cb.encodeSignalEvent(ev, value: UInt64(nrJetzt)); fgLetzte = UInt64(nrJetzt) }
        cb.commit()
        bBereitZeit = CACurrentMediaTime()
        if fg && mitApple, let p = applePlatz, let ap = apple {
            // Apple rechnet auf eigenem Faden (~10 ms), die Anzeige läuft weiter (bis dahin mit Bypass’ eigenen Feldern);
            // eingesetzt wird nur, wenn das Paar dann noch das aktuelle ist
            let meine = appleNr
            let pa = applePlaetze[meine - 1]
            let tAnkunft = jetzt
            // Low-Latency: nur das Mittelbild (2×)
            let nPh = ap.nurMitte ? 2 : max(2, min(AppleBild.hoechstPhasen + 1, linkAn ? linkN : 2))
            // 40 → 60: genau ein Zwischenbild je Paar auf dem ⅓- bzw. ⅔-Rasterplatz. Built-in zeichnet die genaue Phase; Low latency
            // rechnet immer ½ (⅓/⅔ kostet bei Apple 65 statt 16 ms – schafft keine 40 Paare/s): Inhalt 12,5 statt 16,7 ms nach A
            // bzw. 37,5 statt 33,3 ms – gleichmäßige 60 Bilder/s, Inhaltsschritte 12,5/25/12,5 statt 16,7 (ohne Frame Gen 0/25/25)
            let phasen: [Float] = drittel != nil ? [0.5] : (1..<nPh).map { Float($0) / Float(nPh) }
            let pausiert = appleAuto && nAuto < 2
            if !pausiert { appleEreignis?.notify(appleHoerer, atValue: UInt64(meine)) { [weak self] _, _ in
                // kleine Kopie fertig (Apple liest sie außerhalb von Metal)
                guard let self, let pa else { return }
                // zwei Apple-Sitzungen abwechselnd (je eigener Faden): Apple braucht live bis ~36 ms, Bilder kommen alle 33 ms
                self.appleRechenFaeden[meine % 2].async {
                    // schon drei neuere Bilder da: nicht mehr rechnen (kein Stau)
                    self.zwSperre.lock(); let veraltet = meine < self.appleNr - 3; self.zwSperre.unlock()
                    if veraltet { return }
                    guard let (satz, pa2) = ap.rechne(platzA: pa, platzB: p, nr: meine, phasen: phasen) else { return }
                    self.zwSperre.lock()
                    self.appleErgebnis[meine] = (satz, phasen, pa2, p)
                    self.appleErgebnis = self.appleErgebnis.filter { $0.key >= meine - 4 }
                    // Apple-Zeitplan: Bereitzeit ab Ankunft messen und den Zeichen-Faden sofort wecken (wartet ggf. auf dieses Mittelbild)
                    let az = self.azAn
                    if az { self.appleTakt.merkeBereit(CACurrentMediaTime() - tAnkunft) }
                    self.zwSperre.unlock()
                    if az { self.signal.signal() }
                }
            } }
        }

        if mitschnittRest > 0 { schneideMit(ziel, cbNach: cb) }
        sperre.lock(); let foto = fotoWunsch; fotoWunsch = nil; sperre.unlock()
        if let foto { liesTextur(ziel) { foto($0) } }
        bTex = ziel
        bPts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
        bAnkunft = ankunft
        // Ausgabeplan: n Bilder je echtem Bild, gleichmäßig verteilt; das letzte ist das echte Bild B.
        // Zwischenbilder liegen zwischen A und B → B erscheint (n−1)/n Abstand später als ohne.
        let eaQRoh = (bp0(sb) - letzterBp > 0.005 && bp0(sb) - letzterBp < 0.2) ? bp0(sb) - letzterBp : echtAbstand
        // nach einer Stand-Lücke mit dem normalen Spieltakt rechnen (Verzögerung wie sonst, Wechsel ohne Zwischenbild)
        let eaQ = paarSprung ? typisch : eaQRoh
        var n = 1
        // abrunden (mit Spielraum für Messrauschen), damit die Ausgabe nie schneller als der Bildschirm ist
        // n und Link aus dem typischen Spieltakt (Median), sobald bekannt: ein einzelner verrauschter Abstand (USB-Zeitstempel,
        // Takt-Reparatur) würde sonst n umschalten oder den Link abbauen (Simulation 25.11.)
        let eaN = spielTakte.count >= 5 ? typisch : eaQ
        // Apple (low latency) rechnet nur ein Zwischenbild je Paar → höchstens 2×
        let faktorGrenze = mitApple && (apple?.nurMitte ?? false) ? min(2, hoechstFaktor) : hoechstFaktor
        let nWunsch = appleAuto ? nAuto : max(1, min(faktorGrenze, Int((eaN * min(bildschirmHz, zielHz) + 0.3).rounded(.down))))
        // Raster-Schritte des Paars, das mit diesem Bild endet, aus seinem eigenen (rohen) Abstand: ein 50-ms-Spielbild bekommt
        // 3 Schritte statt 2 (immer geschrieben, auch ohne Link). Passt die Schrittzahl nicht auf die Takte des Paars (25/24 fps:
        // 2,4 Takte; über der Kappe), ist das Paar „unpassend“ – bei vielen davon läuft die Phase fortlaufend (Prüfung 25.11.)
        let takteRoh = eaQ * min(bildschirmHz, zielHz)
        ringN[rgbIndex] = max(2, min(hoechstFaktor, Int((takteRoh + 0.3).rounded(.down))))
        paarUnpassend.append(abs(takteRoh - Double(ringN[rgbIndex])) > 0.35)
        if paarUnpassend.count > 15 { paarUnpassend.removeFirst() }
        let unpassend = paarUnpassend.filter { $0 }.count
        if rasterPaarOk && unpassend >= 6 { rasterPaarOk = false } else if !rasterPaarOk && unpassend <= 3 { rasterPaarOk = true }
        // Apple: dessen Bewegung braucht ~22 ms nach Ankunft – Zwischenbild so viel später zeigen, dass sie schon da ist
        let pufferS = fg && mitApple ? min(appleVerzug, eaQ * 1.8) : 0
        if fg, mitApple ? !appleErgebnis.isEmpty : (zwischen?.bereit ?? false) {
            n = nWunsch
        }
        if appleAuto && nWunsch >= 2 { n = nWunsch }
        // 40 → 60: 3 Ausgabebilder je 2 Spielbilder (Faktor 1,5)
        let faktor = drittel != nil && n >= 2 ? 1.5 : Double(n)
        let zm = (faktor - 1) / faktor * echtAbstand * 1000
        sperre.lock(); zusatzMs = zm; ausgabeAbstandMs = echtAbstand / faktor * 1000; sperre.unlock()
        let ausgabeRate = faktor / max(0.001, echtAbstand)
        // Hysterese: an bleibt an bis Hz−2, aus geht erst unter Hz−6 wieder an (kein Flattern)
        // Mit Zwischenbildern immer VSync (unter der Bildschirm-Obergrenze): ohne VSync übergibt Metal sofort,
        // der Zeitpunkt wird ignoriert und das Fenstersystem schiebt Bilder in den Nachbartakt (gemessen 25/8,5-ms-Paare).
        let sync = (vsyncWunsch || (n > 1 && taktRaster)) && ausgabeRate < bildschirmHz - (schicht.displaySyncEnabled ? 2 : 6)
        if taktLink == nil && schicht.displaySyncEnabled != sync { schicht.displaySyncEnabled = sync }
        // Zwischenbilder: höchstens 2 Puffer – mit 3 stauen sich Bilder und ProMotion verteilt sie
        // ungleichmäßig (gemessen 19/10,5 ms); mit 2 + Raster exakt 16,7 ms
        // Queue-Prüfung 30.11. (Log 03:26, 4K30 → 60, Vollbild metal-vrr): mit present(atTime:) und nur 2 Drawables wird das
        // Drawable für Bild k+1 erst frei, wenn Bild k erscheint – macOS meldet das im Vollbild 6–12 ms NACH dem Ziel. Dann
        // bleiben vor dem Ziel von k+1 nur 4–10 ms: nextDrawable blockiert („Drawable 4,7–11 ms“), das Bild kommt zu spät, das
        // nächste noch später (Takt 8,5/25–27,5 ms). Im Apple-Zeitplan ist jeder Zeitpunkt fest vorgegeben, ein drittes Drawable
        // staut also nichts (anders als beim alten Weg ohne Zeitpunkt), es nimmt nur das Warten heraus.
        // `defaults write local.zockfenster azDrawables -int 2` = alter Stand
        let azVoll = appleAuto && nWunsch >= 2 && vollbild && fg
        let puffer = azVoll ? azDrawables : ((n > 1 && taktRaster) ? 2 : (sync && vsyncWunsch ? vrrPuffer : 2))
        if taktLink == nil && schicht.maximumDrawableCount != puffer { schicht.maximumDrawableCount = puffer }
        // pts je Schritt = Inhaltszeit des gezeigten Bildes → die Messung zeigt die echte Verzögerung
        let ea = echtAbstand, bp = bPts
        sperre.lock(); pVerworfen += plan.count; pGeplant += drittel?.count ?? n; sperre.unlock()
        // Feste Anzeigezeiten im gleichen Abstand, um die Rechenzeit (vorlauf) nach hinten versetzt:
        // so bleibt der Takt gleichmäßig, auch wenn Umrechnung/GPU/Wecken schwanken.
        // Vorlauf = feste Reserve + gemessene Verspätung der GPU gegenüber dem Anzeigezeitpunkt (passt sich an)
        let vorlauf = n > 1 ? min(0.014, 0.002 + gpuReserve) : 0
        // Takt aus den Zeitstempeln der Karte (exaktes 60-Hz-Raster) statt aus der schwankenden Ankunft:
        // Abstand der echten Bilder = Differenz der pts; Versatz bis zur Anzeige geglättet (steigt sofort, sinkt langsam).
        if bp - letzterBp > 0.005 && bp - letzterBp < 0.2 { let k = Int(((bp - letzterBp) * 60).rounded()); sperre.lock(); abstandZaehler[min(4, max(0, k)), default: 0] += 1; sperre.unlock() }
        letzterBp = bp
        var plan2: [Schritt] = []
        // Link bleibt an, solange Zwischenbilder an sind und das Spiel langsamer als die Zielrate läuft –
        // auch wenn kurz kein Paar bereit ist (stehendes Bild, Neustart); dann zeigt er das echte Bild
        // Apple (low latency): eigener Zeitplan ohne Display-Link (appletakt.swift) – der Link kostet 25 ms Vorlauf
        let az = appleAuto && nWunsch >= 2
        // Apple gewählt: nie der Display-Link (Takt kommt vom Apple-Zeitplan bzw. Pause der Automatik). Vorher sprang der Link bei
        // 40 fps im 60-Hz-Signal je Bild an/aus (Median der Abstände 16,7/33,3 wechselt; während Apple neu startet) – Log 29.11.: 1429×
        let linkSoll = fg && displayLinkErlaubt && !az && !appleAuto && !(fg && appleZeitplanErlaubt) && Int((eaN * min(bildschirmHz, zielHz) + 0.3).rounded(.down)) >= 2
        if linkSoll {
            sperre.lock(); let still = linkAn && linkLetzterTakt > 0 ? jetzt - linkLetzterTakt : 0; sperre.unlock()
            if still > 1, !linkStummGemeldet {
                linkStummGemeldet = true
                protokoll(String(format: "Display-Link: seit %.1f s kein Takt – macOS ruft ihn nicht (Fenster verdeckt, minimiert oder auf anderem Schreibtisch?), es wird nichts gezeigt", still))
            } else if still < 0.2 && linkStummGemeldet { linkStummGemeldet = false; protokoll("Display-Link: Takt wieder da") }
            if n < 2 { n = max(2, min(hoechstFaktor, Int((eaN * min(bildschirmHz, zielHz) + 0.3).rounded(.down)))) }
            // (fortlaufender Weg: Vorlauf wie bisher – kürzer wird er ungleichmäßiger, Simulation 25.11.)
            let noetig = jetzt + vorlauf - (bp - (1 - 1 / Double(n)) * eaQ) + pufferS
            versatz = max(noetig, versatz * 0.98 + noetig * 0.02)
            if versatz > noetig + 0.03 { versatz = noetig }
            linkN = n; linkEa = eaQ; linkEaN = eaN
            // Link-Takt = tatsächliche Ausgaberate (n Bilder je Spielbild), auf einen Teiler der Bildschirmrate.
            // Läuft der Link schneller als die Ausgabe (z. B. 120 Hz bei 60 Bildern), verschiebt ProMotion
            // die Bilder (gemessen 13/16,5/29,5 ms) – das wirkt wie Ruckeln und Schmieren.
            let ausgabe = spielTakte.count >= 5 ? Double(n) / max(0.001, typisch) : min(bildschirmHz, zielHz)
            let hz = linkVoll ? bildschirmHz : bildschirmHz / max(1, (bildschirmHz / min(bildschirmHz, zielHz, ausgabe)).rounded())
            if !linkAn {
                linkAn = true; linkVersatz = 0; linkGezeigt = (-1, -1); rasterNr = -1
                sperre.lock(); linkLetzterTakt = jetzt; sperre.unlock()
                DispatchQueue.main.async { self.linkStarten(hz: hz) }
            } else if abs(hz - linkHz) > 1 {
                DispatchQueue.main.async { self.linkStarten(hz: hz) }
            }
            plan = []
            return
        }
        if linkAn {
            linkAn = false
            protokoll("Display-Link: aus, weil n=\(n) fg=\(fg) bereit=\(zwischen?.bereit ?? false) eaQ=\(String(format: "%.1f", eaQ * 1000)) ms")
            DispatchQueue.main.async { self.linkLoesen() }
        }
        if az {
            // Mittelbild sobald Apple fertig ist, B einen halben Spieltakt später – Warteschlange über Paare hinweg
            // Built-in (Dez. 2026): dieselbe Warteschlange, „bereit“ = Bewegung des Paars auf der GPU fertig
            plan = []
            let eigen = !mitApple
            if !azAn {
                azAn = true; appleTakt.statistikNull(); sperre.lock(); nachregler.zaehlerNull(); sperre.unlock()
                protokoll("Apple-Zeitplan an (ohne Display-Link, present(atTime:) im Bildschirmtakt)")
            }
            if eigen != azEigen {
                azEigen = eigen; appleTakt.zuruecksetzen()
                protokoll(eigen ? "Zeitplan: Built-in" : "Zeitplan: Low latency")
            }
            if anzeigeNeu {
                anzeigeNeu = false; appleTakt.zuruecksetzen(); sperre.lock(); nachregler.zuruecksetzen(); sperre.unlock()
                protokoll("Apple-Zeitplan: \(vollbild ? "Vollbild" : "Fenster")\(fensterSichtbar ? "" : ", verdeckt") – neu eingerastet")
            }
            sperre.lock(); let r0 = rasterNull; let res = gpuReserve; let gB = gpuBedarf.p95(); let ng = nichtGezeigtFolge
            let nachMeldung = eigen ? nachregler.auswerten() : nil; let extraRes = nachregler.extra; let phasenFolge = nachregler.phasenFolge; sperre.unlock()
            if let nachMeldung { protokoll("Apple-Zeitplan (\(vollbild ? "Vollbild" : "Fenster")): \(nachMeldung)") }
            if eigen && phasenFolge == 1 { protokoll("Apple-Zeitplan (\(vollbild ? "Vollbild" : "Fenster")): alle Bilder etwa gleich spät – Phase/Warteschlange, nicht die GPU-Reserve → Reserve bleibt") }
            // macOS zeigt nichts mehr (presentedTime 0, 30 Bilder ≈ 0,5 s in Folge): einmal melden, sichtbar → neu einrasten
            if ng >= 30 && !nichtGezeigtGemeldet {
                nichtGezeigtGemeldet = true
                protokoll("Apple-Zeitplan: macOS hat \(ng) Bilder in Folge nicht gezeigt (presentedTime 0) – Fenster \(fensterSichtbar ? "sichtbar → Zeitplan neu eingerastet" : "verdeckt, minimiert oder auf anderem Schreibtisch")")
                if fensterSichtbar { appleTakt.zuruecksetzen() }
            } else if ng == 0 && nichtGezeigtGemeldet { nichtGezeigtGemeldet = false; protokoll("Apple-Zeitplan: Bilder werden wieder gezeigt") }
            let mitZw = eigen ? !paarSprung && ringNr.contains(nrJetzt - 1) && zwischen != nil
                              : !paarSprung && applePlatz != nil && applePlaetze[appleNr - 1] != nil
            // Built-in (auch 4K): GPU-Bedarf als p95 (Ausreißer verworfen) + Fenster-Reserve + Nachregler; Low latency wie bisher
            var (vl, gp) = eigen ? GpuBedarf.zeitplan(gpu: gB, reserve: (vollbild ? vollbildReserve : fensterReserve) + extraRes) : (vorlauf, min(0.012, max(0.0015, res)))
            // 3060-Takt (30.11.): Vorlauf nie länger als ein Ausgabeschritt − 3 ms. Mit 2 Drawables braucht das Bild k+1 beim
            // Rechenbeginn (Ziel − Vorlauf) ein freies Drawable, frei wird es erst, wenn Bild k erscheint (Ziel − 1 Schritt).
            // Log 02:49 (Build 0145): Nachregler fuhr die Reserve auf 2 + 10 ms → Vorlauf 17,4 > 16,7 ms → „Drawable 1,5–4 ms“,
            // „bis Anzeige 19–22 ms“, Zwischenbild-Bereitzeit 11 → 33 ms, Takt 8,5/25 statt 16,5. Im Vollbild nur (im Fenster
            // braucht WindowServer die Fenster-Reserve, dort bleibt es wie bisher).
            if eigen && vollbild {
                let schritt = drittel != nil ? 1 / max(30, min(60, quelleHz > 1 ? quelleHz : 60)) : eaQ / Double(max(2, nWunsch))
                let kappe = max(0.006, schritt - 0.003)
                // Queue-Prüfung 30.11.: Reserve über der Kappe bewirkt nichts mehr (Vorlauf ist gekappt) – Regler dort festhalten
                let ohneExtra = vl - extraRes
                sperre.lock(); nachregler.kappen(max(0, kappe - ohneExtra)); sperre.unlock()
                if vl > kappe { gp = max(0.0015, gp - (vl - kappe)); vl = kappe }
            }
            appleTakt.startBereit = eigen ? 0.012 : 0.024
            let u0 = appleTakt.ueberholt
            appleTakt.neuesBild(nr: eigen ? nrJetzt : appleNr, bp: bp, ea: drittel != nil ? 1.5 / max(30, quelleHz > 1 ? quelleHz : 60) : eaQ, jetzt: jetzt, vorlauf: vl, gpu: gp, mitZwischen: mitZw,
                                T: 1 / max(30, bildschirmHz), rasterNull: r0, n: nWunsch,
                                schritte: drittel, schrittAbstand: 1 / max(30, min(60, quelleHz > 1 ? quelleHz : 60)))
            letzterVorlauf = vl
            if appleTakt.ueberholt > u0 { sperre.lock(); pVerworfen += appleTakt.ueberholt - u0; sperre.unlock() }
            if eigen && mitZw { vorrechnen(nr: nrJetzt, b: ziel, w: w, h: h, ankunft: jetzt) }
            let name = eigen ? "Built-in" : (apple?.verfahrenKurz ?? "Low latency")
            AppleBild.merkeWeg((eigen ? "Built-in \(h)p" : (apple?.kurzName ?? name)) + " · " + fgAuto.zeile, kurz: [name + " · " + fgAuto.kurz, fgAuto.kurz])
            return
        }
        if azAn { azAus() }
        // Automatik pausiert (40 fps im 60-Hz-Signal, ungleichmäßig, zu langsam): echte Bilder wie ohne Frame Gen
        if appleAuto { AppleBild.merkeWeg((mitApple ? (apple?.kurzName ?? "Low latency") : "Built-in") + " · " + fgAuto.zeile, kurz: [fgAuto.kurz]) }
        if n > 1 {
            let noetig = jetzt + vorlauf - (bp - (1 - 1 / Double(n)) * eaQ)
            versatz = max(noetig, versatz * 0.98 + noetig * 0.02)
            if versatz > noetig + 0.03 { versatz = noetig }   // nach Pausen nicht zu weit hinten bleiben
            plan2 = (1...n).map { k in
                let zeigen = aufRaster(bp - (1 - Double(k) / Double(n)) * eaQ + versatz, schritt: eaQ / Double(n), fruehestens: jetzt + vorlauf - 0.25 / max(30, bildschirmHz))
                return Schritt(phase: Float(k) / Float(n), zeit: max(jetzt, zeigen - vorlauf), pts: bp - (1 - Double(k) / Double(n)) * eaQ, zeigen: zeigen)
            }
        } else {
            letzterTakt = 0
            plan2 = [Schritt(phase: 1, zeit: jetzt, pts: bp, zeigen: jetzt)]
            // ohne Zwischenbilder (MetalFX, Syphon): Ankunfts-Glättung wie im direkten Weg (29.11.)
            if !fg { glattNaechstes = glattZeit(ankunft: ankunft) }
        }
        plan = plan2
        planSchritt(ankunft: ankunft)
        glattNaechstes = nil
    }

    /// Ein Takt des Display-Links: Phase für genau diesen Anzeigezeitpunkt rechnen und zeigen
    fileprivate func taktUpdate(_ u: CAMetalDisplayLink.Update) {
        let ziel = u.targetPresentationTimestamp
        sperre.lock(); linkLetzterTakt = CACurrentMediaTime(); sperre.unlock()
        // Late Latch: macOS ruft ~25 ms vor der Anzeige. Erst prüfen, ob dieser Takt ein neues Bild braucht,
        // dann bis kurz vor die Anzeige warten und mit dem dann neuesten Kartenbild rechnen (weniger Verzögerung).
        // (nicht mit dem Phasen-Raster: dort entscheidet rasterTakt; „gleich“ ließe den Takt sonst ohne Bild verstreichen)
        if linkSpaet && !phasenRaster {
            zwSperre.lock()
            let n0 = Double(linkN), ea0 = linkEa
            let t0 = linkVersatz > 0 ? max(0, min(1, (((ziel - linkVersatz - (bPts - ea0)) / ea0) * n0).rounded() / n0)) : -1
            let gleich = t0 >= 0 && abs((bPts - (1 - t0) * ea0) - (linkGezeigt.pts - (1 - linkGezeigt.phase) * ea0)) < ea0 / n0 * 0.25
            sperre.lock(); let reserve = gpuReserve; sperre.unlock()
            zwSperre.unlock()
            if gleich { return }
            let warten = ziel - CACurrentMediaTime() - (reserve + 0.005)
            if warten > 0.0005 {
                // auf eigenem Faden später rechnen – der Link-Aufruf kehrt sofort zurück (sonst lässt er Takte aus)
                let drawable = u.drawable
                spaetSchlange.asyncAfter(deadline: .now() + min(0.03, warten)) { self.taktRechnen(ziel: ziel, drawable: drawable) }
                return
            }
        }
        taktRechnen(ziel: ziel, drawable: u.drawable)
    }

    private let spaetSchlange = DispatchQueue(label: "bypass.spaet", qos: .userInteractive)
    private func taktRechnen(ziel: Double, drawable: CAMetalDrawable) {
        zwSperre.lock(); defer { zwSperre.unlock() }
        guard linkAn, let b = bTex, let cb = befehl() else { return }
        let tStart = CACurrentMediaTime()
        let n = Double(linkN), ea = linkEa
        // Diagnose: Takt der Link-Aufrufe und Vorlauf bis zur Anzeige
        if linkLetztesZiel > 0 { linkAbstaende.append(ziel - linkLetztesZiel); linkVorlauf.append(ziel - tStart) }
        linkLetztesZiel = ziel
        if linkFensterNeu {
            // nach Start oder Hz-Wechsel: alte Abstände (anderes Soll) und das Einschwingen nicht werten
            linkFensterNeu = false; linkFenster.removeAll(); linkKurz.removeAll(); linkUeberspringen = 10
            rasterTaktGut = 0; rasterTaktOk = true; rasterNr = -1
        }
        if let d = linkAbstaende.last, d > 0, d < 0.2 {
            if linkUeberspringen > 0 { linkUeberspringen -= 1 } else { linkFenster.append(d); linkKurz.append(d) }
        }
        // kurzes Fenster (30 Takte ≈ 0,5 s): darf das Raster nur ABschalten, wenn der Link deutlich neben dem Soll läuft (~50 Hz)
        if linkKurz.count >= 30 {
            let (med, _) = linkMedian(linkKurz)
            linkKurz.removeAll(keepingCapacity: true)
            if abs(med - 1 / max(30, linkHz)) > 0.0003 {
                rasterTaktGut = 0
                if phasenRaster && rasterTaktOk { rasterAusschalten(med: med, jetzt: tStart) }
            }
        }
        if linkFenster.count >= 120 { linkTaktPruefen(jetzt: tStart) }
        if linkAbstaende.count >= 300 {
            let a = linkAbstaende.sorted(), v = linkVorlauf.sorted()
            let e = linkErst.sorted(), ns = linkErstSprung.reduce(0, +)
            sperre.lock(); let m90 = quantil(messBewegung, 0.9), z90 = quantil(messZwischen, 0.9); sperre.unlock()   // nur Anzeige
            protokoll(String(format: "Display-Link: Ziel-Abstand Median %.2f ms (min %.2f, max %.2f), Vorlauf Median %.1f ms, Versatz %.1f ms, neue Bilder %d (davon nach Stand %d): Karte→erste Anzeige Median %.1f ms", a[150] * 1000, a[0] * 1000, a[299] * 1000, v[150] * 1000, linkVersatz * 1000, e.count, ns, e.isEmpty ? 0 : e[e.count / 2] * 1000)
                      + String(format: " | %@: Zwischenbilder je Paar %.2f, gehalten %d (davon GPU %d), übersprungen %d (freiwillig %d), Lastregler Stufe %d, GPU p90 Bewegung %.1f / Zwischenbild %.1f ms",
                               phasenRaster && rasterTaktOk ? "Raster" : "fortlaufend", Double(rasterZwischen) / Double(max(1, e.count)), rasterHalte + rasterGpuHalte, rasterGpuHalte,
                               rasterSpruenge + rasterFreiwillig, rasterFreiwillig, lastStufe, m90 * 1000, z90 * 1000))
            linkErst.removeAll(); linkErstSprung.removeAll()
            linkAbstaende.removeAll(); linkVorlauf.removeAll()
            rasterHalte = 0; rasterGpuHalte = 0; rasterSpruenge = 0; rasterFreiwillig = 0; rasterZwischen = 0
        }
        // Versatz: wie im Plan (erstes Zwischenbild nach Ankunft + Rechenzeit), plus Vorlauf des Links bis zur Anzeige
        let noetig = versatz + max(0, ziel - tStart) + 0.001
        linkVersatz = linkVersatz == 0 ? noetig : max(noetig, linkVersatz * 0.98 + noetig * 0.02)
        if linkVersatz > noetig + 0.03 { linkVersatz = noetig }
        let tRoh = (ziel - linkVersatz - (bPts - ea)) / ea
        // Feste Ausgabetakte: bei 60 aus 120 Hz genau jeder 2. Bildschirmtakt (nach absoluter Zeit, also stabil).
        // Die Phase wird für genau diesen Zeitpunkt gerechnet, nicht gerundet – so liegen die gezeigten
        // Inhaltszeiten exakt gleichmäßig, egal wie die Uhr der Karte zum Bildschirm steht.
        let T = 1 / max(30, linkHz)
        // (m aus dem typischen Abstand: ein einzelnes 50-ms-Bild ließe sonst jeden zweiten Takt ohne Bild – Simulation 25.11.)
        let m = max(1, Int((linkHz * linkEaN / n).rounded()))
        if Int((ziel / T).rounded()) % m != 0 { return }
        // Raster nur, wenn n Schritte zu m Takten je Paar passen (z. B. nicht 3 Schritte auf 4 Takte bei 120 Hz)
        // (nicht aus dem Median: bei 33/50-Wechseln kippt der jedes Bild – Simulation 25.11.)
        let rasterPasst = m == 1 && abs(linkHz - min(bildschirmHz, zielHz)) < 1 && rasterPaarOk
        // Apple mit Puffer: der Zeitpunkt liegt ein oder zwei Paare zurück – Apple hat die Bilder dafür selbst aufgehoben
        if appleAktiv && tRoh < -0.001 && !paarSprung {
            let zurueck = Int(floor(tRoh))                 // −1 = voriges Paar, −2 = vorvoriges
            let t2 = tRoh - Double(zurueck)
            linkGezeigt = (bPts + Double(zurueck) * ea, t2)
            sperre.lock(); pGezeichnet += 1; sperre.unlock()
            let quelle = appleQuelle(nr: appleNr + zurueck, Float(t2), cb: cb) ?? b
            ausgeben(quelle, cb: cb, pts: bPts + (tRoh - 1) * ea, tStart: tStart, ankunft: 0, echt: t2 >= 0.999, drawable: drawable, diagZiel: ziel)
            return
        }
        // Bypass-Verfahren: feste Phasen (Apple behält seinen eigenen Weg)
        if phasenRaster && rasterTaktOk && rasterPasst && !appleAktiv && rgbRing.count == 3 {
            if !letzterTaktRaster {
                if linkGezeigt.pts == bPts, ringPlatz(bNr) != nil {
                    let nb = max(1, ringN[ringPlatz(bNr)!])
                    rasterNr = bNr; rasterN = nb; rasterVorsprung = 0; rasterLetzte = nil; rasterGpuFolge = 0
                    rasterK = linkGezeigt.phase >= 0.999 ? nb : min(nb - 1, Int((linkGezeigt.phase * Double(nb)).rounded(.down)))
                } else { rasterNr = -1 }
            }
            letzterTaktRaster = true
            rasterTakt(ziel: ziel, tStart: tStart, b: b, cb: cb, drawable: drawable)
            return
        }
        letzterTaktRaster = false
        let tq = max(0, min(1, tRoh))
        // Diagnose: erste Anzeige eines neuen echten Bilds (Zielzeit − Kartenzeit) bzw. erster Schritt Richtung B
        if tq > 0.001 && linkErstPts != bPts { linkErstPts = bPts; linkErst.append(ziel - bPts); linkErstSprung.append(paarSprung ? 1 : 0) }
        linkGezeigt = (bPts, tq)
        sperre.lock(); pGezeichnet += 1; if tRoh > 1 + 0.5 / n { pSpaet += 1 }; sperre.unlock()
        let quelle = quelleFuer(phase: Float(tq), b: b, cb: cb)
        if quelle === zwischenTex { rasterZwischen += 1 }
        messeTakt(cb, ziel: ziel, zwischen: quelle === zwischenTex)
        ausgeben(quelle, cb: cb, pts: bPts - (1 - tq) * ea, tStart: tStart, ankunft: 0, echt: tq >= 0.999, drawable: drawable, diagZiel: ziel)
    }

    // MARK: Phasen-Raster (26.11.)

    /// Platz im rgbRing für Bild Nummer `nr` (nil = nicht mehr im Ring)
    private func ringPlatz(_ nr: Int) -> Int? { nr < 0 ? nil : ringNr.firstIndex(of: nr) }

    /// Ein Display-Link-Takt mit festen Phasen: gezeigt wird immer der nächste Schritt k/n des laufenden Paars (n Bilder je
    /// Spielbild; k = n ist das echte Bild B und kostet keine Zwischenbild-Rechnung). Je Paar also genau n−1 Zwischenbilder –
    /// bei fortlaufender Phase sind es je nach Lage der Kartenuhr zum Bildschirm n−1 ODER n (bei 30 → 60: eins oder zwei).
    /// Die Inhaltsschritte bleiben immer gleich groß, auch wenn die Ankunft der Kartenbilder schwankt.
    /// Bildschirm (60,00 Hz) und Karte (≈ 29,97 Hz) laufen nie genau 2:1, deshalb wandert die Verzögerung langsam:
    ///  – nächstes Bild noch nicht da, oder die GPU würde es nicht mehr bis zum Ziel schaffen → HALTEN (das zuletzt gezeigte
    ///    Bild bleibt einen Takt länger; die Verzögerung wächst um einen Takt),
    ///  – Paar schon veraltet (ein neueres Bild ist da) → nur noch sein echtes Bild (ÜBERSPRINGEN des Zwischenbilds),
    ///  – das nächste Bild lag 30 Paare in Folge schon mit Luft bereit → freiwillig einen Schritt überspringen (Verzögerung −1 Takt).
    /// Zwischen Halten und freiwilligem Überspringen liegt mehr als ein Takt (Hysterese) → kein Pendeln.
    private func rasterTakt(ziel: Double, tStart: Double, b: MTLTexture, cb: MTLCommandBuffer, drawable: CAMetalDrawable) {
        // Schritte je Paar: jedes Paar behält das n aus seinem eigenen Abstand (gesetzt bei seiner Ankunft), es wechselt also
        // nie mitten im Paar – kein Neu-Einrasten bei einem 50-ms-Spielbild (Prüfung 25.11.)
        func nVon(_ nr: Int) -> Int { ringPlatz(nr).map { max(1, ringN[$0]) } ?? max(1, linkN) }
        // (neu) einrasten: beim Start oder wenn das gezeigte Bild nicht mehr im Ring liegt
        if rasterNr < 0 || rasterNr > bNr || ringPlatz(rasterNr) == nil {
            rasterNr = bNr; rasterN = nVon(bNr); rasterK = rasterN; rasterVorsprung = 0; rasterLetzte = nil; rasterGpuFolge = 0
        }
        var nr = rasterNr, k = rasterK + 1, n = rasterN
        if k > n { nr += 1; k = 1; if nr <= bNr { n = nVon(nr) } }
        sperre.lock()
        let mFertig = bewegungFertigNr >= bNr
        let m90 = quantil(messBewegung, 0.9)
        let zJung = juengsteZwischen(tStartJetzt: tStart, halten: rasterGpuFolge > 0), o90 = quantil(messEcht, 0.9)
        pGezeichnet += 1
        sperre.unlock()
        // Schafft die GPU ein Zwischenbild des neuesten Paars noch bis zum Ziel? Die Bewegungsschätzung läuft in derselben
        // Warteschlange davor – ist sie noch nicht fertig, wird ihr Ende aus der gemessenen Dauer geschätzt; ebenso ein noch
        // laufendes Link-Bild des vorigen Takts (bei n ≥ 3). Ohne jüngere Messung (≥ 5 in 1,5 s) wird gerechnet.
        func zwischenPasst(extra: Double) -> Bool {
            guard let z = zJung else { return true }
            let bewegungEnde = mFertig ? tStart : max(tStart, bBereitZeit + m90)
            return max(bewegungEnde, linkGpuEndeSchaetz) + z + rasterReserve + extra <= ziel
        }
        var gehalten = false
        if nr > bNr {
            nr = rasterNr; k = rasterK; n = rasterN; gehalten = true; rasterHalte += 1   // nächstes Bild fehlt noch
        } else if k < n && nr < bNr {
            k = n; rasterSpruenge += 1                                                 // Paar veraltet: nur noch sein echtes Bild
        } else if k < n && !zwischenPasst(extra: 0) && (rasterGpuFolge == 0 || tStart - rasterProbeZeit < 0.3) {
            // (hält er schon, höchstens alle 0,3 s eins zur Probe rechnen: frische Messung, ohne Serien verspäteter Bilder)
            nr = rasterNr; k = rasterK; n = rasterN; gehalten = true; rasterGpuHalte += 1   // GPU würde zu spät fertig
            if rasterGpuFolge == 0 { rasterProbeZeit = tStart }                        // erste Probe frühestens 0,3 s später
            rasterGpuFolge += 1
            sperre.lock(); merke(&messReserveZw, -0.001); pSpaet += 1; sperre.unlock()   // für den Lastregler: wie zu spät
        } else if k == n && n > 1 {
            // Ist das nächste Bild schon da und passt sein erstes Zwischenbild mit Luft, wäre ein Takt weniger Verzögerung möglich
            if nr + 1 == bNr && tStart - bBereitZeit > rasterHysterese && zwischenPasst(extra: rasterHysterese) { rasterVorsprung += 1 } else { rasterVorsprung = 0 }
            if rasterVorsprung >= 30 { nr = bNr; k = 1; n = nVon(bNr); rasterVorsprung = 0; rasterFreiwillig += 1 }
        }
        if !gehalten && k < n {
            if rasterGpuFolge > 0 && !zwischenPasst(extra: 0) { rasterProbeZeit = tStart }   // war eine Probe
            else { rasterGpuFolge = 0 }
        }
        let platz = ringPlatz(nr)
        let ptsNr = platz.map { ringPts[$0] } ?? bPts
        let ea = ringPlatz(nr - 1).map { min(2 * linkEaN, max(0.005, ptsNr - ringPts[$0])) } ?? linkEa
        let echt = k >= n
        var quelle: MTLTexture
        if echt {
            quelle = platz.map { rgbRing[$0] } ?? b
            // (alles in einer Warteschlange: zwischen zwei Warteschlangen verfolgt Metal keine Abhängigkeiten – Ring-Plätze)
        } else if gehalten, let l = rasterLetzte {
            quelle = l                                    // Zwischenbild halten (nur bei n ≥ 3): liegt unverändert vor
        } else {
            quelle = quelleFuer(phase: Float(k) / Float(n), b: b, cb: cb)
            if quelle === zwischenTex { rasterZwischen += 1 }
        }
        // Diagnose wie im fortlaufenden Weg: erster Schritt zu einem neuen echten Bild
        if !gehalten && (k < n || nr != rasterNr) && linkErstPts != ptsNr { linkErstPts = ptsNr; linkErst.append(ziel - ptsNr); linkErstSprung.append(paarSprung ? 1 : 0) }
        rasterNr = nr; rasterK = k; rasterN = n; rasterLetzte = quelle
        linkGezeigt = (ptsNr, Double(k) / Double(n))
        let rechnet = !gehalten && quelle === zwischenTex
        // geschätztes GPU-Ende dieses Bilds (der nächste Takt rechnet erst danach)
        let start = rechnet ? max(tStart, mFertig ? tStart : bBereitZeit + m90, linkGpuEndeSchaetz) : max(tStart, linkGpuEndeSchaetz)
        linkGpuEndeSchaetz = start + (rechnet ? (zJung ?? 0.006) : max(0.0005, o90))
        messeTakt(cb, ziel: ziel, zwischen: rechnet, echt: echt)
        ausgeben(quelle, cb: cb, pts: ptsNr - (1 - Double(k) / Double(n)) * ea, tStart: tStart, ankunft: 0, echt: echt, drawable: drawable, diagZiel: ziel)
    }

    /// GPU-Zeit und Reserve eines Link-Bilds festhalten (für Raster und Lastregler). Beim Zwischenbild zählt nur die eigene
    /// Rechenzeit: wartete der Puffer auf die Bewegungsschätzung davor, beginnt die Messung erst an deren Ende.
    private func messeTakt(_ cb: MTLCommandBuffer, ziel: Double, zwischen: Bool, echt: Bool = false) {
        sperre.lock(); let gen = messGen; sperre.unlock()
        cb.addCompletedHandler { [weak self] c in
            guard let self, c.gpuEndTime > 0, c.gpuStartTime > 0 else { return }
            self.sperre.lock()
            guard gen == self.messGen else { self.sperre.unlock(); return }
            let start = zwischen && self.bewegungGpuEnde < c.gpuEndTime ? max(c.gpuStartTime, self.bewegungGpuEnde) : c.gpuStartTime
            let d = c.gpuEndTime - start
            if zwischen && d > 0 && d < 0.1 { merke(&self.messZwischen, d); merke(&self.messZwischenZeit, c.gpuEndTime) }
            if echt && d > 0 && d < 0.1 { merke(&self.messEcht, d) }
            if zwischen { merke(&self.messReserveZw, ziel - c.gpuEndTime) }
            self.sperre.unlock()
        }
    }

    /// Median der Ziel-Abstände ohne ausgefallene Takte (ganzzahlige Vielfache ≥ 2 des Solls); sind das mehr als die Hälfte,
    /// zählen alle (z. B. Link auf 30 Hz). Gibt auch die gefilterte Reihe zurück.
    private func linkMedian(_ a: [Double]) -> (Double, [Double]) {
        let soll = 1 / max(30, linkHz)
        var g = a.filter { d in let k = (d / soll).rounded(); return !(k >= 2 && abs(d - k * soll) < 0.0006) }
        if g.count * 2 < a.count { g = a }
        let s = g.sorted()
        return (s.isEmpty ? soll : s[s.count / 2], g)
    }
    /// Raster aus (Link läuft neben dem Soll); zurück nach 2 sauberen 120er-Fenstern (ohne Verdopplung: in der Simulation am besten).
    private func rasterAusschalten(med: Double, jetzt: Double) {
        rasterTaktOk = false; rasterTaktGut = 0
        protokoll(String(format: "Display-Link: Raster aus (Takt %.2f ms statt %.2f) – Phase fortlaufend nach Zielzeit", med * 1000, 1000 / max(30, linkHz)))
    }

    /// Link-Wächter (alle 120 Takte ≈ 2 s): weicht der Median der Ziel-Abstände (ohne ausgefallene Takte) um mehr als 0,3 ms vom
    /// Soll ab oder fallen über 15 % der Takte aus, passt das Raster nicht → fortlaufend. Streuung allein wird nur protokolliert.
    private func linkTaktPruefen(jetzt: Double) {
        let s = linkFenster.sorted(), soll = 1 / max(30, linkHz)
        let (med, gefiltert) = linkMedian(linkFenster)
        let daneben = gefiltert.filter { abs($0 - soll) > 0.0015 }.count
        linkFenster.removeAll(keepingCapacity: true)
        // Raster braucht genau n Takte je Paar: läuft der Link im Median daneben (~50 Hz, auch ein Wechsel 12,5/20,8 ms) oder
        // fallen viele Takte aus (Drawables belegt), fortlaufend (Inhalt nach Zielzeit)
        let ausgefallen = s.count - gefiltert.count
        let medDaneben = abs(med - soll) > 0.0003
        let daneb = medDaneben || ausgefallen * 100 > s.count * 15
        let unruhig = daneb || daneben * 10 > gefiltert.count
        // zurück nur bei sauberem Median und höchstens 30 % Ausfällen (sonst pendelt es bei anhaltendem Drawable-Mangel)
        if medDaneben || ausgefallen * 100 > s.count * 30 { rasterTaktGut = 0 } else { rasterTaktGut += 1 }
        if phasenRaster && daneb && rasterTaktOk {
            rasterAusschalten(med: med, jetzt: jetzt)
        } else if phasenRaster && !rasterTaktOk && rasterTaktGut >= 2 {
            rasterTaktOk = true; rasterNr = -1
            protokoll("Display-Link: Raster wieder an (Takt sauber)")
        }
        guard unruhig else { linkNeuVersuche = 0; return }
        guard jetzt > linkWaechterAb else { return }
        protokoll(String(format: "Display-Link: Takt unruhig – Ziel-Abstand Median %.2f ms (Soll %.2f), %d von %d über 1,5 ms daneben, min %.2f, max %.2f ms%@",
                         med * 1000, soll * 1000, daneben, gefiltert.count, s[0] * 1000, s[s.count - 1] * 1000,
                         linkWaechter && linkNeuVersuche < 5 ? " – Link wird neu gestartet" : ""))
        linkWaechterAb = jetzt + (linkWaechter ? 5 : 10)
        guard linkWaechter, linkNeuVersuche < 5 else { if linkNeuVersuche >= 5 { linkWaechterAb = jetzt + 60; linkNeuVersuche = 0 }; return }
        linkNeuVersuche += 1
        let hz = linkHz
        DispatchQueue.main.async {
            guard let l = self.taktLink else { return }
            l.isPaused = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                guard let l2 = self.taktLink, self.linkAn else { return }
                let f = Float(hz)
                l2.preferredFrameRateRange = CAFrameRateRange(minimum: f, maximum: f, preferred: f)
                l2.isPaused = false
            }
        }
    }

    /// 75-%-Wert der Zwischenbild-Dauer aus den letzten 1,5 s (mindestens 5 Werte). Sonst: während gehalten wird die letzten 5
    /// Werte jeden Alters (eine fehlende Messung soll nicht „alles rechnen“ heißen), außerhalb nil (dann wird gerechnet). Unter `sperre`.
    private func juengsteZwischen(tStartJetzt: Double, halten: Bool = false) -> Double? {
        var w: [Double] = []
        for (d, t) in zip(messZwischen, messZwischenZeit) where t >= tStartJetzt - 1.5 { w.append(d) }
        if w.count >= 5 { return quantil(w, 0.75) }
        if halten && messZwischen.count >= 5 { return quantil(Array(messZwischen.suffix(5)), 0.75) }
        return nil
    }

    /// Messungen und Lastregler neu beginnen (neue Bildgröße, Zwischenbilder an/aus) – sonst startet 1080p mit der Sparstufe von 4K
    private func messungenZuruecksetzen() {
        sperre.lock()
        messGen += 1
        messBewegung.removeAll(); messZwischen.removeAll(); messZwischenZeit.removeAll(); messReserveZw.removeAll(); messEcht.removeAll()
        sperre.unlock()
        if lastStufe != 0 { protokoll("Lastregler: Stufe \(lastStufe) → 0 (neu begonnen)") }
        lastStufe = 0; zwischen?.laufStufe = 0; lastHochWarte = 4; lastGutAb = 0; lastHochZuletzt = -100
        rasterGpuFolge = 0; linkGpuEndeSchaetz = 0
    }

    /// Lastregler, je echtem Bild vor der Bewegungsschätzung (unter zwSperre). Werden die Zwischenbilder knapp (10 % der letzten
    /// 40 mit weniger als 3 ms Reserve) oder kommen drei zu spät (GPU-Halten zählt mit), eine Stufe sparsamer (frühestens alle 0,5 s). Wieder eine Stufe
    /// zurück erst nach `lastHochWarte` Sekunden ohne Verspätung mit über 9 ms Reserve; muss direkt danach wieder gespart
    /// werden, verdoppelt sich die Wartezeit (bis 64 s), nach 60 s Ruhe gilt wieder 4 s.
    private func lastRegeln(jetzt: Double) {
        guard lastReglerAn, let z = zwischen else { return }
        sperre.lock(); let res = Array(messReserveZw.suffix(40)); sperre.unlock()
        guard res.count >= 20 else { return }
        let spaet = res.filter { $0 < 0.001 }.count
        let r10 = quantil(res, 0.1)
        if jetzt - lastWechsel > 60 { lastHochWarte = 4 }
        var neu = lastStufe
        // (3 statt 2 zu späte: einzelne Ausreißer ließen ihn sonst bei leichter Last alle ~20 s pendeln – Simulation 25.11.)
        if (spaet >= 3 || r10 < 0.003) && lastStufe < lastHoechst && jetzt - lastWechsel > 0.5 {
            neu = lastStufe + 1
            // Wartezeit nur verdoppeln, wenn kurz nach einem Schritt zurück wieder gespart werden muss – einmal je Schritt zurück
            if jetzt - lastHochZuletzt < 15 { lastHochWarte = min(64, lastHochWarte * 2); lastHochZuletzt = -100 }
            lastGutAb = 0
        } else if spaet == 0 && r10 > 0.006 {
            if lastGutAb == 0 { lastGutAb = jetzt }
            if lastStufe > 0 && jetzt - lastGutAb > lastHochWarte && jetzt - lastWechsel > lastHochWarte {
                neu = lastStufe - 1; lastHochZuletzt = jetzt; lastGutAb = jetzt
            }
        } else { lastGutAb = 0 }
        guard neu != lastStufe else { return }
        protokoll(String(format: "Lastregler: Stufe %d → %d (%@) – Reserve 10 %%-Wert %.1f ms, %d von %d Bildern zu spät, nächster Schritt zurück frühestens nach %.0f s",
                         lastStufe, neu, MetalBild.lastNamen[neu], r10 * 1000, spaet, res.count, lastHochWarte))
        lastStufe = neu; lastWechsel = jetzt; z.laufStufe = neu
        sperre.lock(); messReserveZw.removeAll(); sperre.unlock()
    }

    /// Bild für eine Phase: 1 = echtes B, 0 = echtes A, dazwischen Zwischenbild (mit Minikarten-Schutz)
    private func quelleFuer(phase: Float, b: MTLTexture, cb: MTLCommandBuffer) -> MTLTexture {
        if phase >= 0.999 { return b }
        if paarSprung, rgbRing.count == 3 { return phase < 0.5 ? rgbRing[(rgbIndex + 2) % 3] : b }
        if phase <= 0.001, rgbRing.count == 3 { return rgbRing[(rgbIndex + 2) % 3] }
        if appleAktiv { return appleQuelle(nr: appleNr, phase, cb: cb) ?? b }
        guard let z = zwischen, z.bereit, let zt = zwischenTex else { return phase <= 0.5 && rgbRing.count == 3 ? rgbRing[(rgbIndex + 2) % 3] : b }
        // Minikarte: im Zwischenbild-Kern weich aus A (ganzes Intervall, kein Sprung bei 0,5)
        z.minikarte = minikarteArt
        z.zwischenbild(phase: phase, ziel: zt, in: cb)
        sperre.lock(); erzeugte += 1; sperre.unlock()
        if probeRest > 0, rgbRing.count == 3 { zwischenProbe(zt: zt, a: rgbRing[(rgbIndex + 2) % 3], b: b, cb: cb) }
        return zt
    }

    /// Apple-Zwischenbild für Paar `nr` (Nummer des zweiten Bilds) und Phase; fehlt es (noch), das nächste echte Bild
    private func appleQuelle(nr: Int, _ phase: Float, cb: MTLCommandBuffer) -> MTLTexture? {
        guard let ap = apple, let pb = applePlaetze[nr], let pa = applePlaetze[nr - 1],
              let a = ap.echt(pa), let b = ap.echt(pb) else { return nil }
        // Apple hat feste Phasen (1/n … (n−1)/n): die nächstliegende nehmen, liegt 0 oder 1 näher, das echte Bild
        // (gleichmäßiger Versatz, also weiter flüssig)
        let n = Float((appleErgebnis[nr]?.phasen.count ?? 1) + 1)
        let k = Int((phase * n).rounded())
        if k <= 0 { return a }
        if k >= Int(n) { return b }
        guard let e = appleErgebnis[nr], let zt = zwischenTex, k - 1 < e.phasen.count else {
            appleZaehlen(false); return phase < 0.5 ? a : b
        }
        let i = k - 1
        ap.vergroessere(satz: e.satz, index: i, phase: Float(k) / n, a: a, b: b, platzA: e.platzA, platzB: e.platzB,
                        hud: false, schmier: -1, karte: 0, zonen: false, ziel: zt, in: cb)
        sperre.lock(); erzeugte += 1; sperre.unlock()
        appleZaehlen(true)
        if probeRest > 0 { zwischenProbe(zt: zt, a: a, b: b, cb: cb) }
        return zt
    }
    private func appleZaehlen(_ ok: Bool) {
        if ok { appleTreffer += 1 } else { appleFehlt += 1 }
        if appleTreffer + appleFehlt >= 600 {
            protokoll("Apple: \(appleTreffer) Zwischenbilder gezeigt, \(appleFehlt) fehlten (echtes Bild statt dessen)")
            appleTreffer = 0; appleFehlt = 0
        }
    }

    /// Prüfwerkzeug (-zwischenProbe n): n Zwischenbilder mit A und B als PNG nach ~/Library/Logs/Bypass-Proben,
    /// je eins alle 30 Zwischenbilder ab dem 60. (Name davor: -zwischenProbeName)
    private var probeRest = ud.integer(forKey: "zwischenProbe"), probeZaehler = 0
    private func zwischenProbe(zt: MTLTexture, a: MTLTexture, b: MTLTexture, cb: MTLCommandBuffer) {
        probeZaehler += 1
        guard probeZaehler >= 60, probeZaehler % 30 == 0, let bl = cb.makeBlitCommandEncoder() else { return }
        probeRest -= 1
        let name = ud.string(forKey: "zwischenProbeName") ?? "probe", k = probeZaehler / 30 - 1
        var teile: [(String, MTLBuffer)] = []
        for (n, t) in [("zwischen", zt), ("A", a), ("B", b)] where t.pixelFormat == .rgba16Float {
            guard let puf = device.makeBuffer(length: t.width * t.height * 8, options: .storageModeShared) else { continue }
            bl.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: t.width, height: t.height, depth: 1),
                    to: puf, destinationOffset: 0, destinationBytesPerRow: t.width * 8, destinationBytesPerImage: t.width * t.height * 8)
            teile.append((n, puf))
        }
        bl.endEncoding()
        let w = zt.width, h = zt.height
        cb.addCompletedHandler { _ in
            DispatchQueue.global(qos: .utility).async {
                let ordner = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Bypass-Proben")
                try? FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
                for (n, puf) in teile {
                    let f = puf.contents().assumingMemoryBound(to: Float16.self)
                    var px = [UInt8](repeating: 255, count: w * h * 4)
                    for i in 0..<(w * h) { for c in 0..<3 { px[i * 4 + c] = UInt8(max(0, min(255, Float(f[i * 4 + c]) * 255 + 0.5))) } }
                    let bild = px.withUnsafeMutableBytes { roh -> CGImage? in
                        CGContext(data: roh.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
                    }
                    let url = ordner.appendingPathComponent("\(name)_\(k)_\(n).png")
                    guard let bild, let ziel = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { continue }
                    CGImageDestinationAddImage(ziel, bild, nil); CGImageDestinationFinalize(ziel)
                }
            }
        }
    }

    /// Nächstes geplantes Bild zeigen (Zwischenbild oder das echte Bild B)
    private func planSchritt(ankunft: Double = 0) {
        guard !plan.isEmpty, let b = bTex, let cb = befehl() else { plan.removeAll(); return }
        let tStart = CACurrentMediaTime()
        let s = plan.removeFirst()
        sperre.lock(); pGezeichnet += 1; if tStart - s.zeit > 0.002 { pSpaet += 1 }; sperre.unlock()
        var quelle = b
        if paarSprung && s.phase < 0.999 && rgbRing.count == 3 {
            if s.phase < 0.5 { quelle = rgbRing[(rgbIndex + 2) % 3] }
        } else if s.phase < 0.999, appleAktiv, rgbRing.count == 3 {
            quelle = appleQuelle(nr: appleNr, s.phase, cb: cb) ?? b
        } else if s.phase < 0.999, let z = zwischen, let zt = zwischenTex {
            // Minikarten-Schutz (GTA-Lage unten links: dreht sich, blinkt – keine verfolgbare Bewegung, gemessen bis
            // 23 % Ghosting): im Zwischenbild-Kern weich aus dem echten Bild A, über das ganze Intervall
            z.minikarte = minikarteArt
            z.zwischenbild(phase: s.phase, ziel: zt, in: cb)
            quelle = zt; sperre.lock(); erzeugte += 1; sperre.unlock()
        }
        let glatt = plan.isEmpty && s.phase >= 0.999 ? glattNaechstes : nil
        glattNaechstes = nil
        ausgeben(quelle, cb: cb, pts: s.pts, tStart: tStart, ankunft: ankunft, echt: s.phase >= 0.999, zeigenUm: plan.isEmpty && s.phase >= 0.999 && s.zeigen == s.zeit ? nil : s.zeigen, glattUm: glatt)
    }

    // MARK: Apple-Zeitplan (29.11.)

    /// Zeitplan aus (unter zwSperre aufrufen): Warteschlange leeren; danach gilt wieder Link oder Plan
    private func azAus() {
        azAn = false; azWeck = nil
        vorAbschicken()
        appleTakt.zuruecksetzen()
        protokoll("Apple-Zeitplan aus")
    }

    /// Built-in im Zeitplan: alle Zwischenbilder des Paars, das mit Bild `nr` endet, gleich nach der Bewegung kodieren – je Phase
    /// ein eigener Befehlspuffer (Dez. 2026). Die erste Phase geht sofort hinter die Bewegung, die weiteren schickt `vorWeiter` ab.
    /// Jede Phase meldet sich einzeln bereit (Bereitzeit ab Ankunft minus Rasterabstand zum ersten Zwischenbild, damit p95 für
    /// alle Phasen des Paars reicht) und weckt den Zeichen-Faden. (unter zwSperre)
    private func vorrechnen(nr: Int, b: MTLTexture, w: Int, h: Int, ankunft: Double) {
        guard let z = zwischen else { return }
        let schritte = appleTakt.schlange.filter { $0.nr == nr && $0.mitte }
        guard let erster = schritte.first else { return }
        if vorRing.count != 6 || vorRing.first?.width != w || vorRing.first?.height != h {
            vorAbschicken()
            vorRing = (0..<6).compactMap { _ in textur(.rgba16Float, w, h, [.shaderRead, .shaderWrite]) }
            vorBilder.removeAll()
            vorKosten = max(0.0015, 0.007 * Double(w * h) / (3840 * 2160))
            guard vorRing.count == 6 else { vorRing = []; return }
        }
        var liste: [(phase: Float, tex: MTLTexture, fertig: Bool)] = []
        var puffer: [(Float, MTLCommandBuffer)] = []
        z.minikarte = minikarteArt
        for s in schritte {
            guard let cb = befehlFG() else { break }
            let ph = s.phase, abstand = s.zeigen - erster.zeigen
            let t = vorRing[vorPos % vorRing.count]; vorPos += 1
            z.zwischenbild(phase: ph, ziel: t, in: cb)
            liste.append((ph, t, false))
            cb.addCompletedHandler { [weak self] c in
                guard let self else { return }
                let jetzt = CACurrentMediaTime(), d = c.gpuEndTime - c.gpuStartTime
                if c.gpuEndTime > 0 {
                    self.sperre.lock()
                    self.stufePh.append((c.gpuStartTime - ankunft, c.gpuEndTime - ankunft, jetzt - c.gpuEndTime, abstand))
                    if self.stufePh.count > 300 { self.stufePh.removeFirst() }
                    self.sperre.unlock()
                }
                self.zwSperre.lock()
                self.vorImFlug = max(0, self.vorImFlug - 1)
                if d > 0 && d < 0.05 { self.vorKosten = max(d, self.vorKosten * 0.98 + d * 0.02) }
                if let i = self.vorBilder[nr]?.firstIndex(where: { abs($0.phase - ph) < 0.01 }) { self.vorBilder[nr]![i].fertig = true }
                let az = self.azAn
                if az { self.appleTakt.merkeBereit(jetzt - ankunft - abstand) }
                self.vorWeiter(jetzt: jetzt)
                self.zwSperre.unlock()
                if az { self.signal.signal() }
            }
            puffer.append((ph, cb))
        }
        guard !puffer.isEmpty else { return }
        vorBilder[nr] = liste
        vorBilder = vorBilder.filter { $0.key >= nr - 2 }
        vorImFlug += 1
        puffer[0].1.commit()
        for k in 1..<max(1, puffer.count) { vorWarte.append((nr, puffer[k].0, puffer[k - 1].0, puffer[k].1)) }
        _ = b
    }

    /// Nächste offene Phase abschicken, wenn nichts mehr rechnet und das Anzeigebild der vorigen Phase schon abgeschickt ist
    /// (nicht mehr im Zeitplan) oder erst nach dieser Phase drankommt. (unter zwSperre; Zeichen-Faden und GPU-Rückmeldung)
    private func vorWeiter(jetzt: Double) {
        guard vorImFlug == 0, !vorAnzeigeOffen, let p = vorWarte.first else { return }
        if azAn, appleTakt.schlange.contains(where: { $0.nr == p.nr && $0.mitte && abs($0.phase - p.vorPhase) < 0.01 && $0.zeit <= jetzt + vorKosten + 0.0005 }) { return }
        vorWarte.removeFirst(); vorImFlug += 1
        p.cb.commit()
    }

    /// Alles Offene sofort abschicken (vor der nächsten Bewegung, Zeitplan aus, neue Größe). (unter zwSperre)
    private func vorAbschicken() {
        guard !vorWarte.isEmpty else { return }
        for p in vorWarte { vorImFlug += 1; p.cb.commit() }
        vorWarte.removeAll()
    }

    /// Alle fälligen Schritte des Apple-Zeitplans zeigen (Zeichen-Faden). Mittelbild: Apples Ergebnis für das Paar,
    /// fehlt es bis zur Frist, wird A gehalten. Echtes Bild: Apples Kopie in voller Größe (bTex kann schon neuer sein).
    private func azSchritte() {
        azWeck = nil
        while true {
            zwSperre.lock()
            guard azAn else { zwSperre.unlock(); return }
            let jetzt = CACurrentMediaTime()
            // bereit: Low latency = Apples Ergebnis liegt vor; Built-in = Bewegung des Paars fertig und das Paar ist noch das aktuelle
            let eigen = azEigen
            let a = appleTakt.naechster(jetzt: jetzt) { s in
                eigen ? (self.vorBilder[s.nr]?.contains { $0.fertig && abs($0.phase - s.phase) < 0.01 } ?? false) : self.appleErgebnis[s.nr] != nil
            }
            switch a {
            case .warten(let bis):
                azWeck = bis
                if eigen { vorWeiter(jetzt: jetzt) }
                zwSperre.unlock()
                return
            case .verwerfen:
                zwSperre.unlock()
                sperre.lock(); pVerworfen += 1; sperre.unlock()
                continue
            case .zeigen(let s, let zw):
                guard let cb = befehl(warteAuf: eigen ? 0 : nil) else { zwSperre.unlock(); return }
                var quelle: MTLTexture?
                if eigen {
                    vorAnzeigeOffen = true
                    // Built-in: echtes Bild aus dem Ring (Nummer → Platz); Zwischenbild nur für das aktuelle Paar
                    func ring(_ nr: Int) -> MTLTexture? { ringNr.firstIndex(of: nr).flatMap { $0 < rgbRing.count ? rgbRing[$0] : nil } }
                    if s.mitte && zw, let v = vorBilder[s.nr]?.first(where: { $0.fertig && abs($0.phase - s.phase) < 0.01 }) {
                        quelle = v.tex; sperre.lock(); erzeugte += 1; sperre.unlock()
                    }
                    // eigene Frame-Gen-Queue: nur auf die Bewegung des gezeigten Ringbilds warten (Zwischenbild ist schon fertig)
                    func ringW(_ nr: Int) -> MTLTexture? { let t = ring(nr); if t != nil, let ev = fgEreignis, nr > 0, UInt64(nr) <= fgLetzte { cb.encodeWaitForEvent(ev, value: UInt64(nr)) }; return t }
                    if quelle == nil && s.mitte { quelle = ringW(s.phase < 0.5 ? s.nr - 1 : s.nr) ?? ringW(s.nr) }
                    if quelle == nil { quelle = ringW(s.nr) }
                } else if let ap = apple {
                    if s.mitte && zw { quelle = appleQuelle(nr: s.nr, s.phase, cb: cb) }
                    if quelle == nil && s.mitte { quelle = applePlaetze[s.nr - 1].flatMap { ap.echt($0) }; if !zw { appleZaehlen(false) } }
                    if quelle == nil { quelle = applePlaetze[s.nr].flatMap { ap.echt($0) } }
                }
                let q = quelle ?? bTex
                sperre.lock(); pGezeichnet += 1; if jetzt > s.frist + 0.001 { pSpaet += 1 }; sperre.unlock()
                if appleTakt.zwischen + appleTakt.gehalten >= 600 {
                    sperre.lock(); let gB = gpuBedarf.p95(); let ex = nachregler.extra
                    let sb = stufeBew, sp = stufePh; stufeBew.removeAll(); stufePh.removeAll(); sperre.unlock()
                    func p(_ a: [Double], _ q: Double) -> Double { quantil(a, q) * 1000 }
                    if eigen, !sb.isEmpty || !sp.isEmpty {
                        let ps = sp.filter { $0.3 < 0.001 }
                        protokoll(String(format: "Zeitplan-Stufen (Built-in, Median/p95 ms): Bewegung GPU-Start %.1f/%.1f, fertig %.1f/%.1f nach Verarbeitungsbeginn (GPU %.1f/%.1f) · 1. Phase GPU-Start %.1f/%.1f, fertig %.1f/%.1f nach Ankunft, Rückmeldung +%.2f/%.2f · Vorlauf %.1f ms",
                                         p(sb.map { $0.0 }, 0.5), p(sb.map { $0.0 }, 0.95), p(sb.map { $0.1 }, 0.5), p(sb.map { $0.1 }, 0.95),
                                         p(sb.map { $0.1 - $0.0 }, 0.5), p(sb.map { $0.1 - $0.0 }, 0.95),
                                         p(ps.map { $0.0 }, 0.5), p(ps.map { $0.0 }, 0.95), p(ps.map { $0.1 }, 0.5), p(ps.map { $0.1 }, 0.95),
                                         p(ps.map { $0.2 }, 0.5), p(ps.map { $0.2 }, 0.95), letzterVorlauf * 1000))
                    }
                    protokoll(String(format: "Zeitplan (%@, %@): Zwischenbild %.1f ms nach Ankunft bereit (p95), Inhalt→Anzeige geplant %.1f ms, Zwischenbilder %d, gehalten %d, verworfen %d, überholt %d, neu eingerastet %d, nach Frist %d, GPU-Bedarf p95 %.1f ms, Anzeige-Reserve %.0f ms",
                                     eigen ? "Built-in" : "Low latency", vollbild ? "Vollbild" : "Fenster",
                                     appleTakt.bereitP * 1000, appleTakt.versatz * 1000, appleTakt.zwischen, appleTakt.gehalten,
                                     appleTakt.verworfen, appleTakt.ueberholt, appleTakt.eingerastet, appleTakt.spaet, gB * 1000,
                                     ((vollbild ? vollbildReserve : fensterReserve) + (eigen ? ex : 0)) * 1000))
                    appleTakt.statistikNull()
                }
                zwSperre.unlock()
                guard let q else { cb.commit(); if eigen { zwSperre.lock(); vorAnzeigeOffen = false; vorWeiter(jetzt: CACurrentMediaTime()); zwSperre.unlock() }; continue }
                ausgeben(q, cb: cb, pts: s.pts, tStart: jetzt, ankunft: 0, echt: !s.mitte, zeigenUm: s.zeigen)
                // Anzeigebild liegt in der Warteschlange → jetzt darf die nächste Phase dahinter (Phasenpuffer)
                if eigen { zwSperre.lock(); vorAnzeigeOffen = false; vorWeiter(jetzt: CACurrentMediaTime()); zwSperre.unlock() }
            }
        }
    }

    /// RGB-Bild (Quellgröße) → ggf. hochskalieren → Drawable mit Dithering und Texten → präsentieren
    private func ausgeben(_ quelle: MTLTexture, cb: MTLCommandBuffer, pts: Double, tStart: Double, ankunft: Double, echt: Bool = true, zeigenUm: Double? = nil, drawable: CAMetalDrawable? = nil, diagZiel: Double? = nil, glattUm: Double? = nil) {
        let groesse = CGSize(width: schicht.bounds.width * schicht.contentsScale, height: schicht.bounds.height * schicht.contentsScale)
        guard groesse.width >= 1, groesse.height >= 1 else { cb.commit(); return }
        if schicht.drawableSize != groesse { schicht.drawableSize = groesse }
        // Fenster verdeckt (occlusionState) UND macOS hat schon ≥ 30 Bilder in Folge nicht gezeigt (presentedTime 0):
        // MetalFX, Ausgabe, Unschärfe und present entfallen (Leistung 29.11.: 1,3–5 ms GPU je Bild). Jede 30. Ausgabe läuft
        // als Probe durch – zeigt macOS sie doch, setzt der Presented-Handler die Folge zurück. Syphon/Display-Link: wie bisher.
        // nie während eines Vollbild-Wechsels (1.12.: Wechsel ins Vollbild blieb 61 s „verdeckt“ hängen, während die Karte fast nur
        // gleiche Bilder schickte – so entstand kaum je ein Drawable in der neuen Größe)
        if !fensterSichtbar, !vollbildWechsel, drawable == nil, !syphonAn {
            sperre.lock(); let ng = nichtGezeigtFolge; sperre.unlock()
            if ng >= 30 {
                verdecktUebersprungen &+= 1
                if verdecktUebersprungen % 30 != 0 { cb.commit(); return }
            }
        }
        let bw = Float(quelle.width), bh = Float(quelle.height), fw = Float(groesse.width), fh = Float(groesse.height)
        let bild = bw / bh, fenster = fw / fh
        var skala = SIMD2<Float>(1, 1)
        switch skalierung {
        case .resizeAspectFill: skala = bild > fenster ? [bild / fenster, 1] : [1, fenster / bild]
        case .resize: break
        default: skala = bild > fenster ? [1, fenster / bild] : [bild / fenster, 1]
        }
        // Zielgröße des Bildes auf dem Bildschirm (für den Hochskalierer)
        let zb = Int((fw * min(1, skala.x)).rounded()), zh = Int((fh * min(1, skala.y)).rounded())
        var bildTex = quelle
        var info = ""
        // GPU-Lastregler (29.11.): Stufe 1 = festes Ziel höchstens so groß wie das Fenster (kein Supersampling), ab Stufe 2 MetalFX aus
        let rs = reglerStufe
        let festZiel = HochZiel.wirksam(hochZiel, quellHoehe: quelle.height)   // (hochZiel liest unter `sperre`)
        // Zwischenbilder laufen (29.11.): MetalFX läuft dann für JEDES gezeigte Bild (echt + Zwischenbild) – kein Supersampling
        // über das Fenster/den Bildschirm (kein 4K → 5K/8K) und nur bei echter Vergrößerung (ab 1,45×, also nicht 4K → 5K).
        // `defaults write local.zockfenster fgMetalFXVoll -bool true` = alter Weg (Ziel wie eingestellt, ab 1,05×)
        let fgSpar = warZwischen && zwischenbilderAn && !fgMetalFXVoll
        let zielGekappt = (rs >= 1 || fgSpar) && festZiel != nil && festZiel!.hoehe > zh
        let autoAb = fgSpar ? 1.45 : 1.05
        // Einstellungen ganz offen: das scharfe Bild wird gar nicht gezeigt, die Unschärfe kommt direkt aus der Quelle – kein MetalFX
        let weich = weichWert()
        // für den Regler: welche Stufen gerade etwas bewirken
        reglerMetalFXDa = hochArt != "normal" && hoch != nil; reglerZielUeberFenster = reglerMetalFXDa && festZiel != nil && festZiel!.hoehe > zh
        if weich >= 0.999 {
            // (Texturen bleiben angelegt: beim Schließen ist MetalFX sofort wieder da)
        } else if hochArt != "normal", rs < 2, let hs = hoch {
            // feste Zielauflösung (nur wenn sie über der Quelle liegt): Seitenverhältnis der Quelle behalten.
            // Größer als das Fenster = Supersampling, fsRGB mittelt beim Verkleinern über die Pixelfläche.
            if !zielGekappt, let z = festZiel {
                let tw = Int((Double(z.hoehe) * Double(quelle.width) / Double(quelle.height)).rounded())
                if let t = hs.skaliere(quelle, zielBreite: tw, zielHoehe: z.hoehe, in: cb) { bildTex = t }
                info = "MetalFX \(quelle.width)×\(quelle.height) → \(bildTex.width)×\(bildTex.height) (Ziel \(z.titel))"
            } else if Double(zb) >= Double(quelle.width) * autoAb, let t = hs.skaliere(quelle, zielBreite: zb, zielHoehe: zh, in: cb) {
                // Auto: hochskalieren, sobald wirklich vergrößert wird (auch 4K → 5K = 1,33× für das XDR-Display)
                bildTex = t
                info = "MetalFX \(quelle.width)×\(quelle.height) → \(t.width)×\(t.height) (\(zielGekappt ? (fgSpar ? "Fenster, Zwischenbilder" : "Fenster, GPU-Regler") : "Auto"))"
            } else if fgSpar {
                // mit Zwischenbildern lohnt es nicht (unter 1,45×): bilinear im Ausgabe-Durchgang, Skalierer-Texturen frei
                hoch?.freigeben()
                info = "MetalFX aus (Zwischenbilder, \(quelle.width)×\(quelle.height) → \(zb)×\(zh) bilinear)"
            }
        } else {
            // aus: Skalierer und Texturen sofort freigeben (billig, wenn schon leer)
            hoch?.freigeben()
        }
        if info != hochInfoRoh { hochInfoRoh = info; sperre.lock(); hochInfo = info; sperre.unlock() }
        let tVor = CACurrentMediaTime()
        // Hängt der Display-Link am Layer, darf nur er Drawables vergeben (sonst bricht macOS ab)
        if drawable == nil && taktLink != nil { cb.commit(); return }
        guard let ziel = drawable ?? schicht.nextDrawable() else { sperre.lock(); verworfen += 1; sperre.unlock(); cb.commit(); return }
        let tNach = CACurrentMediaTime()
        let acht = ziel.texture.pixelFormat == .bgra8Unorm
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = ziel.texture
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rp.colorAttachments[0].storeAction = .store
        bildNr = bildNr > 1000 ? 0 : bildNr + 1
        let fx = fw / Float(bildTex.width), fy = fh / Float(bildTex.height)
        let exakt = skala == SIMD2<Float>(1, 1) && fx >= 0.999 && abs(fx - fx.rounded()) < 0.001 && abs(fy - fx) < 0.001
        letzteExakt = exakt && bildTex === quelle
        var par = shaderWerte(voll: false, deband: false, texel: [1 / bw, 1 / bh], exakt: exakt, breite: fw)
        par.voll = hdr ? 2 : 0   // (fertiges RGB: nur für die Farbe der Vergleichslinie – in HDR grau statt 10 000 Nit)
        // Einstellungen offen: Bild zusätzlich klein zeichnen und weichzeichnen (sonst keine Kosten; `weich` steht oben)
        var weichTex: MTLTexture?
        if weich > 0.001, let p16 = weichPipes["rgb_16"] {
            var ph = par; ph.exakt = 0; ph.teilung *= 0.5; ph.linie *= 0.5
            let bt = bildTex
            weichTex = weichesBild(cb, fw: Int(fw), fh: Int(fh), staerke: weich) { e in
                e.setRenderPipelineState(p16)
                e.setVertexBytes(&skala, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
                e.setFragmentTexture(bt, index: 0)
                e.setFragmentBytes(&ph, length: MemoryLayout<ShaderP>.stride, index: 0)
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { cb.commit(); return }
        if weichTex == nil || weich < 0.999 {
            enc.setRenderPipelineState(acht ? rgbAus8 : rgbAus)
            enc.setVertexBytes(&skala, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
            enc.setFragmentTexture(bildTex, index: 0)
            enc.setFragmentBytes(&par, length: MemoryLayout<ShaderP>.stride, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            // (Anzeige und Hinweis: eigene Ebenen über dem Bild, siehe setzeStatistik)
        }
        if let weichTex { weichAuflegen(enc, weichTex, staerke: weich, acht: acht) }
        enc.endEncoding()
        // Syphon (OBS „Syphon Client“): Kopie hier, Veröffentlichen nach dem Anzeige-Puffer (siehe syphonVeroeffentlichen)
        let syphonBild = syphonAn && syphonFaellig(zeigenUm ?? CACurrentMediaTime()) ? syphonKopie(quelle, cb: cb, par: par) : nil
        melde(ziel: ziel, cb: cb, pts: pts, tStart: tStart, ankunft: ankunft, tVor: tVor, tNach: tNach, echt: echt, zielZeit: diagZiel ?? zeigenUm)
        if let z = zeigenUm {
            let renderStart = tStart, drawableWarten = max(0, tNach - tVor)
            cb.addCompletedHandler { [weak self] c in
                guard let self, c.gpuEndTime > 0 else { return }
                let noetig = c.gpuEndTime - renderStart + 0.0005   // Zeit von „Faden beginnt“ bis „GPU fertig“
                // GPU-Bedarf (Built-in-Zeitplan) ohne das Warten auf ein freies Drawable: das entsteht erst durch zu großen Vorlauf
                // und schob Vorlauf und Bedarf gegenseitig bis an die Obergrenze (FG-Latenz 29.11., Log „Drawable 8 ms“, „GPU-Bedarf 12 ms“)
                let bedarf = noetig - drawableWarten
                // Ausreißer (> 30 ms: blockierendes nextDrawable, erstes Weichzeichnen, neuer Skalierer) nicht übernehmen –
                // sonst hängt der Wert monatelang oben und der Apple-Zeitplan plant zwei Paare in die Zukunft (30.11.)
                self.sperre.lock()
                if noetig < 0.030 { self.gpuReserve = max(noetig, self.gpuReserve * 0.995 + noetig * 0.005) }
                self.gpuBedarf.merke(bedarf)
                self.gpuBedarfLang.merke(bedarf)
                self.sperre.unlock()
            }
        }
        if zeigenUm != nil, taktArt == "dauer", ausgabeAbstandMs > 1 {
            // ProMotion/VRR: jedes Bild mindestens einen Ausgabetakt lang zeigen – macOS hält den Abstand selbst
            // exakt (Apple-Weg für gleichmäßigen Takt), statt Zeitpunkte gegen ein schwankendes Raster zu raten
            cb.present(ziel, afterMinimumDuration: ausgabeAbstandMs / 1000)
        } else if let z = zeigenUm, z > CACurrentMediaTime() { cb.present(ziel, atTime: z) }
        else if let g = glattUm, drawable == nil, g > CACurrentMediaTime() + 0.0003 { cb.present(ziel, atTime: g) }   // Ankunfts-Glättung
        else { cb.present(ziel) }
        if glattUm != nil || (ankunft > 0 && zeigenUm == nil) {
            cb.addCompletedHandler { [weak self] c in if c.gpuEndTime > 0 { self?.merkeBereit(c.gpuEndTime - ankunft) } }
        }
        cb.commit()
        if let syphonBild { syphonVeroeffentlichen(syphonBild) }
    }
    // (Versuch 25.11.: Display-Link-Bild mit present(atTime:) → macOS bricht ab, nicht erlaubt)

    // MARK: Unschärfe hinter den Einstellungen
    // Neutral: reine Gauß-Unschärfe (MPS) ohne Sättigung/Tönung; die schwarze Abdunklung (passeGrundAn) liegt
    // weiter als eigene Ebene darüber. Weg: Bild in halber Größe (Float) → genau 2:1 auf ein Viertel gemittelt →
    // MPSImageGaussianBlur → beim Präsentieren hochgezogen aufgelegt. Nur solange die Einstellungen offen sind
    // (bzw. ein-/ausblenden); geschlossen kostet es nichts außer einer Abfrage je Bild.
    private var weichPipes: [String: MTLRenderPipelineState] = [:]
    private let weichSperre = NSLock()
    private var weichZiel: Float = 0, weichVon: Float = 0, weichStart = 0.0, weichDauer = 0.0
    private var weichTexturen: (halb: MTLTexture, viertel: MTLTexture, weich: MTLTexture)?
    private var weichKerne: [Int: MPSImageGaussianBlur] = [:]
    /// Sigma am Ende in Punkten (bei 2× Retina = 64 Bildschirm-Pixel)
    static let weichSigmaPunkte: Float = 32

    /// von Overlay (Einstellungen auf/zu); sofort = „Bewegung reduzieren“
    func setzeHintergrundUnscharf(_ an: Bool, sofort: Bool = false) {
        let jetzt = CACurrentMediaTime()
        // Anzeige-Ebenen lagen vorher unter der Unschärfe (im Bild gezeichnet) – jetzt während der Einstellungen verbergen
        ausfuehrenHaupt { [self] in
            anzeigeUnterUnschaerfe = an
            CATransaction.begin(); CATransaction.setDisableActions(true)
            statistikEbene.isHidden = an || statistikEbene.contents == nil
            if an { hinweisEbene.isHidden = true }
            CATransaction.commit()
        }
        weichSperre.lock()
        let w = weichWertOhneSperre(jetzt)
        weichVon = w; weichZiel = an ? 1 : 0; weichStart = jetzt
        weichDauer = sofort ? 0 : (an ? 0.45 : 0.35)
        if !an && sofort { weichTexturen = nil }
        let bis = jetzt + weichDauer
        weichSperre.unlock()
        neuZeichnen()
        // Während des Übergangs mit Bildschirmtakt neu zeichnen – sonst läuft die Blende nur mit der Bildrate der Quelle (z. B. 30 Hz) und wirkt ruckelig
        weichPumpe?.invalidate()
        guard !sofort else { return }
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] tm in
            guard let self else { tm.invalidate(); return }
            self.neuZeichnen()
            if CACurrentMediaTime() > bis + 0.02 { tm.invalidate() }
        }
        RunLoop.main.add(t, forMode: .common)
        weichPumpe = t
    }
    private var weichPumpe: Timer?
    /// Ende der letzten Ein-/Ausblendung der Unschärfe (für die VRR-Messung)
    private func weichStartSicher() -> Double { weichSperre.lock(); defer { weichSperre.unlock() }; return weichStart + weichDauer }
    private func weichWertOhneSperre(_ jetzt: Double) -> Float {
        guard weichDauer > 0 else { return weichZiel }
        let x = Float(min(1, max(0, (jetzt - weichStart) / weichDauer)))
        let k = x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2   // weich an- und auslaufend
        return weichVon + (weichZiel - weichVon) * k
    }
    /// 0 = scharf (Normalfall), 1 = ganz weich
    private func weichWert() -> Float {
        weichSperre.lock(); defer { weichSperre.unlock() }
        if weichZiel == 0 && (weichDauer == 0 || CACurrentMediaTime() - weichStart >= weichDauer) {
            if weichTexturen != nil { weichTexturen = nil }   // Speicher frei, sobald zu
            return 0
        }
        return weichWertOhneSperre(CACurrentMediaTime())
    }
    /// zeichne = das Bild wie gewohnt, aber in die halbe Float-Textur (Pipeline *_16); Ergebnis: weiche Viertel-Textur
    private func weichesBild(_ cb: MTLCommandBuffer, fw: Int, fh: Int, staerke: Float, zeichne: (MTLRenderCommandEncoder) -> Void) -> MTLTexture? {
        let vw = max(1, (fw + 3) / 4), vh = max(1, (fh + 3) / 4)
        // Sigma in Viertel-Pixeln; beim Ein-/Ausblenden wächst es mit (auf 0,5 gerundet → nur wenige Kerne)
        let sigma = MetalBild.weichSigmaPunkte * Float(self.skala) / 4 * 1   // volle Stärke; übergeblendet wird nur über die Deckkraft (keine Sprünge zwischen Kernen)
        let schluessel = max(1, Int((sigma * 2).rounded()))
        weichSperre.lock()
        if let t = weichTexturen, t.viertel.width == vw, t.viertel.height == vh {} else {
            func tex(_ w: Int, _ h: Int, _ u: MTLTextureUsage) -> MTLTexture? {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
                d.usage = u; d.storageMode = .private
                return device.makeTexture(descriptor: d)
            }
            if let a = tex(vw * 2, vh * 2, [.renderTarget, .shaderRead]), let b = tex(vw, vh, [.renderTarget, .shaderRead]),
               let c = tex(vw, vh, [.shaderRead, .shaderWrite]) { weichTexturen = (a, b, c) } else { weichTexturen = nil }
        }
        let kern: MPSImageGaussianBlur
        if let k = weichKerne[schluessel] { kern = k } else {
            kern = MPSImageGaussianBlur(device: device, sigma: Float(schluessel) / 2)
            kern.edgeMode = .clamp   // Ränder nicht dunkel auslaufen lassen
            weichKerne[schluessel] = kern
        }
        let t = weichTexturen
        weichSperre.unlock()
        guard let t, let kopie = weichPipes["kopie16"] else { return nil }
        func pass(_ ziel: MTLTexture) -> MTLRenderPassDescriptor {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = ziel
            rp.colorAttachments[0].loadAction = .clear
            rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            rp.colorAttachments[0].storeAction = .store
            return rp
        }
        // 1. Bild in halber Größe
        guard let e1 = cb.makeRenderCommandEncoder(descriptor: pass(t.halb)) else { return nil }
        zeichne(e1); e1.endEncoding()
        // 2. genau 2:1 verkleinern: bilinear in der Mitte von 2×2 Pixeln = deren Mittel (kein Flimmern)
        guard let e2 = cb.makeRenderCommandEncoder(descriptor: pass(t.viertel)) else { return nil }
        e2.setRenderPipelineState(kopie)
        var s = SIMD2<Float>(1, 1), k = SIMD4<Float>(1, 0, 0, 0)
        e2.setVertexBytes(&s, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
        e2.setFragmentTexture(t.halb, index: 0)
        e2.setFragmentBytes(&k, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
        e2.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e2.endEncoding()
        // 3. Gauß
        kern.encode(commandBuffer: cb, sourceTexture: t.viertel, destinationTexture: t.weich)
        return t.weich
    }
    /// weiches Bild bildschirmfüllend auflegen (beim Einblenden mit Deckkraft über dem scharfen), mit feinem Rauschen gegen Stufen
    private func weichAuflegen(_ enc: MTLRenderCommandEncoder, _ tex: MTLTexture, staerke: Float, acht: Bool) {
        guard let p = weichPipes[acht ? "kopie8" : "kopie10"] else { return }
        enc.setRenderPipelineState(p)
        var s = SIMD2<Float>(1, 1), k = SIMD4<Float>(min(1, staerke), acht ? 1 / 255 : 1 / 1023, bildNr * 0.37, 0)
        enc.setVertexBytes(&s, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
        enc.setFragmentTexture(tex, index: 0)
        enc.setFragmentBytes(&k, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func zeichneTexte(_ enc: MTLRenderCommandEncoder, fw: Float, fh: Float, acht: Bool) {
        sperre.lock(); let tt = textTextur; let tg = textGroesse; let rechts = textRechts
        if hinweisTextur != nil && CACurrentMediaTime() > hinweisBis { hinweisTextur = nil }
        let ht = hinweisTextur, hg = hinweisGroesse
        sperre.unlock()
        if let tt {
            let rand = 16 * Float(max(1, schicht.contentsScale))
            let x0 = rechts ? 1 - 2 * (rand + Float(tg.width)) / fw : -1 + 2 * rand / fw, y0 = 1 - 2 * rand / fh
            var r = SIMD4<Float>(x0, y0, x0 + 2 * Float(tg.width) / fw, y0 - 2 * Float(tg.height) / fh)
            enc.setRenderPipelineState(hdr ? textHDR : (acht ? text8 : text10))
            enc.setVertexBytes(&r, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
            enc.setFragmentTexture(tt, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        if let ht {
            let unten = 60 * Float(max(1, schicht.contentsScale))
            let breite = 2 * Float(hg.width) / fw, hoehe = 2 * Float(hg.height) / fh
            var r = SIMD4<Float>(-breite / 2, -1 + 2 * unten / fh + hoehe, breite / 2, -1 + 2 * unten / fh)
            enc.setRenderPipelineState(hdr ? textHDR : (acht ? text8 : text10))
            enc.setVertexBytes(&r, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
            enc.setFragmentTexture(ht, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }

    /// Messung Karte → Bildschirm und Zeit-Aufschlüsselung (wie im direkten Weg)
    private func melde(ziel: CAMetalDrawable, cb: MTLCommandBuffer, pts: Double, tStart: Double, ankunft: Double, tVor: Double, tNach: Double, echt: Bool, zielZeit: Double? = nil) {
        var gpuEnde = 0.0
        let tCommit = CACurrentMediaTime()
        ziel.addPresentedHandler { [weak self] d in
            guard let self else { return }
            // von macOS nicht gezeigt (verdeckt, anderer Schreibtisch, verworfen): getrennt zählen statt still „gezeigt 0“
            guard d.presentedTime > 0 else { self.sperre.lock(); self.nichtGezeigt += 1; self.nichtGezeigtFolge += 1; self.sperre.unlock(); return }
            self.sperre.lock(); self.nichtGezeigtFolge = 0; self.sperre.unlock()
            // Diagnose: Abweichung vom geplanten Zeitpunkt und Reserve der GPU davor (je 1 ms)
            if let z = zielZeit {
                let ab = Int(((d.presentedTime - z) * 1000).rounded()), res = gpuEnde > 0 ? Int(((z - gpuEnde) * 1000).rounded(.down)) : 99
                self.sperre.lock(); self.diagAb[ab, default: 0] += 1; self.diagRes[max(-9, min(20, res)), default: 0] += 1
                // FG-Latenz 29.11.: mit der GPU-Reserve dieses Bilds – nur „spät bei knapper Reserve“ erhöht die Reserve
                self.nachregler.merke(abweichung: d.presentedTime - z, reserve: gpuEnde > 0 ? z - gpuEnde : nil, vollbild: self.vollbild, T: 1.0 / max(30, self.bildschirmHz))
                self.sperre.unlock()
            }
            if gpuEnde > 0 { self.sperre.lock(); self.tAnzeige += d.presentedTime - gpuEnde; self.sperre.unlock() }
            let ms = (d.presentedTime - pts) * 1000
            guard ms > 0, ms < 1000 else { return }
            self.sperre.lock(); self.summe += ms; self.anzahl += 1
            if echt { self.summeEcht += ms; self.anzahlEcht += 1 }
            // Rasterlage (Phase im Bildschirmtakt) über viele Bilder glätten, als Kreismittel –
            // ein einzelnes Bild außerhalb des Rasters (ProMotion) darf das Raster nicht verschieben
            let T = 1.0 / max(30, self.bildschirmHz)
            let w = d.presentedTime.truncatingRemainder(dividingBy: T) / T * 2 * .pi
            if self.rasterNull == 0 { self.phaseX = cos(w); self.phaseY = sin(w) }
            else { self.phaseX = self.phaseX * 0.95 + cos(w) * 0.05; self.phaseY = self.phaseY * 0.95 + sin(w) * 0.05 }
            var ph = atan2(self.phaseY, self.phaseX) / (2 * .pi) * T; if ph < 0 { ph += T }
            self.rasterNull = ph   // Rasterpunkte: k·T + Phase
            if self.letzteAnzeige > 0 { self.abstaende.append((d.presentedTime - self.letzteAnzeige) * 1000) }
            self.letzteAnzeige = d.presentedTime
            self.sperre.unlock()
        }
        cb.addCompletedHandler { [weak self] c in
            guard let self, c.gpuEndTime > 0 else { return }
            gpuEnde = c.gpuEndTime
            self.sperre.lock(); self.tGpu += c.gpuEndTime - c.gpuStartTime; self.tGpuStart += c.gpuStartTime - tCommit; self.tGpuAnzahl += 1; self.sperre.unlock()
        }
        sperre.lock()
        if ankunft > 0 { tFaden += tStart - ankunft; tFadenAnzahl += 1 }
        tDrawable += tNach - tVor
        tKodier += (tCommit - tStart) - (tNach - tVor)
        tAnzahl += 1
        sperre.unlock()
    }

    /// Mittelwert Karte → Bildschirm seit dem letzten Aufruf (ms) und verworfene Bilder
    func messwert() -> (ms: Double, gezeigt: Int, verworfen: Int, takt: String, ungleich: Double) {
        sperre.lock(); defer { sperre.unlock() }
        // Abstände zwischen gezeigten Bildern als Häufigkeit (gerundet auf 0,5 ms)
        var haeufig: [Double: Int] = [:]
        for a in abstaende where a < 200 { haeufig[(a * 2).rounded() / 2, default: 0] += 1 }
        let takt = haeufig.sorted { $0.value > $1.value }.prefix(3).map { String(format: "%.1f ms×%d", $0.key, $0.value) }.joined(separator: ", ")
        // Anteil der Abstände, die mehr als 2,5 ms vom Quelltakt abweichen (Ruckel-Muster)
        let soll = verbessertAktiv && ausgabeAbstandMs > 0 ? ausgabeAbstandMs : 1000 / max(1, quelleHz)
        let gueltig = abstaende.filter { $0 < 200 }
        // Queue-Prüfung 30.11. (Log 03:26:18/21, 4K30 ohne Frame Gen: „41 % → 29 % daneben“): gemessen wurde (a) während die
        // Einstellungen offen waren bzw. ausblendeten – die Unschärfe-Pumpe zeichnet dann mit 120 Hz neu (Takt 16,5 ms) – und
        // (b) mit dem Ausgabeabstand der Zwischenbilder (16,7 ms), während Frame Gen Auto noch maß und echte 33,3-ms-Bilder
        // zeigte. Beides ist kein VRR-Ruckeln: Quelltakt UND Ausgabeabstand gelten als passend, Einstellungen offen = nicht werten.
        let sollQ = 1000 / max(1, quelleHz)
        var ungleich = gueltig.isEmpty ? 0 : Double(gueltig.filter { abs($0 - soll) > 2.5 && abs($0 - sollQ) > 2.5 }.count) / Double(gueltig.count)
        if weichWert() > 0.001 || CACurrentMediaTime() - weichStartSicher() < 1.5 { ungleich = 0 }
        // einfacher Weg: gegen die Abstände der Kartenbilder messen (schwankende Quelle mit VRR ist kein Ruckeln); 3 ms Spielraum
        // für das Zittern der Ankunft (Direktweg-pts = Host-Zeit) und die Ankunfts-Glättung
        if !verbessertAktiv && quellAbweichung.count >= 10 {
            ungleich = Double(quellAbweichung.filter { $0 > 3 }.count) / Double(quellAbweichung.count)
        }
        quellAbweichung.removeAll(keepingCapacity: true)
        let r = (anzahl > 0 ? summe / Double(anzahl) : 0, anzahl, verworfen + uebersprungen, takt, ungleich)
        if tAnzahl > 0 {
            let n = Double(tAnzahl), g = Double(max(1, tGpuAnzahl)), a = Double(max(1, anzahl))
            aufteilung = String(format: "Faden %.2f | Drawable %.2f | Kodieren %.2f | GPU-Start %.2f | GPU %.2f | bis Anzeige %.2f ms",
                                tFaden / Double(max(1, tFadenAnzahl)) * 1000, tDrawable / n * 1000, tKodier / n * 1000, tGpuStart / g * 1000, tGpu / g * 1000, tAnzeige / a * 1000)
            if !hochInfo.isEmpty { aufteilung += " | " + hochInfo }
            if uebertragAnzahl > 0 { aufteilung += String(format: " | Übertragung Karte %.2f ms", uebertragSumme / Double(uebertragAnzahl) * 1000) }
            if tHaltAnzahl > 0 { aufteilung += String(format: " | Halt %.2f ms (%@)", tHalt / Double(tHaltAnzahl) * 1000, schicht.displaySyncEnabled && vrrZeitplan ? "VRR-Zeitplan" : (glaettenAn ? "Glättung" : "sofort")) }
        }
        tHalt = 0; tHaltAnzahl = 0
        uebertragSumme = 0; uebertragAnzahl = 0
        let az = abstandZaehler.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: " "); abstandZaehler = [:]
        reparaturAnteil = Double(reparierteTakte) / Double(max(1, echteBilder + reparierteTakte))
        let jetzt = CACurrentMediaTime(), dauer = max(0.2, jetzt - letzteMessung); letzteMessung = jetzt
        // GPU-Last (29.11.): echte Belegung aller Bypass-Befehlspuffer (Zwischenbild, MetalFX, HDR-Umrechnung, Ausgabe, Unschärfe)
        // + Apples VTOpticalFlow/Low-Latency als Vereinigung der Zeitspannen (Überlappung zählt einmal)
        let gl = GpuLast.gemeinsam.anteil(von: jetzt - dauer, bis: jetzt)
        gpuLast = min(1.5, gl.gesamt)
        let msJeBild = anzahl > 0 ? gl.gesamt * dauer / Double(anzahl) * 1000 : 0
        if gpuReglerAn {
            let fgDa = zwischenbilderAn && zwischen != nil && !appleAktiv
            let appleDa = zwischenbilderAn && appleAktiv
            if let m = regler.auswerten(last: gpuLast, jetzt: jetzt, wirkt: { st in
                switch st {
                case 1: return self.reglerZielUeberFenster
                case 2: return self.reglerMetalFXDa
                case 3: return fgDa
                case 4: return appleDa
                default: return true
                }
            }) { protokoll("GPU-Regler: " + m) }
            if regler.stufe != reglerStufe {
                reglerStufe = regler.stufe
                let spar = reglerStufe >= 4 || fgSpar
                if AppleBild.sparEingang != spar { AppleBild.sparEingang = spar }
            }
            if jetzt - reglerBericht >= 10 {
                reglerBericht = jetzt
                let T = 1 / max(30, bildschirmHz)
                protokoll(String(format: "GPU-Regler: Stufe %d (%@), Last %.0f %% (Bypass %.0f %%, Apple %.0f %%), je gezeigtem Bild %.1f ms bei %.1f ms Bildschirmtakt",
                                 reglerStufe, GpuRegler.namen[reglerStufe], gl.gesamt * 100, gl.eigen * 100, gl.apple * 100, msJeBild, T * 1000))
            }
        }
        MetalBild.reglerLive = (gl.gesamt, gl.eigen, gl.apple, reglerStufe, msJeBild)
        if glaettenAn && jetzt - glattBericht >= 10 {
            glattBericht = jetzt
            if let b = glaetter.bericht() { protokoll(String(format: "Ankunfts-Glättung: %@, Bereitzeit %.1f ms", b, glattBereit * 1000)) }
            glaetter.statistikNull()
        }
        // mit Apple: Apples Rechenzeit je Paar fürs „Motion“-Feld (nicht in die GPU-Last: läuft außerhalb unserer Befehlspuffer, z. T. auf der Neural Engine)
        if appleAktiv && zwischenbilderAn, let ap = apple, ap.rechenMs > 0, echteBilder > 0 { bewegungSumme = ap.rechenMs * Double(echteBilder); bewegungAnzahl = echteBilder }
        bewegungMs = bewegungAnzahl > 0 ? bewegungSumme / Double(bewegungAnzahl) : 0; bewegungSumme = 0; bewegungAnzahl = 0
        let ab = diagAb.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: " ")
        let rs = diagRes.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: " ")
        diagAb = [:]; diagRes = [:]
        let ng = nichtGezeigt > 0 ? ", von macOS nicht gezeigt \(nichtGezeigt)\(fensterSichtbar ? "" : " (Fenster verdeckt)")" : ""
        planStatistik = "Abweichung[ms:n] \(ab) | GPU-Reserve[ms:n] \(rs) | Spieltakt[\(az)] repariert \(reparierteTakte), Plan \(pGeplant) geplant, \(pGezeichnet) gezeichnet, \(pVerworfen) verworfen, \(pSpaet) verspätet\(ng)"; pGeplant = 0; pGezeichnet = 0; pVerworfen = 0; pSpaet = 0; reparierteTakte = 0; nichtGezeigt = 0
        spielFPS = echteBilder; ausgabeFPS = anzahl; echtMs = anzahlEcht > 0 ? summeEcht / Double(anzahlEcht) : 0; summeEcht = 0; anzahlEcht = 0; echteBilder = 0; doppelte = 0; erzeugte = 0
        tFadenAnzahl = 0
        tFaden = 0; tDrawable = 0; tKodier = 0; tGpuStart = 0; tGpu = 0; tAnzeige = 0; tAnzahl = 0; tGpuAnzahl = 0
        summe = 0; anzahl = 0; verworfen = 0; uebersprungen = 0; abstaende.removeAll(keepingCapacity: true)
        return r
    }
}

/// Zeichen-Faden als Echtzeit-Faden anmelden (Mach-Zeitbeschränkung), damit er unter Last nicht verdrängt wird
func echtzeitFaden(periodeMs: Double, rechenMs: Double, grenzeMs: Double) {
    var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
    func ticks(_ ms: Double) -> UInt32 { UInt32(ms * 1_000_000 * Double(tb.denom) / Double(tb.numer)) }
    var pol = thread_time_constraint_policy_data_t(period: ticks(periodeMs), computation: ticks(rechenMs), constraint: ticks(grenzeMs), preemptible: 1)
    let n = mach_msg_type_number_t(MemoryLayout<thread_time_constraint_policy_data_t>.size / MemoryLayout<integer_t>.size)
    let st = withUnsafeMutablePointer(to: &pol) { p in
        p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { thread_policy_set(pthread_mach_thread_np(pthread_self()), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, n) }
    }
    protokoll("Zeichen-Faden Echtzeit: \(st == KERN_SUCCESS ? "ja" : "nein (\(st))")")
}

private func bp0(_ sb: CMSampleBuffer) -> Double { CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)) }

/// Messreihe mit fester Länge (älteste fallen heraus)
private func merke(_ a: inout [Double], _ v: Double, _ hoechstens: Int = 90) {
    a.append(v)
    if a.count > hoechstens { a.removeFirst(a.count - hoechstens) }
}
/// Quantil q (0…1) einer Messreihe, 0 bei leerer Reihe
private func quantil(_ a: [Double], _ q: Double) -> Double {
    guard !a.isEmpty else { return 0 }
    let s = a.sorted()
    return s[min(s.count - 1, max(0, Int((Double(s.count - 1) * q).rounded())))]
}


/// Empfänger für CAMetalDisplayLink (MetalBild ist kein NSObject)
final class TaktHelfer: NSObject, CAMetalDisplayLinkDelegate {
    weak var mb: MetalBild?
    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) { mb?.taktUpdate(update) }
}

// MARK: - Spiel-Bildrate (Wunsch 28.11.: „Ingame-FPS“ statt nur der Signalrate der Karte)

/// Zählt die Bilder, die das Spiel wirklich neu gezeichnet hat. Die Karte schickt immer die Signalrate (60/120 Hz),
/// auch wenn die Konsole nur 30 oder 41 Bilder rechnet – dann kommen Bilder doppelt. Verglichen wird die Helligkeit
/// an einem festen Raster von 96 × 54 Punkten (kein Kopieren des Bildes, nur ~5000 Bytes lesen, ~10 µs je Bild,
/// auf der Video-Warteschlange NACH der Übergabe an die Anzeige → keine Verzögerung im Bildweg).
/// Bezug ist das zuletzt als NEU gezählte Bild, damit sich langsame Blenden aufsummieren. Rauschen (MJPEG, Karte)
/// unter 4 Stufen zählt nicht. Kommen die Bilder der Karte selbst unregelmäßig (Karte folgt der Quelle wie bei VRR,
/// 4K über 60 Hz), ist die Ankunftsrate schon die Spielrate.
final class SpielTakt {
    private let gx = 96, gy = 54
    private var bezug: [UInt8] = []
    private var probe: [UInt8] = []
    private var letzteNeuPts = 0.0, letzteAnkunft = 0.0
    private var neuInSekunde = 0, ankunftInSekunde = 0
    private var ankunftAbstaende: [Double] = []
    /// Abstände zwischen neuen Bildern (Sekunden), die letzten ~20 s – für „Tief 1 %“
    private var neuAbstaende: [Double] = []
    private var juengste: [Double] = []
    private var geglaettet = 0.0
    private let sperre = NSLock()
    /// Ergebnis der letzten Sekunde
    private(set) var bilder = 0, tief = 0, variabel = false
    /// Ruckler erkannt (Bildzeit-Spitze, verlorene Kartenbilder) – wird auf dem Hauptfaden gerufen
    var ruckler: (() -> Void)?
    private var letzterRuckler = 0.0

    func zuruecksetzen() {
        sperre.lock(); defer { sperre.unlock() }
        bezug = []; letzteNeuPts = 0; letzteAnkunft = 0; neuAbstaende.removeAll(); juengste.removeAll(); ankunftAbstaende.removeAll()
        neuInSekunde = 0; ankunftInSekunde = 0; geglaettet = 0; bilder = 0; tief = 0
    }

    /// je Kartenbild (Video-Warteschlange). signalHz: Rate, die die Karte schicken soll
    func bild(_ pb: CVPixelBuffer, pts: Double, signalHz: Double) {
        let jetzt = CACurrentMediaTime()
        guard leseProbe(pb) else { return }
        sperre.lock(); defer { sperre.unlock() }
        ankunftInSekunde += 1
        let T = 1 / max(20, signalHz)
        if letzteAnkunft > 0 {
            let a = jetzt - letzteAnkunft
            if a > 0 && a < 1 { ankunftAbstaende.append(a); if ankunftAbstaende.count > 240 { ankunftAbstaende.removeFirst(ankunftAbstaende.count - 240) } }
            // verlorene Kartenbilder: Lücke > 2,5 Takte bei sonst gleichmäßigem Takt
            if !variabel && a > 2.5 * T && a < 0.5 { melde(jetzt) }
        }
        letzteAnkunft = jetzt
        guard bezug.count == probe.count else { bezug = probe; zaehleNeu(pts, jetzt, T); return }
        var summe = 0, geaendert = 0
        for i in 0..<probe.count {
            let d = abs(Int(probe[i]) - Int(bezug[i]))
            summe += d
            if d >= 4 { geaendert += 1 }
        }
        let mittel = Double(summe) / Double(probe.count)
        // neu: wenigstens 2 Punkte sichtbar anders (kleine Bewegung, z. B. eine Figur) oder eine flächige Blende
        if geaendert >= 2 || mittel >= 0.6 {
            bezug = probe
            zaehleNeu(pts, jetzt, T)
        }
    }

    private func zaehleNeu(_ pts: Double, _ jetzt: Double, _ T: Double) {
        neuInSekunde += 1
        if letzteNeuPts > 0 {
            let a = pts - letzteNeuPts
            if a > 0.002 && a < 0.5 {
                neuAbstaende.append(a); if neuAbstaende.count > 1500 { neuAbstaende.removeFirst(neuAbstaende.count - 1500) }
                juengste.append(a); if juengste.count > 15 { juengste.removeFirst() }
                // Bildzeit-Spitze: deutlich länger als der übliche Spieltakt, solange das Spiel läuft (kein Standbild/Menü)
                if juengste.count >= 8 {
                    let median = juengste.sorted()[juengste.count / 2]
                    if median < 0.045 && a > max(2.2 * median, median + 0.020) { melde(jetzt) }
                }
            }
        }
        letzteNeuPts = pts
    }

    private func melde(_ jetzt: Double) {
        guard jetzt - letzterRuckler > 0.25, let r = ruckler else { return }
        letzterRuckler = jetzt
        DispatchQueue.main.async { r() }
    }

    /// einmal je Sekunde (Video-Warteschlange): Spiel-Bilder/s, Tief 1 %, ob die Karte selbst variabel liefert
    func sekunde(signalHz: Double) {
        sperre.lock(); defer { sperre.unlock() }
        // Ankunft unregelmäßig (Streuung > 20 %) und weniger als die Signalrate → Karte folgt der Quelle
        var v = false
        if ankunftAbstaende.count >= 10 {
            let m = ankunftAbstaende.reduce(0, +) / Double(ankunftAbstaende.count)
            let s = (ankunftAbstaende.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(ankunftAbstaende.count)).squareRoot()
            v = s / m > 0.2 && Double(ankunftInSekunde) < signalHz * 0.9
        }
        variabel = v
        let roh = Double(v ? ankunftInSekunde : neuInSekunde)
        // leicht geglättet (springt nicht bei 29/31), bei großen Sprüngen sofort
        geglaettet = abs(roh - geglaettet) > 6 || geglaettet == 0 ? roh : geglaettet * 0.5 + roh * 0.5
        bilder = Int(geglaettet.rounded())
        // Tief 1 %: 99-%-Quantil der Bildzeiten → Bilder/s
        if neuAbstaende.count >= 20 {
            let s = neuAbstaende.sorted()
            let q = s[min(s.count - 1, Int(Double(s.count - 1) * 0.99))]
            tief = min(bilder, Int((1 / q).rounded()))
        } else { tief = bilder }
        neuInSekunde = 0; ankunftInSekunde = 0
        ankunftAbstaende.removeAll(keepingCapacity: true)
    }

    /// Helligkeit an den Rasterpunkten lesen (8 Bit: Y; 10/16 Bit: oberes Byte; YUY2/2vuy/BGRA: passendes Byte)
    private func leseProbe(_ pb: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let planar = CVPixelBufferIsPlanar(pb)
        guard let basis = (planar ? CVPixelBufferGetBaseAddressOfPlane(pb, 0) : CVPixelBufferGetBaseAddress(pb))?.assumingMemoryBound(to: UInt8.self) else { return false }
        let w = planar ? CVPixelBufferGetWidthOfPlane(pb, 0) : CVPixelBufferGetWidth(pb)
        let h = planar ? CVPixelBufferGetHeightOfPlane(pb, 0) : CVPixelBufferGetHeight(pb)
        let zeile = planar ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
        guard w >= gx, h >= gy else { return false }
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        var bpp = max(1, zeile / w), vers = 0
        if planar { bpp = bpp >= 2 ? 2 : 1; vers = bpp == 2 ? 1 : 0 }   // P010 & Co.: kleines Endian, oberes Byte
        else if fmt == kCVPixelFormatType_422YpCbCr8 { bpp = 2; vers = 1 }   // 2vuy: U Y V Y
        else if fmt == kCVPixelFormatType_422YpCbCr8_yuvs { bpp = 2; vers = 0 }   // YUY2: Y U Y V
        else if bpp >= 4 { bpp = 4; vers = 1 }   // BGRA: Grün
        if probe.count != gx * gy { probe = [UInt8](repeating: 0, count: gx * gy) }
        probe.withUnsafeMutableBufferPointer { p in
            for y in 0..<gy {
                let z = basis + ((y * 2 + 1) * h / (gy * 2)) * zeile
                for x in 0..<gx { p[y * gx + x] = z[((x * 2 + 1) * w / (gx * 2)) * bpp + vers] }
            }
        }
        return true
    }
}

// MARK: - Automatische Farberkennung (29.11., Fehlerliste: Bereich kippte durch leere/schwarze Bilder)
/// Ergebnis: Bereich (voll/begrenzt), YCbCr-Matrix, Kurve (SDR/PQ/HLG), Bittiefe – jeweils mit Herkunft.
struct FarbInfo: Equatable {
    /// "begrenzt" (16–235) oder "voll" (0–255)
    var bereich = "begrenzt"
    /// "BT.709", "BT.601" oder "BT.2020"
    var matrix = "BT.709"
    /// "SDR", "PQ" oder "HLG"
    var kurve = "SDR"
    var bits = 8
    /// woher der Bereich kommt: "format" (420f/x420/BGRA), "content" (gemessen), "assumed" (noch keine sichere Messung)
    var bereichQuelle = "assumed"
    var hdr: Bool { kurve != "SDR" }
    /// kurzer englischer Text für die Oberfläche, z. B. "Limited · BT.709 · SDR · 8-bit (measured)"
    var text: String {
        let q = bereichQuelle == "format" ? "from format" : (bereichQuelle == "content" ? "measured" : "assumed")
        return "\(bereich == "voll" ? "Full" : "Limited") · \(matrix) · \(kurve == "SDR" ? "SDR" : "HDR \(kurve)") · \(bits)-bit (\(q))"
    }
}

/// Erkennt Farbbereich, Matrix und Kurve aus Pixelformat, Kennzeichnung und (nur für den Bereich bei 8-Bit-YUV ohne
/// eindeutiges Format) aus dem Inhalt. Inhalt: jedes 12. Bild ein Stichprobengitter der Helligkeit; leere oder einfarbige
/// Bilder (frische Pool-Puffer, Schwarzbilder, Ladebildschirme) zählen nicht. Ein Bild gilt als „voll“, wenn mehr als 0,2 %
/// der Werte unter 12 oder über 240 liegen; ein Fenster aus 10 gültigen Bildern ist „voll“ ab 3 solchen Bildern.
/// Umgeschaltet wird erst nach 2 gleichen Fenstern in Folge (beide Richtungen). Nach Format-/Größenwechsel oder
/// `zuruecksetzen()` werden die ersten 30 Bilder nicht gemessen. Thread-sicher.
final class FarbErkennung: @unchecked Sendable {
    private let sperre = NSLock()
    private var info = FarbInfo()
    private var gemeldet: FarbInfo?
    private var zaehler = 0, ruhe = 30
    private var fensterGueltig = 0, fensterVoll = 0, folgeVoll = 0, folgeBegrenzt = 0
    private var inhaltBereich = "begrenzt", inhaltSicher = false
    private var letzteForm = ""
    /// Statistik fürs Protokoll (letztes Fenster)
    private(set) var letzterAnteil = 0.0
    var aktuell: FarbInfo { sperre.lock(); defer { sperre.unlock() }; return info }

    /// nach Modus-, Format- oder Bildratenwechsel: neu messen (die ersten 30 Bilder danach nicht)
    func zuruecksetzen(behalteBereich: Bool = true) {
        sperre.lock()
        zaehler = 0; ruhe = 30; fensterGueltig = 0; fensterVoll = 0; folgeVoll = 0; folgeBegrenzt = 0
        if !behalteBereich { inhaltBereich = "begrenzt"; inhaltSicher = false }
        sperre.unlock()
    }

    /// je Bild aufrufen; Rückgabe = neues Ergebnis, wenn sich etwas geändert hat (sonst nil)
    func beobachte(_ pb: CVPixelBuffer) -> FarbInfo? {
        let px = CVPixelBufferGetPixelFormatType(pb)
        let f = MetalBild.kartenFormat(px)
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let form = "\(px)|\(w)x\(h)"
        let tf = CVBufferCopyAttachment(pb, kCVImageBufferTransferFunctionKey, nil) as? String
        let mx = CVBufferCopyAttachment(pb, kCVImageBufferYCbCrMatrixKey, nil) as? String
        sperre.lock(); defer { sperre.unlock() }
        if form != letzteForm { letzteForm = form; zaehler = 0; ruhe = 30; fensterGueltig = 0; fensterVoll = 0; folgeVoll = 0; folgeBegrenzt = 0 }
        var neu = info
        neu.bits = f.zehnBit ? 10 : 8
        if tf == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) { neu.kurve = "PQ" }
        else if tf == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) { neu.kurve = "HLG" }
        else { neu.kurve = "SDR" }
        if let mx {
            neu.matrix = mx == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) ? "BT.2020"
                : (mx == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) || mx == (kCVImageBufferYCbCrMatrix_SMPTE_240M_1995 as String) ? "BT.601" : "BT.709")
        } else {
            neu.matrix = neu.hdr ? "BT.2020" : (h < 720 ? "BT.601" : "BT.709")
        }
        if let b = f.bereichAusFormat, !(f == .biplanar8(voll: false)) {
            // 420f/xf20/BGRA: voll; x420 (P010): begrenzt – das Format sagt es eindeutig.
            // (420v nicht: die Karte kodiert auch volles RGB der Konsole als 420v – dort entscheidet der Inhalt)
            neu.bereich = b ? "voll" : "begrenzt"; neu.bereichQuelle = "format"
        } else if case .unbekannt = f {
            neu.bereichQuelle = "assumed"
        } else {
            zaehler += 1
            if zaehler > ruhe && zaehler % 12 == 0 { messe(pb, f) }
            neu.bereich = inhaltBereich; neu.bereichQuelle = inhaltSicher ? "content" : "assumed"
        }
        info = neu
        guard neu != gemeldet else { return nil }
        gemeldet = neu
        return neu
    }

    /// eine Stichprobe (unter `sperre`)
    private func messe(_ pb: CVPixelBuffer, _ f: MetalBild.KartenFormat) {
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let planar = CVPixelBufferIsPlanar(pb)
        guard let basis = (planar ? CVPixelBufferGetBaseAddressOfPlane(pb, 0) : CVPixelBufferGetBaseAddress(pb))?.assumingMemoryBound(to: UInt8.self) else { return }
        let zeile = planar ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        // Byte der Helligkeit je Pixel x: planar x; yuvs (Y Cb Y Cr) 2x; 2vuy (Cb Y Cr Y) 2x + 1
        var schritt = 1, vers = 0
        if case .gepackt(let pf) = f { schritt = 2; vers = pf == .bgrg422 ? 1 : 0 }
        var n = 0, aussen = 0, nullnah = 0, kl = 255, gr = 0
        var y = 8
        while y < h - 8 {
            let z = basis + y * zeile
            var x = 8
            while x < w - 8 {
                let v = Int(z[x * schritt + vers])
                if v < 12 || v > 240 { aussen += 1 }
                if v < 2 { nullnah += 1 }
                if v < kl { kl = v }; if v > gr { gr = v }
                n += 1
                x += 16
            }
            y += 16
        }
        guard n > 100 else { return }
        // leer (frischer Puffer, ganz schwarz) oder einfarbig: verwerfen
        if Double(nullnah) > 0.98 * Double(n) || gr - kl < 4 { return }
        let anteil = Double(aussen) / Double(n)
        fensterGueltig += 1
        if anteil > 0.002 { fensterVoll += 1 }
        letzterAnteil = max(letzterAnteil * 0.5, anteil)
        guard fensterGueltig >= 10 else { return }
        let fensterIstVoll = fensterVoll >= 3
        fensterGueltig = 0; fensterVoll = 0
        if fensterIstVoll { folgeVoll += 1; folgeBegrenzt = 0 } else { folgeBegrenzt += 1; folgeVoll = 0 }
        if folgeVoll >= 2 { inhaltBereich = "voll"; inhaltSicher = true }
        else if folgeBegrenzt >= 2 { inhaltBereich = "begrenzt"; inhaltSicher = true }
    }
}

// MARK: - VRR-Neueinrasten mit Obergrenze (29.11., Fehlerliste: 220 Versuche, „99 % daneben“ bei schwankender Quelle)
/// Je Sekunde mit `messwert().ungleich` füttern. Neu eingerastet wird nach 3 Sekunden in Folge über 20 % daneben, höchstens
/// 3-mal mit wachsendem Abstand (5 s, 15 s, 60 s). 3 s nach jedem Versuch wird geprüft, ob er etwas gebracht hat; wenn nicht
/// (ungleich nicht mindestens um ein Drittel kleiner), gibt der Wächter auf. Neu gezählt wird erst, wenn sich `schluessel`
/// ändert (Modus, Darstellung, Quellrate, Bildschirm) – dann beginnt alles von vorn.
struct VrrWaechter {
    private(set) var versuche = 0
    private(set) var aufgegeben = false
    private var folge = 0, naechsterAb = 0.0, vorher = -1.0, pruefeAb = 0.0, schluessel = ""
    private static let abstaende = [5.0, 15.0, 60.0]

    mutating func zuruecksetzen() { versuche = 0; aufgegeben = false; folge = 0; naechsterAb = 0; vorher = -1; pruefeAb = 0 }

    /// Rückgabe: neuEinrasten = VSync jetzt kurz aus- und wieder einschalten; meldung = Zeile fürs Protokoll (oder nil)
    mutating func sekunde(sync: Bool, gezeigt: Int, ungleich: Double, schluessel neu: String, jetzt: Double) -> (neuEinrasten: Bool, meldung: String?) {
        if neu != schluessel { schluessel = neu; zuruecksetzen() }
        var meldung: String?
        if vorher >= 0 && jetzt >= pruefeAb {
            if ungleich > vorher * 0.67 && ungleich > 0.05 {
                aufgegeben = true
                meldung = String(format: "VRR-Neueinrasten brachte nichts (%.0f %% → %.0f %% daneben) – kein weiterer Versuch bis zum nächsten Modus-/Bildschirmwechsel", vorher * 100, ungleich * 100)
            }
            vorher = -1
        }
        guard sync, gezeigt > 20 else { folge = 0; return (false, meldung) }
        if ungleich < 0.05 { folge = 0; if !aufgegeben { versuche = 0 }; return (false, meldung) }
        folge = ungleich > 0.2 ? folge + 1 : 0
        guard folge >= 3, !aufgegeben, jetzt >= naechsterAb else { return (false, meldung) }
        folge = 0
        if versuche >= VrrWaechter.abstaende.count {
            aufgegeben = true
            return (false, "VRR-Neueinrasten aufgegeben nach \(versuche) Versuchen (\(Int(ungleich * 100)) % daneben) – bis zum nächsten Modus-/Bildschirmwechsel")
        }
        versuche += 1
        naechsterAb = jetzt + VrrWaechter.abstaende[versuche - 1]
        vorher = ungleich; pruefeAb = jetzt + 3
        return (true, "VRR-Takt ungleichmäßig (\(Int(ungleich * 100)) % daneben) – rastet neu ein (Versuch \(versuche) von \(VrrWaechter.abstaende.count))")
    }
}
