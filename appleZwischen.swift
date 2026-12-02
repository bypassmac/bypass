// Verfahren „Apple“ (24.11., Nutzerwunsch „nur das Apple-Ding in 1080p“): macOS rechnet das ganze Zwischenbild
// (VideoToolbox VTFrameRateConversion) auf einer 1080p-Kopie, Bypass vergrößert es nur auf die Bildgröße.
// Prüfstand 1080p: ~25 ms je Zwischenbild, mittlerer Fehler 1,48 (geringe Verzögerung: 15 ms, aber 1,83).
// Weil Apple länger braucht, als bis zum ersten Zwischenbild Zeit ist, zeigt Bypass das Bild etwas später
// (Puffer) und nimmt dann die Zwischenbilder des vorigen Paars.
// Eingangsformat RGhA (rgba16Float) = Bypass’ eigenes Format → keine YUV-Umwandlung, HDR bleibt erhalten.
//
// 29.11.: zweites Apple-Verfahren „Apple (low latency)“ = VTLowLatencyFrameInterpolation (macOS 26, wie FrameAmp),
// jetzt Standard unter den Apple-Verfahren; das bisherige heißt „Apple (quality)“.
// Low-Latency nimmt nur 420v (8 Bit YUV, begrenzter Bereich, höchstens 1920 px / 2,07 MP): Bypass wandelt seine
// 1080p-Kopie (rgba16Float) auf der GPU nach 420v (zuYUV) und Apples Ergebnis zurück (ausYUV), dann wie gehabt
// vergrößern. Nur ein Zwischenbild je Paar (Phase 0,5 → 2×): 2 bzw. 3 Bilder brauchten im Prüfstand 60–100 ms.
// 10-Bit-HDR (P010) bliebe in 8 Bit nicht sauber (Stufen nur in jedem zweiten Bild = Flackern); 8-Bit-HDR (NV12 von
// der Karte) ist schon 8 Bit und läuft mit Low-Latency.
// 29.11. (spät): 10-Bit-HDR und 4K-SDR laufen mit „Apple Flow“ statt Apple (quality) bzw. Low-Latency: Apple rechnet nur die
// Bewegung (VTOpticalFlow auf der 1080p-Kopie, ~21 ms), Bypass verzerrt die echten Bilder in voller Größe (flussVerzerren,
// 16 Bit, 4K ~3 ms GPU) → scharf und mit dem Apple-Zeitplan (nurMitte). Prüfstand pruefstand/fluss_live (echter Code):
//   HDR 4K: 60,1 Bilder/s = 30,0 Zwischenbilder/s, Karte→Bildschirm ~65 ms (vorher quality + Link ~98 ms), PSNR 39–45 dB
//   4K-SDR: Flow Schärfe 90–92 % der Referenz, Low-Latency 1080p nur 45–53 % (dafür ~49 ms statt ~65 ms)
// Dez. 2026: „Flow“ komplett entfernt (Nutzer). Es bleiben Low latency (nur 1080p SDR 8 Bit) und Bypass’ eigenes „Built-in“
// (zwischenbild.swift) – das läuft auch von selbst, wenn Low latency gewählt ist und die Quelle nicht passt (4K, HDR, 10 Bit).
// Flow-Kernel und Vergleichsmessungen: pruefstand/fg_qualitaet/flow_referenz.swift.
// Prüfstand (pruefstand/apple_ll.swift, 44 Paare aus dem Mitschnitt, ×2, Fehler gegen das echte Mittelbild in 1080p):
//   quality 1080p   35,6 ms Ø / 41,1 p95 · Fehler 1,62 · grob 0,35 % · falsche Kanten 0,20 % · verlorene 0,36 %
//   LL 1080p        18,0 ms Ø / 26,1 p95 · Fehler 1,95 · grob 0,98 % · falsche Kanten 0,54 % · verlorene 2,08 %
//   LL 720p         8,2 ms Ø / 14,1 p95 · Fehler 4,09 (Grundfehler 720p allein 2,96)
//   LL 720p + SR    14,2 ms Ø / 23,4 p95 · Fehler 4,11
// Echter Bypass-Weg (dieser Code, RGhA → 420v → Catmull-Rom, 1080p, gleichmäßig alle 33,3 ms, 43 Paare):
//   quality 32,5 Ø / 37,5 p95 ms (über einem 30-fps-Takt!) · Fehler 1,73 · grob 1,00 %
//   LL 1080p 20,0 / 25,0 ms · Fehler 1,72 · grob 0,76 % · Puffer 29 ms;  LL 720p 10,2 / 12,1 ms · 3,44 · Puffer 16 ms
//   LL 720p + SR 7,1 / 7,7 ms · 3,74
// (Variante 2 „Apple-Bewegung + Bypass-Zeichnung“ liegt in sicherung-apple-variante2/)
import CoreMedia
import CoreVideo
import Foundation
import Metal
import QuartzCore
import VideoToolbox

