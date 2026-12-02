// Zwischenbild v2 („Built-in v2“, 30.11.) – Frame Generation nur aus den fertigen Videobildern, neu aufgebaut, damit
// Objekte ganz bleiben (Masten, Kabel, Dachkanten, Figuren) und nichts in Blöcken/Säumen zerfällt. Lieber weich als pixelig.
//
// Ideen nach AMD FidelityFX SDK 1.1 (FSR3 Frame Interpolation / Optical Flow, MIT) und Softmax-Splatting – Code eigenständig:
//  1. Luma auf der Arbeitsebene P (≈ 960 breit: 1080p halb, 4K viertel; aus der HUD-freien RGB-Kopie, bei HDR PQ-Luma),
//     Pyramide P … P/8
//  2. Kamerabewegung je Ebene robust (affin, Translations-Hypothesen + IRLS/Tukey) – Kandidat überall
//  3. 3DRS-Blocksuche 8x8 in BEIDE Richtungen: Eltern-Nachbarn, Kamera, Null, letztes Feld, Nachbarn derselben Ebene,
//     kleine Zufallsschritte, Kosten = SAD + λ·Abstand zum Vektor-Median der Nachbarschaft
//  4. Hin-/Rückprobe → Verlässlichkeit; unstimmige Blöcke aus verlässlichen Nachbarn (Hintergrund bevorzugt), schwacher Median
//  5. Je Pixel auf P: kantengeführte Wahl unter den 3x3 Blockvektoren (bilaterales Fenster) + Feinsuche ±1 / ±½
//  6. Je Phase: NUR Vektoren beider Felder auf die Zeit t werfen (Atomics, Vorrang = Abweichung von der Kamera),
//     Löcher per Mip-Pyramide mit dem Hintergrund-Vektor füllen
//  7. Entscheidung je P-Pixel: Kandidaten aus beiden Würfen, symmetrischer Fehler + „sieht A/B diese Bewegung?“
//     (Verdeckung, Bildrand) → Vektor + Sichtbarkeit je Seite
//  8. Volle Auflösung: beide Bilder RÜCKWÄRTS abtasten (keine Risse), an Bewegungskanten weich nach Farbtreue mischen,
//     unsichere Stellen gerichtet verwischt; Verdecktes nur aus der Seite, die es zeigt; Szenenwechsel → überblenden
//  9. HUD: genaue HUD-Maske (wie v1), feste Zonen nur, wo kein Vordergrund hindurchläuft; Minikarte wie v1
// Schnittstelle wie Zwischenbild (Protokoll ZwischenVerfahren), Auswahl in metalbild.swift.
import Foundation
import Metal
import QuartzCore

/// Gemeinsame Schnittstelle von Built-in v1 (Zwischenbild) und v2 (Zwischenbild2) für metalbild.swift
protocol ZwischenVerfahren: AnyObject {
    var hudSchutz: Bool { get set }
    var qualitaet: Int { get set }
    var laufStufe: Int { get set }
    var minikarte: Int { get set }
    var bereit: Bool { get }
    func zuruecksetzen()
    func neuesBild(luma: MTLTexture, rgb: MTLTexture, in cb: MTLCommandBuffer)
    func zwischenbild(phase t: Float, ziel: MTLTexture, in cb: MTLCommandBuffer)
}
extension Zwischenbild: ZwischenVerfahren {}

private let zwischenbild2Quelle = """
#include <metal_stdlib>
using namespace metal;

constant float3 W709 = float3(0.2126, 0.7152, 0.0722);
constexpr sampler sLin(filter::linear, address::clamp_to_edge, coord::pixel);
inline float gl(float a, float b, float x) { float t = clamp((x - a) / (b - a), 0.0, 1.0); return t * t * (3.0 - 2.0 * t); }
inline float glatt(float a, float b, float x) { return gl(a, b, x); }
inline float hellig(float3 c) { return dot(c, W709); }
inline float maxKanal(float3 d) { return max(d.r, max(d.g, d.b)); }

struct Kam { float a0, a1, a2, b0, b1, b2, gueltig, guete; };
inline float2 kamV(Kam k, float2 posVoll, float2 gr) {
    float2 n = posVoll / gr - 0.5;
    return float2(k.a0 + k.a1 * n.x + k.a2 * n.y, k.b0 + k.b1 * n.x + k.b2 * n.y);
}
inline float2 vmed(thread float2* v, int n) {
    int bi = 0; float bs = 1e30;
    for (int i = 0; i < n; ++i) { float s = 0.0; for (int j = 0; j < n; ++j) s += length(v[i] - v[j]); if (s < bs) { bs = s; bi = i; } }
    return v[bi];
}
inline float2 zufall2(int2 b, int it) {
    uint h = uint(b.x) * 73856093u ^ uint(b.y) * 19349663u ^ uint(it + 7) * 83492791u;
    h ^= h >> 13; h *= 0x5bd1e995u; h ^= h >> 15;
    return float2(float(h & 0xFFFFu), float((h >> 16) & 0xFFFFu)) / 65535.0 * 2.0 - 1.0;
}

// ---------- Kopie, Luma, Pyramide ----------
kernel void v2Kopie(texture2d<float, access::read> q [[texture(0)]], texture2d<float, access::write> z [[texture(1)]],
                    uint2 g [[thread_position_in_grid]]) {
    if (g.x >= z.get_width() || g.y >= z.get_height()) return;
    z.write(float4(saturate(q.read(g).rgb), 1.0), g);
}
kernel void v2LumaP(texture2d<float, access::read> q [[texture(0)]], texture2d<float, access::write> z [[texture(1)]],
                    constant int& f [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    if (g.x >= z.get_width() || g.y >= z.get_height()) return;
    int W = int(q.get_width()), H = int(q.get_height());
    float s = 0.0;
    for (int j = 0; j < f; ++j) for (int i = 0; i < f; ++i)
        s += hellig(q.read(uint2(min(int(g.x) * f + i, W - 1), min(int(g.y) * f + j, H - 1))).rgb);
    z.write(float4(s / float(f * f)), g);
}
kernel void v2Halb(texture2d<float, access::read> q [[texture(0)]], texture2d<float, access::write> z [[texture(1)]],
                   uint2 g [[thread_position_in_grid]]) {
    if (g.x >= z.get_width() || g.y >= z.get_height()) return;
    int W = int(q.get_width()) - 1, H = int(q.get_height()) - 1;
    int x = int(g.x) * 2, y = int(g.y) * 2;
    float s = q.read(uint2(min(x, W), min(y, H))).r + q.read(uint2(min(x + 1, W), min(y, H))).r
            + q.read(uint2(min(x, W), min(y + 1, H))).r + q.read(uint2(min(x + 1, W), min(y + 1, H))).r;
    z.write(float4(s * 0.25), g);
}

// ---------- HUD-Schutz (unverändert aus v1: Zustand, Maske, binär; Füllen nur RGB) ----------
kernel void hudZustandVoll(texture2d<float, access::read> neu [[texture(0)]],
                           texture2d<float, access::read> alt [[texture(1)]],
                           texture2d<float, access::read> zAlt [[texture(2)]],
                           texture2d<float, access::write> zNeu [[texture(3)]],
                           constant int& erstes [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    int w = int(neu.get_width()), h = int(neu.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    if (erstes == 1) { zNeu.write(float4(0.0), gid); return; }
    float3 c = neu.read(gid).rgb;
    float aend = maxKanal(abs(c - alt.read(gid).rgb));
    float v = hellig(c), k = 0.0;
    int x = int(gid.x), y = int(gid.y);
    if (x > 0)     k = max(k, abs(v - hellig(neu.read(uint2(x - 1, y)).rgb)));
    if (x + 1 < w) k = max(k, abs(v - hellig(neu.read(uint2(x + 1, y)).rgb)));
    if (y > 0)     k = max(k, abs(v - hellig(neu.read(uint2(x, y - 1)).rgb)));
    if (y + 1 < h) k = max(k, abs(v - hellig(neu.read(uint2(x, y + 1)).rgb)));
    float4 s = zAlt.read(gid);
    bool still = aend < 0.02;
    s.x = still ? s.x + (1.0 - s.x) * 0.06 : (aend < 0.04 && erstes == -1 ? s.x * 0.5 : 0.0);
    s.y = still ? max(k, s.y * 0.97) : k;
    s.z = aend <= 2.0 / 255.0 + 1e-4 ? 1.0 : 0.0;
    zNeu.write(s, gid);
}
kernel void hudMaskeVoll(texture2d<float, access::read> z [[texture(0)]],
                         texture2d<float, access::write> maske [[texture(1)]],
                         constant float4& mitte [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    int w = int(z.get_width()), h = int(z.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    float4 s = z.read(gid);
    float st = glatt(0.80, 0.95, s.x), m = 0.0;
    if (st > 0.0) {
        for (int dy = -1; dy <= 1; ++dy) for (int dx = -1; dx <= 1; ++dx) {
            int xx = int(gid.x) + dx, yy = int(gid.y) + dy;
            if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
            float4 q = z.read(uint2(xx, yy));
            m = max(m, glatt(0.04, 0.10, q.y) * glatt(0.80, 0.95, q.x));
        }
        m *= st;
    }
    float2 p = float2(gid);
    if (s.z > 0.5 && p.x >= mitte.x && p.y >= mitte.y && p.x < mitte.z && p.y < mitte.w) {
        float kante = glatt(0.04, 0.10, s.y);
        if (kante > 0.0) {
            int n3 = 0, n5 = 0;
            for (int dy = -2; dy <= 2; ++dy) for (int dx = -2; dx <= 2; ++dx) {
                int xx = int(gid.x) + dx, yy = int(gid.y) + dy;
                if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
                if (z.read(uint2(xx, yy)).z > 0.5) { n5++; if (abs(dx) <= 1 && abs(dy) <= 1) n3++; }
            }
            if (n3 >= 4 && n5 >= 6) m = max(m, kante);
        }
    }
    maske.write(float4(m), gid);
}
struct BinParam { int wachsen; int zonen; int rad; };
kernel void hudBinaer(texture2d<float, access::read> maske [[texture(0)]],
                      texture2d<float, access::write> bin [[texture(1)]],
                      texture2d<float, access::read> neuRGB [[texture(2)]],
                      texture2d<float, access::read> altRGB [[texture(3)]],
                      constant BinParam& p [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    int w = int(maske.get_width()), h = int(maske.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    float b = maske.read(gid).r > 0.5 ? 1.0 : 0.0;
    if (b == 0.0 && p.zonen != 0) {
        float2 u = (float2(gid) + 0.5) / float2(w, h);
        bool oben = u.y < 0.115 && (u.x < 0.160 || u.x > 0.870), karte = u.y > 0.790 && u.x < 0.200;
        if (oben || karte) {
            for (int dy = -p.rad; dy <= p.rad && b == 0.0; ++dy) for (int dx = -p.rad; dx <= p.rad; ++dx) {
                uint2 o = uint2(clamp(int(gid.x) + dx, 0, w - 1), clamp(int(gid.y) + dy, 0, h - 1));
                float3 d = abs(neuRGB.read(o).rgb - altRGB.read(o).rgb);
                if (max(d.x, max(d.y, d.z)) < 8.0 / 255.0) { b = 0.75; break; }
            }
        }
    }
    bin.write(float4(b), gid);
}
kernel void v2HudFuellen(texture2d<float, access::read> rgb [[texture(0)]],
                         texture2d<float, access::read> bin [[texture(1)]],
                         texture2d<float, access::write> rgbF [[texture(2)]],
                         constant int& reich [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    int w = int(rgb.get_width()), h = int(rgb.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    if (bin.read(gid).r < 0.5) { rgbF.write(float4(rgb.read(gid).rgb, 1.0), gid); return; }
    const int2 richt[8] = { int2(1,0), int2(-1,0), int2(0,1), int2(0,-1), int2(1,1), int2(-1,-1), int2(1,-1), int2(-1,1) };
    float3 sc = float3(0.0); float sw = 0.0;
    for (int r = 0; r < 8; ++r) {
        for (int k = 1; k <= reich; ++k) {
            int2 q = int2(gid) + richt[r] * k;
            if (q.x < 0 || q.y < 0 || q.x >= w || q.y >= h) break;
            if (bin.read(uint2(q)).r < 0.5) { float g = 1.0 / float(k); sc += rgb.read(uint2(q)).rgb * g; sw += g; break; }
        }
    }
    rgbF.write(float4(sw > 0.0 ? sc / sw : rgb.read(gid).rgb, 1.0), gid);
}

// ---------- Blocksuche (3DRS) ----------
constant float kKappe = 4.0;   // Glätte abgeschnitten (Level-Pixel): Bewegungskanten bleiben möglich
constant float kRaus = 0.03;   // Kosten je Pixel außerhalb des Bildes (Herauslaufendes)
struct SP { int lw; int lh; int bw; int bh; float skala; int modus; int radius; float lam;
            int zeitl; int tbw; int tbh; float tblock; float W; float H; int dir; int kamSlot; int kamGrob; int iter; int gegen; float gegenW; };

inline float sad8(texture2d<float, access::read> LA, texture2d<float> LB, int2 b0, float2 vl, int lw, int lh) {
    float s = 0.0, aus = 0.0;
    for (int j = 0; j < 8; ++j) for (int i = 0; i < 8; ++i) {
        int2 p = min(b0 + int2(i, j), int2(lw - 1, lh - 1));
        float2 q = float2(p) + 0.5 + vl;
        if (q.x < 0.0 || q.y < 0.0 || q.x > float(lw) || q.y > float(lh)) { aus += 1.0; continue; }
        s += abs(LA.read(uint2(p)).r - LB.sample(sLin, q).r);
    }
    // außerhalb: Mittel nur über die Pixel im Bild + Aufschlag je Anteil draußen; fast ganz draußen = schlecht
    if (aus > 48.0) return 0.12;
    return s / (64.0 - aus) + kRaus * aus / 64.0;
}
inline float streu8(texture2d<float, access::read> LA, int2 b0, int lw, int lh) {
    float s = 0.0, s2 = 0.0;
    for (int j = 0; j < 8; ++j) for (int i = 0; i < 8; ++i) {
        float a = LA.read(uint2(min(b0 + int2(i, j), int2(lw - 1, lh - 1)))).r; s += a; s2 += a * a;
    }
    s /= 64.0; return sqrt(max(s2 / 64.0 - s * s, 0.0));
}
#define PROBE(V) { float2 _v = (V); float _c = sad8(LA, LB, b0, _v / p.skala, p.lw, p.lh) + lam * min(length(_v - prior) / p.skala, kKappe); if (_c < best) { best = _c; bv = _v; } }

kernel void v2Suche(texture2d<float, access::read> LA [[texture(0)]], texture2d<float> LB [[texture(1)]],
                    texture2d<float, access::read> eltern [[texture(2)]], texture2d<float, access::read> vorig [[texture(3)]],
                    texture2d<float, access::write> aus [[texture(4)]],
                    constant SP& p [[buffer(0)]], device const Kam* kam [[buffer(1)]],
                    uint2 g [[thread_position_in_grid]]) {
    if (int(g.x) >= p.bw || int(g.y) >= p.bh) return;
    int2 b = int2(g), b0 = b * 8;
    float2 mitteV = (float2(b0) + 4.0) * p.skala, gr = float2(p.W, p.H);
    float best = 1e9; float2 bv = 0.0, prior = 0.0;
    float lam = p.lam;
    Kam kz = kam[p.dir * 6 + 4];
    if (p.modus == 0) {
        lam = p.lam * 0.15;
        for (int dy = -p.radius; dy <= p.radius; dy += 2) for (int dx = -p.radius; dx <= p.radius; dx += 2) PROBE(float2(dx, dy) * p.skala)
        if (kz.gueltig > 0.5) PROBE(kamV(kz, mitteV, gr))
    } else {
        if (p.modus == 2) {
            // zweite Vollsuche (gröbere Blöcke verwechseln Wiederholungen, z. B. zwei Pfosten): ohne Vorgabe, Glätte schwach
            float lam0 = lam; lam = p.lam * 0.15;
            for (int dy = -p.radius; dy <= p.radius; dy += 2) for (int dx = -p.radius; dx <= p.radius; dx += 2) PROBE(float2(dx, dy) * p.skala)
            lam = lam0;
            best = 1e9;
            int2 pb = b / 2;
            float2 c9[9];
            for (int k = 0; k < 9; ++k) c9[k] = eltern.read(uint2(clamp(pb + int2(k % 3 - 1, k / 3 - 1), int2(0), int2(eltern.get_width() - 1, eltern.get_height() - 1)))).xy;
            prior = vmed(c9, 9);
            float2 vv = bv; PROBE(vv)
        }
        int2 pb = b / 2;
        float2 c9[9];
        for (int k = 0; k < 9; ++k) {
            int2 q = clamp(pb + int2(k % 3 - 1, k / 3 - 1), int2(0), int2(eltern.get_width() - 1, eltern.get_height() - 1));
            c9[k] = eltern.read(uint2(q)).xy;
        }
        prior = vmed(c9, 9);
        for (int k = 0; k < 9; ++k) PROBE(c9[k])
        Kam kg = kam[p.dir * 6 + p.kamGrob];
        if (kg.gueltig > 0.5) PROBE(kamV(kg, mitteV, gr))
        if (kz.gueltig > 0.5) PROBE(kamV(kz, mitteV, gr))
        PROBE(float2(0.0))
    }
    if (p.zeitl != 0) {
        int2 tb = clamp(int2(mitteV / p.tblock), int2(0), int2(p.tbw - 1, p.tbh - 1));
        float2 v = vorig.read(uint2(tb)).xy;
        PROBE(p.dir == 0 ? v : -v)
    }
    for (int s = 2; s >= 1; --s) {
        float2 c = bv;
        for (int k = 0; k < 9; ++k) { if (k == 4) continue; PROBE(c + float2(k % 3 - 1, k / 3 - 1) * float(s) * p.skala) }
    }
    float roh = sad8(LA, LB, b0, bv / p.skala, p.lw, p.lh);
    aus.write(float4(bv, roh, streu8(LA, b0, p.lw, p.lh)), g);
}

// Gegenprobe gegen das Feld der anderen Richtung (gleiche Ebene): |v + G(pos + v)|, abgeschnitten; außerhalb ohne Aufschlag
inline float gegenKost(texture2d<float, access::read> ge, int2 b0, float2 v, constant SP& p) {
    if (p.gegen == 0) return 0.0;
    float2 pos = (float2(b0) + 4.0) * p.skala + v;
    if (pos.x < 0.0 || pos.y < 0.0 || pos.x > p.W || pos.y > p.H) return 0.0;
    float blk = 8.0 * p.skala;
    int2 c = int2(floor(pos / blk - 0.5));
    float e = 1e9;
    for (int k = 0; k < 4; ++k) e = min(e, length(v + ge.read(uint2(clamp(c + int2(k & 1, k >> 1), int2(0), int2(p.bw - 1, p.bh - 1)))).xy));
    return p.gegenW * min(e / p.skala, 6.0);
}
#define PROBEG(V) { float2 _v = (V); float _c = sad8(LA, LB, b0, _v / p.skala, p.lw, p.lh) + lam * min(length(_v - prior) / p.skala, kKappe) + gegenKost(ge, b0, _v, p); if (_c < best) { best = _c; bv = _v; } }
kernel void v2Ausbreiten(texture2d<float, access::read> LA [[texture(0)]], texture2d<float> LB [[texture(1)]],
                         texture2d<float, access::read> ein [[texture(2)]], texture2d<float, access::write> aus [[texture(4)]],
                         texture2d<float, access::read> ge [[texture(5)]],
                         constant SP& p [[buffer(0)]], device const Kam* kam [[buffer(1)]],
                         uint2 g [[thread_position_in_grid]]) {
    if (int(g.x) >= p.bw || int(g.y) >= p.bh) return;
    int2 b = int2(g), b0 = b * 8;
    float2 mitteV = (float2(b0) + 4.0) * p.skala, gr = float2(p.W, p.H);
    float4 eigen = ein.read(g);
    float2 n9[9];
    for (int k = 0; k < 9; ++k) {
        int2 q = clamp(b + int2(k % 3 - 1, k / 3 - 1), int2(0), int2(p.bw - 1, p.bh - 1));
        n9[k] = ein.read(uint2(q)).xy;
    }
    float2 prior = vmed(n9, 9);
    float lam = p.lam;
    // strukturarme Blöcke (Himmel, glatte Wand) folgen stärker der Nachbarschaft
    lam *= 1.0 + 3.0 * (1.0 - gl(0.004, 0.02, eigen.w));
    float best = 1e9; float2 bv = eigen.xy;
    for (int k = 0; k < 9; ++k) PROBEG(n9[k])
    Kam kg = kam[p.dir * 6 + p.kamSlot];
    if (kg.gueltig > 0.5) PROBEG(kamV(kg, mitteV, gr))
    float2 z1 = round(zufall2(b, p.iter) * 2.0), z2 = round(zufall2(b, p.iter + 31) * 1.0);
    PROBEG(eigen.xy + z1 * p.skala)
    PROBEG(eigen.xy + z2 * p.skala)
    float2 c = bv;
    for (int k = 0; k < 9; ++k) { if (k == 4) continue; PROBEG(c + float2(k % 3 - 1, k / 3 - 1) * p.skala) }
    float roh = sad8(LA, LB, b0, bv / p.skala, p.lw, p.lh);
    aus.write(float4(bv, roh, eigen.w), g);
}

// ---------- Kamerabewegung: Translations-Hypothesen (Rückhalt) → affin per IRLS (Tukey) ----------
struct KP { int bw; int bh; float block; float W; float H; int dir; int slotAus; int auchZeit; };
kernel void v2Kamera(texture2d<float, access::read> f [[texture(0)]], device Kam* kam [[buffer(0)]], constant KP& p [[buffer(1)]],
                     uint tid [[thread_index_in_threadgroup]]) {
    threadgroup float red[256 * 14];
    threadgroup float kand[66 * 3];
    threadgroup float mod[8];
    int n = p.bw * p.bh;
    int schritt = max(1, n / 2048);
    Kam alt = kam[p.dir * 6 + 4];
    if (tid < 66) {
        float2 c;
        if (tid < 64) { int idx = min(n - 1, int((uint(tid) * uint(n)) / 64u + uint(n / 128))); c = f.read(uint2(idx % p.bw, idx / p.bw)).xy; }
        else if (tid == 64) c = alt.gueltig > 0.5 ? float2(alt.a0, alt.b0) : float2(0.0);
        else c = float2(0.0);
        float sup = 0.0, tol = 2.0 + 0.05 * length(c);
        for (int i = 0; i < n; i += schritt) {
            float4 q = f.read(uint2(i % p.bw, i / p.bw));
            if (length(q.xy - c) < tol) sup += gl(0.003, 0.015, q.w) + 0.05;
        }
        kand[tid * 3] = c.x; kand[tid * 3 + 1] = c.y; kand[tid * 3 + 2] = sup;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (tid == 0) {
        int bi = 0; for (int i = 1; i < 66; ++i) if (kand[i * 3 + 2] > kand[bi * 3 + 2]) bi = i;
        mod[0] = kand[bi * 3]; mod[1] = 0; mod[2] = 0; mod[3] = kand[bi * 3 + 1]; mod[4] = 0; mod[5] = 0; mod[6] = 4.0; mod[7] = 0;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (int it = 0; it < 5; ++it) {
        float s[14];
        for (int k = 0; k < 14; ++k) s[k] = 0.0;
        float a0 = mod[0], a1 = mod[1], a2 = mod[2], b0 = mod[3], b1 = mod[4], b2 = mod[5], sk = mod[6];
        for (int i = int(tid); i < n; i += 256) {
            int bx = i % p.bw, by = i / p.bw;
            float x = ((float(bx) + 0.5) * p.block) / p.W - 0.5, y = ((float(by) + 0.5) * p.block) / p.H - 0.5;
            float4 q = f.read(uint2(bx, by));
            float2 m = float2(a0 + a1 * x + a2 * y, b0 + b1 * x + b2 * y);
            float r = length(q.xy - m);
            float c = max(2.0, 2.5 * sk) + 0.06 * length(m);
            float u = r / c, wr = u < 1.0 ? (1.0 - u * u) * (1.0 - u * u) : 0.0;
            float wt = gl(0.003, 0.015, q.w) + 0.02;
            float w = wt * wr;
            s[0] += w; s[1] += w * x; s[2] += w * y; s[3] += w * x * x; s[4] += w * x * y; s[5] += w * y * y;
            s[6] += w * q.x; s[7] += w * x * q.x; s[8] += w * y * q.x; s[9] += w * q.y; s[10] += w * x * q.y; s[11] += w * y * q.y;
            s[12] += w * r; s[13] += wt;
        }
        for (int k = 0; k < 14; ++k) red[tid * 14 + k] = s[k];
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint st = 128; st > 0; st >>= 1) {
            if (tid < st) for (int k = 0; k < 14; ++k) red[tid * 14 + k] += red[(tid + st) * 14 + k];
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }
        if (tid == 0) {
            float S = red[0], Sx = red[1], Sy = red[2], Sxx = red[3] + 1e-3 * S, Sxy = red[4], Syy = red[5] + 1e-3 * S;
            if (S > 1e-3) {
                // 3x3 symmetrisch lösen (Cramer)
                float m00 = S, m01 = Sx, m02 = Sy, m11 = Sxx, m12 = Sxy, m22 = Syy;
                float det = m00 * (m11 * m22 - m12 * m12) - m01 * (m01 * m22 - m12 * m02) + m02 * (m01 * m12 - m11 * m02);
                if (abs(det) > 1e-9) {
                    float i00 = (m11 * m22 - m12 * m12) / det, i01 = (m02 * m12 - m01 * m22) / det, i02 = (m01 * m12 - m02 * m11) / det;
                    float i11 = (m00 * m22 - m02 * m02) / det, i12 = (m01 * m02 - m00 * m12) / det, i22 = (m00 * m11 - m01 * m01) / det;
                    float rx0 = red[6], rx1 = red[7], rx2 = red[8], ry0 = red[9], ry1 = red[10], ry2 = red[11];
                    mod[0] = i00 * rx0 + i01 * rx1 + i02 * rx2; mod[1] = i01 * rx0 + i11 * rx1 + i12 * rx2; mod[2] = i02 * rx0 + i12 * rx1 + i22 * rx2;
                    mod[3] = i00 * ry0 + i01 * ry1 + i02 * ry2; mod[4] = i01 * ry0 + i11 * ry1 + i12 * ry2; mod[5] = i02 * ry0 + i12 * ry1 + i22 * ry2;
                }
                mod[6] = max(0.5, red[12] / S);
            }
            mod[7] = red[13] > 0.0 ? S / red[13] : 0.0;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0) {
        Kam k; k.a0 = mod[0]; k.a1 = mod[1]; k.a2 = mod[2]; k.b0 = mod[3]; k.b1 = mod[4]; k.b2 = mod[5];
        k.guete = mod[7]; k.gueltig = mod[7] > 0.1 ? 1.0 : 0.0;
        kam[p.dir * 6 + p.slotAus] = k;
        if (p.auchZeit != 0) kam[p.dir * 6 + 4] = k;
    }
}

// ---------- Hin-/Rückprobe, Reparatur ----------
struct PP { int bw; int bh; float block; float f; float W; float H; int dir; };
kernel void v2Pruefen(texture2d<float, access::read> fe [[texture(0)]], texture2d<float, access::read> ge [[texture(1)]],
                      texture2d<float, access::write> aus [[texture(2)]], constant PP& p [[buffer(0)]],
                      device atomic_uint* zaehl [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
    if (int(g.x) >= p.bw || int(g.y) >= p.bh) return;
    float4 q = fe.read(g); float2 v = q.xy;
    float2 pos = (float2(g) + 0.5) * p.block + v;
    bool raus = pos.x < 0.0 || pos.y < 0.0 || pos.x > p.W || pos.y > p.H;
    int2 c = int2(floor(pos / p.block - 0.5));
    float e = 1e9;
    for (int k = 0; k < 4; ++k) {
        int2 cc = clamp(c + int2(k & 1, k >> 1), int2(0), int2(p.bw - 1, p.bh - 1));
        e = min(e, length(v + ge.read(uint2(cc)).xy));
    }
    float rel = raus ? 0.5 : 1.0 - gl(1.0 * p.f, 3.0 * p.f + 0.1 * length(v), e);
    rel *= 1.0 - 0.5 * gl(0.04, 0.10, q.z);
    aus.write(float4(v, rel, q.w), g);
    if (p.dir == 0) {
        atomic_fetch_add_explicit(&zaehl[0], 1u, memory_order_relaxed);
        if (q.z > 0.07 && q.w > 0.01) atomic_fetch_add_explicit(&zaehl[1], 1u, memory_order_relaxed);
    }
}
#define PROBE2(V, PEN) { float2 _v = (V); float _c = sad8(LA, LB, b0, _v / p.skala, p.lw, p.lh) + (PEN); if (_c < best) { best = _c; bv = _v; } }
kernel void v2Reparieren(texture2d<float, access::read> LA [[texture(0)]], texture2d<float> LB [[texture(1)]],
                         texture2d<float, access::read> ein [[texture(2)]], texture2d<float, access::write> aus [[texture(4)]],
                         constant SP& p [[buffer(0)]], device const Kam* kam [[buffer(1)]],
                         uint2 g [[thread_position_in_grid]]) {
    if (int(g.x) >= p.bw || int(g.y) >= p.bh) return;
    int2 b = int2(g), b0 = b * 8;
    float4 q = ein.read(g);
    float2 mitteV = (float2(b0) + 4.0) * p.skala;
    Kam k = kam[p.dir * 6];
    float2 cam = k.gueltig > 0.5 ? kamV(k, mitteV, float2(p.W, p.H)) : q.xy;
    float best = 1e9; float2 bv = q.xy;
    if (q.z >= 0.5) {
        // schwacher Median: nur ersetzen, wenn der Median mindestens so gut passt (dünne Strukturen bleiben)
        float2 n9[9];
        for (int i = 0; i < 9; ++i) n9[i] = ein.read(uint2(clamp(b + int2(i % 3 - 1, i / 3 - 1), int2(0), int2(p.bw - 1, p.bh - 1)))).xy;
        float2 m = vmed(n9, 9);
        if (length(m - q.xy) > 1.5 * p.skala) {
            float eo = sad8(LA, LB, b0, q.xy / p.skala, p.lw, p.lh), em = sad8(LA, LB, b0, m / p.skala, p.lw, p.lh);
            if (em <= eo + 0.002) bv = m;
        }
        aus.write(float4(bv, q.z, q.w), g);
        return;
    }
    // unstimmig: aus verlässlichen Nachbarn (5x5) neu füllen, Hintergrund (nahe der Kamera) bevorzugt
    PROBE2(q.xy, 0.004 * length(q.xy - cam) / p.skala + 0.004)
    if (k.gueltig > 0.5) PROBE2(cam, 0.0)
    for (int dy = -2; dy <= 2; ++dy) for (int dx = -2; dx <= 2; ++dx) {
        if (dx == 0 && dy == 0) continue;
        float4 n = ein.read(uint2(clamp(b + int2(dx, dy), int2(0), int2(p.bw - 1, p.bh - 1))));
        if (n.z < 0.5) continue;
        PROBE2(n.xy, 0.004 * length(n.xy - cam) / p.skala)
    }
    aus.write(float4(bv, q.z, q.w), g);
}

// ---------- Je Pixel (P): kantengeführte Wahl unter Blockvektoren + Feinsuche ----------
struct FP { int pw; int ph; int bw; int bh; float f; float W; float H; int dir; float lamD; float lamNull; float lamLok; };
inline float fenster(texture2d<float> LB, thread float* la, thread float* w, int2 pi, float2 vP, int pw, int ph) {
    float s = 0.0, sw = 0.0;
    for (int k = 0; k < 9; ++k) {
        float2 q = float2(pi + int2(k % 3 - 1, k / 3 - 1)) + 0.5 + vP;
        float d = (q.x < 0.0 || q.y < 0.0 || q.x > float(pw) || q.y > float(ph)) ? 0.05 : abs(la[k] - LB.sample(sLin, q).r);
        s += w[k] * d; sw += w[k];
    }
    return s / sw;
}
#define PROBE3(V, PEN, REL) { float2 _v = (V); float _c = fenster(LB, la, w, pi, _v / p.f, p.pw, p.ph) + (PEN); if (_c < best) { best = _c; bv = _v; brel = (REL); } }
kernel void v2PixelFein(texture2d<float, access::read> LA [[texture(0)]], texture2d<float> LB [[texture(1)]],
                        texture2d<float, access::read> feld [[texture(2)]], texture2d<float, access::write> aus [[texture(3)]],
                        constant FP& p [[buffer(0)]], device const Kam* kam [[buffer(1)]],
                        uint2 g [[thread_position_in_grid]]) {
    if (int(g.x) >= p.pw || int(g.y) >= p.ph) return;
    int2 pi = int2(g);
    float la[9], w[9];
    float l0 = LA.read(g).r, kontrast = 0.0;
    for (int k = 0; k < 9; ++k) {
        int2 q = clamp(pi + int2(k % 3 - 1, k / 3 - 1), int2(0), int2(p.pw - 1, p.ph - 1));
        la[k] = LA.read(uint2(q)).r;
        float d = (la[k] - l0) / 0.03;
        w[k] = exp(-d * d) * (k == 4 ? 2.0 : 1.0);
        kontrast = max(kontrast, abs(la[k] - l0));
    }
    float best = 1e9, brel = 0.5; float2 bv = 0.0;
    int2 bb = pi / 8;
    float2 pos = float2(pi) + 0.5;
    for (int k = 0; k < 9; ++k) {
        int2 c = clamp(bb + int2(k % 3 - 1, k / 3 - 1), int2(0), int2(p.bw - 1, p.bh - 1));
        float4 q = feld.read(uint2(c));
        float dist = length(pos - (float2(c) * 8.0 + 4.0)) / 8.0;
        PROBE3(q.xy, p.lamD * dist + 0.008 * (1.0 - q.z), q.z)
    }
    Kam km = kam[p.dir * 6];
    if (km.gueltig > 0.5) PROBE3(kamV(km, pos * p.f, float2(p.W, p.H)), p.lamD * 0.8, 0.6)
    // Null-Vektor (HUD, Stillstand): gewinnt bei kleiner Differenz an einer kontrastreichen Stelle leichter
    bool still = abs(LB.read(g).r - l0) < 2.0 / 255.0 && kontrast > 0.06;
    PROBE3(float2(0.0), still ? 0.0 : p.lamNull, 0.6)
    float2 c = bv;
    for (int k = 0; k < 9; ++k) { if (k == 4) continue; PROBE3(c + float2(k % 3 - 1, k / 3 - 1) * p.f, p.lamLok, brel) }
    c = bv;
    for (int k = 0; k < 9; ++k) { if (k == 4) continue; PROBE3(c + float2(k % 3 - 1, k / 3 - 1) * 0.5 * p.f, p.lamLok * 0.5, brel) }
    float roh = fenster(LB, la, w, pi, bv / p.f, p.pw, p.ph);
    // Eindeutigkeit: wie viel schlechter passt die Kamerabewegung (bzw. Null)? Auf glatten Flächen (Himmel) ≈ 0 → der Vektor
    // ist beliebig und darf beim Werfen nicht gegen Strukturiertes gewinnen
    float2 vr = km.gueltig > 0.5 ? kamV(km, pos * p.f, float2(p.W, p.H)) : float2(0.0);
    float alt = min(fenster(LB, la, w, pi, vr / p.f, p.pw, p.ph), min(fenster(LB, la, w, pi, (bv + float2(3.0 * p.f, 0)) / p.f, p.pw, p.ph),
                                                                       fenster(LB, la, w, pi, (bv + float2(0, 3.0 * p.f)) / p.f, p.pw, p.ph)));
    float konf = gl(0.003, 0.03, alt - roh);
    aus.write(float4(bv, roh, konf), g);
}

// Kantenerhaltendes Glätten je Pixel (gleiche Helligkeit in A, ähnliche Bewegung, guter Treffer): ein starres Objekt
// (Mast) bekommt EINE Bewegung statt Stufen an Blockgrenzen; Hintergrund mischt sich nicht hinein
struct GP { int pw; int ph; float f; float sigL; float sigV; int schritt; };
kernel void v2PixGlatt(texture2d<float, access::read> ein [[texture(0)]], texture2d<float, access::read> LA [[texture(1)]],
                       texture2d<float, access::write> aus [[texture(2)]], constant GP& p [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    if (int(g.x) >= p.pw || int(g.y) >= p.ph) return;
    float4 m = ein.read(g);
    float l0 = LA.read(g).r;
    float2 s = 0.0; float sw = 0.0;
    for (int j = -3; j <= 3; ++j) for (int i = -3; i <= 3; ++i) {
        int2 c = clamp(int2(g) + int2(i, j) * p.schritt, int2(0), int2(p.pw - 1, p.ph - 1));
        float4 q = ein.read(uint2(c));
        float dl = (LA.read(uint2(c)).r - l0) / p.sigL;
        float2 dv = (q.xy - m.xy) / (p.sigV * p.f);
        float w = exp(-dl * dl - dot(dv, dv)) * (1.0 - 0.8 * gl(0.03, 0.08, q.z));
        s += w * q.xy; sw += w;
    }
    aus.write(float4(s / max(sw, 1e-6), m.z, m.w), g);
}

// ---------- Szenenwechsel: Histogramme + unerklärte Blöcke ----------
kernel void v2Hist(texture2d<float, access::read> L [[texture(0)]], device atomic_uint* h [[buffer(0)]],
                   uint2 g [[thread_position_in_grid]], uint li [[thread_index_in_threadgroup]]) {
    threadgroup atomic_uint lok[32];
    if (li < 32) atomic_store_explicit(&lok[li], 0u, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (g.x < L.get_width() && g.y < L.get_height()) {
        uint bin = min(31u, uint(saturate(L.read(g).r) * 32.0));
        atomic_fetch_add_explicit(&lok[bin], 1u, memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (li < 32) { uint v = atomic_load_explicit(&lok[li], memory_order_relaxed); if (v > 0u) atomic_fetch_add_explicit(&h[li], v, memory_order_relaxed); }
}
kernel void v2Null(device uint* a [[buffer(0)]], constant uint& n [[buffer(1)]], uint g [[thread_position_in_grid]]) { if (g < n) a[g] = 0u; }
// status: [0] Schnitt (1 = ja); Histogramm A (32) + B (32) ab h[0], Zähler (alle, schlecht) in z
kernel void v2Schnitt(device const uint* hA [[buffer(0)]], device const uint* hB [[buffer(1)]], device const uint* z [[buffer(2)]],
                      device uint* status [[buffer(3)]], uint g [[thread_position_in_grid]]) {
    if (g != 0) return;
    float na = 0.0, nb = 0.0, d = 0.0;
    for (int i = 0; i < 32; ++i) { na += float(hA[i]); nb += float(hB[i]); }
    for (int i = 0; i < 32; ++i) d += abs(float(hA[i]) / max(na, 1.0) - float(hB[i]) / max(nb, 1.0));
    float schlecht = float(z[1]) / max(float(z[0]), 1.0);
    status[0] = ((d * 0.5 > 0.45 && schlecht > 0.35) || schlecht > 0.6) ? 1u : 0u;
}

// ---------- Je Phase: Vektoren auf t werfen, auflösen, Löcher füllen ----------
struct TP { int pw; int ph; float f; float t; float W; float H; int dir; };
inline float kontrast3(texture2d<float, access::read> L, int2 c, int w, int h) {
    float l0 = L.read(uint2(clamp(c, int2(0), int2(w - 1, h - 1)))).r, k = 0.0;
    for (int i = 0; i < 9; ++i) k = max(k, abs(L.read(uint2(clamp(c + int2(i % 3 - 1, i / 3 - 1), int2(0), int2(w - 1, h - 1)))).r - l0));
    return k;
}
kernel void v2Splat(texture2d<float, access::read> pix [[texture(0)]], texture2d<float, access::read> LQ [[texture(1)]], device atomic_uint* keys [[buffer(0)]],
                    constant TP& p [[buffer(1)]], device const Kam* kam [[buffer(2)]], uint2 g [[thread_position_in_grid]]) {
    if (int(g.x) >= p.pw || int(g.y) >= p.ph) return;
    float4 q = pix.read(g); float2 v = q.xy;
    float s = p.dir == 0 ? p.t : 1.0 - p.t;
    float2 pos = float2(g) + 0.5 + s * v / p.f;
    Kam k = kam[p.dir * 6];
    float2 cv = k.gueltig > 0.5 ? kamV(k, (float2(g) + 0.5) * p.f, float2(p.W, p.H)) : float2(0.0);
    float dev = max(0.0, length(v - cv) - 1.0 * p.f);
    float pr = dev / (dev + 24.0 + 0.25 * length(cv));
    pr *= 1.0 - 0.6 * gl(0.04, 0.10, q.z);
    // Beleg: Vektoren aus strukturlosen Flächen (Himmel) passen überall – sie verlieren gegen eindeutige (Mast, Kabel)
    pr *= 0.15 + 0.85 * q.w;
    uint key = (uint(1.0 + pr * 1022.0) << 22) | (uint(int(g.y) * p.pw + int(g.x)) & 0x3FFFFFu);
    int2 i0 = int2(floor(pos - 0.5));
    for (int kk = 0; kk < 4; ++kk) {
        int2 c = i0 + int2(kk & 1, kk >> 1);
        if (c.x < 0 || c.y < 0 || c.x >= p.pw || c.y >= p.ph) continue;
        atomic_fetch_max_explicit(&keys[c.y * p.pw + c.x], key, memory_order_relaxed);
    }
}
kernel void v2Aufloesen(device const uint* kA [[buffer(0)]], device const uint* kB [[buffer(1)]], constant TP& p [[buffer(2)]],
                        texture2d<float, access::read> pixF [[texture(0)]], texture2d<float, access::read> pixK [[texture(1)]],
                        texture2d<float, access::write> tA [[texture(2)]], texture2d<float, access::write> tB [[texture(3)]],
                        uint2 g [[thread_position_in_grid]]) {
    if (int(g.x) >= p.pw || int(g.y) >= p.ph) return;
    uint i = g.y * uint(p.pw) + g.x;
    uint a = kA[i], b = kB[i];
    if (a != 0u) { uint s = a & 0x3FFFFFu; tA.write(float4(pixF.read(uint2(s % uint(p.pw), s / uint(p.pw))).xy, float((a >> 22) - 1u) / 1022.0, 1.0), g); }
    else tA.write(float4(0.0), g);
    if (b != 0u) { uint s = b & 0x3FFFFFu; tB.write(float4(-pixK.read(uint2(s % uint(p.pw), s / uint(p.pw))).xy, float((b >> 22) - 1u) / 1022.0, 1.0), g); }
    else tB.write(float4(0.0), g);
}
// Mip hoch: unter getroffenen Kindern den Hintergrund (kleinster Vorrang) behalten
kernel void v2MipHoch(texture2d<float, access::read> q [[texture(0)]], texture2d<float, access::write> z [[texture(1)]],
                      uint2 g [[thread_position_in_grid]]) {
    if (g.x >= z.get_width() || g.y >= z.get_height()) return;
    int W = int(q.get_width()) - 1, H = int(q.get_height()) - 1;
    float4 best = float4(0.0); float bp = 2.0;
    for (int k = 0; k < 4; ++k) {
        float4 c = q.read(uint2(min(int(g.x) * 2 + (k & 1), W), min(int(g.y) * 2 + (k >> 1), H)));
        if (c.w > 0.0 && c.z < bp) { bp = c.z; best = c; }
    }
    z.write(best, g);
}

// ---------- Entscheidung je P-Pixel: Vektor zur Zeit t + Sichtbarkeit in A/B ----------
struct EP { int pw; int ph; float f; float t; float W; float H; float beleg; float hier; };
inline float4 ziehe(int2 g, texture2d<float, access::read> m1, texture2d<float, access::read> m2,
                    texture2d<float, access::read> m3, texture2d<float, access::read> m4) {
    float4 q = m1.read(uint2(min(g >> 1, int2(m1.get_width() - 1, m1.get_height() - 1)))); if (q.w > 0.0) return q;
    q = m2.read(uint2(min(g >> 2, int2(m2.get_width() - 1, m2.get_height() - 1)))); if (q.w > 0.0) return q;
    q = m3.read(uint2(min(g >> 3, int2(m3.get_width() - 1, m3.get_height() - 1)))); if (q.w > 0.0) return q;
    q = m4.read(uint2(min(g >> 4, int2(m4.get_width() - 1, m4.get_height() - 1)))); return q;
}
inline float kontrastS(texture2d<float> L, float2 q) {
    float l0 = L.sample(sLin, q).r;
    return max(max(abs(L.sample(sLin, q + float2(1.5, 0)).r - l0), abs(L.sample(sLin, q - float2(1.5, 0)).r - l0)),
               max(abs(L.sample(sLin, q + float2(0, 1.5)).r - l0), abs(L.sample(sLin, q - float2(0, 1.5)).r - l0)));
}
kernel void v2Entscheiden(texture2d<float> LA [[texture(0)]], texture2d<float> LB [[texture(1)]],
                          texture2d<float, access::read> pixF [[texture(2)]], texture2d<float, access::read> pixK [[texture(3)]],
                          texture2d<float, access::read> tA [[texture(4)]], texture2d<float, access::read> tB [[texture(5)]],
                          texture2d<float, access::read> a1 [[texture(6)]], texture2d<float, access::read> a2 [[texture(7)]],
                          texture2d<float, access::read> a3 [[texture(8)]], texture2d<float, access::read> a4 [[texture(9)]],
                          texture2d<float, access::read> b1 [[texture(10)]], texture2d<float, access::read> b2 [[texture(11)]],
                          texture2d<float, access::read> b3 [[texture(12)]], texture2d<float, access::read> b4 [[texture(13)]],
                          texture2d<float, access::write> vt [[texture(14)]],
                          constant EP& p [[buffer(0)]], device const Kam* kam [[buffer(1)]],
                          uint2 g [[thread_position_in_grid]]) {
    if (int(g.x) >= p.pw || int(g.y) >= p.ph) return;
    int2 gi = int2(g);
    float2 cv[12]; float cpen[12]; float cpr[12]; int n = 0;
    float4 qa = tA.read(g), qb = tB.read(g);
    if (qa.w > 0.0) { cv[n] = qa.xy; cpen[n] = -p.hier * qa.z; cpr[n] = qa.z; n++; }
    else { float4 f = ziehe(gi, a1, a2, a3, a4); if (f.w > 0.0) { cv[n] = f.xy; cpen[n] = 0.004; cpr[n] = 0.0; n++; } }
    if (qb.w > 0.0) { cv[n] = qb.xy; cpen[n] = -p.hier * qb.z; cpr[n] = qb.z; n++; }
    // beide Würfe hier mit derselben Bewegung: doppelter Beleg
    if (qa.w > 0.0 && qb.w > 0.0 && length(qa.xy - qb.xy) < 2.0 * p.f + 0.05 * length(qa.xy)) { cpen[0] -= p.hier * qb.z; cpen[1] -= p.hier * qa.z; }
    else { float4 f = ziehe(gi, b1, b2, b3, b4); if (f.w > 0.0) { cv[n] = f.xy; cpen[n] = 0.004; cpr[n] = 0.0; n++; } }
    for (int k = 0; k < 4; ++k) {
        int2 o = k == 0 ? int2(1, 0) : (k == 1 ? int2(-1, 0) : (k == 2 ? int2(0, 1) : int2(0, -1)));
        uint2 c = uint2(clamp(gi + o * 2, int2(0), int2(p.pw - 1, p.ph - 1)));
        float4 na = tA.read(c), nb = tB.read(c);
        if (na.w > 0.0) { cv[n] = na.xy; cpen[n] = 0.003 - 0.5 * p.hier * na.z; cpr[n] = na.z; n++; }
        if (nb.w > 0.0) { cv[n] = nb.xy; cpen[n] = 0.003 - 0.5 * p.hier * nb.z; cpr[n] = nb.z; n++; }
    }
    float2 pos = float2(g) + 0.5, gr = float2(p.W, p.H);
    Kam kf = kam[0], kk = kam[6];
    if (kf.gueltig > 0.5 && kk.gueltig > 0.5) { cv[n] = 0.5 * (kamV(kf, pos * p.f, gr) - kamV(kk, pos * p.f, gr)); cpen[n] = 0.006; cpr[n] = 0.0; n++; }
    else if (n == 0) { cv[n] = float2(0.0); cpen[n] = 0.0; cpr[n] = 0.0; n++; }
    float t = p.t;
    float best = 1e9; float4 erg = float4(0.0, 0.0, 1.0, 1.0);
    for (int i = 0; i < n; ++i) {
        float2 v = cv[i], vP = v / p.f;
        float2 pa = pos - t * vP, pb = pos + (1.0 - t) * vP;
        bool inA = pa.x >= 0.0 && pa.y >= 0.0 && pa.x <= float(p.pw) && pa.y <= float(p.ph);
        bool inB = pb.x >= 0.0 && pb.y >= 0.0 && pb.x <= float(p.pw) && pb.y <= float(p.ph);
        float eS = 0.0;
        if (inA && inB) {
            eS = abs(LA.sample(sLin, pa).r - LB.sample(sLin, pb).r) * 2.0;
            eS += abs(LA.sample(sLin, pa + float2(1, 0)).r - LB.sample(sLin, pb + float2(1, 0)).r);
            eS += abs(LA.sample(sLin, pa - float2(1, 0)).r - LB.sample(sLin, pb - float2(1, 0)).r);
            eS += abs(LA.sample(sLin, pa + float2(0, 1)).r - LB.sample(sLin, pb + float2(0, 1)).r);
            eS += abs(LA.sample(sLin, pa - float2(0, 1)).r - LB.sample(sLin, pb - float2(0, 1)).r);
            eS /= 6.0;
        }
        float t0 = 1.0 * p.f + 0.05 * length(v), t1 = 3.0 * p.f + 0.15 * length(v);
        float aA = 0.0, aB = 0.0;
        if (inA) { float2 fa = pixF.read(uint2(clamp(int2(floor(pa)), int2(0), int2(p.pw - 1, p.ph - 1)))).xy; aA = 1.0 - gl(t0, t1, length(fa - v)); }
        if (inB) { float2 fk = pixK.read(uint2(clamp(int2(floor(pb)), int2(0), int2(p.pw - 1, p.ph - 1)))).xy; aB = 1.0 - gl(t0, t1, length(-fk - v)); }
        // Farbgleichheit an beiden Enden ersetzt ein fehlendes Ja der anderen Seite (deren Feld kann bei Wiederholungen
        // auf ein Doppel zeigen); bei echter Verdeckung zeigt die andere Seite anderen Inhalt → bleibt einseitig
        if (inA && inB) {
            float foto = 1.0 - gl(0.015, 0.05, eS);
            float a2 = max(aA, aB * foto), b2 = max(aB, aA * foto);
            aA = a2; aB = b2;
        }
        float beide = aA * aB, eins = max(aA, aB);
        float s = beide * eS + (1.0 - beide) * (0.03 + 0.08 * (1.0 - eins)) + cpen[i];
        // Beleg: passt die Bewegung auf Struktur in A UND B (Kante des Masts), gewinnt sie gegen „passt auch“ auf glatter Fläche
        if (beide > 0.3 && inA && inB) {
            float k = min(kontrastS(LA, pa), kontrastS(LB, pb));
            s -= p.beleg * beide * gl(0.01, 0.06, k) * (1.0 - gl(0.01, 0.04, eS));
        }
        if (s < best) { best = s; erg = float4(v, aA, aB + (cpr[i] > 0.4 && beide > 0.5 ? 2.0 : 0.0)); }
    }
    vt.write(erg, g);
}

// Vektor-Median 3x3 der Entscheidung: einzelne umgekippte Pixel (Splitter) verschwinden, Kanten bleiben (echte Vektoren)
kernel void v2VtMedian(texture2d<float, access::read> ein [[texture(0)]], texture2d<float, access::write> aus [[texture(1)]],
                       uint2 g [[thread_position_in_grid]]) {
    int w = int(ein.get_width()), h = int(ein.get_height());
    if (int(g.x) >= w || int(g.y) >= h) return;
    float4 q[9];
    for (int k = 0; k < 9; ++k) q[k] = ein.read(uint2(clamp(int2(g) + int2(k % 3 - 1, k / 3 - 1), int2(0), int2(w - 1, h - 1))));
    int bi = 4; float bs = 1e30;
    for (int i = 0; i < 9; ++i) { float s = 0.0; for (int j = 0; j < 9; ++j) s += length(q[i].xy - q[j].xy); if (s < bs - 1e-4) { bs = s; bi = i; } }
    aus.write(q[bi], g);
}

// ---------- Volle Auflösung: rückwärts abtasten, weich mischen, HUD, Minikarte ----------
struct ZP { float W; float H; float f; float t; int pw; int ph; int hud; int hudFuell; int karteAn;
            float kx0; float ky0; float kx1; float ky1; float kRand; int zeige; int unruhe; int diag; int misch; float ruL; float ruMax; };
inline float3 farbe(texture2d<float> A, texture2d<float> B, float2 x, float2 v, float aA, float aB, float t, float2 gr, int unruhe,
                    float ruL, float ruMax, float fg, thread float& e) {
    float2 pa = x - t * v, pb = x + (1.0 - t) * v;
    bool inA = pa.x >= 0.0 && pa.y >= 0.0 && pa.x <= gr.x && pa.y <= gr.y;
    bool inB = pb.x >= 0.0 && pb.y >= 0.0 && pb.x <= gr.x && pb.y <= gr.y;
    float3 ca = A.sample(sLin, pa).rgb, cb = B.sample(sLin, pb).rgb;
    aA = inA ? aA : 0.0; aB = inB ? aB : 0.0;
    if (!inA && !inB) { aA = 1.0; aB = 1.0; }
    float wa = (1.0 - t) * (aA + 0.02), wb = t * (aB + 0.02);
    if (aA + aB < 0.15) { wa = 1.0 - t; wb = t; }
    float sicher = aA * aB;
    e = sicher > 0.3 ? maxKanal(abs(ca - cb)) : 0.03;
    // RUHE wie v1 (Nutzer: lieber weich als pixelig): Bewegungsunschärfe entlang v, Länge ∝ |v|, bei Unsicherheit länger
    float lv = length(v);
    float L = min(ruL * lv, ruMax) * (1.0 - 0.8 * fg);   // sicherer Vordergrund (Mast) bleibt scharf
    if (unruhe != 0) L = min(max(L, gl(0.08, 0.25, e) * sicher * min(0.3 * lv, 2.0 * ruMax)), 2.0 * ruMax);
    if (L > 0.75 && lv > 0.5) {
        float2 d = v / lv * L;
        float3 sa = ca, sb = cb;
        for (int i = 0; i < 4; ++i) {
            float2 o = d * ((float(i) + 0.5) / 4.0 - 0.5) * 1.0;
            float2 o2 = d * (float(i) / 4.0 - 0.375);
            sa += A.sample(sLin, pa + (i < 2 ? o : o2)).rgb; sb += B.sample(sLin, pb + (i < 2 ? o : o2)).rgb;
        }
        ca = sa / 5.0; cb = sb / 5.0;
    }
    return (wa * ca + wb * cb) / (wa + wb);
}
kernel void v2Zeichnen(texture2d<float> A [[texture(0)]], texture2d<float> B [[texture(1)]],
                       texture2d<float> Ao [[texture(2)]], texture2d<float> Bo [[texture(3)]],
                       texture2d<float, access::read> vt [[texture(4)]],
                       texture2d<float> binA [[texture(5)]], texture2d<float> binB [[texture(6)]],
                       texture2d<float, access::write> ziel [[texture(7)]],
                       constant ZP& p [[buffer(0)]], device const uint* status [[buffer(1)]], device const Kam* kam [[buffer(2)]],
                       uint2 g [[thread_position_in_grid]]) {
    if (g.x >= ziel.get_width() || g.y >= ziel.get_height()) return;
    float t = p.t;
    if (p.zeige != 0) { ziel.write(float4(Bo.read(g).rgb, 1.0), g); return; }
    float2 gr = float2(p.W, p.H);
    if (status[0] != 0u) { ziel.write(float4(mix(Ao.read(g).rgb, Bo.read(g).rgb, t), 1.0), g); return; }
    float2 x = float2(g) + 0.5;
    float2 xP = x / p.f - 0.5;
    int2 i0 = int2(floor(xP)); float2 fr = xP - float2(i0);
    float4 V[4]; float be[4]; float fgk[4];
    for (int k = 0; k < 4; ++k) {
        int2 c = clamp(i0 + int2(k & 1, k >> 1), int2(0), int2(p.pw - 1, p.ph - 1));
        V[k] = vt.read(uint2(c));
        fgk[k] = V[k].w > 1.5 ? 1.0 : 0.0; V[k].w -= 2.0 * fgk[k];
        be[k] = ((k & 1) ? fr.x : 1.0 - fr.x) * ((k >> 1) ? fr.y : 1.0 - fr.y);
    }
    float spread = 0.0;
    for (int k = 1; k < 4; ++k) spread = max(spread, length(V[k].xy - V[0].xy));
    float3 c; float2 vSel;
    if (spread < 0.5 * p.f) {
        float4 m = V[0] * be[0] + V[1] * be[1] + V[2] * be[2] + V[3] * be[3];
        float e;
        c = farbe(A, B, x, m.xy, m.z, m.w, t, gr, p.unruhe, p.ruL, p.ruMax, 0.25 * (fgk[0] + fgk[1] + fgk[2] + fgk[3]), e);
        vSel = m.xy;
    } else {
        // Bewegungskante: alle 4 Kandidaten, weich nach Farbtreue und Nähe gemischt (kein harter Saum)
        float3 s = 0.0; float sw = 0.0, wbest = -1.0; vSel = V[0].xy;
        for (int k = 0; k < 4; ++k) {
            float e;
            float3 ck = farbe(A, B, x, V[k].xy, V[k].z, V[k].w, t, gr, p.unruhe, p.ruL, p.ruMax, fgk[k], e);
            float w;
            if (p.misch == 0) { float d = e / 0.04; w = (be[k] + 0.05) * exp(-d * d) + 1e-4 * be[k]; }
            else { float d = e / 0.25; w = be[k] * (0.3 + 0.7 * exp(-d * d)) + 1e-5; }
            s += w * ck; sw += w;
            if (w > wbest) { wbest = w; vSel = V[k].xy; }
        }
        c = s / max(sw, 1e-6);
    }
    // HUD wieder einsetzen (wie v1, PushOverlayCompose): genaue Maske (1,0) immer; feste Zone (0,75) nur, wo kein
    // Vordergrund (von der Kamera abweichende Bewegung) hindurchläuft
    if (p.hud != 0) {
        float binW = binB.read(g).r;
        if (binW > 0.5) {
            bool frei = false;
            // feste Zone: nur frei, wo ein sicherer Vordergrund (eindeutige, von der Kamera abweichende Bewegung, von beiden
            // Seiten bestätigt) hindurchläuft – nie in der Minikarte
            float2 u = x / gr;
            if (binW < 0.9 && !(u.y > 0.79 && u.x < 0.2)) frei = (fgk[0] + fgk[1] + fgk[2] + fgk[3]) >= 3.0 && length(vSel) > 2.0;
            if (!frei) {
                int w = int(p.W), h = int(p.H);
                float zaehl = 0.0, nenn = 0.0;
                for (int dy = -2; dy <= 2; ++dy) for (int dx = -2; dx <= 2; ++dx) {
                    int xx = int(g.x) + dx, yy = int(g.y) + dy;
                    if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
                    uint2 q = uint2(xx, yy);
                    if (binB.read(q).r < 0.5) continue;
                    float3 d = Ao.read(q).rgb - Bo.read(q).rgb, df = A.read(q).rgb - B.read(q).rgb;
                    zaehl += dot(d, df); nenn += dot(df, df);
                }
                float m = p.hudFuell != 0 ? clamp(zaehl / (nenn + 1e-4), 0.0, 1.0) : 0.0;
                float3 a0 = A.read(g).rgb, b0 = B.read(g).rgb;
                c = mix(Ao.read(g).rgb, Bo.read(g).rgb, t) + m * (c - mix(a0, b0, t));
            }
        }
    }
    if (p.diag == 1) { float4 q = vt.read(uint2(min(int2(xP + 0.5), int2(p.pw - 1, p.ph - 1)))); c = float3(0.5 + q.x / 160.0, 0.5 + q.y / 160.0, 0.0) * 0.8 + 0.2 * float3(q.z, q.w, q.z * q.w); }
    if (p.diag == 2) { float4 q = vt.read(uint2(min(int2(xP + 0.5), int2(p.pw - 1, p.ph - 1)))); c = float3(q.z, q.w, 0.0); }
    if (p.karteAn != 0) {
        float d = min(min(x.x - p.kx0, p.kx1 - x.x), min(x.y - p.ky0, p.ky1 - x.y));
        float gk = gl(-p.kRand, 0.0, d);
        if (gk > 0.0) c = mix(c, p.karteAn == 2 ? mix(Ao.read(g).rgb, Bo.read(g).rgb, t) : Ao.read(g).rgb, gk);
    }
    ziel.write(float4(c, 1.0), g);
}
"""