private let appleShader = """
#include <metal_stdlib>
using namespace metal;
// RGB (Quellgröße) → 1080p-Kopie, bilinear. Mit HUD-Zonen: Apple sieht dort kein HUD (sonst zieht Apple bei schnellen
// Drehungen Kopien der Anzeigen nach links/rechts) – die Zone wird mit der Bildzeile direkt daneben aufgefüllt
// (oben: Zeile darunter, Minikarte unten: Zeile darüber), die bewegt sich mit der Welt.
kernel void verkleinern(texture2d<float> q [[texture(0)]], texture2d<float, access::write> z [[texture(1)]],
                        constant int &zonen [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    if (g.x >= z.get_width() || g.y >= z.get_height()) return;
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 uv = (float2(g) + 0.5) / float2(z.get_width(), z.get_height());
    if (zonen != 0 && uv.y > 0.790 && uv.x < 0.200) uv.y = 0.785;   // Minikarte (oben: genaue HUD-Maske, siehe zonenMaske)
    // stark verkleinert (4K → 960×540): 4 bilineare Abtastungen ≈ Mittel über 4×4 Quellpixel statt einer (sonst Treppen und
    // Flimmern feiner Muster in Apples Eingang → falsche Bewegung)
    if (q.get_width() >= 2 * z.get_width()) {
        float2 d = 0.25 / float2(z.get_width(), z.get_height());
        float3 c = q.sample(lin, uv + float2(-d.x, -d.y)).rgb + q.sample(lin, uv + float2(d.x, -d.y)).rgb
                 + q.sample(lin, uv + float2(-d.x, d.y)).rgb + q.sample(lin, uv + float2(d.x, d.y)).rgb;
        z.write(float4(max(c * 0.25, 0.0), 1.0), g); return;
    }
    z.write(float4(max(q.sample(lin, uv).rgb, 0.0), 1.0), g);
}
// Apples 1080p-Zwischenbild → volle Größe (Catmull-Rom über 4×4, schärfer als bilinear) …
static float cr(float x) {
    x = abs(x);
    return x < 1 ? (1.5 * x - 2.5) * x * x + 1 : (x < 2 ? ((-0.5 * x + 2.5) * x - 4) * x + 2 : 0);
}
// Genaue HUD-Maske in den oberen Zonen (Balken oben links, Geld oben rechts): Pixel, die über zwei Bildpaare stillstehen
// (P → A → B), plus 2 px Rand (Kantenglättung der Schrift). Nur diese Pixel bekommt Apple aufgefüllt – der Hintergrund
// dazwischen bleibt sichtbar und wird von Apple mit 60 FPS mitgerechnet.
kernel void zonenMaske(texture2d<float, access::read> B [[texture(0)]], texture2d<float, access::read> A [[texture(1)]],
                       texture2d<float, access::read> P [[texture(2)]], texture2d<float, access::write> m [[texture(3)]],
                       constant int &rad [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    int w = int(m.get_width()), h = int(m.get_height());
    if (int(g.x) >= w || int(g.y) >= h) return;
    float2 u = (float2(g) + 0.5) / float2(w, h);
    bool oben = u.y < 0.115 && (u.x < 0.160 || u.x > 0.870), karte = u.y > 0.790 && u.x < 0.200;
    if (!oben && !karte) { m.write(float4(0), g); return; }
    const float schwelle = 8.0 / 255.0;
    float hud = 0;
    for (int dy = -rad; dy <= rad && hud == 0; ++dy) for (int dx = -rad; dx <= rad; ++dx) {
        uint2 o = uint2(clamp(int(g.x) + dx, 0, w - 1), clamp(int(g.y) + dy, 0, h - 1));
        float3 b = B.read(o).rgb, a = A.read(o).rgb, pv = P.read(o).rgb;
        float3 d1 = abs(b - a), d2 = abs(a - pv);
        if (max(d1.x, max(d1.y, d1.z)) < schwelle && max(d2.x, max(d2.y, d2.z)) < schwelle) { hud = 1; break; }
    }
    m.write(float4(hud), g);
}
struct HP { float t; int hud; int diag; int still; float stAb, stBis; int karte; float4 karteR; float karteRand; int zonen; };
// feste HUD-Zonen (Anteile des Bilds, nach dem Spielbild des Nutzers 24.11.): Balken oben links, Geld oben rechts,
// Minikarte + Uhrzeit unten links
static float zone(float2 u, float4 r, float rand) {
    float d = min(min(u.x - r.x, r.z - u.x), min(u.y - r.y, r.w - u.y));
    return smoothstep(-rand, 0.0, d);
}
static float maxAbs(float3 v) { v = abs(v); return max(v.x, max(v.y, v.z)); }
// … und Bypass’ HUD-Schutz (wie im eigenen Zwischenbild, PushOverlayCompose): Apple hat die HUD-freien Kopien
// bekommen; auf der HUD-Maske (Fadenkreuz, Text, Anzeigen) kommt das echte HUD aus A/B nach t zurück, plus der
// durchscheinende Anteil m des bewegten Hintergrunds: m = Σ(A−B)·(fA−fB) / Σ|fA−fB|² im 5x5-Umfeld der Maske.
kernel void vergroessern(texture2d<float> q [[texture(0)]], texture2d<float, access::write> z [[texture(1)]],
                         texture2d<float, access::read> Ao [[texture(2)]], texture2d<float, access::read> Bo [[texture(3)]],
                         texture2d<float, access::read> FA [[texture(4)]], texture2d<float, access::read> FB [[texture(5)]],
                         texture2d<float, access::read> binB [[texture(6)]],
                         texture2d<float, access::read> zmA [[texture(7)]], texture2d<float, access::read> zmB [[texture(8)]],
                         constant HP &hp [[buffer(0)]],
                         uint2 g [[thread_position_in_grid]]) {
    if (g.x >= z.get_width() || g.y >= z.get_height()) return;
    int w = int(z.get_width()), h = int(z.get_height());
    float2 gq = float2(q.get_width(), q.get_height());
    float2 p = (float2(g) + 0.5) / float2(w, h) * gq - 0.5;
    float2 f = floor(p), t = p - f;
    float3 s = 0; float wk = 0;
    for (int j = -1; j <= 2; j++) for (int i = -1; i <= 2; i++) {
        float k = cr(float(i) - t.x) * cr(float(j) - t.y);
        int2 c = clamp(int2(f) + int2(i, j), int2(0), int2(gq) - 1);
        s += q.read(uint2(c)).rgb * k; wk += k;
    }
    float3 c = max(s / wk, 0.0);
    if (hp.hud != 0 && binB.read(g).r > 0.5) {
        float zaehl = 0.0, nenn = 0.0;
        for (int dy = -2; dy <= 2; ++dy) for (int dx = -2; dx <= 2; ++dx) {
            int xx = int(g.x) + dx, yy = int(g.y) + dy;
            if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
            uint2 o = uint2(xx, yy);
            if (binB.read(o).r < 0.5) continue;
            float3 d = Ao.read(o).rgb - Bo.read(o).rgb, df = FA.read(o).rgb - FB.read(o).rgb;
            zaehl += dot(d, df); nenn += dot(df, df);
        }
        float m = clamp(zaehl / (nenn + 1e-4), 0.0, 1.0);
        float3 f0 = mix(FA.read(g).rgb, FB.read(g).rgb, hp.t);
        c = mix(Ao.read(g).rgb, Bo.read(g).rgb, hp.t) + m * (c - f0);
        if (hp.diag != 0) c = mix(c, float3(1, 0, 1), 0.5);
    } else if (hp.still != 0) {
        // Standbild-Schutz: steht das 3x3-Umfeld zwischen den echten Bildern still (Fadenkreuz, Schrift, HUD-Ränder,
        // stehende Welt), das echte Bild statt Apples weichem 1080p-Bild – scharf und ohne Wabern
        float dab = 0;
        for (int dy = -1; dy <= 1; ++dy) for (int dx = -1; dx <= 1; ++dx) {
            uint2 o = uint2(clamp(int(g.x) + dx, 0, w - 1), clamp(int(g.y) + dy, 0, h - 1));
            dab = max(dab, maxAbs(Ao.read(o).rgb - Bo.read(o).rgb));
        }
        float st = 1.0 - smoothstep(hp.stAb, hp.stBis, dab);
        if (st > 0) c = mix(c, mix(Ao.read(g).rgb, Bo.read(g).rgb, hp.t), st);
    }
    // HUD-Zonen (Balken, Geld, Minikarte): echte Bilder A/B überblendet
    if (hp.zonen != 0) {
        float2 u = (float2(g) + 0.5) / float2(w, h);
        float rand = 6.0 / float(h);
        float zk = hp.zonen == 2 ? 0.0 : zone(u, float4(0.005, 0.795, 0.195, 0.995), rand);
        if (zk > 0) c = mix(c, mix(Ao.read(g).rgb, Bo.read(g).rgb, hp.t), zk);
        // Balken oben links + Geld oben rechts: nur die HUD-Pixel (genaue Maske von A und B) aus dem echten Bild,
        // der Hintergrund dazwischen kommt von Apple (60 FPS). Ohne Masken (Anlauf): A/B überblendet.
        if (hp.zonen == 2) {
            float hm = max(zmA.read(g).r, zmB.read(g).r);
            if (hm > 0) c = mix(c, mix(Ao.read(g).rgb, Bo.read(g).rgb, hp.t), hm);
        } else {
            float zh = max(zone(u, float4(0.005, 0.005, 0.155, 0.110), rand), zone(u, float4(0.875, 0.005, 0.995, 0.110), rand));
            if (zh > 0) c = mix(c, mix(Ao.read(g).rgb, Bo.read(g).rgb, hp.t), zh);
        }
    }
    // Minikarte (unten links): 1 = echtes Bild A, 2 = A/B überblendet; weicher Rand außen
    if (hp.karte != 0) {
        float2 pp = float2(g) + 0.5;
        float d = min(min(pp.x - hp.karteR.x, hp.karteR.z - pp.x), min(pp.y - hp.karteR.y, hp.karteR.w - pp.y));
        float gk = smoothstep(-hp.karteRand, 0.0, d);
        if (gk > 0) c = mix(c, hp.karte == 2 ? mix(Ao.read(g).rgb, Bo.read(g).rgb, hp.t) : Ao.read(g).rgb, gk);
    }
    z.write(float4(max(c, 0.0), 1.0), g);
}
// Low-Latency (420v): RGB-Kopie → Y (volle Größe) + CbCr (halbe Größe), BT.709, begrenzter Bereich. Ein Faden je 2×2.
kernel void zuYUV(texture2d<float, access::read> q [[texture(0)]], texture2d<float, access::write> y [[texture(1)]],
                  texture2d<float, access::write> uv [[texture(2)]], uint2 g [[thread_position_in_grid]]) {
    if (g.x >= uv.get_width() || g.y >= uv.get_height()) return;
    const float3 k = float3(0.2126, 0.7152, 0.0722);
    float3 s = 0;
    for (uint j = 0; j < 2; ++j) for (uint i = 0; i < 2; ++i) {
        uint2 p = min(g * 2 + uint2(i, j), uint2(q.get_width() - 1, q.get_height() - 1));
        float3 c = clamp(q.read(p).rgb, 0.0, 1.0);
        y.write(float4(16.0 / 255.0 + dot(c, k) * 219.0 / 255.0), g * 2 + uint2(i, j));
        s += c;
    }
    s *= 0.25;
    float ys = dot(s, k);
    uv.write(float4(128.0 / 255.0 + (s.b - ys) / 1.8556 * 224.0 / 255.0, 128.0 / 255.0 + (s.r - ys) / 1.5748 * 224.0 / 255.0, 0, 0), g);
}
// … und Apples 420v-Ergebnis zurück nach RGB (rgba16Float, Größe des Ergebnisses)
kernel void ausYUV(texture2d<float, access::read> y [[texture(0)]], texture2d<float> uv [[texture(1)]],
                   texture2d<float, access::write> z [[texture(2)]], uint2 g [[thread_position_in_grid]]) {
    if (g.x >= z.get_width() || g.y >= z.get_height()) return;
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    float l = (y.read(g).r - 16.0 / 255.0) * 255.0 / 219.0;
    float2 c = (uv.sample(lin, (float2(g) + 0.5) / float2(z.get_width(), z.get_height())).rg - 128.0 / 255.0) * 255.0 / 224.0;
    float3 rgb = float3(l + 1.5748 * c.y, l - 0.1873 * c.x - 0.4681 * c.y, l + 1.8556 * c.x);
    z.write(float4(clamp(rgb, 0.0, 1.0), 1.0), g);
}
// HUD-Hülle: Bypass’ Maske erfasst nur die Kanten der HUD-Teile (Kästchen, Balken, Schrift). Dazu kommt jedes
// stillstehende Pixel, das in allen vier Richtungen nah von Maske umschlossen ist (Innenflächen).
kernel void huelle(texture2d<float, access::read> bin [[texture(0)]], texture2d<float, access::read> neu [[texture(1)]],
                   texture2d<float, access::read> alt [[texture(2)]], texture2d<float, access::write> aus [[texture(3)]],
                   constant int &reich [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    int w = int(aus.get_width()), h = int(aus.get_height());
    if (int(g.x) >= w || int(g.y) >= h) return;
    if (bin.read(g).r > 0.5) { aus.write(float4(1), g); return; }
    float3 d3 = abs(neu.read(g).rgb - alt.read(g).rgb);
    bool zu = max(d3.x, max(d3.y, d3.z)) < 6.0 / 255.0;
    const int2 richt[4] = { int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1) };
    for (int r = 0; r < 4 && zu; ++r) {
        bool hit = false;
        for (int k = 2; k <= reich; k += 2) {
            int2 o = int2(g) + richt[r] * k;
            if (o.x < 0 || o.y < 0 || o.x >= w || o.y >= h) break;
            if (bin.read(uint2(o)).r > 0.5) { hit = true; break; }
        }
        zu = hit;
    }
    aus.write(float4(zu ? 1.0 : 0.0), g);
}
// HUD herausfüllen (wie Bypass’ hudFuellen): Hüllen-Pixel aus den nächsten Nicht-HUD-Pixeln in 8 Richtungen
kernel void fuellen(texture2d<float, access::read> rgb [[texture(0)]], texture2d<float, access::read> bin [[texture(1)]],
                    texture2d<float, access::write> aus [[texture(2)]], constant int &reich [[buffer(0)]],
                    uint2 g [[thread_position_in_grid]]) {
    int w = int(rgb.get_width()), h = int(rgb.get_height());
    if (int(g.x) >= w || int(g.y) >= h) return;
    if (bin.read(g).r < 0.5) { aus.write(float4(rgb.read(g).rgb, 1.0), g); return; }
    const int2 richt[8] = { int2(1,0), int2(-1,0), int2(0,1), int2(0,-1), int2(1,1), int2(-1,-1), int2(1,-1), int2(-1,1) };
    float3 sc = 0; float sw = 0;
    for (int r = 0; r < 8; ++r) {
        for (int k = 1; k <= reich; ++k) {
            int2 q = int2(g) + richt[r] * k;
            if (q.x < 0 || q.y < 0 || q.x >= w || q.y >= h) break;
            if (bin.read(uint2(q)).r < 0.5) { float gw = 1.0 / float(k); sc += rgb.read(uint2(q)).rgb * gw; sw += gw; break; }
        }
    }
    aus.write(float4(sw > 0 ? sc / sw : rgb.read(g).rgb, 1.0), g);
}
"""