// Parameter-Strukturen (nur 4-Byte-Felder: gleiche Anordnung wie im Shader)
private struct SP2 { var lw: Int32 = 0, lh: Int32 = 0, bw: Int32 = 0, bh: Int32 = 0; var skala: Float = 1; var modus: Int32 = 0, radius: Int32 = 16; var lam: Float = 0.002
                     var zeitl: Int32 = 0, tbw: Int32 = 1, tbh: Int32 = 1; var tblock: Float = 16; var W: Float = 0, H: Float = 0
                     var dir: Int32 = 0, kamSlot: Int32 = 0, kamGrob: Int32 = 0, iter: Int32 = 0; var gegen: Int32 = 0; var gegenW: Float = 0 }
private struct KP2 { var bw: Int32, bh: Int32; var block: Float, W: Float, H: Float; var dir: Int32, slotAus: Int32, auchZeit: Int32 }
private struct PP2 { var bw: Int32, bh: Int32; var block: Float, f: Float, W: Float, H: Float; var dir: Int32 }
private struct FP2 { var pw: Int32, ph: Int32, bw: Int32, bh: Int32; var f: Float, W: Float, H: Float; var dir: Int32; var lamD: Float, lamNull: Float, lamLok: Float }
private struct TP2 { var pw: Int32, ph: Int32; var f: Float, t: Float, W: Float, H: Float; var dir: Int32 }
private struct GP2 { var pw: Int32, ph: Int32; var f: Float, sigL: Float, sigV: Float; var schritt: Int32 }
private struct EP2 { var pw: Int32, ph: Int32; var f: Float, t: Float, W: Float, H: Float; var beleg: Float; var hier: Float }
private struct ZP2 { var W: Float, H: Float, f: Float, t: Float; var pw: Int32, ph: Int32, hud: Int32, hudFuell: Int32, karteAn: Int32
                     var kx0: Float, ky0: Float, kx1: Float, ky1: Float, kRand: Float; var zeige: Int32, unruhe: Int32; var diag: Int32 = 0; var misch: Int32 = 1; var ruL: Float = 0; var ruMax: Float = 0 }

final class Zwischenbild2: ZwischenVerfahren, @unchecked Sendable {
    /// Auswahl in metalbild.swift: Standard v1; v2 über die Einstellung „builtinV2“ (defaults write local.zockfenster builtinV2 -bool YES)
    /// oder die Umgebung BYPASS_BUILTIN_V2=1 (wirkt beim nächsten Anlegen des Zwischenbilds)
    static var gewaehlt: Bool {
        if let e = ProcessInfo.processInfo.environment["BYPASS_BUILTIN_V2"] { return e == "1" }
        return ud.bool(forKey: "builtinV2")
    }
    // Prüfstand-Schalter (Umgebung), Standardwerte = App
    static let lam = Float(ProcessInfo.processInfo.environment["V2_LAM"] ?? "") ?? 0.002
    static let lamD = Float(ProcessInfo.processInfo.environment["V2_LAMD"] ?? "") ?? 0.003
    static let lamNull = Float(ProcessInfo.processInfo.environment["V2_NULL"] ?? "") ?? 0.004
    static let lamLok = Float(ProcessInfo.processInfo.environment["V2_LOK"] ?? "") ?? 0.0015
    static let gegenW = Float(ProcessInfo.processInfo.environment["V2_GEGEN"] ?? "") ?? 0.003
    static let beleg = Float(ProcessInfo.processInfo.environment["V2_BELEG"] ?? "") ?? 0.02
    static let pixGlatt = Float(ProcessInfo.processInfo.environment["V2_PG"] ?? "") ?? 4
    static let mischArt = Int(ProcessInfo.processInfo.environment["V2_MISCH"] ?? "") ?? 1
    static let hier = Float(ProcessInfo.processInfo.environment["V2_HIER"] ?? "") ?? 0.02
    static let vtMedian = (ProcessInfo.processInfo.environment["V2_VM"] ?? "1") != "0"
    static let ruL = Float(ProcessInfo.processInfo.environment["V2_RUL"] ?? "") ?? 0.6
    static let ruMax = Float(ProcessInfo.processInfo.environment["V2_RUMAX"] ?? "") ?? 20
    static let kamZweimal = (ProcessInfo.processInfo.environment["V2_KAM2"] ?? "1") != "0"
    static let ausbreiten = Int(ProcessInfo.processInfo.environment["V2_AUSB"] ?? "") ?? 2
    static let diag = Int32(ProcessInfo.processInfo.environment["V2_DIAG"] ?? "") ?? 0
    static let unruhe = (ProcessInfo.processInfo.environment["V2_UNRUHE"] ?? "1") != "0"
    private static let ebenen = 4