final class AppleBild: @unchecked Sendable {
    // MARK: Wahl (Einstellungen → Smoothness), gilt für alle Fenster; Wechsel legt Apple beim nächsten Bild neu an
    /// 0 = Low latency (läuft nur bei 1080p SDR 8 Bit, sonst von selbst Built-in). Dez. 2026: Flow entfernt – ein gespeicherter
    /// Wert 1 (Flow) wird beim Start still zu Built-in (MetalBild.verfahrenUmstellen).
    static var art: Int = ud.object(forKey: "appleArt") as? Int ?? 0 { didSet { ud.set(art, forKey: "appleArt") } }
    /// Low-Latency in 720p statt 1080p (schneller, weicher)
    static var klein720 = ud.bool(forKey: "apple720") { didSet { ud.set(klein720, forKey: "apple720") } }
    /// GPU-Lastregler (29.11., Stufe 4): kleinerer Eingang für Apple (Low-Latency 720p) –
    /// nur vorübergehend, nicht gespeichert; ein Wechsel baut Apples Sitzungen neu auf
    static var sparEingang = false
    /// passt die laufende Quelle zu Low latency (1080p oder kleiner, SDR, 8 Bit)? nil = noch keine Quelle (für die Einstellungen)
    static var quelleLL: Bool? { liveSperre.lock(); defer { liveSperre.unlock() }; return _quelleLL }
    private static var _quelleLL: Bool?
    static func merkeQuelle(_ w: Int, _ h: Int, hdr: Bool, zehnBit: Bool) {
        liveSperre.lock(); _quelleLL = w * h <= 1920 * 1080 && !hdr && !zehnBit; liveSperre.unlock()
    }
    /// Low-Latency in 720p: Apples Low-Latency-Super-Resolution bringt das Zwischenbild auf 1080p (1,5×)
    static var superRes = ud.bool(forKey: "appleSR") { didSet { ud.set(superRes, forKey: "appleSR") } }
    /// Low-Latency auf diesem Mac überhaupt möglich (macOS 26 + Apple-Chip)
    static var niedrigMoeglich: Bool {
        if #available(macOS 26.0, *) { return VTLowLatencyFrameInterpolationConfiguration.isSupported }
        return false
    }
    static var superResMoeglich: Bool {
        if #available(macOS 26.0, *) { return VTLowLatencySuperResolutionScalerConfiguration.isSupported }
        return false
    }
    /// Live-Messung fürs Statistik-Feld und die Einstellungen (Verfahren, Zwischenbilder je Paar, ms Ø / p95)
    struct Messung { var name: String; var zwischen: Int; var avg: Double; var p95: Double; var zeit: Double }
    /// low latency gewählt, aber 10-Bit-HDR → läuft Apple (quality) (für den Hinweis in Smoothness und der Statistik)
    static var hdrErsatz: Bool { liveSperre.lock(); defer { liveSperre.unlock() }; return _hdrErsatz }
    private static var _hdrErsatz = false
    private static let liveSperre = NSLock()
    private static var _live: Messung?
    /// nil, wenn Apple seit 2 s nichts gerechnet hat
    static var live: Messung? {
        liveSperre.lock(); defer { liveSperre.unlock() }
        guard let l = _live, CACurrentMediaTime() - l.zeit < 2 else { return nil }
        return l
    }