    private let device: MTLDevice
    private var pip: [String: MTLComputePipelineState] = [:]
    private let kam: MTLBuffer          // 2 Richtungen × 6 Plätze × Kam (8 float)
    private let zaehl: MTLBuffer        // [alle, schlecht]
    private let hist: MTLBuffer         // [Platz][32]
    private let status: MTLBuffer
    private let leer: MTLTexture

    var hudSchutz = true { didSet { if !hudSchutz { hudBilder = 0; hudVollFrisch = true } } }
    var qualitaet = 1
    var laufStufe = 0
    var minikarte = 0
    var bereit: Bool { paarBereit }

    // Größe
    private var breite = 0, hoehe = 0, fak = 2
    private var pw = 0, ph = 0
    private var lvl: [(w: Int, h: Int, bw: Int, bh: Int)] = []
    // Texturen
    private var rgbK: [MTLTexture] = [], fuell: [MTLTexture] = []
    private var hudZ: [MTLTexture] = [], hudMV: MTLTexture?, hudBin: [MTLTexture] = []
    private var lum: [[MTLTexture]] = []              // [Platz][Ebene]
    private var feld: [[[MTLTexture]]] = []           // [Richtung][Ebene][Pingpong]
    private var blockEnd: [MTLTexture] = [], blockTmp: [MTLTexture] = []
    private var vorig: [MTLTexture] = []              // [Wechsel] Vorwärtsfeld des letzten Paars (feinste Ebene)
    private var vorigWechsel = 0, vorigGueltig = false
    private var pix: [MTLTexture] = []                // [Richtung] je P-Pixel
    private var tA: [MTLTexture] = [], tB: [MTLTexture] = []   // [Mip 0…4]
    private var vt: MTLTexture?, pixTmp: MTLTexture?
    private var keyA: MTLBuffer?, keyB: MTLBuffer?