    private let device: MTLDevice
    private let befehle: MTLCommandQueue
    private let pVerkleinern: MTLComputePipelineState, pVergroessern: MTLComputePipelineState
    private let pHuelle: MTLComputePipelineState, pFuellen: MTLComputePipelineState, pZonenMaske: MTLComputePipelineState
    private let pZuYUV: MTLComputePipelineState, pAusYUV: MTLComputePipelineState
    /// genaue HUD-Masken der oberen Zonen je Platz + Bild mit aufgefüllten HUD-Pixeln (für Apples Eingang)
    private var zonenMasken: [MTLTexture] = [], zonenOk: [Bool] = [], fuellEins: MTLTexture?
    private var cache: CVMetalTextureCache?
    private var rechner: VTFrameProcessor?
    /// zwei Apple-Sitzungen, die abwechselnd rechnen: Apple braucht live bis ~36 ms je Paar, ein Spielbild kommt alle 33 ms
    private var rechnerListe: [VTFrameProcessor] = []
    /// Low-Latency-Super-Resolution, je Sitzung eine (leer = aus)
    private var srListe: [VTFrameProcessor] = []
    private var breite = 0, hoehe = 0           // Quellgröße
    private var kb = 1920, kh = 1080            // Apples Größe
    private var kopien: [(CVPixelBuffer, MTLTexture)] = []          // Ring der 1080p-Kopien
    // gleicher Ring in voller Größe für den HUD-Schutz: HUD-freie Kopie + HUD-Maske je echtem Bild
    private var fuellRing: [MTLTexture] = [], maskeRing: [MTLTexture] = []
    /// echte Bilder in voller Größe (gleicher Ring): so kann der Puffer weiter zurück als Bypass’ 3er-Ring reicht
    private var vollRing: [MTLTexture] = []
    static let ringGroesse = 6
    private var hatHud: [Bool] = []
    private var ergebnisse: [[(CVPixelBuffer, MTLTexture)]] = []    // Ring der Ergebnis-Sätze (je Phase ein Bild)
    /// Low-Latency: 420v-Kopien (gleicher Ring wie `kopien`), 420v-Ergebnisse und (mit Super Resolution) 1080p-Ergebnisse je Satz
    private struct YUV { let pb: CVPixelBuffer; let y: MTLTexture; let uv: MTLTexture }
    private var yuvKopien: [YUV] = [], yuvErg: [YUV] = [], srErg: [YUV] = []
    private var satz = 0
    private var vorig: Int?
    private var nr = 0
    /// VideoToolbox-Qualität „quality“ statt „normal“ (nur Apple (quality)); Wechsel legt Apple beim nächsten Bild neu an
    var hoch = true
    /// 10-Bit-HDR-Quelle (P010): Low-Latency kann nur 8 Bit → dann Apple (quality). Von metalbild je Bild gesetzt.
    var hdr10 = false
    /// HDR-Signal (auch 8 Bit) oder 10-Bit-Quelle ohne HDR: dann kein Low latency (Dez. 2026), von metalbild je Bild gesetzt
    var hdrSignal = false, zehnBit = false
    /// läuft gerade Low-Latency (sonst Apple (quality))
    private(set) var niedrig = false
    /// zählt jeden Neuaufbau der Ringe (Zeichen-Faden): metalbild verwirft dann alte Plätze/Ergebnisse – sie zeigen sonst
    /// in die neuen, noch leeren Puffer
    private(set) var aufbau = 0
    /// Low-Latency rechnet nur das Mittelbild (Phase 0,5): metalbild zeigt dann höchstens 2× so viele Bilder
    /// und nimmt den eigenen Apple-Zeitplan (appletakt.swift) statt des Display-Links
    var nurMitte: Bool { niedrig }
    /// das gerade laufende Verfahren in Kurzform (vom Zeichenweg gesetzt, für „Now“ in den Einstellungen); nil nach 2 s ohne
    static var wegLive: String? {
        liveSperre.lock(); defer { liveSperre.unlock() }
        guard let w = _weg, CACurrentMediaTime() - w.zeit < 2 else { return nil }
        return w.text
    }
    private static var _weg: (text: String, zeit: Double)?
    /// ganz kurze Fassungen für die Messtafel („Now“ → Method), längste zuerst; die erste, die passt, wird gezeigt
    static var wegKurz: [String] {
        liveSperre.lock(); defer { liveSperre.unlock() }
        guard let w = _weg, CACurrentMediaTime() - w.zeit < 2 else { return [] }
        return _wegKurz
    }
    private static var _wegKurz: [String] = []
    static func merkeWeg(_ text: String, kurz: [String] = []) { liveSperre.lock(); _weg = (text, CACurrentMediaTime()); _wegKurz = kurz; liveSperre.unlock() }
    /// Name des Verfahrens, kurz (Messtafel)
    var verfahrenKurz: String { zustand.lock(); defer { zustand.unlock() }; return niedrig ? "Low latency" : "Apple" }
    /// Kurzname des laufenden Verfahrens (Low-Latency mit Apples Größe)
    var kurzName: String {
        zustand.lock(); defer { zustand.unlock() }
        if niedrig { return "Low latency \(kh)p" }
        return rechner == nil ? "Apple" : "Quality \(kh)p"
    }
    private(set) var status = "aus"
    private(set) var rechenMs = 0.0
    static let hoechstPhasen = 3
    /// Eingang für Apple (quality) (APPLE_B setzt ihn fest, zum Messen)
    private let eingangsBreite = Int(ProcessInfo.processInfo.environment["APPLE_B"] ?? "") ?? 1920
    private var zOk = 0
    /// letzte Rechenzeiten je Paar (Apple + Umwandlung) für Ø / p95 und den Puffer
    private var zeiten: [Double] = [], zeitPos = 0
    private var name = "Apple"
    private let statSperre = NSLock()
    /// schützt die Ringe gegen den Neuaufbau, während ein Rechen-Faden sie liest
    private let zustand = NSLock()
    private let hudRoh = ProcessInfo.processInfo.environment["APPLE_HUDROH"] == "1"
    private let zufaellig = ProcessInfo.processInfo.environment["APPLE_ZUF"] == "1"

    init?(device: MTLDevice) {
        guard VTFrameRateConversionConfiguration.isSupported, let q = device.makeCommandQueue(),
              let lib = try? device.makeLibrary(source: appleShader, options: nil),
              let f1 = lib.makeFunction(name: "verkleinern"), let f2 = lib.makeFunction(name: "vergroessern"),
              let p1 = try? device.makeComputePipelineState(function: f1), let p2 = try? device.makeComputePipelineState(function: f2),
              let f3 = lib.makeFunction(name: "huelle"), let f4 = lib.makeFunction(name: "fuellen"),
              let p3 = try? device.makeComputePipelineState(function: f3), let p4 = try? device.makeComputePipelineState(function: f4),
              let f5 = lib.makeFunction(name: "zonenMaske"), let p5 = try? device.makeComputePipelineState(function: f5),
              let f6 = lib.makeFunction(name: "zuYUV"), let p6 = try? device.makeComputePipelineState(function: f6),
              let f7 = lib.makeFunction(name: "ausYUV"), let p7 = try? device.makeComputePipelineState(function: f7) else { return nil }
        self.device = device; befehle = q; pVerkleinern = p1; pVergroessern = p2; pHuelle = p3; pFuellen = p4; pZonenMaske = p5
        pZuYUV = p6; pAusYUV = p7
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
    }

    deinit { rechnerListe.forEach { $0.endSession() }; srListe.forEach { $0.endSession() } }

    func zuruecksetzen() { vorig = nil }