    // Zustand
    private var platzB = 0, hatBild = false, paarBereit = false
    private var hudBilder = 0, hudVollFrisch = true, hudZWechsel = 0
    private var iter: Int32 = 0

    init?(device: MTLDevice) {
        self.device = device
        guard let lib = try? device.makeLibrary(source: zwischenbild2Quelle, options: nil) else { return nil }
        for n in ["v2Kopie", "v2LumaP", "v2Halb", "hudZustandVoll", "hudMaskeVoll", "hudBinaer", "v2HudFuellen", "v2Suche", "v2Ausbreiten",
                  "v2Kamera", "v2Pruefen", "v2Reparieren", "v2PixelFein", "v2PixGlatt", "v2Hist", "v2Null", "v2Schnitt", "v2Splat", "v2Aufloesen",
                  "v2MipHoch", "v2Entscheiden", "v2Zeichnen", "v2VtMedian"] {
            guard let f = lib.makeFunction(name: n), let p = try? device.makeComputePipelineState(function: f) else { return nil }
            pip[n] = p
        }
        guard let k = device.makeBuffer(length: 2 * 6 * 32, options: .storageModeShared),
              let z = device.makeBuffer(length: 16, options: .storageModeShared),
              let h = device.makeBuffer(length: 2 * 32 * 4, options: .storageModeShared),
              let s = device.makeBuffer(length: 16, options: .storageModeShared) else { return nil }
        memset(k.contents(), 0, k.length); memset(z.contents(), 0, z.length); memset(h.contents(), 0, h.length); memset(s.contents(), 0, s.length)
        kam = k; zaehl = z; hist = h; status = s
        let ld = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 1, height: 1, mipmapped: false)
        ld.usage = [.shaderRead, .shaderWrite]; ld.storageMode = .private
        guard let l = device.makeTexture(descriptor: ld) else { return nil }
        leer = l
    }

    /// Fehlertext beim Übersetzen (nur Prüfstand)
    static func uebersetzungsFehler(_ d: MTLDevice) -> String? {
        do { _ = try d.makeLibrary(source: zwischenbild2Quelle, options: nil); return nil } catch { return "\(error)" }
    }

    /// Prüfstand: Kameramodelle [Richtung][Platz] (a0 a1 a2 b0 b1 b2 gültig güte)
    func kameraZumPruefen() -> [Float] { Array(UnsafeBufferPointer(start: kam.contents().assumingMemoryBound(to: Float.self), count: 96)) }
    func statusZumPruefen() -> [UInt32] { let z = zaehl.contents().assumingMemoryBound(to: UInt32.self); return [status.contents().assumingMemoryBound(to: UInt32.self)[0], z[0], z[1]] }

    func texturenZumPruefen() -> [String: MTLTexture] {
        var d: [String: MTLTexture] = [:]
        if let v = vt { d["vt"] = v }
        if pix.count == 2 { d["pixF"] = pix[0]; d["pixK"] = pix[1]; d["blockF"] = blockEnd[0]; d["blockK"] = blockEnd[1]; d["tA"] = tA[0]; d["tB"] = tB[0] }
        if lum.count == 2 { d["lumA"] = lum[paarBereit ? 1 - platzB : platzB][0]; d["lumB"] = lum[platzB][0] }
        if feld.count == 2 { for l in 0..<feld[0].count { d["feldF\(l)"] = feld[0][l][0]; d["feldK\(l)"] = feld[1][l][0] } }
        return d
    }

    func zuruecksetzen() {
        hatBild = false; paarBereit = false; vorigGueltig = false
        hudBilder = 0; hudVollFrisch = true
        // Kamera des letzten Paars (Platz 4) ungültig
        let p = kam.contents().assumingMemoryBound(to: Float.self)
        for d in 0..<2 { p[(d * 6 + 4) * 8 + 6] = 0 }
    }

    private func textur(_ fmt: MTLPixelFormat, _ w: Int, _ h: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: max(1, w), height: max(1, h), mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    private func anlegen(_ w: Int, _ h: Int) -> Bool {
        breite = 0; hoehe = 0
        zuruecksetzen()
        fak = w > 2560 ? 4 : 2
        pw = (w + fak - 1) / fak; ph = (h + fak - 1) / fak
        lvl = []
        var lw = pw, lh = ph
        for _ in 0..<Zwischenbild2.ebenen {
            lvl.append((lw, lh, (lw + 7) / 8, (lh + 7) / 8))
            lw = (lw + 1) / 2; lh = (lh + 1) / 2
        }
        let rgbFmt: MTLPixelFormat = w > 2560 ? .rgb10a2Unorm : .rgba16Float
        func t(_ f: MTLPixelFormat, _ a: Int, _ b: Int) -> MTLTexture? { textur(f, a, b) }
        var r: [MTLTexture] = [], fu: [MTLTexture] = [], hz: [MTLTexture] = [], hb: [MTLTexture] = []
        for _ in 0..<2 {
            guard let a = t(rgbFmt, w, h), let b = t(rgbFmt, w, h), let c = t(.rgba16Float, w, h), let d = t(.r8Unorm, w, h) else { return false }
            r.append(a); fu.append(b); hz.append(c); hb.append(d)
        }
        guard let mv = t(.r8Unorm, w, h) else { return false }
        var lu: [[MTLTexture]] = []
        for _ in 0..<2 {
            var e: [MTLTexture] = []
            for l in lvl { guard let x = t(.r16Float, l.w, l.h) else { return false }; e.append(x) }
            lu.append(e)
        }
        var fe: [[[MTLTexture]]] = []
        for _ in 0..<2 {
            var proE: [[MTLTexture]] = []
            for l in lvl { guard let a = t(.rgba32Float, l.bw, l.bh), let b = t(.rgba32Float, l.bw, l.bh) else { return false }; proE.append([a, b]) }
            fe.append(proE)
        }
        let f0 = lvl[0]
        var be: [MTLTexture] = [], bt: [MTLTexture] = [], vo: [MTLTexture] = [], px: [MTLTexture] = []
        for _ in 0..<2 {
            guard let a = t(.rgba32Float, f0.bw, f0.bh), let b = t(.rgba32Float, f0.bw, f0.bh), let c = t(.rgba32Float, f0.bw, f0.bh),
                  let d = t(.rgba32Float, pw, ph) else { return false }
            be.append(a); bt.append(b); vo.append(c); px.append(d)
        }
        var ta: [MTLTexture] = [], tb: [MTLTexture] = []
        var mw = pw, mh = ph
        for _ in 0...4 {
            guard let a = t(.rgba32Float, mw, mh), let b = t(.rgba32Float, mw, mh) else { return false }
            ta.append(a); tb.append(b)
            mw = (mw + 1) / 2; mh = (mh + 1) / 2
        }
        guard let v = t(.rgba32Float, pw, ph), let ptmp = t(.rgba32Float, pw, ph),
              let ka = device.makeBuffer(length: pw * ph * 4, options: .storageModePrivate),
              let kb = device.makeBuffer(length: pw * ph * 4, options: .storageModePrivate) else { return false }
        rgbK = r; fuell = fu; hudZ = hz; hudBin = hb; hudMV = mv; lum = lu; feld = fe
        blockEnd = be; blockTmp = bt; vorig = vo; pix = px; tA = ta; tB = tb; vt = v; pixTmp = ptmp; keyA = ka; keyB = kb
        breite = w; hoehe = h
        return true
    }

    private func disp(_ enc: MTLComputeCommandEncoder, _ name: String, _ w: Int, _ h: Int, tg: Int = 16) {
        let p = pip[name]!
        enc.setComputePipelineState(p)
        enc.dispatchThreads(MTLSize(width: max(1, w), height: max(1, h), depth: 1), threadsPerThreadgroup: MTLSize(width: tg, height: tg, depth: 1))
    }
    private func nullen(_ enc: MTLComputeCommandEncoder, _ b: MTLBuffer, _ n: Int, offset: Int = 0) {
        var nn = UInt32(n)
        enc.setComputePipelineState(pip["v2Null"]!)
        enc.setBuffer(b, offset: offset, index: 0); enc.setBytes(&nn, length: 4, index: 1)
        enc.dispatchThreads(MTLSize(width: n, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
    }

    func neuesBild(luma: MTLTexture, rgb: MTLTexture, in cb: MTLCommandBuffer) {
        let w = rgb.width, h = rgb.height
        guard w >= 64, h >= 64 else { return }
        if w != breite || h != hoehe { guard anlegen(w, h) else { return } }
        let platzA = platzB
        let neu = hatBild ? 1 - platzB : 0
        let paar = hatBild
        let W = Float(w), H = Float(h), f = Float(fak)

        if rgbK[neu].pixelFormat == rgb.pixelFormat, let bl = cb.makeBlitCommandEncoder() {
            bl.copy(from: rgb, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                    to: rgbK[neu], destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
            bl.endEncoding()
        }
        guard let enc = cb.makeComputeCommandEncoder() else { return }
        if rgbK[neu].pixelFormat != rgb.pixelFormat {
            enc.setTexture(rgb, index: 0); enc.setTexture(rgbK[neu], index: 1); disp(enc, "v2Kopie", w, h)
        }
        // HUD-Schutz (wie v1): Zustand → Maske → binär → HUD herausfüllen
        var hudAn = false
        if hudSchutz, let mv = hudMV {
            var erstes: Int32 = (hudVollFrisch || !paar) ? 1 : -1
            let alt = hudZWechsel, nu = 1 - hudZWechsel
            enc.setTexture(rgbK[neu], index: 0); enc.setTexture(paar ? rgbK[platzA] : rgbK[neu], index: 1)
            enc.setTexture(hudZ[alt], index: 2); enc.setTexture(hudZ[nu], index: 3)
            enc.setBytes(&erstes, length: 4, index: 0)
            disp(enc, "hudZustandVoll", w, h)
            let seite = Float(400 * h) / 2160
            var mitte = SIMD4<Float>(W / 2 - seite / 2, H / 2 - seite / 2, W / 2 + seite / 2, H / 2 + seite / 2)
            enc.setTexture(hudZ[nu], index: 0); enc.setTexture(mv, index: 1)
            enc.setBytes(&mitte, length: 16, index: 0)
            disp(enc, "hudMaskeVoll", w, h)
            var bp = (Int32(0), Int32(1), Int32(max(1, 2 * h / 2160)))
            enc.setTexture(mv, index: 0); enc.setTexture(hudBin[neu], index: 1)
            enc.setTexture(rgbK[neu], index: 2); enc.setTexture(paar ? rgbK[platzA] : rgbK[neu], index: 3)
            enc.setBytes(&bp, length: 12, index: 0)
            disp(enc, "hudBinaer", w, h)
            var reich = Int32(max(4, min(32, Int((24.0 * Double(h) / 2160).rounded()))))
            enc.setTexture(rgbK[neu], index: 0); enc.setTexture(hudBin[neu], index: 1); enc.setTexture(fuell[neu], index: 2)
            enc.setBytes(&reich, length: 4, index: 0)
            disp(enc, "v2HudFuellen", w, h)
            hudZWechsel = nu
            hudBilder = erstes != 1 ? hudBilder + 1 : 1
            hudVollFrisch = false
            hudAn = true
            // A mit der Maske von B neu füllen (beide Seiten des Paars HUD-frei mit derselben Maske)
            if paar && hudBilder >= 2 {
                enc.setTexture(rgbK[platzA], index: 0); enc.setTexture(hudBin[neu], index: 1); enc.setTexture(fuell[platzA], index: 2)
                enc.setBytes(&reich, length: 4, index: 0)
                disp(enc, "v2HudFuellen", w, h)
            }
        } else { hudBilder = 0 }
        // Luma-Pyramide (P … P/8) aus der HUD-freien Kopie; A neu, wenn es eben neu gefüllt wurde
        var fk = Int32(fak)
        let neuLuma = paar && hudAn && hudBilder >= 2 ? [platzA, neu] : [neu]
        for s in neuLuma {
            enc.setTexture(hudAn ? fuell[s] : rgbK[s], index: 0); enc.setTexture(lum[s][0], index: 1)
            enc.setBytes(&fk, length: 4, index: 0)
            disp(enc, "v2LumaP", pw, ph)
            for l in 1..<lvl.count {
                enc.setTexture(lum[s][l - 1], index: 0); enc.setTexture(lum[s][l], index: 1)
                disp(enc, "v2Halb", lvl[l].w, lvl[l].h)
            }
        }
        if paar {
            iter &+= 1
            let kamB = kam
            // Szenenwechsel-Zähler und Histogramme
            nullen(enc, zaehl, 4); nullen(enc, hist, 64)
            for (i, s) in [platzA, neu].enumerated() {
                enc.setTexture(lum[s][1], index: 0); enc.setBuffer(hist, offset: i * 128, index: 0)
                disp(enc, "v2Hist", lvl[1].w, lvl[1].h)
            }
            // grob → fein, beide Richtungen
            let vo = vorig[vorigWechsel]
            for l in stride(from: lvl.count - 1, through: 0, by: -1) {
                let L = lvl[l]
                let skala = f * Float(1 << l)
                for d in 0..<2 {
                    let la = lum[d == 0 ? platzA : neu][l], lb = lum[d == 0 ? neu : platzA][l]
                    var sp = SP2()
                    sp.lw = Int32(L.w); sp.lh = Int32(L.h); sp.bw = Int32(L.bw); sp.bh = Int32(L.bh); sp.skala = skala
                    sp.modus = l == lvl.count - 1 ? 0 : (l == lvl.count - 2 ? 2 : 1); sp.radius = 16; sp.lam = Zwischenbild2.lam
                    sp.zeitl = vorigGueltig ? 1 : 0; sp.tbw = Int32(lvl[0].bw); sp.tbh = Int32(lvl[0].bh); sp.tblock = 8 * f
                    sp.W = W; sp.H = H; sp.dir = Int32(d); sp.kamSlot = Int32(l); sp.kamGrob = Int32(min(l + 1, 3)); sp.iter = iter
                    enc.setTexture(la, index: 0); enc.setTexture(lb, index: 1)
                    enc.setTexture(l == lvl.count - 1 ? leer : feld[d][l + 1][0], index: 2)
                    enc.setTexture(vo, index: 3)
                    enc.setTexture(feld[d][l][0], index: 4)
                    enc.setBytes(&sp, length: MemoryLayout<SP2>.stride, index: 0)
                    enc.setBuffer(kamB, offset: 0, index: 1)
                    disp(enc, "v2Suche", L.bw, L.bh, tg: 8)
                    // Kamera dieser Ebene (für die Ausbreitung und die nächste Ebene)
                    var kp = KP2(bw: Int32(L.bw), bh: Int32(L.bh), block: 8 * skala, W: W, H: H, dir: Int32(d), slotAus: Int32(l), auchZeit: 0)
                    if Zwischenbild2.kamZweimal {
                        enc.setTexture(feld[d][l][0], index: 0); enc.setBuffer(kamB, offset: 0, index: 0)
                        enc.setBytes(&kp, length: MemoryLayout<KP2>.stride, index: 1)
                        enc.setComputePipelineState(pip["v2Kamera"]!)
                        enc.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
                    }
                    // Ausbreitung (3DRS-Durchgänge mit Nachbarn derselben Ebene)
                    var cur = 0
                    for a in 0..<Zwischenbild2.ausbreiten {
                        sp.iter = iter &* 8 &+ Int32(a)
                        enc.setTexture(la, index: 0); enc.setTexture(lb, index: 1)
                        enc.setTexture(feld[d][l][cur], index: 2); enc.setTexture(feld[d][l][1 - cur], index: 4); enc.setTexture(leer, index: 5)
                        enc.setBytes(&sp, length: MemoryLayout<SP2>.stride, index: 0)
                        enc.setBuffer(kamB, offset: 0, index: 1)
                        disp(enc, "v2Ausbreiten", L.bw, L.bh, tg: 8)
                        cur = 1 - cur
                    }
                    if cur == 1 {   // Ergebnis immer in [0]
                        enc.setTexture(la, index: 0); enc.setTexture(lb, index: 1)
                        sp.iter = iter &* 8 &+ 7
                        enc.setTexture(feld[d][l][1], index: 2); enc.setTexture(feld[d][l][0], index: 4); enc.setTexture(leer, index: 5)
                        enc.setBytes(&sp, length: MemoryLayout<SP2>.stride, index: 0)
                        disp(enc, "v2Ausbreiten", L.bw, L.bh, tg: 8)
                    }
                    kp.auchZeit = l == 0 ? 1 : 0
                    enc.setTexture(feld[d][l][0], index: 0); enc.setBuffer(kamB, offset: 0, index: 0)
                    enc.setBytes(&kp, length: MemoryLayout<KP2>.stride, index: 1)
                    enc.setComputePipelineState(pip["v2Kamera"]!)
                    enc.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
                }
                // Gegenprobe: je Richtung ein Durchgang mit Aufschlag für Vektoren, die das Gegenfeld nicht bestätigt
                if Zwischenbild2.gegenW > 0 {
                    for d in 0..<2 {
                        var sp = SP2()
                        sp.lw = Int32(L.w); sp.lh = Int32(L.h); sp.bw = Int32(L.bw); sp.bh = Int32(L.bh); sp.skala = skala; sp.lam = Zwischenbild2.lam
                        sp.W = W; sp.H = H; sp.dir = Int32(d); sp.kamSlot = Int32(l); sp.iter = iter &* 8 &+ 5; sp.gegen = 1; sp.gegenW = Zwischenbild2.gegenW
                        enc.setTexture(lum[d == 0 ? platzA : neu][l], index: 0); enc.setTexture(lum[d == 0 ? neu : platzA][l], index: 1)
                        enc.setTexture(feld[d][l][0], index: 2); enc.setTexture(feld[d][l][1], index: 4); enc.setTexture(feld[1 - d][l][0], index: 5)
                        enc.setBytes(&sp, length: MemoryLayout<SP2>.stride, index: 0); enc.setBuffer(kamB, offset: 0, index: 1)
                        disp(enc, "v2Ausbreiten", L.bw, L.bh, tg: 8)
                    }
                    // Ergebnis zurück nach [0] (beide erst nach beiden Durchgängen, damit die Gegenprobe das alte Gegenfeld sieht)
                    for d in 0..<2 {
                        var sp = SP2()
                        sp.lw = Int32(L.w); sp.lh = Int32(L.h); sp.bw = Int32(L.bw); sp.bh = Int32(L.bh); sp.skala = skala; sp.lam = Zwischenbild2.lam
                        sp.W = W; sp.H = H; sp.dir = Int32(d); sp.kamSlot = Int32(l); sp.iter = iter &* 8 &+ 6; sp.gegen = 1; sp.gegenW = Zwischenbild2.gegenW
                        enc.setTexture(lum[d == 0 ? platzA : neu][l], index: 0); enc.setTexture(lum[d == 0 ? neu : platzA][l], index: 1)
                        enc.setTexture(feld[d][l][1], index: 2); enc.setTexture(feld[d][l][0], index: 4); enc.setTexture(feld[1 - d][l][1], index: 5)
                        enc.setBytes(&sp, length: MemoryLayout<SP2>.stride, index: 0); enc.setBuffer(kamB, offset: 0, index: 1)
                        disp(enc, "v2Ausbreiten", L.bw, L.bh, tg: 8)
                    }
                }
            }
            // Hin-/Rückprobe + Reparatur (feinste Ebene)
            let L0 = lvl[0]
            for d in 0..<2 {
                var pp = PP2(bw: Int32(L0.bw), bh: Int32(L0.bh), block: 8 * f, f: f, W: W, H: H, dir: Int32(d))
                enc.setTexture(feld[d][0][0], index: 0); enc.setTexture(feld[1 - d][0][0], index: 1); enc.setTexture(blockTmp[d], index: 2)
                enc.setBytes(&pp, length: MemoryLayout<PP2>.stride, index: 0); enc.setBuffer(zaehl, offset: 0, index: 1)
                disp(enc, "v2Pruefen", L0.bw, L0.bh, tg: 8)
            }
            for d in 0..<2 {
                var sp = SP2()
                sp.lw = Int32(L0.w); sp.lh = Int32(L0.h); sp.bw = Int32(L0.bw); sp.bh = Int32(L0.bh); sp.skala = f; sp.W = W; sp.H = H; sp.dir = Int32(d)
                enc.setTexture(lum[d == 0 ? platzA : neu][0], index: 0); enc.setTexture(lum[d == 0 ? neu : platzA][0], index: 1)
                enc.setTexture(blockTmp[d], index: 2); enc.setTexture(blockEnd[d], index: 4)
                enc.setBytes(&sp, length: MemoryLayout<SP2>.stride, index: 0); enc.setBuffer(kamB, offset: 0, index: 1)
                disp(enc, "v2Reparieren", L0.bw, L0.bh, tg: 8)
            }
            // je Pixel
            for d in 0..<2 {
                var fp = FP2(pw: Int32(pw), ph: Int32(ph), bw: Int32(L0.bw), bh: Int32(L0.bh), f: f, W: W, H: H, dir: Int32(d),
                             lamD: Zwischenbild2.lamD, lamNull: Zwischenbild2.lamNull, lamLok: Zwischenbild2.lamLok)
                enc.setTexture(lum[d == 0 ? platzA : neu][0], index: 0); enc.setTexture(lum[d == 0 ? neu : platzA][0], index: 1)
                enc.setTexture(blockEnd[d], index: 2); enc.setTexture(pix[d], index: 3)
                enc.setBytes(&fp, length: MemoryLayout<FP2>.stride, index: 0); enc.setBuffer(kamB, offset: 0, index: 1)
                disp(enc, "v2PixelFein", pw, ph)
            }
            // je Pixel kantenerhaltend glätten (pix → blockTmp ist zu klein: eigene Zwischentextur pixTmp)
            if Zwischenbild2.pixGlatt > 0, let pt = pixTmp {
                for d in 0..<2 {
                    var gp = GP2(pw: Int32(pw), ph: Int32(ph), f: f, sigL: 0.04, sigV: Zwischenbild2.pixGlatt, schritt: 2)
                    enc.setTexture(pix[d], index: 0); enc.setTexture(lum[d == 0 ? platzA : neu][0], index: 1); enc.setTexture(pt, index: 2)
                    enc.setBytes(&gp, length: MemoryLayout<GP2>.stride, index: 0)
                    disp(enc, "v2PixGlatt", pw, ph)
                    gp.schritt = 1
                    enc.setTexture(pt, index: 0); enc.setTexture(pix[d], index: 2)
                    enc.setBytes(&gp, length: MemoryLayout<GP2>.stride, index: 0)
                    disp(enc, "v2PixGlatt", pw, ph)
                }
            }
            // Szenenwechsel
            enc.setBuffer(hist, offset: 0, index: 0); enc.setBuffer(hist, offset: 128, index: 1)
            enc.setBuffer(zaehl, offset: 0, index: 2); enc.setBuffer(status, offset: 0, index: 3)
            enc.setComputePipelineState(pip["v2Schnitt"]!)
            enc.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
            // Vorwärtsfeld für das nächste Paar merken
            let nv = 1 - vorigWechsel
            enc.endEncoding()
            if let bl = cb.makeBlitCommandEncoder() {
                bl.copy(from: blockEnd[0], to: vorig[nv]); bl.endEncoding()
            }
            vorigWechsel = nv; vorigGueltig = true
        } else {
            enc.endEncoding()
        }
        paarBereit = paar
        hatBild = true
        platzB = neu
    }

    func zwischenbild(phase t: Float, ziel: MTLTexture, in cb: MTLCommandBuffer) {
        guard hatBild, ziel.width == breite, ziel.height == hoehe, let v = vt, let ka = keyA, let kb = keyB else { return }
        let platzA = paarBereit ? 1 - platzB : platzB
        let W = Float(breite), H = Float(hoehe), f = Float(fak)
        let phase = t.isFinite ? min(max(t, 0), 1) : 0
        let hudAn = hudSchutz && hudBilder >= 2
        guard let enc = cb.makeComputeCommandEncoder() else { return }
        var zp = ZP2(W: W, H: H, f: f, t: phase, pw: Int32(pw), ph: Int32(ph), hud: hudAn ? 1 : 0, hudFuell: 1,
                     karteAn: paarBereit ? Int32(minikarte) : 0,
                     kx0: W * 0.012, ky0: H * 0.72, kx1: W * 0.012 + W * 0.19, ky1: H * 0.98, kRand: max(2, Float(2 * hoehe) / 2160),
                     zeige: paarBereit ? 0 : 1, unruhe: Zwischenbild2.unruhe && laufStufe < 2 ? 1 : 0, diag: Zwischenbild2.diag, misch: Int32(Zwischenbild2.mischArt), ruL: Zwischenbild2.ruL, ruMax: Zwischenbild2.ruMax * H / 1080)
        if paarBereit {
            let n = pw * ph
            nullen(enc, ka, n); nullen(enc, kb, n)
            for d in 0..<2 {
                var tp = TP2(pw: Int32(pw), ph: Int32(ph), f: f, t: phase, W: W, H: H, dir: Int32(d))
                enc.setTexture(pix[d], index: 0); enc.setTexture(lum[d == 0 ? platzA : platzB][0], index: 1); enc.setBuffer(d == 0 ? ka : kb, offset: 0, index: 0)
                enc.setBytes(&tp, length: MemoryLayout<TP2>.stride, index: 1); enc.setBuffer(kam, offset: 0, index: 2)
                disp(enc, "v2Splat", pw, ph)
            }
            var tp = TP2(pw: Int32(pw), ph: Int32(ph), f: f, t: phase, W: W, H: H, dir: 0)
            enc.setBuffer(ka, offset: 0, index: 0); enc.setBuffer(kb, offset: 0, index: 1); enc.setBytes(&tp, length: MemoryLayout<TP2>.stride, index: 2)
            enc.setTexture(pix[0], index: 0); enc.setTexture(pix[1], index: 1); enc.setTexture(tA[0], index: 2); enc.setTexture(tB[0], index: 3)
            disp(enc, "v2Aufloesen", pw, ph)
            for m in 1...4 {
                for tt in [tA, tB] {
                    enc.setTexture(tt[m - 1], index: 0); enc.setTexture(tt[m], index: 1)
                    disp(enc, "v2MipHoch", tt[m].width, tt[m].height)
                }
            }
            var ep = EP2(pw: Int32(pw), ph: Int32(ph), f: f, t: phase, W: W, H: H, beleg: Zwischenbild2.beleg, hier: Zwischenbild2.hier)
            enc.setTexture(lum[platzA][0], index: 0); enc.setTexture(lum[platzB][0], index: 1)
            enc.setTexture(pix[0], index: 2); enc.setTexture(pix[1], index: 3)
            enc.setTexture(tA[0], index: 4); enc.setTexture(tB[0], index: 5)
            for m in 1...4 { enc.setTexture(tA[m], index: 5 + m); enc.setTexture(tB[m], index: 9 + m) }
            enc.setTexture(v, index: 14)
            enc.setBytes(&ep, length: MemoryLayout<EP2>.stride, index: 0); enc.setBuffer(kam, offset: 0, index: 1)
            disp(enc, "v2Entscheiden", pw, ph)
            if Zwischenbild2.vtMedian, let pt = pixTmp {
                enc.setTexture(v, index: 0); enc.setTexture(pt, index: 1); disp(enc, "v2VtMedian", pw, ph)
            }
        }
        enc.setTexture(hudAn ? fuell[platzA] : rgbK[platzA], index: 0)
        enc.setTexture(hudAn ? fuell[platzB] : rgbK[platzB], index: 1)
        enc.setTexture(rgbK[platzA], index: 2); enc.setTexture(rgbK[platzB], index: 3)
        enc.setTexture(paarBereit && Zwischenbild2.vtMedian ? (pixTmp ?? v) : v, index: 4)
        enc.setTexture(hudAn ? hudBin[platzA] : leer, index: 5); enc.setTexture(hudAn ? hudBin[platzB] : leer, index: 6)
        enc.setTexture(ziel, index: 7)
        enc.setBytes(&zp, length: MemoryLayout<ZP2>.stride, index: 0)
        enc.setBuffer(status, offset: 0, index: 1); enc.setBuffer(kam, offset: 0, index: 2)
        disp(enc, "v2Zeichnen", breite, hoehe)
        enc.endEncoding()
    }
}