    private func puffer(_ w: Int, _ h: Int) -> (CVPixelBuffer, MTLTexture)? {
        let attr: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true]
        var pb: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_64RGBAHalf, attr as CFDictionary, &pb) == kCVReturnSuccess, let pb, let cache else { return nil }
        var t: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, .rgba16Float, w, h, 0, &t) == kCVReturnSuccess, let t,
              let tex = CVMetalTextureGetTexture(t) else { return nil }
        return (pb, tex)
    }

    /// 420v-Puffer (8 Bit, begrenzter Bereich, BT.709) mit Metal-Sicht auf beide Ebenen
    private func yuvPuffer(_ w: Int, _ h: Int) -> YUV? {
        let attr: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true]
        var pb: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attr as CFDictionary, &pb) == kCVReturnSuccess,
              let pb, let cache else { return nil }
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        var ty: CVMetalTexture?, tc: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, .r8Unorm, w, h, 0, &ty) == kCVReturnSuccess,
              CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, .rg8Unorm, w / 2, h / 2, 1, &tc) == kCVReturnSuccess,
              let ty, let tc, let y = CVMetalTextureGetTexture(ty), let uv = CVMetalTextureGetTexture(tc) else { return nil }
        return YUV(pb: pb, y: y, uv: uv)
    }

    // MARK: Anlegen (Apples Sitzungen starten im Hintergrund: das Laden des Modells dauert 20 ms bis 3 s)

    private struct Paket {
        var wunsch: String, w: Int, h: Int
        var kb = 0, kh = 0, ab = 0, ah = 0          // Apples Größe, Größe des Ergebnisses (mit Super Resolution größer)
        var ll = false
        var rechner: [VTFrameProcessor] = [], sr: [VTFrameProcessor] = []
        var name = "", hinweis = "", fehler = "", startMs = 0.0
        var hdrErsatz = false
    }
    private var angelegt = ""                    // Wunsch, zu dem die Ringe passen (Zeichen-Faden)
    private var gestartet = ""                   // unter statSperre
    private var paket: Paket?                    // unter statSperre

    private func wunschText(_ w: Int, _ h: Int) -> String {
        "\(w)x\(h)|\(AppleBild.art)|\(AppleBild.klein720 || AppleBild.sparEingang)|\(AppleBild.superRes)|\(hdr10)|\(hoch)|\(hdrSignal)|\(zehnBit)"
    }

    /// true, wenn Apple für diese Bildgröße und Wahl bereit ist; sonst Neuaufbau anstoßen (Zeichen-Faden)
    private func bereit(_ w: Int, _ h: Int) -> Bool {
        let wunsch = wunschText(w, h)
        if wunsch == angelegt { return rechner != nil }
        if !angelegt.isEmpty || rechner != nil { abbauen() }
        statSperre.lock()
        let pk = paket?.wunsch == wunsch ? paket : nil
        if pk != nil { paket = nil }
        let starten = gestartet != wunsch
        var veraltet: Paket?
        if starten { gestartet = wunsch; veraltet = paket; paket = nil }
        statSperre.unlock()
        if let veraltet { (veraltet.rechner + veraltet.sr).forEach { $0.endSession() } }
        if let pk { einbauen(pk); return rechner != nil }
        if starten {
            status = "startet …"
            let art = AppleBild.art, klein = AppleBild.klein720 || AppleBild.sparEingang, sr = AppleBild.superRes, h10 = hdr10, hq = hoch
            DispatchQueue.global(qos: .userInitiated).async { [self] in baue(wunsch, w, h, art: art, klein: klein, sr: sr, hdr10: h10, hoch: hq) }
        }
        return false
    }

    private func abbauen() {
        zustand.lock()
        let alte = rechnerListe + srListe
        rechnerListe = []; srListe = []; rechner = nil
        kopien = []; ergebnisse = []; vorig = nil; fuellRing = []; maskeRing = []; hatHud = []; vollRing = []; zonenMasken = []; zonenOk = []; fuellEins = nil
        yuvKopien = []; yuvErg = []; srErg = []; niedrig = false
        aufbau += 1
        zustand.unlock()
        angelegt = ""
        statSperre.lock(); zeiten = []; zeitPos = 0; zOk = 0; rechenMs = 0; statSperre.unlock()
        // alte Sitzung erst später beenden (dort kann gerade noch ein Paar laufen)
        if !alte.isEmpty { DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { alte.forEach { $0.endSession() } } }
    }

    /// Hintergrund: Konfiguration wählen und Sitzungen starten
    private func baue(_ wunsch: String, _ w: Int, _ h: Int, art: Int, klein: Bool, sr: Bool, hdr10: Bool, hoch: Bool) {
        var pk = Paket(wunsch: wunsch, w: w, h: h)
        let t0 = CACurrentMediaTime()
        // Dez. 2026: Low latency nur bei 1080p (oder kleiner) SDR 8 Bit – sonst nichts (metalbild nimmt dann Built-in).
        let llQuelle = w * h <= 1920 * 1080 && !hdr10 && !hdrSignal && !zehnBit
        if art == 0 && llQuelle {
            if #available(macOS 26.0, *), baueNiedrig(&pk, klein: klein, sr: sr) {}
            else { pk.hinweis = "low latency needs macOS 26"; if pk.fehler.isEmpty { pk.fehler = pk.hinweis } }
        } else { pk.fehler = "low latency: 1080p SDR only (Built-in runs instead)" }
        pk.startMs = (CACurrentMediaTime() - t0) * 1000
        statSperre.lock()
        let aktuell = gestartet == wunsch
        if aktuell { paket = pk }
        statSperre.unlock()
        if !aktuell { (pk.rechner + pk.sr).forEach { $0.endSession() } }
    }

    @available(macOS 26.0, *)
    private func baueNiedrig(_ pk: inout Paket, klein: Bool, sr: Bool) -> Bool {
        guard VTLowLatencyFrameInterpolationConfiguration.isSupported else { return false }
        var maxSeite = 1920, maxPixel = 1920 * 1080
        if #available(macOS 27.0, *) {
            maxSeite = VTLowLatencyFrameInterpolationConfiguration.maximumDimension(forSpatialScaleFactor: 1) ?? maxSeite
            maxPixel = VTLowLatencyFrameInterpolationConfiguration.maximumPixelCount(forSpatialScaleFactor: 1) ?? maxPixel
        }
        // Zielhöhe 1080 bzw. 720 (Seitenverhältnis der Quelle), innerhalb Apples Grenzen
        let zielH = Double(klein ? 720 : 1080)
        var f = min(1, zielH / Double(pk.h), Double(maxSeite) / Double(max(pk.w, pk.h)))
        if Double(pk.w) * f * Double(pk.h) * f > Double(maxPixel) { f = (Double(maxPixel) / Double(pk.w * pk.h)).squareRoot() }
        let b = Int(Double(pk.w) * f) & ~1, hh = Int(Double(pk.h) * f) & ~1
        guard b >= 64, hh >= 64, let k = VTLowLatencyFrameInterpolationConfiguration(frameWidth: b, frameHeight: hh, numberOfInterpolatedFrames: 1),
              k.supportedPixelFormats.contains(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) else {
            protokoll("Apple Low-Latency: \(pk.w)×\(pk.h) → nicht möglich"); return false
        }
        var liste: [VTFrameProcessor] = []
        for i in 0..<2 {
            let p = VTFrameProcessor()
            do { try p.startSession(configuration: k); liste.append(p) } catch {
                protokoll("Apple Low-Latency (Sitzung \(i + 1)): \(error)")
                if liste.isEmpty { pk.fehler = error.localizedDescription; return false }
            }
        }
        pk.kb = b; pk.kh = hh; pk.ab = b; pk.ah = hh; pk.ll = true; pk.rechner = liste
        pk.name = "Apple Low-Latency \(hh)p"
        // Super Resolution 1,5× (720p → 1080p), nur in 720p
        if klein && sr && AppleBild.klein720 {
            if VTLowLatencySuperResolutionScalerConfiguration.isSupported,
               VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(frameWidth: b, frameHeight: hh).contains(1.5) {
                let s = VTLowLatencySuperResolutionScalerConfiguration(frameWidth: b, frameHeight: hh, scaleFactor: 1.5)
                var sl: [VTFrameProcessor] = []
                for _ in liste {
                    let p = VTFrameProcessor()
                    do { try p.startSession(configuration: s); sl.append(p) } catch { protokoll("Apple Super Resolution: \(error)"); break }
                }
                if sl.count == liste.count {
                    pk.sr = sl; pk.ab = (b * 3 / 2) & ~1; pk.ah = (hh * 3 / 2) & ~1
                    pk.name += " + Super Resolution"
                } else { sl.forEach { $0.endSession() }; pk.hinweis = "super resolution not available, plain 720p" }
            } else { pk.hinweis = "super resolution not available at \(b)×\(hh), plain 720p" }
        }
        return true
    }

    /// Ringe zum fertigen Paket anlegen (Zeichen-Faden)
    private func einbauen(_ pk: Paket) {
        angelegt = pk.wunsch
        breite = pk.w; hoehe = pk.h
        guard !pk.rechner.isEmpty else { status = "Fehler: \(pk.fehler)"; protokoll("Apple: \(pk.fehler)"); return }
        let w = pk.w, h = pk.h, ll = pk.ll
        var ko: [(CVPixelBuffer, MTLTexture)] = [], yk: [YUV] = [], ye: [YUV] = [], se: [YUV] = []
        var vr: [MTLTexture] = [], zm: [MTLTexture] = [], erg: [[(CVPixelBuffer, MTLTexture)]] = []
        var ok = true
        for _ in 0..<AppleBild.ringGroesse {
            if let b = puffer(pk.kb, pk.kh) { ko.append(b) } else { ok = false }
            if ll { if let y = yuvPuffer(pk.kb, pk.kh) { yk.append(y) } else { ok = false } }
        }
        let df = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        df.usage = [.shaderRead, .shaderWrite]; df.storageMode = .private
        let dm = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
        dm.usage = [.shaderRead, .shaderWrite]; dm.storageMode = .private
        for _ in 0..<AppleBild.ringGroesse {
            if let v = device.makeTexture(descriptor: df), let m = device.makeTexture(descriptor: dm) { vr.append(v); zm.append(m) } else { ok = false }
        }
        let fe = device.makeTexture(descriptor: df)
        // HUD-freie Kopien + Masken nur für den (zurzeit abgeschalteten) HUD-Schutz – nicht angelegt
        let phasenJeSatz = ll ? 1 : AppleBild.hoechstPhasen
        for _ in 0..<8 {
            var s: [(CVPixelBuffer, MTLTexture)] = []
            for _ in 0..<phasenJeSatz { if let b = puffer(pk.ab, pk.ah) { s.append(b) } else { ok = false } }
            erg.append(s)
            if ll {
                if let y = yuvPuffer(pk.kb, pk.kh) { ye.append(y) } else { ok = false }
                if !pk.sr.isEmpty { if let g = yuvPuffer(pk.ab, pk.ah) { se.append(g) } else { ok = false } }
            }
        }
        guard ok, fe != nil else {
            (pk.rechner + pk.sr).forEach { $0.endSession() }
            status = "Fehler: kein Speicher"; protokoll("Apple: Puffer fehlen"); return
        }
        zustand.lock()
        kb = pk.kb; kh = pk.kh; niedrig = ll; name = pk.name
        kopien = ko; yuvKopien = yk; yuvErg = ye; srErg = se; ergebnisse = erg
        vollRing = vr; zonenMasken = zm; hatHud = vr.map { _ in false }; zonenOk = vr.map { _ in false }; fuellEins = fe
        rechnerListe = pk.rechner; srListe = pk.sr
        rechner = pk.rechner.first
        aufbau += 1
        zustand.unlock()
        AppleBild.liveSperre.lock(); AppleBild._hdrErsatz = pk.hdrErsatz && !ll; AppleBild.liveSperre.unlock()
        let wie = ll ? "low latency, 1 frame per pair (2×)" : (hoch ? "quality, high" : "quality, normal")
        status = "running · \(name) (\(wie)) · \(kb)×\(kh)" + (pk.sr.isEmpty ? "" : " → \(pk.ab)×\(pk.ah)") + ", Bypass scales to \(w)×\(h)"
            + (pk.hinweis.isEmpty ? "" : " · " + pk.hinweis)
        protokoll(String(format: "Zwischenbilder: %@ gestartet (%d×%d%@, Bild %d×%d, Start %.0f ms)%@", name, kb, kh,
                         pk.sr.isEmpty ? "" : " → \(pk.ab)×\(pk.ah)", w, h, pk.startMs, pk.hinweis.isEmpty ? "" : " – " + pk.hinweis))
    }

    /// empfohlener Puffer (s) für Low-Latency aus der gemessenen Rechenzeit (p95 + 4 ms, 12–34 ms);
    /// nil = feste Werte (quality). Mit dem Apple-Zeitplan zählt dessen eigene Bereitzeit (appletakt.swift), das hier nur im Link-Weg.
    var empfohlenerPuffer: Double? {
        guard niedrig else { return nil }
        statSperre.lock(); defer { statSperre.unlock() }
        guard zeiten.count >= 20 else { return 0.026 }
        let s = zeiten.sorted()
        return min(0.034, max(0.012, (s[Int(Double(s.count - 1) * 0.95)] + 4) / 1000))
    }

    /// 1080p-Kopie des neuen echten Bilds in `cb` kodieren. Mit HUD-Schutz (`maske` = Bypass’ HUD-Maske, `vorher` =
    /// voriges echtes Bild): Hülle (Kanten + stillstehende Innenflächen) und HUD-freie Kopie bilden – die bekommt Apple;
    /// beide werden für die Anzeige aufgehoben. Rückgabe: Platz für `rechne`
    func verkleinere(rgb: MTLTexture, maske: MTLTexture?, vorher: MTLTexture?, zonen: Bool = false, in cb: MTLCommandBuffer) -> Int? {
        guard bereit(rgb.width, rgb.height) else { return nil }
        nr += 1
        let platz = nr % kopien.count
        let mitHud = maske != nil && vorher != nil && maske!.width == breite && vorher!.width == breite && fuellRing.count > platz
        hatHud[platz] = mitHud
        // schon direkt in den Ring umgerechnet (naechsterPlatz): keine Kopie in voller Größe nötig
        if rgb !== vollRing[platz], let bl = cb.makeBlitCommandEncoder() { bl.copy(from: rgb, to: vollRing[platz]); bl.endEncoding() }
        guard let enc = cb.makeComputeCommandEncoder() else { return nil }
        let tg = MTLSize(width: 16, height: 16, depth: 1), voll = MTLSize(width: breite, height: hoehe, depth: 1)
        if mitHud, let maske, let vorher {
            var r1 = Int32(max(8, 60 * hoehe / 2160)), r2 = Int32(max(8, 48 * hoehe / 2160))
            enc.setComputePipelineState(pHuelle)
            enc.setTexture(maske, index: 0); enc.setTexture(rgb, index: 1); enc.setTexture(vorher, index: 2); enc.setTexture(maskeRing[platz], index: 3)
            enc.setBytes(&r1, length: 4, index: 0)
            enc.dispatchThreads(voll, threadsPerThreadgroup: tg)
            enc.setComputePipelineState(pFuellen)
            enc.setTexture(rgb, index: 0); enc.setTexture(maskeRing[platz], index: 1); enc.setTexture(fuellRing[platz], index: 2)
            enc.setBytes(&r2, length: 4, index: 0)
            enc.dispatchThreads(voll, threadsPerThreadgroup: tg)
        }
        // obere HUD-Zonen: genaue Maske aus P → A → B, HUD-Pixel für Apple auffüllen
        var quelle: MTLTexture = mitHud && !hudRoh ? fuellRing[platz] : rgb
        zonenOk[platz] = false
        if zonen && !mitHud && nr >= 3, let fe = fuellEins {
            let a = vollRing[(nr - 1) % vollRing.count], pv = vollRing[(nr - 2) % vollRing.count]
            var rad = Int32(max(1, 2 * hoehe / 2160)), reich = Int32(max(8, 48 * hoehe / 2160))
            enc.setComputePipelineState(pZonenMaske)
            enc.setTexture(rgb, index: 0); enc.setTexture(a, index: 1); enc.setTexture(pv, index: 2); enc.setTexture(zonenMasken[platz], index: 3)
            enc.setBytes(&rad, length: 4, index: 0)
            enc.dispatchThreads(voll, threadsPerThreadgroup: tg)
            enc.setComputePipelineState(pFuellen)
            enc.setTexture(rgb, index: 0); enc.setTexture(zonenMasken[platz], index: 1); enc.setTexture(fe, index: 2)
            enc.setBytes(&reich, length: 4, index: 0)
            enc.dispatchThreads(voll, threadsPerThreadgroup: tg)
            zonenOk[platz] = true
            quelle = fe
        }
        enc.setComputePipelineState(pVerkleinern)
        var zn: Int32 = zonen && !zonenOk[platz] ? 1 : 0   // Minikarte nur ohne genaue Maske auffüllen
        enc.setBytes(&zn, length: 4, index: 0)
        enc.setTexture(quelle, index: 0); enc.setTexture(kopien[platz].1, index: 1)
        enc.dispatchThreads(MTLSize(width: kb, height: kh, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        // Low-Latency: dieselbe Kopie als 420v für Apple
        if niedrig, platz < yuvKopien.count {
            enc.setComputePipelineState(pZuYUV)
            enc.setTexture(kopien[platz].1, index: 0); enc.setTexture(yuvKopien[platz].y, index: 1); enc.setTexture(yuvKopien[platz].uv, index: 2)
            enc.dispatchThreads(MTLSize(width: kb / 2, height: kh / 2, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        }
        enc.endEncoding()
        return platz
    }

    /// Ziel für die Umrechnung des NÄCHSTEN echten Bilds (w×h): der Ring-Platz, den `verkleinere` als nächstes belegt.
    /// Rechnet der Aufrufer direkt hinein (und gibt dieselbe Textur an `verkleinere`), entfällt die Kopie in voller Größe
    /// (29.11.: 4K-rgba16Float = 66 MB lesen + schreiben je echtem Bild). nil = Apple noch nicht bereit → eigene Textur nehmen.
    func naechsterPlatz(_ w: Int, _ h: Int) -> MTLTexture? {
        guard bereit(w, h), !kopien.isEmpty, vollRing.count == kopien.count else { return nil }
        return vollRing[(nr + 1) % kopien.count]
    }

    /// echtes Bild (volle Größe) eines Platzes
    func echt(_ p: Int) -> MTLTexture? { p >= 0 && p < vollRing.count ? vollRing[p] : nil }

    /// Bild nur als Vorbild fürs nächste Paar merken (ausgelassen, weil schon ein neueres da ist)
    func merken(platz p: Int) { vorig = p }

    /// Nach Fertigstellung der Kopie: Zwischenbilder vorig → neu für `phasen` rechnen (wartet, Low-Latency ~18 ms,
    /// quality ~25–36 ms). Low-Latency rechnet nur Phase 0,5 (siehe `nurMitte`).
    /// Rückgabe: Nummer des Ergebnis-Satzes und Platz des ersten Bilds, oder nil (erstes Bild, Fehler)
    /// `nr` wählt Sitzung (abwechselnd) und Ergebnis-Satz – darf parallel auf zwei Fäden laufen
    func rechne(platzA a: Int, platzB p: Int, nr: Int, phasen: [Float]) -> (satz: Int, platzA: Int)? {
        // Stand der Ringe unter der Sperre abholen (der Zeichen-Faden kann sie beim Wechsel neu anlegen)
        zustand.lock()
        guard a != p, !rechnerListe.isEmpty, !phasen.isEmpty, a < kopien.count, p < kopien.count, !ergebnisse.isEmpty else { zustand.unlock(); return nil }
        let ll = niedrig
        let r = rechnerListe[nr % rechnerListe.count]
        let sr = srListe.isEmpty ? nil : srListe[nr % srListe.count]
        // Low latency: ein Zwischenbild je Paar. Nur Phase ½ ist schnell (gemessen 29.11., 1080p, zwei Sitzungen im Wechsel alle
        // 25 ms: ½ 16 ms je Aufruf, Durchsatz locker; ⅓/⅔ 65 ms je Aufruf, nur ~31 Paare/s – 40 → 60 unmöglich; eine Sitzung mit
        // abwechselnd ⅓/⅔ sogar 97 ms). Darum bekommt Low latency bei 40 → 60 ebenfalls ½ (metalbild), andere Phasen nur auf Wunsch.
        let ph = ll ? [phasen.count == 1 && phasen[0] > 0.05 && phasen[0] < 0.95 ? phasen[0] : Float(0.5)] : Array(phasen.prefix(AppleBild.hoechstPhasen))
        let satz = nr % ergebnisse.count
        let s = ergebnisse[satz]
        let ka = kopien[a].0, kp = kopien[p].0
        let ya = ll && a < yuvKopien.count ? yuvKopien[a] : nil, yp = ll && p < yuvKopien.count ? yuvKopien[p] : nil
        let ye = ll && satz < yuvErg.count ? yuvErg[satz] : nil, se = sr != nil && satz < srErg.count ? srErg[satz] : nil
        let nm = name
        zustand.unlock()
        guard s.count >= ph.count else { return nil }
        let t0 = CACurrentMediaTime()
        func warte(_ proc: VTFrameProcessor, _ par: any VTFrameProcessorParameters, _ was: String) -> Bool {
            let warten = DispatchSemaphore(value: 0)
            var fehler: Error?
            let w0 = CACurrentMediaTime()
            proc.process(parameters: par) { _, e in fehler = e; warten.signal() }
            guard warten.wait(timeout: .now() + 0.2) == .success else { protokoll("Apple: Zeitüberschreitung (\(was))"); return false }
            // GPU-Last (29.11.): Apples Rechenzeit (VTOpticalFlow / Low-Latency / Super Resolution) zählt mit
            GpuLast.gemeinsam.melde(w0, CACurrentMediaTime(), apple: true)
            if let fehler { protokoll("Apple (\(was)): \(fehler.localizedDescription)"); return false }
            return true
        }
        if ll {
            guard #available(macOS 26.0, *), let ya, let yp, let ye,
                  let fa = VTFrameProcessorFrame(buffer: ya.pb, presentationTimeStamp: CMTime(value: 0, timescale: 600)),
                  let fb = VTFrameProcessorFrame(buffer: yp.pb, presentationTimeStamp: CMTime(value: 600, timescale: 600)),
                  let fz = VTFrameProcessorFrame(buffer: ye.pb, presentationTimeStamp: CMTime(value: CMTimeValue((ph[0] * 600).rounded()), timescale: 600)),
                  let par = VTLowLatencyFrameInterpolationParameters(sourceFrame: fb, previousFrame: fa, interpolationPhase: ph, destinationFrames: [fz])
            else { return nil }
            guard warte(r, par, "Low-Latency") else { return nil }
            var quelle = ye
            if let sr, let se, let q = VTFrameProcessorFrame(buffer: ye.pb, presentationTimeStamp: CMTime(value: 300, timescale: 600)),
               let z = VTFrameProcessorFrame(buffer: se.pb, presentationTimeStamp: CMTime(value: 300, timescale: 600)) {
                if warte(sr, VTLowLatencySuperResolutionScalerParameters(sourceFrame: q, destinationFrame: z), "Super Resolution") { quelle = se }
            }
            // 420v → RGB (rgba16Float) für das Vergrößern
            let ziel = s[0].1
            guard let cb = befehle.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder() else { return nil }
            cb.addCompletedHandler { c in GpuLast.gemeinsam.melde(c.gpuStartTime, c.gpuEndTime, apple: true) }
            enc.setComputePipelineState(pAusYUV)
            enc.setTexture(quelle.y, index: 0); enc.setTexture(quelle.uv, index: 1); enc.setTexture(ziel, index: 2)
            enc.dispatchThreads(MTLSize(width: ziel.width, height: ziel.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            enc.endEncoding()
            cb.commit(); cb.waitUntilCompleted()
        } else {
            guard let fa = VTFrameProcessorFrame(buffer: ka, presentationTimeStamp: CMTime(value: 0, timescale: 600)),
                  let fb = VTFrameProcessorFrame(buffer: kp, presentationTimeStamp: CMTime(value: 600, timescale: 600)) else { return nil }
            var ziele: [VTFrameProcessorFrame] = []
            for (i, t) in ph.enumerated() {
                guard let z = VTFrameProcessorFrame(buffer: s[i].0, presentationTimeStamp: CMTime(value: CMTimeValue(t * 600), timescale: 600)) else { return nil }
                ziele.append(z)
            }
            guard let par = VTFrameRateConversionParameters(sourceFrame: fa, nextFrame: fb, opticalFlow: nil, interpolationPhase: ph,
                                                            submissionMode: zufaellig ? .random : .sequential, destinationFrames: ziele) else { return nil }
            guard warte(r, par, "quality") else { return nil }
        }
        let ms = (CACurrentMediaTime() - t0) * 1000
        statSperre.lock(); defer { statSperre.unlock() }
        rechenMs = rechenMs == 0 ? ms : rechenMs * 0.9 + ms * 0.1
        if zeiten.count < 240 { zeiten.append(ms) } else { zeiten[zeitPos] = ms; zeitPos = (zeitPos + 1) % 240 }
        let sortiert = zeiten.sorted()
        let avg = zeiten.reduce(0, +) / Double(zeiten.count), p95 = sortiert[Int(Double(sortiert.count - 1) * 0.95)]
        AppleBild.liveSperre.lock()
        AppleBild._live = Messung(name: nm, zwischen: ph.count, avg: avg, p95: p95, zeit: CACurrentMediaTime())
        AppleBild.liveSperre.unlock()
        zOk += 1
        if zOk >= 300 {
            protokoll(String(format: "Zwischenbilder: %@, %d Zwischenbilder, %.1f ms (avg) / %.1f ms (p95)", nm, ph.count, avg, p95))
            zOk = 0
        }
        return (satz, a)
    }

    /// Ergebnis (Satz, Phasen-Nummer) auf volle Größe in `ziel` zeichnen, mit HUD-Schutz aus den echten Bildern a/b
    /// (Plätze pa/pb des Paars für HUD-freie Kopien und Maske)
    func vergroessere(satz s: Int, index i: Int, phase t: Float, a: MTLTexture, b: MTLTexture, platzA pa: Int, platzB pb: Int,
                      hud: Bool, schmier: Int, karte: Int, zonen: Bool = false, ziel: MTLTexture, in cb: MTLCommandBuffer) {
        guard s < ergebnisse.count, i < ergebnisse[s].count, pa < hatHud.count, pb < hatHud.count,
              let enc = cb.makeComputeCommandEncoder() else { return }
        struct HP { var t: Float; var hud: Int32; var diag: Int32; var still: Int32; var stAb: Float; var stBis: Float
            var karte: Int32; var karteR: SIMD4<Float>; var karteRand: Float; var zonen: Int32 }
        let mitHud = hud && hatHud[pa] && hatHud[pb] && a.width == breite && b.width == breite && fuellRing.count > max(pa, pb)
        var hp = HP(t: t, hud: mitHud ? 1 : 0, diag: ProcessInfo.processInfo.environment["APPLE_DIAG"] == "1" ? 1 : 0,
                    still: schmier >= 0 ? 1 : 0, stAb: [3, 5, 8][min(2, max(0, schmier))] / 255, stBis: [8, 12, 18][min(2, max(0, schmier))] / 255,
                    karte: Int32(karte), karteR: SIMD4(Float(breite) * 0.012, Float(hoehe) * 0.72, Float(breite) * 0.202, Float(hoehe) * 0.98),
                    karteRand: max(2, 2 * Float(hoehe) / 2160), zonen: zonen ? 1 : 0)
        enc.setComputePipelineState(pVergroessern)
        enc.setTexture(ergebnisse[s][i].1, index: 0); enc.setTexture(ziel, index: 1)
        enc.setTexture(a, index: 2); enc.setTexture(b, index: 3)
        if mitHud { enc.setTexture(fuellRing[pa], index: 4); enc.setTexture(fuellRing[pb], index: 5); enc.setTexture(maskeRing[pb], index: 6) }
        else { enc.setTexture(a, index: 4); enc.setTexture(b, index: 5); enc.setTexture(a, index: 6) }
        let feinOk = zonen && pa < zonenOk.count && pb < zonenOk.count && zonenOk[pa] && zonenOk[pb]
        if feinOk { enc.setTexture(zonenMasken[pa], index: 7); enc.setTexture(zonenMasken[pb], index: 8); hp.zonen = 2 }
        else { enc.setTexture(a, index: 7); enc.setTexture(b, index: 8) }
        enc.setBytes(&hp, length: MemoryLayout<HP>.stride, index: 0)
        enc.dispatchThreads(MTLSize(width: ziel.width, height: ziel.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        enc.endEncoding()
    }
}
