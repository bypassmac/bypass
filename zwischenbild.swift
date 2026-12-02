// SPDX-License-Identifier: GPL-3.0-only
// Portions ported from PushFPS (github.com/DosukaSOL/PushFPS), © 2026 DosukaSOL and the PushFPS
// contributors, GPL-3.0-or-later (used here under GPL-3.0): portable/core Motion.cpp, Interpolate.cpp,
// HudLock.h, Image.h and portable/app/shaders/frame.frag, PushFPS v4.4.5 / main of 2026-11-23/24.
// The disocclusion fill ("FlowFill") and minimap exclusion ("EffectExclusion") follow shaders that PushFPS
// took from Veyra (github.com/Likely7/Veyra-NRVideo), © Likely7 and the Veyra contributors, GPL-3.0.
// Modified for Bypass (Metal/Swift), 2026. See docs/PROVENANCE.md.
//
// Zwischenbild – Frame Generation auf der GPU, Port des PushFPS-Mac-Kerns
// (portable/core: Motion.cpp, Interpolate.cpp, HudLock.h; portable/app/shaders/frame.frag).
//
// Ablauf je echtem Bild: Luma-Pyramide (halb/viertel/achtel/sechzehntel) → Blocksuche vorwärts
// (A→B) und rückwärts (B→A) von grob nach fein → 3x3-Median → Szenenwechsel-Zählung. Je Zwischenbild
// wählt eine Vektorwahl je Pixel (halbe Größe) unter den Blockvektoren am Herkunftsort den, der lokal
// am besten passt. Das Zwischenbild mischt diese zwei Hypothesen und den Null-Vektor nach ihrem
// Fehler und übernimmt HUD-Pixel (Text, Fadenkreuz) unverändert.
//
// Gegenüber dem Original (gegen Ghosting bei schnellen Kameraschwenks):
// - gröbste Ebene 1/16 mit ±16 (= ±256 volle Pixel) und 16x16-Träger statt 1/8 mit ±8 (±64 px)
// - zweiter Durchgang auf 1/8, 1/4 und der feinsten Ebene mit den Nachbarn derselben Ebene,
//   alle 9 Eltern-Nachbarn als Kandidaten, Subpixel per Geradenanpassung
// - feinste Ebene mit überlappenden Blöcken im Abstand 4 → Feld alle 8 statt 16 volle Pixel
// - Blocksuche je SIMD-Gruppe (32 Threads je Block), damit alles in der Zeit bleibt
// - Vektorwahl je Pixel am Herkunftsort (Fixpunkt p − t·v bzw. p + (1−t)·v) statt bilinearer Mischung
// - Null-Vektor als dritte Hypothese, weichere Gewichte 1/(e+8)², kein Rückfall auf das mit dem
//   (oft falschen) Vektor verschobene „nähere“ Bild mehr
// - gegen Doppelkonturen (Regen, Schwenk): globale Kamerabewegung (zwei Kandidaten G1/G2) als Kandidat
//   in allen feineren Ebenen und in der Vektorwahl, Rand beim Schwenk einseitig, Hypothesen mit großem
//   Fehler einseitig zum näheren Bild, härtere Gewichte, Catmull-Rom-Abtastung der verschobenen Bilder
// - über 2560 breit (4K): Bewegungsschätzung samt Vektorwahl und HUD-Schutz auf dem 2x2-Mittel der Luma
//   (wie eine Quelle halber Größe), RGB-Kopien in 10 Bit, gleiche Abtastung bei gleichen Hypothesen nur
//   einmal; das Zwischenbild selbst bleibt in voller Größe. Bis 2560 breit bitgleich zu vorher.
// - 4K, Feinheit: Vektorwahl je Pixel zusätzlich auf dem 2x2-Mittel (1920 breit) verfeinert, nur an
//   Bewegungskanten (wahlVerfeinern, Kandidaten = grobe Wahl der 3x3-Nachbarn) – Silhouetten, Laub und
//   dünne Strukturen sitzen auf 2 statt 4 volle Pixel genau. Bis 2560 breit unverändert.
// - Kanten bewegter Figuren (Kopf/Schulter vor hellem Nebel, Taschenlampe, Flackern):
//   · Blocksuche mit halbem Helligkeitsausgleich (Blockmittel) und strukturabhängiger Glätte: Lichtwechsel und
//     einfarbige Flächen ziehen keinen wilden Vektor mehr an (Nebel quer durch den Kopf, helle Streifen)
//   · Vektorwahl bis 2560 breit mit engem Kreuz (1,5 statt 3 halbe Pixel): die Grenze zweier Bewegungen sitzt
//     näher an der Bildkante
//   · Einseitigkeit nach Abzug des örtlichen Helligkeitsunterschieds: bei Lichtwechsel wird überblendet
//   · Sprung-Sperre der bewegten Hypothesen nicht mehr an Stellen, die sich selbst ändern und nicht stillstehen,
//     wenn die Herkunft keine HUD-Kontur hat (dunkler Splitter, wo eine Figur vor einfarbigem Nebel wegzieht)
import Foundation
import Metal
import QuartzCore

private let zwischenbildQuelle = """
#include <metal_stdlib>
using namespace metal;

// Block der Suche auf jeder Ebene (wie kBlock in Motion.cpp)
constant int kBlock = 8;
// Blockkosten: Anteil des Blockmittel-Unterschieds, der abgezogen wird (Lichtwechsel, Flackern, Taschenlampe)
constant float kZsad = 0.0;   // Halbausgleich aus: verschob in r79 einen HUD-Stern
// Glätte auf strukturarmen Blöcken: λ·(1 + kTexK·exp(−Streuung/kTexS)), Streuung in 0..255
constant float kTexK = 4.0;
constant float kTexS = 3.0;

// Untersetzung der Bewegungsschätzung (nur Vektorwahl und Zwischenbild): 0 = Pyramide ab der halben
// Größe (bis 2560 breit), 1 = ab der Viertelgröße (4K: Schätzung auf dem 2x2-Mittel der Luma)
constant int kUnter [[function_constant(0)]];
// 4K: Vektorwahl verfeinert auf dem 2x2-Mittel (1920 breit) statt nur auf der feinsten Schätzebene (960 breit)
constant int kWahlFein [[function_constant(1)]];
constant bool kFein = kUnter != 0 && kWahlFein != 0;
// DS (GTA6-6, Versuch): Maske dünner Vordergrund-Strukturen im Zwischenbild lesen (nur übersetzt, wenn DS an ist)
constant int kDuennFC [[function_constant(2)]];
constant bool kDuenn = is_function_constant_defined(kDuennFC) && kDuennFC != 0;
// FP/TP (GTA6-9): Vorbild P (Bild vor A) im Zwischenbild lesen (nur übersetzt, wenn ein P-Baustein an ist)
constant int kVorbildFC [[function_constant(3)]];
constant bool kVorbild = is_function_constant_defined(kVorbildFC) && kVorbildFC != 0;
// ZT/ZTG (GTA6-10): Zeitvorhersage aus P in der Bewegungsschätzung (nur übersetzt, wenn an – aus = alter Code, gleiche Kosten)
constant int kZeitFC [[function_constant(4)]];
constant bool kZeit = is_function_constant_defined(kZeitFC) && kZeitFC != 0;
constant float kVoll = kFein ? 2.0 : (kUnter != 0 ? 4.0 : 2.0);     // Pixel der Vektorwahl → volle Pixel
constant float kHalb = kFein ? 0.5 : (kUnter != 0 ? 0.25 : 0.5);    // volle Pixel → Pixel der Vektorwahl
constant uint kTeiler = kFein ? 2u : (kUnter != 0 ? 4u : 2u);
constant float kVollFeld = kUnter != 0 ? 4.0 : 2.0;  // Pixel der feinsten Schätzebene → volle Pixel

struct BewegungParam {
    int2 groesse;        // Ebene in Pixeln
    int2 bloecke;        // Blöcke dieser Ebene
    int2 elternBloecke;  // Blöcke der nächstgröberen Ebene
    int2 vorigBloecke;   // Blöcke des vorigen Felds (gleiche Richtung)
    float vorigBlock;    // dessen Blockgröße in vollen Pixeln
    float skala;         // 1 << Ebene
    float lambda;        // Glätte-Strafe je Pixel Abstand
    int bereich;         // erschöpfende Suche auf der gröbsten Ebene
    int groebste;
    int feinste;
    int vorigGueltig;
    int durchgang;       // 0 = Kandidaten aus der Elternebene, 1 = Nachbarn derselben Ebene
    int schritt;         // Abstand der Blöcke (8 = lückenlos, 4 = überlappend, feineres Feld)
    int globalPlatz;     // Platz der globalen Bewegung (gröbere Ebene), -1 = keine
    float vorz;          // +1 vorwärts, -1 rückwärts (globale Bewegung ist vorwärts gespeichert)
    float lambdaGlobal;  // Glätte zur globalen Bewegung (zweiter Durchgang der gröbsten Ebene)
    float kameraBonus;   // Wiederholmuster: Kamerabewegung, wenn höchstens so viel schlechter (Anteil) …
    float kameraAbs;     // … plus so viel je Pixel (0..255); 0 = aus
    int richtGlaette;    // richtungsabhängige Glätte (Blendenproblem bei Streifen)
    // GTA6-10 Zeitvorhersage aus P: Bit 0 = Kandidat, Bit 1 = Bonus (Glätte zur Vorhersage), 0 = aus
    int zeit;
    int zeitRueck;       // 0 = vorwärts (A→B an A), 1 = rückwärts (B→A an B)
    int zeitAlt;         // Feld vor dem vorigen gültig (Beschleunigung)
    float zeitBeschl;    // Anteil der Beschleunigung (0 = konstante Geschwindigkeit)
    float zeitLam;       // Bonus: Strafe je Pixel Abstand zur Vorhersage (Anteil von lambda)
    float zeitKappe;     // Bonus gekappt bei so vielen Ebenen-Pixeln
    float zeitK0, zeitK1;// Vertrauen: Kosten des vorigen Vektors (je Pixel 0..255) von K0 (voll) bis K1 (null)
    int gVorPlatz;       // globale Bewegung des vorigen Paars als Kandidat (Platz), -1 = keine
};

struct ZwischenParam {
    float2 groesse;
    int2 bloecke;
    float block;
    float t;
    int hud;
    int zeige;           // -1 erzeugen, 0 = A zeigen, 1 = B zeigen
    uint n;              // Blöcke des Felds (Szenenwechsel-Anteil)
    float anteil;
    int global;          // globale Bewegung vorhanden
    float einseitig;     // Stärke der Einseitigkeit bei großem Fehler (0 = aus)
    float einAb, einBis; // Fehlerbereich (0..1), in dem sie einsetzt
    float gewK, gewPot;  // Gewichte (k/(e+k))^pot der drei Hypothesen
    int rueck;           // Sicherheits-Rückfall an
    float bildAb, bildBis; // bildweiter Rückfall: mittlere Unsicherheit, ab der das ganze Bild zurückfällt
    float zellen;        // Zellen der Unsicherheitsmaske (für den Mittelwert)
    int diag;            // nur Diagnose: Maske rot einfärben
    float ghAb, ghBis;   // Geister-Sperre: kleinster Fehler aller Hypothesen, ab dem nicht mehr gemischt wird
    int ghArt;           // 0 aus, 1 beste Hypothese einseitig, 2 näheres echtes Bild (wie AMD „Repeat Frame“)
    int spAn;            // Sprung-Sperre: was „sich bewegt“, stand in A vorher still → kein Gleiten, echtes Bild
    float spAb, spBis;   // Stillstand (0..1, +0,06 je stillem Bild) an der Herkunft in A
    float spMinAb, spMinBis; // Mindestlänge des Vektors (volle Pixel)
    float spVAb, spVBis; // Bewegung derselben Stelle im vorigen Paar (volle Pixel): nur wo sie da stillstand
    int spVorig;         // voriges Feld vorhanden
    int spHart;          // Sprungmaß hart (0/1) statt weich
    float spAntAb, spAntBis; // Anteil springender Blöcke im Bild, ab dem es als Kamerabewegung gilt
    float validW;        // Valid-Warp-Schwelle (0 = aus)
    int ekomp;           // Einseitigkeit nach Abzug des örtlichen Helligkeitsunterschieds (grobe Luma mA/mB)
    float spGate;        // Sprung-Sperre bewegter Hypothesen nur bis zu diesem |A−B| an der Stelle (0 = immer)
    float spKAb, spKBis; // … außer die Herkunft hat eine HUD-Kontur (Kontrast 0..1)
    float karteX0, karteY0, karteX1, karteY1;  // Minikarte (Pixel), weich aus A
    float karteRand;     // weicher Rand in Pixeln
    int karteAn;
    int hudFuell;        // 1 = A/B sind HUD-freie Kopien (Overlay-Compose), 0 = reine Sperre
    int lueckeAn;        // aufgedeckte/verdeckte Flächen aus der Lücken-Füllung
    int randAlle;        // Bildrand einseitig für jeden Vektor (nicht nur die globale Bewegung)
    int einHyp;          // eine Bewegung (Mittel der Felder) statt zwei Hypothesen
    int halo;            // Sichtbarkeits-Mischung (HALO): 0 aus, 1 Seitenprobe + Vordergrund-Vorrang, 2 + weicher Median-Rückfall
    float haloTol;       // Toleranz der Seitenprobe (volle Pixel, + 0,1·|v|)
    float haloZp;        // Vordergrund-Vorrang: Null-Hypothese darf so viel schlechter sein (0..1)
    int haloDiag;        // nur Diagnose: 1 = (verdeckt in A, verdeckt in B, Null vorn) als Farbe
    int haloAus;         // nur Prüfstand: Teile abschalten (1 Seitenprobe, 2 Vordergrund, 4 Doppelstimme)
    int haloS;           // nur Prüfstand: Varianten der Seitenprobe (Bits)
    int haloFg;          // Vordergrund-Vorrang: 1 = Null-Fehler (Plan), 2 = Schicht am Ort aus beiden Feldern
    float haloFb;        // HALO=2: weicher Rückfall ab diesem kleinsten Fehler (0..1), voll ab dem Doppelten + 2/255
    int splat;           // Vorwärts-Splatting: Treffer-Masken (verdeckt/aufgedeckt) für die Seitenwahl
    int splatDiag;       // nur Diagnose: 1 = (TrefferA, TrefferB, Vorrang), 2 = |sA|,|sB|, 3 = |vf|,|vk|
    int splatEin;        // EINHYP: Splat-Gewinner statt des Mittels (1 = überall mit Treffer, 2 = nur Vordergrund)
    int splatFuell;      // verdeckt/aufgedeckt: beide bewegten Hypothesen = Splat-Vektor der sichtbaren Seite, nur diese Seite
    int splatVerd;       // … auch der Gewinner der sichtbaren Seite zählt als Hintergrund
    float splatEinPrio;  // SPLAT_EIN=4: Vorrang im Umkreis, ab dem der Splat-Gewinner gilt
    int weich;           // WEICH (Runde 2): weiches Scheitern statt harter Splitter, Teile als Bits (0 = aus)
    float weichAb, weichBis; // Unruhe-Band: kleinster Fensterfehler (0..1), ab/bis zu dem nachgeweicht wird
    float weichDop;      // Zufallstreffer: Stärke des robusten Rückfalls
    float weichSprung;   // Vektorsprung-Probe: Abstand der Nachbarn (Pixel der Vektorwahl)
    int weichDiag;       // nur Diagnose
    int weichDirekt;     // 1 = fertiges Bild zusätzlich direkt ins Ziel (texture 26), Unruhe-Kacheln markieren (buffer 6)
    int kachelnX;        // Kacheln (16x16) je Zeile
    float schAb, schBis; // SCHMIER: kleinster Fensterfehler (0..1), ab/bis zu dem verwischt wird (0/0 = aus)
    float schTv;         // … Vektorstreuung im Umfeld (volle Pixel, + 0,1·|v|), ab der es als zerrissen gilt
    float schSprung;     // … Abstand der Nachbarn (Zellen der Vektorwahl)
    int schSperre;       // … auch hinter Rückfall (1) / Sprung-Sperre (2) nicht verwischen
    int vnAn;            // VORNE: Vordergrund-Vorrang zwischen gleich gut passenden Hypothesen mit verschiedenem Inhalt
    float vnE0, vnE1;    // … Pixelfehler (0..1), bis zu dem eine Hypothese als „passt“ gilt (weich)
    float vnD;           // … Inhaltsunterschied (0..1, größter Kanal), ab dem sie Verschiedenes zeigen
    float vnV;           // … Mindestvorsprung gegen G1 (volle Pixel)
    float ruMark;        // RUHE: Kacheln mit Bewegung ab dieser Länge (volle Pixel) für den Nachlauf markieren (0 = aus)
    int gzDiag;          // nur Prüfstand (GZ_DIAG): 1 = Gewichte w1,w2,w0; 2 = Fehler e1,e2,e0 ×8
    int ganzZone;        // GANZ: HUD-Zone gibt stimmig gesplattete bewegte Objekte frei
    int ganzRand;        // GANZ: Randläufer einseitig aus dem Splat
    int ganzTex;         // GANZ: Randläufer nicht, wo eine zweiseitige Bewegung Struktur erklärt
    int vs;              // VORDERGRUND-SCHUTZ (v1plus, aus v2): sicherer Vordergrund (beide Seiten sehen dieselbe, von der Kamera
                         // abweichende Bewegung) wird nicht nachgeweicht: Bit 1 = SCHMIER/RUHE gesperrt, Bit 2 = Unruhe-Band × (1 − vsW)
    float vsW;
    float vsP;           // … Mindest-Bezug der Abweichung von G1 (volle Pixel)
    float fpSt;          // FP (GTA6-9): Freilegung aus P – Stärke (0 = aus oder P ungültig)
    float fpAb;          // … kleinster Fehler aller Hypothesen (A gegen B), ab dem die Stelle als unerklärt gilt (voll ab 2x)
    float fpGut;         // … P passt zu einer Seite bis hier (voll), ab 2x gar nicht
    float fpR;           // … Abstand P→A relativ zu A→B (konstante Bewegung)
    int fpModus;         // … Bit 1 B-Seite (in A verdeckt), Bit 2 A-Seite (in B verdeckt)
    float tpSt;          // TP (GTA6-9): Drei-Bild-Spur bei Gleichstand zweier Hypothesen – Stärke (0 = aus)
    float tpAb;          // … Fehler A–B, bis zu dem eine Hypothese als „passt“ gilt
    float tpD;           // … Abstand der P-Fehler (|P−A|) für volle Strafe
};

struct LueckeParam { float2 voll; float teiler; float t; float thr; float distW; int halo; float tol; int2 bloecke; float block; float gw; int glob; float gv; };

// --- Sichtbarkeit (HALO, 25.11.): ist der Inhalt einer Hypothese v im Bild A bzw. B zu sehen? ---
// Vorbereiteten Block am Herkunftsort lesen (haloNeu/haloRel, einmal je Paar): bewegt er sich verlässlich NICHT mit v,
// liegt dort etwas anderes (Vordergrund) – die Hypothese ist in diesem Bild verdeckt. Unverlässliche Blöcke (hoher
// Fehler oder Gegenprobe scheitert, z. B. frei werdender Hintergrund ohne Gegenstück) gelten als unbekannt, nie als verdeckt.
inline float hGlatt(float e0, float e1, float x) {
    float t = clamp((x - e0) / (e1 - e0), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}
// r = vorbereiteter Block (haloRel): xy = wirksamer Vektor in Vorwärtsrichtung, z = Verlässlichkeit
inline float verdecktBlock(float4 r, float2 v, float tol) {
    return r.z * hGlatt(tol, 2.0 * tol, length(r.xy - v));
}
// bilinear über die 4 nächsten Blöcke (die Verdeckung wird gemischt, nicht die Vektoren – sonst ergäben
// Mischvektoren an der Silhouette scheinbare Verdeckung)
inline float verdecktAn(texture2d<float> f, int2 bl, float block, float2 pos, float2 v, float tol) {
    float2 g = clamp(pos / block - 0.5, float2(0.0), float2(bl - 1));
    int2 i0 = int2(g);
    int2 i1 = min(i0 + 1, bl - 1);
    float2 fr = g - float2(i0);
    float a = verdecktBlock(f.read(uint2(i0)), v, tol), b = verdecktBlock(f.read(uint2(i1.x, i0.y)), v, tol);
    float c = verdecktBlock(f.read(uint2(i0.x, i1.y)), v, tol), d = verdecktBlock(f.read(uint2(i1)), v, tol);
    return mix(mix(a, b, fr.x), mix(c, d, fr.x), fr.y);
}
// Seite der Hypothese v am Punkt pp: > 0 = in A verdeckt, in B sichtbar (B nehmen), < 0 umgekehrt, 0 = offen
inline float2 haloSeite(texture2d<float> hF, texture2d<float> hK, int2 bl, float block, float2 pp, float2 v, float t, float tol0) {
    float tol = tol0 + 0.1 * length(v);
    float oA = verdecktAn(hF, bl, block, pp - t * v, v, tol);
    float oB = verdecktAn(hK, bl, block, pp + (1.0 - t) * v, v, tol);
    return float2(oA * (1.0 - oB) - oB * (1.0 - oA), max(oA, oB));
}
// Schicht am Ort: sagen A-Feld (an A) und B-Feld (an B) am SELBEN Ort verlässlich dieselbe Bewegung u, liegt diese
// Schicht dort in beiden Bildern – also auch dazwischen, sie ist vorn. Eine Hypothese mit ganz anderem Vektor würde
// dort fremden Inhalt (Hintergrund „durch“ den Kopf hindurch) über sie legen. Je Block der 4 nächsten bewertet
// (nicht die Vektoren mischen). Rückgabe: xy = u des stärksten Blocks, z = Stärke (bilinear), w = Strafe für v1;
// Strafe für v2 und den Null-Vektor über pen.
inline float4 schichtAn(texture2d<float> hF, texture2d<float> hK, int2 bl, float block, float2 pos, float tol0,
                        float2 v1, float2 v2, thread float2& pen) {
    float2 g = clamp(pos / block - 0.5, float2(0.0), float2(bl - 1));
    int2 i0 = int2(g);
    int2 i1 = min(i0 + 1, bl - 1);
    float2 fr = g - float2(i0);
    float4 r = float4(0.0); float bestW = -1.0;
    pen = float2(0.0);
    for (int k = 0; k < 4; ++k) {
        int2 ii = int2((k & 1) ? i1.x : i0.x, (k & 2) ? i1.y : i0.y);
        float wb = ((k & 1) ? fr.x : 1.0 - fr.x) * ((k & 2) ? fr.y : 1.0 - fr.y);
        float4 a = hF.read(uint2(ii)), b = hK.read(uint2(ii));
        float2 u = 0.5 * (a.xy + b.xy);
        float tol = tol0 + 0.1 * length(u);
        float c = a.z * b.z * (1.0 - hGlatt(tol, 2.0 * tol, length(a.xy - b.xy)));
        float t1 = tol0 + 0.1 * max(length(u), length(v1)), t2 = tol0 + 0.1 * max(length(u), length(v2)), t0 = tol;
        r.z += wb * c;
        r.w += wb * c * hGlatt(t1, 2.0 * t1, length(v1 - u));
        pen.x += wb * c * hGlatt(t2, 2.0 * t2, length(v2 - u));
        pen.y += wb * c * hGlatt(t0, 2.0 * t0, length(u));
        if (wb * c > bestW) { bestW = wb * c; r.xy = u; }
    }
    return r;
}
// je Block einmal je Paar: xy = u, z = Stärke c, w = Strafe der Null-Hypothese (wie in schichtAn)
struct SchichtParam { int2 bloecke; float tol0; };
kernel void haloSchicht(texture2d<float, access::read> hF [[texture(0)]],
                        texture2d<float, access::read> hK [[texture(1)]],
                        texture2d<float, access::write> aus [[texture(2)]],
                        constant SchichtParam& p [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (int(gid.x) >= p.bloecke.x || int(gid.y) >= p.bloecke.y) return;
    float4 a = hF.read(gid), b = hK.read(gid);
    float2 u = 0.5 * (a.xy + b.xy);
    float tol = p.tol0 + 0.1 * length(u);
    float c = a.z * b.z * (1.0 - hGlatt(tol, 2.0 * tol, length(a.xy - b.xy)));
    aus.write(float4(u, c, hGlatt(tol, 2.0 * tol, length(u))), gid);
}
// wie schichtAn, mit den vorgerechneten Blöcken
inline float4 schichtAnV(texture2d<float> hS, int2 bl, float block, float2 pos, float tol0,
                         float2 v1, float2 v2, thread float2& pen) {
    float2 g = clamp(pos / block - 0.5, float2(0.0), float2(bl - 1));
    int2 i0 = int2(g);
    int2 i1 = min(i0 + 1, bl - 1);
    float2 fr = g - float2(i0);
    float4 r = float4(0.0); float bestW = -1.0;
    pen = float2(0.0);
    for (int k = 0; k < 4; ++k) {
        int2 ii = int2((k & 1) ? i1.x : i0.x, (k & 2) ? i1.y : i0.y);
        float wb = ((k & 1) ? fr.x : 1.0 - fr.x) * ((k & 2) ? fr.y : 1.0 - fr.y);
        float4 q = hS.read(uint2(ii));
        float2 u = q.xy;
        float c = q.z;
        float t1 = tol0 + 0.1 * max(length(u), length(v1)), t2 = tol0 + 0.1 * max(length(u), length(v2));
        r.z += wb * c;
        r.w += wb * c * hGlatt(t1, 2.0 * t1, length(v1 - u));
        pen.x += wb * c * hGlatt(t2, 2.0 * t2, length(v2 - u));
        pen.y += wb * c * q.w;
        if (wb * c > bestW) { bestW = wb * c; r.xy = u; }
    }
    return r;
}
inline float lfehler(texture2d<float> LA, texture2d<float> LB, sampler s, float2 pos, float2 v, float t, float2 inv) {
    return abs(LA.sample(s, (pos - t * v) * inv).r - LB.sample(s, (pos + (1.0 - t) * v) * inv).r);
}
// Auffüllen frei werdender Flächen (PushFPS FlowFill): passt der gewählte Vektor nicht (A und B zeigen dort
// Verschiedenes), hat die Stelle in einem der beiden Bilder kein Gegenstück – meist Hintergrund, den eine Figur
// gerade auf- oder zudeckt. Dann den Vektor des passendsten sicheren Nachbarn (Hintergrund bewegt sich wie der
// Hintergrund daneben) und nur die Seite, die dort Hintergrund zeigt. Ausgabe: Vektor, Seite (0 = A, 1 = B), Gewicht.
kernel void luecke(texture2d<float> LA [[texture(0)]],
                   texture2d<float> LB [[texture(1)]],
                   texture2d<float, access::read> wahl [[texture(2)]],
                   texture2d<float, access::write> aus [[texture(3)]],
                   constant LueckeParam& p [[buffer(0)]],
                   texture2d<float> hF [[texture(4)]],
                   texture2d<float> hK [[texture(5)]],
                   device const float4* global [[buffer(1)]],
                   texture2d<float> hS [[texture(6)]],
                   uint2 gid [[thread_position_in_grid]]) {
    int w = int(wahl.get_width()), h = int(wahl.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 inv = 1.0 / p.voll;
    float2 pp = (float2(gid) + 0.5) * p.teiler;
    float4 eig = wahl.read(gid);
    float e = min(lfehler(LA, LB, lin, pp, eig.xy, p.t, inv), lfehler(LA, LB, lin, pp, eig.zw, p.t, inv));
    if (e < p.thr) { aus.write(float4(0.0), gid); return; }
    const int2 richt[8] = { int2(1,0), int2(-1,0), int2(0,1), int2(0,-1), int2(1,1), int2(-1,1), int2(1,-1), int2(-1,-1) };
    const int radien[7] = { 1, 2, 4, 6, 8, 12, 16 };
    // HALO: frei werdende Streifen beim Schwenk sind so breit wie der halbe Kameraweg (100–125 px) – zusätzlich
    // entlang ±G1 suchen; die stehende Figur ist kein Hintergrund; Seite aus der Sichtbarkeit statt aus der Helligkeit
    if (p.halo != 0) {
        float2 g1 = p.glob != 0 ? global[0].xy : float2(0.0);
        float gl = length(g1);
        float2 gd = gl > 1.0 ? g1 / gl : float2(1.0, 0.0);
        float tm = max(p.t, 1.0 - p.t);
        int nG = gl > 1.0 ? min(64, int(ceil(1.1 * tm * gl / p.teiler / 4.0))) : 0;
        float best = 1e9, bestFoto = 1e9; float2 bv = float2(0.0); float seiteL = 0.0;
        int nAll = 56 + 2 * nG;
        for (int i = 0; i < nAll; ++i) {
            float2 qf; float dist;
            if (i < 56) { int r = i / 8, d = i % 8; qf = float2(int2(gid) + richt[d] * radien[r]); dist = float(radien[r]); }
            else { int k = (i - 56) / 2 + 1; float sg = ((i - 56) % 2 == 0) ? 1.0 : -1.0; qf = float2(gid) + round(gd * sg * float(4 * k)); dist = float(4 * k) * p.gw; }
            int2 q = int2(qf);
            if (q.x < 0 || q.y < 0 || q.x >= w || q.y >= h) continue;
            float2 vq = wahl.read(uint2(q)).xy;
            if (gl > 40.0 && length(vq) < 0.3 * gl) continue;   // stehende Figur ist kein Hintergrund
            float2 qp = (float2(q) + 0.5) * p.teiler;
            if (lfehler(LA, LB, lin, qp, vq, p.t, inv) > 0.5 * p.thr) continue;
            float bg = 0.5 * (LA.sample(lin, (qp - p.t * vq) * inv).r + LB.sample(lin, (qp + (1.0 - p.t) * vq) * inv).r);
            float sa = abs(LA.sample(lin, (pp - p.t * vq) * inv).r - bg);
            float sb = abs(LB.sample(lin, (pp + (1.0 - p.t) * vq) * inv).r - bg);
            float foto = min(sa, sb);
            float sc = foto + p.distW * dist * p.teiler + p.gv * length(vq - g1) / 255.0;
            if (sc < best) { best = sc; bestFoto = foto; bv = vq; seiteL = sa <= sb ? 0.0 : 1.0; }
        }
        if (best > 1e8) { aus.write(float4(0.0), gid); return; }
        float2 sv = haloSeite(hF, hK, p.bloecke, p.block, pp, bv, p.t, p.tol);
        float seite = abs(sv.x) > 0.2 ? (sv.x > 0.0 ? 1.0 : 0.0) : seiteL;
        // Gewicht nur aus der Bildprobe der gewählten Seite (Abstand und Vektorbindung entscheiden nur die Wahl)
        float g = smoothstep(p.thr, 2.0 * p.thr, e) * (1.0 - smoothstep(p.thr, 2.0 * p.thr, bestFoto));
        // liegt hier verlässlich eine andere Schicht (Kopf, in A und B am selben Ort), nicht mit Hintergrund füllen
        float2 pn;
        float4 sch = schichtAn(hF, hK, p.bloecke, p.block, pp, p.tol, bv, bv, pn);
        g *= 1.0 - hGlatt(0.0, 0.5, sch.w);
        aus.write(float4(bv, seite, g), gid);
        return;
    }
    float best = 1e9; float2 bv = float2(0.0); float seite = 0.0;
    for (int r = 0; r < 7; ++r) for (int d = 0; d < 8; ++d) {
        int2 q = int2(gid) + richt[d] * radien[r];
        if (q.x < 0 || q.y < 0 || q.x >= w || q.y >= h) continue;
        float2 vq = wahl.read(uint2(q)).xy;
        float2 qp = (float2(q) + 0.5) * p.teiler;
        if (lfehler(LA, LB, lin, qp, vq, p.t, inv) > 0.5 * p.thr) continue;   // nur sichere Nachbarn
        float bg = 0.5 * (LA.sample(lin, (qp - p.t * vq) * inv).r + LB.sample(lin, (qp + (1.0 - p.t) * vq) * inv).r);
        float sa = abs(LA.sample(lin, (pp - p.t * vq) * inv).r - bg);
        float sb = abs(LB.sample(lin, (pp + (1.0 - p.t) * vq) * inv).r - bg);
        float sc = min(sa, sb) + p.distW * float(radien[r]) * p.teiler;
        if (sc < best) { best = sc; bv = vq; seite = sa <= sb ? 0.0 : 1.0; }
    }
    if (best > 1e8) { aus.write(float4(0.0), gid); return; }
    float g = smoothstep(p.thr, 2.0 * p.thr, e) * (1.0 - smoothstep(p.thr, 2.0 * p.thr, best));
    aus.write(float4(bv, seite, g), gid);
}

// --- Pyramide: 2x2-Box, ungerade Ränder wiederholen die letzte Zeile/Spalte (Image.h halve) ---
kernel void halbieren(texture2d<float, access::read> q [[texture(0)]],
                      texture2d<float, access::write> z [[texture(1)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= z.get_width() || gid.y >= z.get_height()) return;
    int sw = int(q.get_width()), sh = int(q.get_height());
    int x0 = int(gid.x) * 2, y0 = int(gid.y) * 2;
    int x1 = min(x0 + 1, sw - 1), y1 = min(y0 + 1, sh - 1);
    // Ganzzahlig wie im Original: (a+b+c+d+2)>>2
    float s = round(q.read(uint2(x0, y0)).r * 255.0) + round(q.read(uint2(x1, y0)).r * 255.0)
            + round(q.read(uint2(x0, y1)).r * 255.0) + round(q.read(uint2(x1, y1)).r * 255.0);
    z.write(float4(floor((s + 2.0) * 0.25) / 255.0), gid);
}

// 4K: eigene RGB-Kopie in 10 Bit je Kanal (4 statt 8 Byte je Pixel) – das Zwischenbild ist bei 4K
// durch den Speicher gebremst; die Ausgabe ist ohnehin 10 Bit
kernel void rgbKopieren(texture2d<float, access::read> q [[texture(0)]],
                        texture2d<float, access::write> z [[texture(1)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= z.get_width() || gid.y >= z.get_height()) return;
    z.write(float4(saturate(q.read(gid).rgb), 1.0), gid);
}

// --- Bewegungsschätzung ---
inline int mitte3(int a, int b, int c) { return max(min(a, b), min(max(a, b), c)); }

// SAD des 8x8-Blocks (a, schon geladen) gegen B um d verschoben, in 0..255-Einheiten.
// Teilblöcke am Rand werden auf einen vollen Block hochgerechnet, damit die Kosten vergleichbar sind.
inline float sadBlock(thread const float* a, texture2d<float, access::read> B, int2 g,
                      int x0, int y0, int bw, int bh, int2 d) {
    float sum = 0.0;
    int bx = x0 + d.x, by = y0 + d.y;
    for (int y = 0; y < bh; ++y) {
        uint yy = uint(clamp(by + y, 0, g.y - 1));
        for (int x = 0; x < bw; ++x) {
            uint xx = uint(clamp(bx + x, 0, g.x - 1));
            sum += abs(a[y * kBlock + x] - B.read(uint2(xx, yy)).r);
        }
    }
    sum *= 255.0;
    if (bw * bh != kBlock * kBlock) sum = sum * float(kBlock * kBlock) / float(bw * bh);
    return sum;
}

// Eine SIMD-Gruppe (32 Threads) je 8x8-Block: jeder Thread hält 2 Pixel von A (Zeile y und
// y+4), die Summe über die Gruppe liefert simd_sum. So wartet ein Block nicht auf 64 Lesezugriffe
// nacheinander, sondern auf zwei – die kleinen Ebenen sind sonst latenzgebunden.
// Pixel außerhalb des Bilds wiederholen den Rand (wie clamp im Original).
struct Spur { float a0, a1; int2 o0, o1; float ma; };

inline float sadSpur(thread const Spur& sp, texture2d<float, access::read> B, int2 g, int2 d) {
    int2 q0 = clamp(sp.o0 + d, int2(0), g - 1), q1 = clamp(sp.o1 + d, int2(0), g - 1);
    float b0 = B.read(uint2(q0)).r, b1 = B.read(uint2(q1)).r;
    // halber Helligkeitsausgleich: Unterschied der Blockmittel zur Hälfte abziehen
    float dd = kZsad * (sp.ma - simd_sum(b0 + b1) * (1.0 / 64.0));
    float sum = abs(sp.a0 - b0 - dd) + abs(sp.a1 - b1 - dd);
    return simd_sum(sum) * 255.0;
}

// reines SAD (für Szenenwechsel-Zählung und Nullkosten unverändert wie bisher)
inline float sadSpurRoh(thread const Spur& sp, texture2d<float, access::read> B, int2 g, int2 d) {
    int2 q0 = clamp(sp.o0 + d, int2(0), g - 1), q1 = clamp(sp.o1 + d, int2(0), g - 1);
    float sum = abs(sp.a0 - B.read(uint2(q0)).r) + abs(sp.a1 - B.read(uint2(q1)).r);
    return simd_sum(sum) * 255.0;
}

// Wie sadSpur, aber Pixel, die mit d aus dem Bild fallen, kosten pauschal kAussen statt den
// geklemmten Rand zu vergleichen: Inhalt, der beim Schwenk das Bild verlässt, hat in B kein
// Gegenstück – dort ist die globale Bewegung die beste Annahme.
constant float kAussen = 8.0 / 255.0;
inline float sadSpurG(thread const Spur& sp, texture2d<float, access::read> B, int2 g, int2 d) {
    int2 p0 = sp.o0 + d, p1 = sp.o1 + d;
    bool r0 = any(p0 < int2(0)) || any(p0 >= g), r1 = any(p1 < int2(0)) || any(p1 >= g);
    int2 q0 = clamp(p0, int2(0), g - 1), q1 = clamp(p1, int2(0), g - 1);
    float b0 = B.read(uint2(q0)).r, b1 = B.read(uint2(q1)).r;
    float dd = kZsad * (sp.ma - simd_sum(b0 + b1) * (1.0 / 64.0));
    float sum = (r0 ? kAussen : abs(sp.a0 - b0 - dd)) + (r1 ? kAussen : abs(sp.a1 - b1 - dd));
    return simd_sum(sum) * 255.0;
}

struct Suche { int2 best; float bestRaw; float bestKosten; };

inline void pruefe(thread Suche& s, int2 c, int2 pred, float2 lambda, int2 lim,
                   thread const Spur& sp, texture2d<float, access::read> B, int2 g) {
    // Suchpositionen bleiben nahe am Bild, damit ein wilder Kandidat nicht weit hinaus führt
    c = clamp(c, -lim, lim);
    float raw = sadSpur(sp, B, g, c);
    float k = raw + lambda.x * float(abs(c.x - pred.x)) + lambda.y * float(abs(c.y - pred.y));
    if (k < s.bestKosten) { s.bestKosten = k; s.best = c; s.bestRaw = raw; }
}

// Bilinear zwischen Blockmitten, am Rand geklemmt (MotionField::sample)
inline float2 feldAn(texture2d<float, access::read> f, int2 bl, float block, float2 pos) {
    float2 g = clamp(pos / block - 0.5, float2(0.0), float2(bl - 1));
    int2 i0 = int2(g);
    int2 i1 = min(i0 + 1, bl - 1);
    float2 fr = g - float2(i0);
    float2 a = f.read(uint2(i0)).xy;
    float2 b = f.read(uint2(i1.x, i0.y)).xy;
    float2 c = f.read(uint2(i0.x, i1.y)).xy;
    float2 d = f.read(uint2(i1)).xy;
    return mix(mix(a, b, fr.x), mix(c, d, fr.x), fr.y);
}

inline float glatt0(float e0, float e1, float x) {
    float t = clamp((x - e0) / (e1 - e0), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

inline float2 feldAnS(texture2d<float> f, int2 bl, float block, float2 pos) {
    float2 g = clamp(pos / block - 0.5, float2(0.0), float2(bl - 1));
    int2 i0 = int2(g);
    int2 i1 = min(i0 + 1, bl - 1);
    float2 fr = g - float2(i0);
    float2 a = f.read(uint2(i0)).xy, b = f.read(uint2(i1.x, i0.y)).xy;
    float2 c = f.read(uint2(i0.x, i1.y)).xy, d = f.read(uint2(i1)).xy;
    return mix(mix(a, b, fr.x), mix(c, d, fr.x), fr.y);
}

// Sprung-Anteil je Bildpaar (blockweise): wie viel des Bilds „springt“ (stand still, bewegte sich im vorigen
// Paar nicht, jetzt großer Vektor)? Menübalken ≈ 5–10 %, Kamera fährt los ≈ 50–70 % → dann keine Sperre.
struct SprungZParam { int2 bloecke; float block; float spAb, spBis, spMinAb, spMinBis, spVAb, spVBis; int vorig; };
kernel void sprungNullen(device atomic_uint* z [[buffer(0)]], uint gid [[thread_position_in_grid]]) {
    if (gid < 2) atomic_store_explicit(&z[gid], 0u, memory_order_relaxed);
}
kernel void sprungZaehlen(texture2d<float> fF [[texture(0)]], texture2d<float> kVor [[texture(1)]],
                          texture2d<float> still [[texture(2)]], device atomic_uint* z [[buffer(0)]],
                          constant SprungZParam& p [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    if (int(gid.x) >= p.bloecke.x || int(gid.y) >= p.bloecke.y) return;
    float2 pos = (float2(gid) + 0.5) * p.block;
    float2 v = fF.read(gid).xy;
    uint2 sh = uint2(clamp(pos * 0.5, float2(0.0), float2(still.get_width() - 1, still.get_height() - 1)));
    float s = still.read(sh).r;
    float m = p.vorig != 0 ? 1.0 - glatt0(p.spVAb, p.spVBis, length(feldAnS(kVor, p.bloecke, p.block, pos))) : 1.0;
    float j = glatt0(p.spAb, p.spBis, s) * glatt0(p.spMinAb, p.spMinBis, length(v)) * m;
    if (j > 0.5) atomic_fetch_add_explicit(&z[0], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit(&z[1], 1u, memory_order_relaxed);
}

inline int2 elternAn(texture2d<float, access::read> f, int2 bl, int i, int j) {
    i = clamp(i, 0, bl.x - 1); j = clamp(j, 0, bl.y - 1);
    return int2(round(f.read(uint2(i, j)).xy));
}

inline float parabel(float cm, float c0, float cp) {
    // SAD ist V-förmig: Geradenanpassung mit gleichem Winkel statt Parabel
    float den = 2.0 * (max(cm, cp) - c0);
    if (den <= 0.0) return 0.0;
    return clamp((cm - cp) / den, -0.5, 0.5);
}

// GTA6-10: zeitliche Vorhersage aus dem Rückwärtsfeld des vorigen Paars (A→P, liegt an A) – konstante Geschwindigkeit,
// wahlweise mit grober Beschleunigung aus dem Feld davor (P→P−1, liegt an P). Ergebnis in vollen Pixeln in Suchrichtung.
inline float2 zeitVorher(texture2d<float, access::read> f, texture2d<float, access::read> fAlt, constant BewegungParam& p,
                         float2 pos, thread float& vertrauen) {
    float2 xA = pos;
    if (p.zeitRueck != 0) xA = pos + feldAn(f, p.vorigBloecke, p.vorigBlock, pos);   // Stelle in A (B→A ≈ A→P)
    float2 uAP = feldAn(f, p.vorigBloecke, p.vorigBlock, xA);
    float2 vAB = -uAP;
    int2 bi = clamp(int2(xA / p.vorigBlock), int2(0), p.vorigBloecke - 1);
    float k = f.read(uint2(bi)).z;
    vertrauen = 1.0 - glatt0(p.zeitK0, p.zeitK1, k);
    if (p.zeitAlt != 0 && p.zeitBeschl != 0.0) {
        float2 w = feldAn(fAlt, p.vorigBloecke, p.vorigBlock, xA + uAP);   // P→P−1 an P
        vAB += p.zeitBeschl * (vAB + w);                                       // v_PA − v_(P−1)P
    }
    return p.zeitRueck != 0 ? -vAB : vAB;
}
inline void pruefeZ(thread Suche& s, int2 c, int2 pred, float2 lambda, int2 lim,
                    thread const Spur& sp, texture2d<float, access::read> B, int2 g, int2 zv, float lamZ, float kappe) {
    c = clamp(c, -lim, lim);
    float raw = sadSpur(sp, B, g, c);
    float k = raw + lambda.x * float(abs(c.x - pred.x)) + lambda.y * float(abs(c.y - pred.y));
    if (kZeit && lamZ > 0.0) k += lamZ * min(float(abs(c.x - zv.x) + abs(c.y - zv.y)), kappe);
    if (k < s.bestKosten) { s.bestKosten = k; s.best = c; s.bestRaw = raw; }
}
#define PRUEFE(c) pruefeZ(s, (c), pred, lamXY, lim, sp, B, p.groesse, zeitV, lamZ, p.zeitKappe)
inline void pruefeG(thread Suche& s, int2 c, int2 pred, float2 lambda, int2 lim,
                    thread const Spur& sp, texture2d<float, access::read> B, int2 g) {
    c = clamp(c, -lim, lim);
    float raw = sadSpurG(sp, B, g, c);
    float k = raw + lambda.x * float(abs(c.x - pred.x)) + lambda.y * float(abs(c.y - pred.y));
    if (k < s.bestKosten) { s.bestKosten = k; s.best = c; s.bestRaw = raw; }
}

// Eine SIMD-Gruppe je 8x8-Block der Ebene. Auf der GPU sind die linken/oberen Nachbarn derselben
// Ebene noch nicht fertig – deshalb kommt die Vorhersage im ersten Durchgang aus dem Eltern-Vektor
// und seinen Nachbarn (plus voriges Feld und Null); ein zweiter Durchgang prüft dann die
// fertigen Nachbarn derselben Ebene (wie left/up auf der CPU, nur in alle vier Richtungen).
kernel void bewegung(texture2d<float, access::read> A [[texture(0)]],
                     texture2d<float, access::read> B [[texture(1)]],
                     texture2d<float, access::read> eltern [[texture(2)]],
                     texture2d<float, access::read> vorig [[texture(3)]],
                     texture2d<float, access::write> aus [[texture(4)]],
                     texture2d<float, access::read> erst [[texture(5)]],
                     texture2d<float, access::read> zeitF [[texture(6)]],
                     texture2d<float, access::read> zeitAltF [[texture(7)]],
                     constant BewegungParam& p [[buffer(0)]],
                     device const float4* global [[buffer(1)]],
                     device const float4* globalVor [[buffer(2)]],
                     uint2 gid [[thread_position_in_grid]],
                     uint spur [[thread_index_in_simdgroup]]) {
    // Raster: x = Block·32 + Spur (Threadgroup 32 breit = eine SIMD-Gruppe je Block)
    int i = int(gid.x) / 32, j = int(gid.y);
    if (i >= p.bloecke.x || j >= p.bloecke.y) return;
    int st = p.schritt;
    int x0 = i * st + st / 2 - kBlock / 2, y0 = j * st + st / 2 - kBlock / 2;
    Spur sp;
    sp.o0 = int2(x0 + int(spur) % kBlock, y0 + int(spur) / kBlock);
    sp.o1 = sp.o0 + int2(0, 4);
    sp.a0 = A.read(uint2(clamp(sp.o0, int2(0), p.groesse - 1))).r;
    sp.a1 = A.read(uint2(clamp(sp.o1, int2(0), p.groesse - 1))).r;
    sp.ma = simd_sum(sp.a0 + sp.a1) * (1.0 / 64.0);
    int2 lim = int2(p.groesse.x / 2 + p.bereich * 2, p.groesse.y / 2 + p.bereich * 2);

    bool hatVorig = p.vorigGueltig != 0;
    int2 vorigV = int2(0);
    if (hatVorig) {
        float2 v = feldAn(vorig, p.vorigBloecke, p.vorigBlock, (float2(x0, y0) + float(kBlock) * 0.5) * p.skala);
        vorigV = int2(round(v / p.skala));
    }
    int2 zeitV = int2(0); float lamZ = 0.0;
    if (kZeit && p.zeit != 0) {
        float vt = 0.0;
        float2 v = zeitVorher(zeitF, zeitAltF, p, (float2(x0, y0) + float(kBlock) * 0.5) * p.skala, vt);
        zeitV = int2(round(v / p.skala));
        if ((p.zeit & 2) != 0) lamZ = p.zeitLam * p.lambda * vt;
    }
    int2 par = int2(0), pn1 = int2(0), pn2 = int2(0), pn3 = int2(0), pred;
    int2 nl = int2(0), nr = int2(0), no = int2(0), nu = int2(0), selbst = int2(0);
    if (p.durchgang != 0) {
        // zweiter Durchgang: Ergebnis des ersten und seiner 4 Nachbarn derselben Ebene
        selbst = elternAn(erst, p.bloecke, i, j);
        nl = elternAn(erst, p.bloecke, i - 1, j); nr = elternAn(erst, p.bloecke, i + 1, j);
        no = elternAn(erst, p.bloecke, i, j - 1); nu = elternAn(erst, p.bloecke, i, j + 1);
        int2 m1 = int2(mitte3(nl.x, nr.x, no.x), mitte3(nl.y, nr.y, no.y));
        pred = int2(mitte3(m1.x, nu.x, selbst.x), mitte3(m1.y, nu.y, selbst.y));
    } else if (p.groebste == 0) {
        // Elternblock, der die Blockmitte enthält, und die Nachbarn zur nächstgelegenen Seite
        int cx = (x0 + kBlock / 2) / 2, cy = (y0 + kBlock / 2) / 2;
        int pi = cx / kBlock, pj = cy / kBlock;
        int ox = (cx % kBlock) >= kBlock / 2 ? 1 : -1, oy = (cy % kBlock) >= kBlock / 2 ? 1 : -1;
        par = 2 * elternAn(eltern, p.elternBloecke, pi, pj);
        pn1 = 2 * elternAn(eltern, p.elternBloecke, pi + ox, pj);
        pn2 = 2 * elternAn(eltern, p.elternBloecke, pi, pj + oy);
        pn3 = 2 * elternAn(eltern, p.elternBloecke, pi + ox, pj + oy);
        pred = int2(mitte3(par.x, pn1.x, pn2.x), mitte3(par.y, pn1.y, pn2.y));
    } else {
        // gröbste Ebene: keine Eltern – Glätte zum vorigen Feld (sonst zu Null)
        pred = vorigV;
    }

    // Glätte abhängig von der Struktur des Blocks: auf einfarbigen Flächen (Nebel, Haut, Himmel) passt jeder Vektor
    // gleich gut – dort entschied sonst Rauschen oder ein Lichtwechsel für einen wilden Vektor
    float sd = sqrt(simd_sum((sp.a0 - sp.ma) * (sp.a0 - sp.ma) + (sp.a1 - sp.ma) * (sp.a1 - sp.ma)) * (1.0 / 64.0)) * 255.0;
    float lamE = p.lambda * (1.0 + kTexK * exp(-sd / kTexS));
    // Richtungsabhängige Glätte (eigene Ergänzung 24.11., Lamellenwand im Prüfstand): bei Streifen ist nur die Bewegung
    // quer zu den Streifen messbar (Blendenproblem) – längs passt jede Verschiebung gleich gut und jeder Block rät anders
    // (senkrechte Lamellen: senkrechte Vektoren zwischen −16 und +60) → Flecken. Längs der Streifen deshalb so stark zur
    // Vorhersage ziehen wie auf einfarbigen Flächen, quer dazu nicht. Maß: mittlerer Helligkeitsanstieg je Richtung.
    float2 lamXY = float2(lamE);
    if (p.richtGlaette != 0) {
        int2 q0 = clamp(sp.o0, int2(1), p.groesse - 2), q1 = clamp(sp.o1, int2(1), p.groesse - 2);
        float gx0 = A.read(uint2(q0 + int2(1, 0))).r - A.read(uint2(q0 - int2(1, 0))).r;
        float gy0 = A.read(uint2(q0 + int2(0, 1))).r - A.read(uint2(q0 - int2(0, 1))).r;
        float gx1 = A.read(uint2(q1 + int2(1, 0))).r - A.read(uint2(q1 - int2(1, 0))).r;
        float gy1 = A.read(uint2(q1 + int2(0, 1))).r - A.read(uint2(q1 - int2(0, 1))).r;
        float2 rg = sqrt(float2(simd_sum(gx0 * gx0 + gx1 * gx1), simd_sum(gy0 * gy0 + gy1 * gy1)) * (1.0 / 64.0)) * 127.5;
        lamXY = max(float2(lamE), p.lambda * (1.0 + kTexK * exp(-rg / kTexS)));
    }
    Suche s; s.best = int2(0); s.bestRaw = 0.0; s.bestKosten = 1e30;
    PRUEFE(int2(0));
    PRUEFE(pred);
    if (hatVorig) PRUEFE(vorigV);
    if (kZeit && (p.zeit & 1) != 0) PRUEFE(zeitV);
    if (kZeit && p.gVorPlatz >= 0) {
        float4 g = globalVor[p.gVorPlatz] * p.vorz / p.skala;
        PRUEFE(int2(round(g.xy)));
        PRUEFE(int2(round(g.zw)));
    }
    if (p.globalPlatz >= 0) {
        // globale Kamerabewegung (zwei häufigste Bewegungen beider Richtungen) in jedem Block anbieten:
        // bei Fensterrastern und Wiederholungen findet die lokale Suche sonst einen Scheintreffer
        float4 g = global[p.globalPlatz] * p.vorz / p.skala;
        pruefeG(s, int2(round(g.xy)), pred, lamXY, lim, sp, B, p.groesse);
        pruefeG(s, int2(round(g.zw)), pred, lamXY, lim, sp, B, p.groesse);
    }
    if (p.durchgang != 0) {
        PRUEFE(selbst); PRUEFE(nl); PRUEFE(nr); PRUEFE(no); PRUEFE(nu);
        // dazu Diagonalen und die übernächsten Nachbarn, damit sich ein richtiger Vektor weiter ausbreitet
        PRUEFE(elternAn(erst, p.bloecke, i - 1, j - 1)); PRUEFE(elternAn(erst, p.bloecke, i + 1, j - 1));
        PRUEFE(elternAn(erst, p.bloecke, i - 1, j + 1)); PRUEFE(elternAn(erst, p.bloecke, i + 1, j + 1));
        PRUEFE(elternAn(erst, p.bloecke, i - 2, j)); PRUEFE(elternAn(erst, p.bloecke, i + 2, j));
        PRUEFE(elternAn(erst, p.bloecke, i, j - 2)); PRUEFE(elternAn(erst, p.bloecke, i, j + 2));
    } else {
        PRUEFE(par); PRUEFE(pn1); PRUEFE(pn2); PRUEFE(pn3);
        if (p.groebste == 0) {
            // die übrigen Eltern-Nachbarn: bei Parallaxe liegt der richtige Vektor oft dort
            int cx = (x0 + kBlock / 2) / 2, cy = (y0 + kBlock / 2) / 2;
            int pi = cx / kBlock, pj = cy / kBlock;
            int ox = (cx % kBlock) >= kBlock / 2 ? 1 : -1, oy = (cy % kBlock) >= kBlock / 2 ? 1 : -1;
            PRUEFE(2 * elternAn(eltern, p.elternBloecke, pi - ox, pj));
            PRUEFE(2 * elternAn(eltern, p.elternBloecke, pi, pj - oy));
            PRUEFE(2 * elternAn(eltern, p.elternBloecke, pi - ox, pj - oy));
            PRUEFE(2 * elternAn(eltern, p.elternBloecke, pi - ox, pj + oy));
            PRUEFE(2 * elternAn(eltern, p.elternBloecke, pi + ox, pj - oy));
        }
    }
    // ±1-Verfeinerung, solange sie besser wird (höchstens 3 Schritte)
    for (int step = 0; step < 3; ++step) {
        int2 mitte = s.best;
        for (int dy = -1; dy <= 1; ++dy)
            for (int dx = -1; dx <= 1; ++dx)
                if (dx != 0 || dy != 0) PRUEFE(mitte + int2(dx, dy));
        if (all(s.best == mitte)) break;
    }
    // Wiederholmuster (eigene Ergänzung 24.11., Lamellenwand im Prüfstand): passt die Kamerabewegung fast so gut wie
    // der beste Treffer und liegt der Treffer weiter weg, ist er meist eine Periode daneben (Lamellen, Gitter, Fliesen).
    // Nachbarblöcke rasten sonst auf verschiedene Lamellen ein → fleckiges Zwischenbild. Dann die Kamerabewegung.
    if (p.globalPlatz >= 0 && p.kameraBonus > 0.0) {
        float4 gk = global[p.globalPlatz] * p.vorz / p.skala;
        for (int m = 0; m < 2; ++m) {
            int2 c = clamp(int2(round(m == 0 ? gk.xy : gk.zw)), -lim, lim);
            if (abs(c.x - s.best.x) + abs(c.y - s.best.y) <= 2) break;   // Treffer liegt schon an der Kamerabewegung
            float raw = sadSpurG(sp, B, p.groesse, c);
            if (raw <= s.bestRaw * (1.0 + p.kameraBonus) + 64.0 * p.kameraAbs) { s.best = c; s.bestRaw = raw; s.bestKosten = raw; break; }
        }
    }
    if (p.feinste != 0) {
        float null0 = sadSpurRoh(sp, B, p.groesse, int2(0));
        float rohBest = sadSpurRoh(sp, B, p.groesse, s.best);
        // Subpixel: Parabel durch die Rohkosten links/rechts und oben/unten
        float sx = parabel(sadSpur(sp, B, p.groesse, s.best - int2(1, 0)), s.bestRaw,
                           sadSpur(sp, B, p.groesse, s.best + int2(1, 0)));
        float sy = parabel(sadSpur(sp, B, p.groesse, s.best - int2(0, 1)), s.bestRaw,
                           sadSpur(sp, B, p.groesse, s.best + int2(0, 1)));
        // Vektoren in vollen Pixeln, Kosten je Pixel (0..255)
        if (spur == 0)
            aus.write(float4((float(s.best.x) + sx) * p.skala, (float(s.best.y) + sy) * p.skala,
                             rohBest / 64.0, null0 / 64.0), uint2(i, j));
    } else if (spur == 0) {
        aus.write(float4(float2(s.best), s.bestRaw, 0.0), uint2(i, j));
    }
}

// Gröbste Ebene (1/16): erschöpfende Suche ±bereich (höchstens kGrobR). Eine Threadgroup
// (256 Threads) je Block; das Suchfenster von B liegt im Threadgroup-Speicher, damit die vielen
// Kandidaten nicht jedes Mal die Textur lesen. Verglichen wird ein 16x16-Träger um den 8x8-Block
// (Fensterraster und Wolken sind sonst mehrdeutig). Gleichstand → früherer Kandidat.
constant int kGrobR = 16;
constant int kRandG = 4;                            // Rand des Trägers auf der 1/16-Ebene
constant int kTraeger = kBlock + 2 * kRandG;
constant int kFenster = kTraeger + 2 * kGrobR;
inline bool besser(float k, int n, float kb, int nb) { return k < kb || (k == kb && n < nb); }

kernel void grobSuche(texture2d<float, access::read> A [[texture(0)]],
                      texture2d<float, access::read> B [[texture(1)]],
                      texture2d<float, access::read> vorig [[texture(3)]],
                      texture2d<float, access::write> aus [[texture(4)]],
                      texture2d<float, access::read> erst [[texture(5)]],
                      texture2d<float, access::read> zeitF [[texture(6)]],
                      texture2d<float, access::read> zeitAltF [[texture(7)]],
                      constant BewegungParam& p [[buffer(0)]],
                      device const float4* global [[buffer(1)]],
                      device const float4* globalVor [[buffer(2)]],
                      uint2 tgPos [[threadgroup_position_in_grid]],
                      uint tid [[thread_index_in_threadgroup]]) {
    threadgroup float blockA[kTraeger * kTraeger];
    threadgroup float fenster[kFenster * kFenster];
    threadgroup float tgK[256];
    threadgroup int tgN[256];
    threadgroup float tgRaw[256];
    threadgroup int2 tgC[256];
    int i = int(tgPos.x), j = int(tgPos.y);
    int x0 = i * kBlock, y0 = j * kBlock;
    int bw = min(kBlock, p.groesse.x - x0), bh = min(kBlock, p.groesse.y - y0);
    for (int k = int(tid); k < kTraeger * kTraeger; k += 256) {
        int xx = clamp(x0 - kRandG + k % kTraeger, 0, p.groesse.x - 1);
        int yy = clamp(y0 - kRandG + k / kTraeger, 0, p.groesse.y - 1);
        blockA[k] = A.read(uint2(xx, yy)).r;
    }
    for (int k = int(tid); k < kFenster * kFenster; k += 256) {
        int xx = clamp(x0 - kRandG - kGrobR + k % kFenster, 0, p.groesse.x - 1);
        int yy = clamp(y0 - kRandG - kGrobR + k / kFenster, 0, p.groesse.y - 1);
        fenster[k] = B.read(uint2(xx, yy)).r;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    float a[64];
    for (int k = 0; k < 64; ++k) a[k] = blockA[(k / kBlock + kRandG) * kTraeger + k % kBlock + kRandG];
    int R = min(p.bereich, kGrobR);
    int2 lim = int2(p.groesse.x / 2 + R * 2, p.groesse.y / 2 + R * 2);
    bool hatVorig = p.vorigGueltig != 0;
    int2 vorigV = int2(0);
    if (hatVorig) {
        float2 v = feldAn(vorig, p.vorigBloecke, p.vorigBlock, (float2(x0, y0) + float(kBlock) * 0.5) * p.skala);
        vorigV = int2(round(v / p.skala));
    }
    int2 pred = vorigV;
    float lam = p.lambda;
    if (p.globalPlatz >= 0) {
        // zweiter Durchgang: Glätte zur globalen Bewegung, die dem ersten Ergebnis näher liegt –
        // bei Fensterrastern entscheidet sonst ein Zufall zwischen gleich guten Rasterversätzen
        float4 g = global[p.globalPlatz] * p.vorz / p.skala;
        float2 v1 = erst.read(tgPos).xy;
        float2 gw = distance(v1, g.xy) <= distance(v1, g.zw) ? g.xy : g.zw;
        pred = int2(round(gw));
        lam = p.lambdaGlobal;
    }
    int2 zeitV = int2(0); float lamZ = 0.0;
    if (kZeit && p.zeit != 0) {
        float vt = 0.0;
        float2 v = zeitVorher(zeitF, zeitAltF, p, (float2(x0, y0) + float(kBlock) * 0.5) * p.skala, vt);
        zeitV = int2(round(v / p.skala));
        if ((p.zeit & 2) != 0) lamZ = p.zeitLam * lam * vt;
    }
    // Bit 2: auf der gröbsten Ebene (erster Durchgang) Glätte zur Zeitvorhersage statt zum vorigen Feld am selben Ort
    if (kZeit && (p.zeit & 4) != 0 && p.globalPlatz < 0) pred = zeitV;
    float4 gv = kZeit && p.gVorPlatz >= 0 ? globalVor[p.gVorPlatz] * p.vorz / p.skala : float4(0.0);
    int seite = 2 * R + 1;
    const int sonder = kZeit ? 6 : 3;
    int anzahl = sonder + seite * seite;
    float kb = 1e30, rb = 0.0; int nb = 1 << 30; int2 cb = int2(0);
    for (int n = int(tid); n < anzahl; n += 256) {
        int2 c;
        if (n == 0) c = int2(0);
        else if (n == 1) c = pred;
        else if (n == 2) { if (!hatVorig) continue; c = vorigV; }
        else if (kZeit && n == 3) { if ((p.zeit & 1) == 0) continue; c = zeitV; }
        else if (kZeit && n == 4) { if (p.gVorPlatz < 0) continue; c = int2(round(gv.xy)); }
        else if (kZeit && n == 5) { if (p.gVorPlatz < 0) continue; c = int2(round(gv.zw)); }
        else { int m = n - sonder; c = int2(m % seite - R, m / seite - R); }
        c = clamp(c, -lim, lim);
        float raw;
        if (any(abs(c) > int2(kGrobR))) {
            raw = sadBlock(a, B, p.groesse, x0, y0, bw, bh, c);
        } else {
            float sum = 0.0;
            for (int y = 0; y < kTraeger; ++y) {
                int zeile = (y + c.y + kGrobR) * kFenster + c.x + kGrobR;
                for (int x = 0; x < kTraeger; ++x) sum += abs(blockA[y * kTraeger + x] - fenster[zeile + x]);
            }
            raw = sum * 255.0 * float(kBlock * kBlock) / float(kTraeger * kTraeger);
        }
        float k = raw + lam * float(abs(c.x - pred.x) + abs(c.y - pred.y));
        if (kZeit && lamZ > 0.0) k += lamZ * min(float(abs(c.x - zeitV.x) + abs(c.y - zeitV.y)), p.zeitKappe);
        if (besser(k, n, kb, nb)) { kb = k; nb = n; rb = raw; cb = c; }
    }
    tgK[tid] = kb; tgN[tid] = nb; tgRaw[tid] = rb; tgC[tid] = cb;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint s = 128; s > 0; s >>= 1) {
        if (tid < s && besser(tgK[tid + s], tgN[tid + s], tgK[tid], tgN[tid])) {
            tgK[tid] = tgK[tid + s]; tgN[tid] = tgN[tid + s]; tgRaw[tid] = tgRaw[tid + s]; tgC[tid] = tgC[tid + s];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0) aus.write(float4(float2(tgC[0]), tgRaw[0], 0.0), tgPos);
}

// Globale Bewegung: Modus der Blockvektoren beider Richtungen (rückwärts negiert) auf einer Ebene.
// Jeder Vektor ist Kandidat und bekommt eine Stimme von jedem Vektor im Abstand ≤ 1 (Ebenen-Pixel).
// G1 = meiste Stimmen, G2 = meiste Stimmen mit Abstand > 2 zu G1 (Schwenk: Hintergrund und
// mitfahrender Vordergrund/HUD). Ergebnis = Mittel der Stimmgeber, in vollen Pixeln (vorwärts).
constant int kGlobalMax = 512;
constant int kGlobalStimmen = kGlobalMax;
kernel void globalSchaetzen(texture2d<float, access::read> gF [[texture(0)]],
                            texture2d<float, access::read> gK [[texture(1)]],
                            constant int2& bl [[buffer(0)]],
                            constant float& skala [[buffer(2)]],
                            constant int& platz [[buffer(3)]],
                            device float4* aus [[buffer(1)]],
                            device float4* stimmen [[buffer(4)]],
                            uint tid [[thread_index_in_threadgroup]]) {
    threadgroup short2 v[kGlobalMax];
    threadgroup ushort zahl[kGlobalMax];
    threadgroup int redN[256];
    threadgroup int redI[256];
    int n = bl.x * bl.y, gesamt = 2 * n;
    int M = min(gesamt, kGlobalStimmen);   // gleichmäßig ausgedünnt: 512 Stimmen reichen für den Modus
    for (int m = int(tid); m < M; m += 256) {
        int q = int((long(m) * long(gesamt)) / long(M));
        int k = q % n; bool rueck = q >= n;
        uint2 pos = uint2(k % bl.x, k / bl.x);
        float2 w = rueck ? -gK.read(pos).xy : gF.read(pos).xy;
        v[m] = short2(round(w));
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (int m = int(tid); m < M; m += 256) {
        short2 c = v[m]; int z = 0;
        for (int k = 0; k < M; ++k) { short2 d = v[k] - c; z += (abs(d.x) <= 1 && abs(d.y) <= 1) ? 1 : 0; }
        zahl[m] = ushort(z);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    short2 g1 = short2(0);
    for (int runde = 0; runde < 2; ++runde) {
        int bn = -1, bi = 0;
        for (int m = int(tid); m < M; m += 256) {
            if (runde == 1) { short2 d = v[m] - g1; if (abs(d.x) <= 2 && abs(d.y) <= 2) continue; }
            if (int(zahl[m]) > bn) { bn = int(zahl[m]); bi = m; }
        }
        redN[tid] = bn; redI[tid] = bi;
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint s = 128; s > 0; s >>= 1) {
            if (tid < s && redN[tid + s] > redN[tid]) { redN[tid] = redN[tid + s]; redI[tid] = redI[tid + s]; }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }
        int beste = redI[0], besteN = redN[0];
        threadgroup_barrier(mem_flags::mem_threadgroup);
        short2 c = besteN > 0 ? v[beste] : g1;
        if (runde == 0) g1 = c;
        if (tid == 0) {
            float2 sum = 0.0; float cnt = 0.0;
            for (int k = 0; k < M; ++k) { short2 d = v[k] - c; if (abs(d.x) <= 1 && abs(d.y) <= 1) { sum += float2(v[k]); cnt += 1.0; } }
            float2 r = (cnt > 0.0 ? sum / cnt : float2(c)) * skala;
            float4 alt = aus[platz];
            float4 neu = runde == 0 ? float4(r, r) : float4(alt.xy, r);
            aus[platz] = neu; aus[0] = neu;
            // Stimmenanteil von G1/G2 (wie viel vom Bild der jeweiligen Bewegung folgt) und Längen
            float anteil = cnt / float(max(M, 1));
            float4 alt2 = stimmen[platz];
            float4 neu2 = runde == 0 ? float4(anteil, 0.0, length(r), 0.0) : float4(alt2.x, anteil, alt2.z, length(r));
            stimmen[platz] = neu2; stimmen[0] = neu2;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device);
    }
}

// 3x3-Median je Komponente (entfernt einzelne falsche Blöcke) + Szenenwechsel-Zählung
#define S2(x, y) { float t_ = min(v[x], v[y]); v[y] = max(v[x], v[y]); v[x] = t_; }
inline float median9(thread float* v) {
    S2(1,2); S2(4,5); S2(7,8); S2(0,1); S2(3,4); S2(6,7); S2(1,2); S2(4,5); S2(7,8);
    S2(0,3); S2(5,8); S2(4,7); S2(3,6); S2(1,4); S2(2,5); S2(4,7); S2(4,2); S2(6,4); S2(4,2);
    return v[4];
}

kernel void feldMedian(texture2d<float, access::read> roh [[texture(0)]],
                       texture2d<float, access::write> feld [[texture(1)]],
                       constant int2& bl [[buffer(0)]],
                       device atomic_uint* zaehler [[buffer(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (int(gid.x) >= bl.x || int(gid.y) >= bl.y) return;
    float vx[9], vy[9];
    int m = 0;
    for (int dj = -1; dj <= 1; ++dj)
        for (int di = -1; di <= 1; ++di) {
            int ii = clamp(int(gid.x) + di, 0, bl.x - 1), jj = clamp(int(gid.y) + dj, 0, bl.y - 1);
            float2 w = roh.read(uint2(ii, jj)).xy;
            vx[m] = w.x; vy[m] = w.y; ++m;
        }
    float4 r = roh.read(gid);
    feld.write(float4(median9(vx), median9(vy), r.z, r.w), gid);
    // Unerklärt: Block hat sich verändert und Bewegung erklärt wenig davon (Motion.cpp sceneCut)
    if (r.z > 5.0 && r.z > 0.6 * r.w) atomic_fetch_add_explicit(zaehler, 1u, memory_order_relaxed);
}

// --- Zusammenhängendes Feld (eigene Ergänzung 24.11., Lamellenwand im Prüfstand) ---
// Die Blocksuche entscheidet je Block fast allein; bei Wiederholmustern (Lamellen, Gitter) und strukturarmen Flächen
// passen viele Vektoren gleich gut und Nachbarn raten verschieden → Flecken. Diese Stufe minimiert auf jeder Ebene
// Bildfehler + Abweichung zu den 4 Nachbarn (gekappt bei T, damit echte Bewegungskanten bleiben; Nachbarn mit
// anderer Helligkeit zählen kaum). Schachbrett-Durchgänge: jede Hälfte liest nur fertige Nachbarn der anderen.
// Kandidaten je Block: eigener Vektor, 8 Nachbarn, ±1 Schritt. Bild-Fehler: 4x4-Raster im 8x8-Block.
struct RegelParam { int2 groesse; int2 bloecke; int schritt; float skala; float lambda; float kappe; float sigma; int paritaet; };
inline float sadNetz(texture2d<float, access::read> A, texture2d<float, access::read> B, int2 g, int2 m, float2 d) {
    int2 di = int2(round(d));
    float s = 0.0;
    for (int y = -3; y <= 3; y += 2) for (int x = -3; x <= 3; x += 2) {
        int2 pa = clamp(m + int2(x, y), int2(0), g - 1);
        int2 pb = clamp(m + int2(x, y) + di, int2(0), g - 1);
        s += abs(A.read(uint2(pa)).r - B.read(uint2(pb)).r);
    }
    return s * 255.0;
}
inline float mittelNetz(texture2d<float, access::read> A, int2 g, int2 m) {
    float s = 0.0;
    for (int y = -3; y <= 3; y += 2) for (int x = -3; x <= 3; x += 2) s += A.read(uint2(clamp(m + int2(x, y), int2(0), g - 1))).r;
    return s * (1.0 / 16.0);
}
kernel void feldRegeln(texture2d<float, access::read> A [[texture(0)]],
                       texture2d<float, access::read> B [[texture(1)]],
                       texture2d<float, access::read_write> feld [[texture(2)]],
                       constant RegelParam& p [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    int2 b = int2(gid);
    if (b.x >= p.bloecke.x || b.y >= p.bloecke.y) return;
    if (((b.x + b.y) & 1) != p.paritaet) return;
    int2 m = b * p.schritt + p.schritt / 2;
    float4 eig = feld.read(gid);
    float mi = mittelNetz(A, p.groesse, m);
    const int2 nb[4] = { int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1) };
    float2 vn[4]; float wn[4];
    for (int k = 0; k < 4; ++k) {
        int2 q = b + nb[k];
        bool drin = all(q >= int2(0)) && all(q < p.bloecke);
        q = clamp(q, int2(0), p.bloecke - 1);
        vn[k] = feld.read(uint2(q)).xy / p.skala;
        float d = (mittelNetz(A, p.groesse, q * p.schritt + p.schritt / 2) - mi) / p.sigma;
        wn[k] = drin ? exp(-d * d) : 0.0;
    }
    float2 kand[13];
    kand[0] = eig.xy / p.skala;
    for (int k = 0; k < 4; ++k) kand[1 + k] = vn[k];
    const int2 dg[4] = { int2(1, 1), int2(-1, 1), int2(1, -1), int2(-1, -1) };
    for (int k = 0; k < 4; ++k) kand[5 + k] = feld.read(uint2(clamp(b + dg[k], int2(0), p.bloecke - 1))).xy / p.skala;
    kand[9] = kand[0] + float2(1, 0); kand[10] = kand[0] - float2(1, 0); kand[11] = kand[0] + float2(0, 1); kand[12] = kand[0] - float2(0, 1);
    float bestE = 1e30; int bestI = 0;
    for (int i = 0; i < 13; ++i) {
        float2 c = kand[i];
        float e = sadNetz(A, B, p.groesse, m, c);
        for (int k = 0; k < 4; ++k) e += p.lambda * wn[k] * min(abs(c.x - vn[k].x) + abs(c.y - vn[k].y), p.kappe);
        if (e < bestE) { bestE = e; bestI = i; }
    }
    if (bestI != 0) feld.write(float4(kand[bestI] * p.skala, eig.z, eig.w), gid);
}

// --- HALO (25.11.): Blöcke für die Sichtbarkeitsprobe vorbereiten, einmal je Paar ---
// Die Felder selbst bleiben unberührt. Für die Probe zählt aber, was ein Block WIRKLICH tut: die Feld-Reparatur und
// die Glätte ziehen Ränder einer Figur (Haaransatz) auf den Hintergrundvektor, und die Kosten im Feld stammen dann noch
// vom alten Vektor. Deshalb je Block neu prüfen: eigener Vektor, Null, Vektoren der Nachbarn (Ring 1 und 3) – ein anderer
// gilt nur, wenn er klar besser passt (8x8 Punkte der Schätzebene, Subpixel). Ausgabe: xy = Vektor in Vorwärtsrichtung,
// z = Fehler je Punkt (0..255).
struct HaloNeuParam { int2 bloecke; int2 groesse; int schritt; float skala; float vz; int dicht; };
// Blockfehler 8x8 (Schätzebene) mit Subpixel-Verschiebung, je Punkt 0..255
inline float sadHalo(texture2d<float> L0, texture2d<float> L1, float2 inv, float2 m, float2 d, int dicht) {
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    float s = 0.0; int n = 0;
    int st = dicht != 0 ? 1 : 2;
    for (int y = -4; y < 4; y += st) for (int x = -4; x < 4; x += st) {
        float2 q = m + float2(x, y) + 0.5;
        s += abs(L0.sample(lin, q * inv).r - L1.sample(lin, (q + d) * inv).r); n++;
    }
    return s * 255.0 / float(n);
}
kernel void haloNeu(texture2d<float, access::read> feld [[texture(0)]],
                    texture2d<float> L0 [[texture(1)]],
                    texture2d<float> L1 [[texture(2)]],
                    texture2d<float, access::write> aus [[texture(3)]],
                    constant HaloNeuParam& p [[buffer(0)]],
                    uint2 gid [[thread_position_in_grid]]) {
    int2 b = int2(gid);
    if (b.x >= p.bloecke.x || b.y >= p.bloecke.y) return;
    float2 m = float2(b * p.schritt + p.schritt / 2);
    float2 inv = 1.0 / float2(p.groesse);
    // der eigene Vektor bleibt, solange kein anderer KLAR besser passt (Wiederholmuster: Fenstergitter, Lamellen –
    // ein Nachbar eine Periode daneben passt dort oft gleich gut)
    float2 eig = feld.read(gid).xy;
    float2 bv = eig;
    float bk = sadHalo(L0, L1, inv, m, eig / p.skala, p.dicht);
    float k0 = sadHalo(L0, L1, inv, m, float2(0.0), p.dicht);
    if (k0 + 2.0 < 0.8 * bk) { bk = k0; bv = float2(0.0); }
    const int2 richt[8] = { int2(1,0), int2(-1,0), int2(0,1), int2(0,-1), int2(1,1), int2(-1,1), int2(1,-1), int2(-1,-1) };
    for (int r = 1; r <= 3; r += 2) for (int d = 0; d < 8; ++d) {
        float2 v = feld.read(uint2(clamp(b + richt[d] * r, int2(0), p.bloecke - 1))).xy;
        if (all(abs(v - bv) < 1.0)) continue;
        float k = sadHalo(L0, L1, inv, m, v / p.skala, p.dicht);
        if (k + 2.0 < 0.8 * bk) { bk = k; bv = v; }
    }
    aus.write(float4(bv * p.vz, max(bk, 0.0), 0.0), gid);
}
// Wie haloNeu, aber eine SIMD-Gruppe (32 Threads) je Block: Lane 0 = eigener Vektor, 1 = Null, 2…17 = Nachbarn (Abstand 1, dann 3);
// jede Lane rechnet ihren Blockfehler, danach entscheidet jede Lane gleich in derselben Reihenfolge wie haloNeu (gleiches Ergebnis)
kernel void haloNeuSimd(texture2d<float, access::read> feld [[texture(0)]],
                        texture2d<float> L0 [[texture(1)]],
                        texture2d<float> L1 [[texture(2)]],
                        texture2d<float, access::write> aus [[texture(3)]],
                        constant HaloNeuParam& p [[buffer(0)]],
                        uint2 tg [[threadgroup_position_in_grid]],
                        ushort lane [[thread_index_in_simdgroup]]) {
    int2 b = int2(tg);
    if (b.x >= p.bloecke.x || b.y >= p.bloecke.y) return;
    float2 m = float2(b * p.schritt + p.schritt / 2);
    float2 inv = 1.0 / float2(p.groesse);
    const int2 richt[8] = { int2(1,0), int2(-1,0), int2(0,1), int2(0,-1), int2(1,1), int2(-1,1), int2(1,-1), int2(-1,-1) };
    float2 v = float2(0.0);
    if (lane == 0) v = feld.read(uint2(b)).xy;
    else if (lane >= 2 && lane < 18) { int i = int(lane) - 2; v = feld.read(uint2(clamp(b + richt[i & 7] * (i < 8 ? 1 : 3), int2(0), p.bloecke - 1))).xy; }
    float k = 0.0;
    if (lane == 1) k = sadHalo(L0, L1, inv, m, float2(0.0), p.dicht);
    else if (lane < 18) k = sadHalo(L0, L1, inv, m, v / p.skala, p.dicht);
    float2 bv = simd_shuffle(v, ushort(0));
    float bk = simd_shuffle(k, ushort(0));
    float k0 = simd_shuffle(k, ushort(1));
    if (k0 + 2.0 < 0.8 * bk) { bk = k0; bv = float2(0.0); }
    for (ushort i = 0; i < 16; ++i) {
        float2 vi = simd_shuffle(v, ushort(2 + i));
        float ki = simd_shuffle(k, ushort(2 + i));
        if (all(abs(vi - bv) < 1.0)) continue;
        if (ki + 2.0 < 0.8 * bk) { bk = ki; bv = vi; }
    }
    if (lane == 0) aus.write(float4(bv * p.vz, max(bk, 0.0), 0.0), uint2(b));
}
// Verlässlichkeit: niedriger Fehler UND Gegenprobe (der neu geprüfte Block der Gegenrichtung am Ziel bewegt sich gleich).
// Inhalt ohne Gegenstück (frei werdender Hintergrund) bekommt auf strukturarmen Flächen oft einen billigen Zufallsvektor –
// er gilt als unbekannt, nie als verdeckt. Ausgabe: xy = Vektor (vorwärts), z = Verlässlichkeit 0..1.
struct HaloRelParam { int2 bloecke; float block; float vz; float tol; };
kernel void haloRel(texture2d<float, access::read> neu [[texture(0)]],
                    texture2d<float, access::read> gegen [[texture(1)]],
                    texture2d<float, access::write> aus [[texture(2)]],
                    constant HaloRelParam& p [[buffer(0)]],
                    uint2 gid [[thread_position_in_grid]]) {
    if (int(gid.x) >= p.bloecke.x || int(gid.y) >= p.bloecke.y) return;
    float4 r = neu.read(gid);
    float2 pos = (float2(gid) + 0.5) * p.block;
    float2 w = feldAn(gegen, p.bloecke, p.block, pos + p.vz * r.xy);
    float tolC = p.tol + 0.1 * length(r.xy);
    float rel = (1.0 - glatt0(6.0, 12.0, r.z)) * (1.0 - glatt0(tolC, 2.0 * tolC, length(w - r.xy)));
    aus.write(float4(r.xy, rel, 0.0), gid);
}

// --- KGLATT (Runde 2, 25.11.): kantenerhaltende Feldregelung gegen Flecken auf Wiederholmustern (Lamellen) ---
// (1) 3x3-VEKTORmedian (wie der Fluss-Filter in FSR3): der Nachbarvektor mit der kleinsten Abstandssumme zu den anderen.
//     Der Median je Komponente setzt x und y verschiedener Blöcke zusammen – ein Vektor, den es nirgends gibt.
kernel void feldVektorMedian(texture2d<float, access::read> roh [[texture(0)]],
                             texture2d<float, access::write> feld [[texture(1)]],
                             constant int2& bl [[buffer(0)]],
                             device atomic_uint* zaehler [[buffer(1)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (int(gid.x) >= bl.x || int(gid.y) >= bl.y) return;
    float2 v[9];
    int m = 0;
    for (int dj = -1; dj <= 1; ++dj)
        for (int di = -1; di <= 1; ++di) {
            int ii = clamp(int(gid.x) + di, 0, bl.x - 1), jj = clamp(int(gid.y) + dj, 0, bl.y - 1);
            v[m++] = roh.read(uint2(ii, jj)).xy;
        }
    int best = 4; float bs = 1e30;
    for (int i = 0; i < 9; ++i) {
        float s = 0.0;
        for (int j = 0; j < 9; ++j) s += abs(v[i].x - v[j].x) + abs(v[i].y - v[j].y);
        if (s < bs - 1e-4 || (i == 4 && s <= bs + 1e-4)) { bs = s; best = i; }   // Gleichstand: der eigene
    }
    float4 r = roh.read(gid);
    feld.write(float4(v[best], r.z, r.w), gid);
    if (r.z > 5.0 && r.z > 0.6 * r.w) atomic_fetch_add_explicit(zaehler, 1u, memory_order_relaxed);
}
// (2) Wiederholmuster: Lamellen, Gitter und Streifen passen mit Vektoren, die sich um ganze Perioden unterscheiden, fast gleich
//     gut. Bei t = 0,5 liegt eine UNGERADE Periode daneben genau eine halbe Periode falsch – dunkle Lücke statt Lamelle. Die
//     Blocksuche rastet fleckenweise auf verschiedene Perioden ein (Lamellenwand: 65 | 175 | 100 px nebeneinander) → Flecken.
//     Je Block: hat ein anderer Vektor aus der Umgebung (Ringe 1,2,4,8,16 Blöcke) oder G1/G2 FAST denselben Bildfehler, aber
//     klar mehr Rückhalt in der Umgebung (gewichtete Modus-Stimme: ähnliche Helligkeit × verlässlicher Block), wird er genommen.
//     Nie ein Mischvektor (gewichteter Median nach Sun/Roth/Black statt Gauß); Blöcke ohne Struktur (einfarbig: Haut, Nebel,
//     Himmel) und Blöcke, deren Vektor eindeutig passt (Figur vor Hintergrund), bleiben unberührt – Bewegungskanten bleiben.
struct KgParam { int2 bloecke; int2 groesse; int schritt; float skala; float vz; float rel; float abs; float sMin; float sigma;
                 float tol; int ringe; float marg; int fein; float sMinN; float fb; float blockVoll; float koh; float aniso; float ringPot; float trel; float zMax; float gMin; };
kernel void kgStat(texture2d<float> L0 [[texture(0)]],
                   texture2d<float, access::write> stat [[texture(1)]],
                   constant KgParam& p [[buffer(0)]],
                   uint2 gid [[thread_position_in_grid]]) {
    int2 b = int2(gid);
    if (b.x >= p.bloecke.x || b.y >= p.bloecke.y) return;
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 m = float2(b * p.schritt + p.schritt / 2);
    float2 inv = 1.0 / float2(p.groesse);
    float s = 0.0, q = 0.0, jxx = 0.0, jxy = 0.0, jyy = 0.0;
    for (int y = -4; y < 4; y += 2) for (int x = -4; x < 4; x += 2) {
        float2 c = (m + float2(x, y) + 0.5) * inv;
        float l = L0.sample(lin, c).r * 255.0;
        float gx = (L0.sample(lin, c + float2(inv.x, 0)).r - L0.sample(lin, c - float2(inv.x, 0)).r) * 127.5;
        float gy = (L0.sample(lin, c + float2(0, inv.y)).r - L0.sample(lin, c - float2(0, inv.y)).r) * 127.5;
        s += l; q += l * l; jxx += gx * gx; jxy += gx * gy; jyy += gy * gy;
    }
    float mi = s / 16.0;
    // Strukturtensor: Richtung des stärksten Anstiegs (quer zu Streifen) und Kohärenz (1 = reine Streifen)
    float tr = jxx + jyy, df = sqrt((jxx - jyy) * (jxx - jyy) + 4.0 * jxy * jxy);
    float ang = 0.5 * atan2(2.0 * jxy, jxx - jyy);
    stat.write(float4(mi, sqrt(max(0.0, q / 16.0 - mi * mi)), ang, tr > 1e-3 ? df / tr : 0.0), gid);
}
// Abstand zweier Vektoren: bei Streifen (Kohärenz a > 0) zählt längs der Streifen nur ein Teil – dort passt jeder Wert
// (Blendenproblem), sonst spalten zufällige Längswerte die Stimmen derselben Periode auf
inline float kgAbstand(float2 d, float2 nr, float a) {
    float q = abs(dot(d, nr)), l = abs(dot(d, float2(-nr.y, nr.x)));
    return mix(abs(d.x) + abs(d.y), q + 0.15 * l, a);
}
kernel void kgRegel(texture2d<float, access::read> ein [[texture(0)]],
                    texture2d<float, access::write> aus [[texture(1)]],
                    texture2d<float, access::read> stat [[texture(2)]],
                    texture2d<float> L0 [[texture(3)]],
                    texture2d<float> L1 [[texture(4)]],
                    texture2d<float, access::read> gegen [[texture(5)]],
                    constant KgParam& p [[buffer(0)]],
                    device const float4* global [[buffer(1)]],
                    uint2 gid [[thread_position_in_grid]]) {
    int2 b = int2(gid);
    if (b.x >= p.bloecke.x || b.y >= p.bloecke.y) return;
    float4 e = ein.read(gid);
    float4 sx0 = stat.read(gid);
    if (sx0.y < p.sMin) { aus.write(e, gid); return; }          // ohne Struktur (Haut, Nebel, Himmel): unberührt
    if (e.z > p.zMax) { aus.write(e, gid); return; }            // passt gar nicht (Verdeckung): Sache der Reparatur/HALO
    // nur bei schneller Kamerabewegung: erst große Sprünge machen Perioden mehrdeutig; ruhige Szenen (Rauch, Funken) unberührt
    if (p.gMin > 0.0 && length(global[0].xy) < p.gMin) { aus.write(e, gid); return; }
    float2 nr = float2(cos(sx0.z), sin(sx0.z));
    float an = p.aniso * glatt0(p.koh - 0.2, p.koh, sx0.w);
    float tol0 = p.tol * p.skala;
    // Bewegungen der Umgebung gierig zu höchstens 8 Gruppen zusammenfassen (je Gruppe Gewicht und gewichtete Summe).
    // Gewicht je Nachbar: ähnliche Helligkeit (dieselbe Fläche) × verlässlicher Block × strukturiert × Ringabstand^pot
    const int2 richt[8] = { int2(1,0), int2(-1,0), int2(0,1), int2(0,-1), int2(1,1), int2(-1,1), int2(1,-1), int2(-1,-1) };
    const int rr[7] = { 1, 2, 4, 8, 16, 32, 64 };
    float2 mRep[8], mSum[8]; float mW[8];
    int K = 1;
    float w0 = 1.0 - glatt0(4.0, 12.0, e.z);
    mRep[0] = e.xy; mSum[0] = w0 * e.xy; mW[0] = w0;
    float sw = w0 + 1e-3;
    for (int r = 0; r < p.ringe; ++r) {
        float wr = pow(float(rr[r]), p.ringPot);
        for (int d = 0; d < 8; ++d) {
            int2 q = b + richt[d] * rr[r];
            if (any(q < int2(0)) || any(q >= p.bloecke)) continue;
            float4 f = ein.read(uint2(q));
            float2 s = stat.read(uint2(q)).xy;
            float dl = (s.x - sx0.x) / p.sigma;
            float w = exp(-dl * dl) * (1.0 - glatt0(4.0, 12.0, f.z)) * (s.y >= p.sMin ? 1.0 : p.sMinN) * wr;
            sw += w;
            int k = 0;
            for (; k < K; ++k) if (kgAbstand(f.xy - mRep[k], nr, an) < tol0 + p.trel * length(mRep[k])) break;
            if (k == K) { if (K == 8) continue; mRep[K] = f.xy; mSum[K] = float2(0.0); mW[K] = 0.0; K++; }
            mW[k] += w; mSum[k] += w * f.xy;
        }
    }
    // Gegenprobe: zeigt das Feld der Gegenrichtung am Ziel p + c auf −c, sehen beide Felder dieselbe Periode
    float2 pos = (float2(b) + 0.5) * p.blockVoll;
    float2 v0 = e.xy;
    float s0 = mW[0] / sw;
    float c0 = max(0.0, 1.0 - length(feldAn(gegen, p.bloecke, p.blockVoll, pos + v0) + v0) / (tol0 + p.trel * length(v0)));
    s0 += p.fb * c0;
    float2 inv = 1.0 / float2(p.groesse);
    float2 m = float2(b * p.schritt + p.schritt / 2);
    float k0 = sadHalo(L0, L1, inv, m, v0 / p.skala, 0);
    float kmax = k0 * (1.0 + p.rel) + p.abs;   // andere Vektoren nur, wenn fast so gut wie der eigene
    float2 best = v0; float bestS = s0, bestK = k0; int bestM = 0;
    float4 g = global[0] * p.vz;
    for (int i = 1; i < K + 2; ++i) {
        float2 c; int mk;
        if (i < K) { c = mRep[i]; mk = i; }
        else {
            // G1/G2: Stimme der Gruppe, zu der sie gehören (passen oft besser als deren erster Vertreter)
            c = i == K ? g.xy : g.zw; mk = -1;
            for (int k = 0; k < K; ++k) if (kgAbstand(c - mRep[k], nr, an) < tol0 + p.trel * length(mRep[k])) { mk = k; break; }
            if (mk <= 0) continue;
        }
        float tc = tol0 + p.trel * length(c);
        float s = mW[mk] / sw;
        if (p.fb > 0.0) s += p.fb * max(0.0, 1.0 - length(feldAn(gegen, p.bloecke, p.blockVoll, pos + c) + c) / tc);
        if (s <= bestS * (1.0 + p.marg) + 0.02) continue;
        float k = sadHalo(L0, L1, inv, m, c / p.skala, 0);
        if (an > 0.5) {
            // Streifen: dieselbe Periode mit dem eigenen Längswert (der passt an diesem Block schon)
            float2 tt = float2(-nr.y, nr.x);
            float2 c2 = nr * dot(c, nr) + tt * dot(v0, tt);
            float k2 = sadHalo(L0, L1, inv, m, c2 / p.skala, 0);
            if (k2 < k) { k = k2; c = c2; }
        }
        if (k > kmax) continue;
        best = c; bestS = s; bestK = k; bestM = mk;
    }
    // innerhalb der gewählten Bewegung gewichtet mitteln (gemeinsame Bewegung statt Zufallswert längs der Streifen) –
    // nie über Gruppen hinweg, also kein Mischvektor zwischen Perioden oder zwischen Figur und Hintergrund
    if (p.fein != 0 && mW[bestM] > 1e-3) {
        float2 c = mSum[bestM] / mW[bestM];
        float k = sadHalo(L0, L1, inv, m, c / p.skala, 0);
        if (k <= max(bestK, kmax)) { best = c; bestK = k; }
    }
    aus.write(float4(best, e.z + max(0.0, bestK - k0), e.w), gid);
}

// --- Fremdes Bewegungsfeld (Apple VTOpticalFlow, 24.11.): Pixel-Fluss → Blockfelder ---
// Je Block der Median aus 3x3 Proben um die Blockmitte (robust an Kanten), skaliert auf volle Pixel.
struct FremdParam { int2 bloecke; float block; float skala; float vorz; float wert; };
kernel void feldFremd(texture2d<float> fluss [[texture(0)]],
                      texture2d<float, access::read> alt [[texture(1)]],
                      texture2d<float, access::write> feld [[texture(2)]],
                      constant FremdParam& p [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (int(gid.x) >= p.bloecke.x || int(gid.y) >= p.bloecke.y) return;
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 groesse = float2(fluss.get_width(), fluss.get_height());
    float2 mitte = (float2(gid) + 0.5) * p.block / p.skala;          // in Fluss-Pixeln
    float vx[9], vy[9]; int n = 0;
    for (int dy = -1; dy <= 1; ++dy) for (int dx = -1; dx <= 1; ++dx) {
        float2 v = fluss.sample(lin, (mitte + float2(dx, dy) * p.block / p.skala * 0.33) / groesse).xy;
        vx[n] = v.x; vy[n] = v.y; ++n;
    }
    float4 a = alt.read(gid);
    feld.write(float4(float2(median9(vx), median9(vy)) * p.wert * p.vorz, a.z, a.w), gid);
}

// --- Feld-Reparatur (eigene Ergänzung 24.11., Vergleich im Prüfstand) ---
// Gegenprobe zwischen den beiden Feldern: ein Block mit Vektor v muss am Ziel im anderen Bild auf Inhalt zeigen,
// der sich mit −v zurückbewegt. Sonst ist v ein Zufallstreffer auf einer strukturarmen Fläche (Tank mit waagerechten
// Streifen, Himmel): typischerweise frei werdender Hintergrund, in den die Nachbarschaft der Figur ihre Bewegung
// hineingezogen hat. Solche Blöcke bekommen den Vektor des stimmigen Nachbarn (5x5), der der Kamerabewegung am
// nächsten ist – Hintergrund folgt der Kamera, die Figur davor hat ihre eigene Bewegung. Markiert als verdeckt.
struct ReparaturParam { int2 bloecke; float block; float vorz; float tolAbs; float tolRel; int globalAn; int durchgang; };
inline float gegenFehler(texture2d<float, access::read> gegen, int2 bl, float block, float2 pos, float2 v) {
    return length(feldAn(gegen, bl, block, pos + v) + v);
}
kernel void feldReparatur(texture2d<float, access::read> feld [[texture(0)]],
                          texture2d<float, access::read> gegen [[texture(1)]],
                          texture2d<float, access::write> aus [[texture(2)]],
                          texture2d<float, access::write> verdeckt [[texture(3)]],
                          texture2d<float, access::read> verdecktVorher [[texture(4)]],
                          constant ReparaturParam& p [[buffer(0)]],
                          device const float4* global [[buffer(1)]],
                          uint2 gid [[thread_position_in_grid]]) {
    int2 b = int2(gid);
    if (b.x >= p.bloecke.x || b.y >= p.bloecke.y) return;
    float4 eig = feld.read(gid);
    float2 pos = (float2(b) + 0.5) * p.block;
    float2 v = eig.xy;
    float2 g = p.globalAn != 0 ? global[0].xy * p.vorz : float2(0.0);
    // Verdeckungs-Zeichen: v widerspricht der Gegenprobe, am Ziel bewegt sich der Inhalt wie der Hintergrund
    // (Kamera), und v selbst ist keine Hintergrundbewegung → v ist die Bewegung der Figur, in deren frei gewordene
    // Fläche die Nachbarschaft sie hineingezogen hat. Alles andere (verrauschte Flächen auf der Figur) bleibt.
    float2 gv = feldAn(gegen, p.bloecke, p.block, pos + v);
    bool widerspruch = length(gv + v) > max(p.tolAbs, p.tolRel * length(v));
    bool zielHinten = length(gv + g) <= max(p.tolAbs, p.tolRel * length(g));
    bool selbstVorn = length(v - g) > 2.0 * p.tolAbs;
    if (!(widerspruch && zielHinten && selbstVorn)) { aus.write(eig, gid); verdeckt.write(float4(0.0), gid); return; }
    // Ersatz: stimmiger Nachbar (5x5) nahe der Hintergrundbewegung, sonst die Hintergrundbewegung selbst
    float bestD = 1e9; float2 bestV = g;
    for (int dy = -2; dy <= 2; ++dy) for (int dx = -2; dx <= 2; ++dx) {
        if (dx == 0 && dy == 0) continue;
        int2 n = clamp(b + int2(dx, dy), int2(0), p.bloecke - 1);
        float2 vn = feld.read(uint2(n)).xy;
        float2 pn = (float2(n) + 0.5) * p.block;
        if (gegenFehler(gegen, p.bloecke, p.block, pn, vn) > max(p.tolAbs, p.tolRel * length(vn))) continue;
        float d = length(vn - g);
        if (d < bestD) { bestD = d; bestV = vn; }
    }
    if (bestD > 2.0 * p.tolAbs) bestV = g;
    aus.write(float4(bestV, eig.z, eig.w), gid);
    verdeckt.write(float4(1.0), gid);
}
// „Wellig statt Punkte“ (25.11., Nutzerwunsch, Vorbild Apple): das Blockfeld glätten (Gauß über ±rad Blöcke,
// optional robust gegen Ausreißer), dann eine Bewegung je Pixel. Fehler werden so zu weichen Verbiegungen statt Flecken.
struct WeichParam { int2 bloecke; int rad; float sigma; float robust; };
kernel void feldWeich(texture2d<float, access::read> q [[texture(0)]], texture2d<float, access::write> z [[texture(1)]],
                      constant WeichParam& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (int(gid.x) >= p.bloecke.x || int(gid.y) >= p.bloecke.y) return;
    float4 m = q.read(gid);
    float2 s = 0; float ws = 0;
    for (int dy = -p.rad; dy <= p.rad; ++dy) for (int dx = -p.rad; dx <= p.rad; ++dx) {
        int2 o = clamp(int2(gid) + int2(dx, dy), int2(0), p.bloecke - 1);
        float4 v = q.read(uint2(o));
        float g = exp(-float(dx * dx + dy * dy) / (2.0 * p.sigma * p.sigma));
        float2 d = v.xy - m.xy;
        float r = p.robust > 0 ? 1.0 / (1.0 + dot(d, d) / (p.robust * p.robust)) : 1.0;
        s += v.xy * g * r; ws += g * r;
    }
    z.write(float4(s / max(ws, 1e-6), m.zw), gid);
}

kernel void feldKopieren(texture2d<float, access::read> q [[texture(0)]], texture2d<float, access::write> z [[texture(1)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= z.get_width() || gid.y >= z.get_height()) return;
    z.write(q.read(gid), gid);
}


// WAHL-WEICH (Nov. 2026): wo die gewählten Vektoren im Umfeld stark streuen (dünne, schnell bewegte Masten/Kabel,
// Splitter an Figurkanten), weich zum gaußgewichteten Mittel des Umfelds ziehen – zusammenhängend verwischt statt
// in Blöcken zerrissen (wie Apple LL). Ruhige Bereiche (geringe Streuung) bleiben unverändert.
struct WahlWeichParam { int rad; int schritt; float tv0; float tvRel; float staerke; int art; };
kernel void wahlWeichen(texture2d<float, access::read> ein [[texture(0)]], texture2d<float, access::write> aus [[texture(1)]],
                        constant WahlWeichParam& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    int w = int(ein.get_width()), h = int(ein.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    float4 m = ein.read(gid);
    float4 s = 0; float4 s2 = 0; float ws = 0;
    float sig = float(p.rad * p.schritt) * 0.6;
    for (int dy = -p.rad; dy <= p.rad; ++dy) for (int dx = -p.rad; dx <= p.rad; ++dx) {
        int2 o = clamp(int2(gid) + int2(dx, dy) * p.schritt, int2(0), int2(w - 1, h - 1));
        float4 v = ein.read(uint2(o));
        float d2 = float(dx * dx + dy * dy) * float(p.schritt * p.schritt);
        float g = exp(-d2 / (2.0 * sig * sig));
        s += v * g; s2 += v * v * g; ws += g;
    }
    float4 mu = s / ws, var = max(s2 / ws - mu * mu, 0.0);
    float sf = sqrt(var.x + var.y), sk = sqrt(var.z + var.w);
    float tf = p.tv0 + p.tvRel * length(mu.xy), tk = p.tv0 + p.tvRel * length(mu.zw);
    float uf = smoothstep(tf, 2.0 * tf, sf) * p.staerke, uk = smoothstep(tk, 2.0 * tk, sk) * p.staerke;
    if (p.art == 1) uf = 0.0;
    float4 r = float4(mix(m.xy, mu.xy, uf), mix(m.zw, mu.zw, uk));
    aus.write(r, gid);
}
// --- Live HUD Lock (HudLock.h) auf der halben Größe ---
kernel void hudZustand(texture2d<float, access::read> luma [[texture(0)]],
                       texture2d<float, access::read> vorher [[texture(1)]],
                       texture2d<float, access::read> stillAlt [[texture(2)]],
                       texture2d<float, access::read> heldAlt [[texture(3)]],
                       texture2d<float, access::write> stillNeu [[texture(4)]],
                       texture2d<float, access::write> heldNeu [[texture(5)]],
                       constant int& erstes [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    int w = int(luma.get_width()), h = int(luma.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    if (erstes != 0) { stillNeu.write(float4(0.0), gid); heldNeu.write(float4(0.0), gid); return; }
    int x = int(gid.x), y = int(gid.y);
    int v = int(round(luma.read(gid).r * 255.0));
    bool still = abs(v - int(round(vorher.read(gid).r * 255.0))) < 5;
    float s = stillAlt.read(gid).r;
    s = still ? s + (1.0 - s) * 0.06 : 0.0;
    // Kontrast: größter Unterschied zu den 4 Nachbarn
    int c = 0;
    if (x > 0)     c = max(c, abs(v - int(round(luma.read(uint2(x - 1, y)).r * 255.0))));
    if (x + 1 < w) c = max(c, abs(v - int(round(luma.read(uint2(x + 1, y)).r * 255.0))));
    if (y > 0)     c = max(c, abs(v - int(round(luma.read(uint2(x, y - 1)).r * 255.0))));
    if (y + 1 < h) c = max(c, abs(v - int(round(luma.read(uint2(x, y + 1)).r * 255.0))));
    float hc = heldAlt.read(gid).r;
    hc = still ? max(float(c), hc * 0.97) : float(c);
    stillNeu.write(float4(s), gid);
    heldNeu.write(float4(hc), gid);
}

inline float glatt(float e0, float e1, float x) {
    float t = clamp((x - e0) / (e1 - e0), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

kernel void hudMaske(texture2d<float, access::read> still [[texture(0)]],
                     texture2d<float, access::read> held [[texture(1)]],
                     texture2d<float, access::write> maske [[texture(2)]],
                     uint2 gid [[thread_position_in_grid]]) {
    int w = int(still.get_width()), h = int(still.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    // Gesperrt: lange genug still (0,80..0,95) und eine Kante innerhalb von 1 Pixel
    float stillness = glatt(0.80, 0.95, still.read(gid).r);
    float edge = 0.0;
    if (stillness > 0.0) {
        for (int dy = -1; dy <= 1; ++dy)
            for (int dx = -1; dx <= 1; ++dx) {
                int xx = int(gid.x) + dx, yy = int(gid.y) + dy;
                if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
                uint2 q = uint2(xx, yy);
                edge = max(edge, glatt(10.0, 25.0, held.read(q).r) * glatt(0.80, 0.95, still.read(q).r));
            }
    }
    // auf 8 Bit gerundet wie die Gray-Maske im Original
    maske.write(float4(round(stillness * edge * 255.0) / 255.0), gid);
}

// --- Vektorwahl je Pixel (halbe Größe): unter den nächsten Blockvektoren des Vorwärts- und des
// (negierten) Rückwärtsfelds am Herkunftsort jeweils den nehmen, unter dem A(p−t·v) und B(p+(1−t)·v)
// lokal am besten zusammenpassen – statt der bilinearen Mischung, die an Objektkanten verschmiert.
struct WahlParam {
    float2 groesse;      // halbe Größe in Pixeln
    int2 bloecke;
    float block;         // Blockgröße in vollen Pixeln
    float t;
    float lambda;        // leichte Bindung an den bilinearen Vektor (je vollem Pixel)
    float abstand;       // Abstand der Fensterpunkte (halbe Pixel)
    int radius;          // Nachbarblöcke je Seite
    int schrittB;        // Blockschritt der Kandidaten
    int global;          // globale Bewegung vorhanden
    float kostenAb, kostenBis; // Restfehler je Fensterpunkt (0..1), ab dem die Stelle unsicher wird
    float inkAb, inkBis;       // Vorwärts/Rückwärts-Widerspruch (volle Pixel), ab dem sie unsicher wird
    float inkRel;              // davon abgezogener Anteil der Vektorlänge
    float erklAb, erklBis;     // erklärter Anteil, ab dem die Bewegung als verlässlich gilt
    float g2Ab, g2Bis;         // Stimmenanteil von G2, ab dem sie als Schwenk zählt
    float s1Ab, s1Bis;         // Stimmenanteil von G1, ab dem die Kamera als stehend gilt
    float panAb, panBis;       // Schwenk (Pixel der Vektorwahl), ab dem Stellen mit globaler Bewegung sicher sind
    int splat;                 // 0 aus, 1 Splat-Gewinner als Kandidat/Anker, 2 dazu ohne Fixpunkt
    float splatTie;            // Gleichstand (Fensterkosten), bei dem der Vordergrund gewinnt
    float splatPrio;           // Vorrang, ab dem ein Splat-Gewinner als Vordergrund gilt
    int splatAnker;            // Splat-Gewinner als Anker der Bindung: 0 nie, 1 immer, 2 nur Vordergrund
    float splatAus;            // Vordergrund-Ausdehnung: Umkreis in vollen Pixeln (0 = aus)
    float splatAusMax;         // … nur bis zu diesen Fensterkosten (Summe der 5 Punkte, 0..1)
    float splatHitSchw;        // Treffer-Code, ab dem die eigene Stelle als getroffen gilt (0,75 sicher, 0,375 hier)
    int splatVerd;             // verdeckt/aufgedeckt: Hypothese der fehlenden Seite = Gewinner der sichtbaren Seite
    int fein;                  // FEINSUCHE (aus v2): gewählte Vektoren je Pixel um ±1 / ±½ Wahl-Pixel nachsuchen (0 = aus)
    float feinAb;              // … nur wo die Fensterkosten (Summe der 5 Punkte, 0..1) darüber liegen
    float feinLam;             // Strafe je Schritt (Summe der 5 Punkte)
    float vk;                  // VK (GTA6-9): Bewegung P→A am Herkunftsort in A fortgesetzt als Kandidat (Faktor; 0 = aus)
    float vkTie;               // … gewinnt auch bei Gleichstand bis zu diesen Fensterkosten (Summe 5 Punkte)
};

inline float glattW(float e0, float e1, float x) {
    float t = clamp((x - e0) / (e1 - e0), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

inline float fensterSAD(texture2d<float> LA, texture2d<float> LB, sampler s, float2 q, float2 va, float2 vb, float2 inv, float ab) {
    float sum = 0.0;
    sum += abs(LA.sample(s, (q - va) * inv).r - LB.sample(s, (q + vb) * inv).r);
    sum += abs(LA.sample(s, (q - va + float2(ab, 0)) * inv).r - LB.sample(s, (q + vb + float2(ab, 0)) * inv).r);
    sum += abs(LA.sample(s, (q - va - float2(ab, 0)) * inv).r - LB.sample(s, (q + vb - float2(ab, 0)) * inv).r);
    sum += abs(LA.sample(s, (q - va + float2(0, ab)) * inv).r - LB.sample(s, (q + vb + float2(0, ab)) * inv).r);
    sum += abs(LA.sample(s, (q - va - float2(0, ab)) * inv).r - LB.sample(s, (q + vb - float2(0, ab)) * inv).r);
    return sum;
}

// --- HUD-Schutz in voller Auflösung (PushFPS 4.4: Live HUD Lock, Crosshair-Fill, Overlay-Compose) ---
// Zustand je Pixel: x = Stillstand, y = gehaltener Kontrast, z = in diesem Paar gleich (≤ 2/255)
inline float maxKanal(float3 d) { return max(d.r, max(d.g, d.b)); }
inline float hellig(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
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
    float aend = maxKanal(abs(c - alt.read(gid).rgb));      // größter Kanal statt Luma (wie PushFPS)
    float v = hellig(c), k = 0.0;
    int x = int(gid.x), y = int(gid.y);
    if (x > 0)     k = max(k, abs(v - hellig(neu.read(uint2(x - 1, y)).rgb)));
    if (x + 1 < w) k = max(k, abs(v - hellig(neu.read(uint2(x + 1, y)).rgb)));
    if (y > 0)     k = max(k, abs(v - hellig(neu.read(uint2(x, y - 1)).rgb)));
    if (y + 1 < h) k = max(k, abs(v - hellig(neu.read(uint2(x, y + 1)).rgb)));
    float4 s = zAlt.read(gid);
    bool still = aend < 0.02;
    // eigene Ergänzung: kleine Ausreißer der Karte (Rauschen bis zur doppelten Schwelle) halbieren nur,
    // statt den Stillstand ganz zu löschen – echte Bewegung (größer) löscht sofort
    s.x = still ? s.x + (1.0 - s.x) * 0.06 : (aend < 0.04 && erstes == -1 ? s.x * 0.5 : 0.0);
    s.y = still ? max(k, s.y * 0.97) : k;
    s.z = aend <= 2.0 / 255.0 + 1e-4 ? 1.0 : 0.0;
    zNeu.write(s, gid);
}

// Maske in voller Auflösung: still · Kante (3x3 nur über selbst stille Nachbarn) – dazu in der Fadenkreuz-Zone
// (Bildmitte) ohne Anlaufzeit, wenn die Stelle in diesem Paar gleich bleibt und genug Nachbarn auch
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
            if (n3 >= 4 && n5 >= 6) m = max(m, kante);   // inkl. Mitte: 3 bzw. 5 Nachbarn wie PushFPS
        }
    }
    maske.write(float4(m), gid);
}

// Binäre Maske, um „wachsen“ Pixel verbreitert (PushOverlay grow)
struct BinParam { int wachsen; int zonen; int rad; int strich; float strichW; float strichStill; int strichS; };
// UT (GTA6-8): dünne, kontrastreiche, in A und B gleiche Striche (Untertitel-„I“, Schrift über bewegtem Hintergrund).
// Kern = Grat quer zum Strich (heller oder dunkler als beide Seiten im Abstand d, 2d) in A, Mitte und beide Seiten
// zwischen A und B unverändert. Die lange Stillstands-Anlaufzeit der HUD-Maske entfällt hier (wirkt ab dem ersten Paar).
struct StrichParam { int d; float still; float k0; float k1; int s; };   // s = Raster (4K: 2, jede zweite Zeile/Spalte)
kernel void strichKern(texture2d<float, access::read> neuRGB [[texture(0)]],
                       texture2d<float, access::read> altRGB [[texture(1)]],
                       texture2d<float, access::write> aus [[texture(2)]],
                       texture2d<float, access::read> lumaB [[texture(3)]],
                       constant StrichParam& p [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    int w = int(neuRGB.get_width()), h = int(neuRGB.get_height());
    if (int(gid.x) >= int(aus.get_width()) || int(gid.y) >= int(aus.get_height())) return;
    int2 g = min(int2(gid) * p.s, int2(w - 1, h - 1));
    // zuerst der Grat in B (Luma, 8 Bit – billig), erst dann A/B-Gleichheit an Mitte und Flanken (RGB)
    float vb = lumaB.read(uint2(g)).r, k = 0.0;
    int2 f0 = g, f1 = g;
    for (int ach = 0; ach < 2; ++ach) for (int m = 1; m <= 2; ++m) {
        int2 e = (ach == 0 ? int2(1, 0) : int2(0, 1)) * (p.d * m);
        int2 q0 = clamp(g - e, int2(0), int2(w - 1, h - 1)), q1 = clamp(g + e, int2(0), int2(w - 1, h - 1));
        float l = lumaB.read(uint2(q0)).r, r = lumaB.read(uint2(q1)).r;
        float grat = max(min(vb - l, vb - r), min(l - vb, r - vb));
        if (grat > k) { k = grat; f0 = q0; f1 = q1; }
    }
    float kw = glatt(p.k0, p.k1, k);
    if (kw > 0.0) {
        float3 a = altRGB.read(uint2(g)).rgb, b = neuRGB.read(uint2(g)).rgb;
        if (!(maxKanal(abs(a - b)) < p.still) ||
            !(abs(hellig(altRGB.read(uint2(f0)).rgb) - lumaB.read(uint2(f0)).r) < p.still) ||
            !(abs(hellig(altRGB.read(uint2(f1)).rgb) - lumaB.read(uint2(f1)).r) < p.still)) kw = 0.0;
    }
    aus.write(float4(kw), gid);
}
kernel void hudBinaer(texture2d<float, access::read> maske [[texture(0)]],
                      texture2d<float, access::write> bin [[texture(1)]],
                      texture2d<float, access::read> neuRGB [[texture(2)]],
                      texture2d<float, access::read> altRGB [[texture(3)]],
                      texture2d<float, access::read> strich [[texture(4)]],
                      constant BinParam& p [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    int w = int(maske.get_width()), h = int(maske.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    float b = 0.0;
    int wachsen = p.wachsen;
    for (int dy = -wachsen; dy <= wachsen && b == 0.0; ++dy) for (int dx = -wachsen; dx <= wachsen; ++dx) {
        int xx = int(gid.x) + dx, yy = int(gid.y) + dy;
        if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
        if (maske.read(uint2(xx, yy)).r > 0.5) { b = 1.0; break; }
    }
    // HUD-Zonen (24.11., nach dem Spielbild des Nutzers: Balken oben links, Geld oben rechts, Minikarte unten links):
    // dort zählt jedes Pixel als HUD, das zwischen A und B stillsteht (+ rad px Rand für die Kantenglättung) –
    // fängt auch flache Innenflächen und Schrift, die Bypass’ Maske nur an den Kanten erkennt
    if (b == 0.0 && p.zonen != 0) {
        float2 u = (float2(gid) + 0.5) / float2(w, h);
        bool oben = u.y < 0.115 && (u.x < 0.160 || u.x > 0.870), karte = u.y > 0.790 && u.x < 0.200;
        if (oben || karte) {
            for (int dy = -p.rad; dy <= p.rad && b == 0.0; ++dy) for (int dx = -p.rad; dx <= p.rad; ++dx) {
                uint2 o = uint2(clamp(int(gid.x) + dx, 0, w - 1), clamp(int(gid.y) + dy, 0, h - 1));
                float3 d = abs(neuRGB.read(o).rgb - altRGB.read(o).rgb);
                if (max(d.x, max(d.y, d.z)) < 8.0 / 255.0) { b = 0.75; break; }   // 0,75 = nur Zone (VORNE darf davor)
            }
        }
    }
    // UT: Strichkern im Umkreis rad und die Stelle selbst zwischen A und B (fast) gleich → Schrift (Kantenglättung/Umriss mit)
    if (b == 0.0 && p.strich != 0) {
        int sw = int(strich.get_width()), sh = int(strich.get_height()), rs = max(1, p.rad / p.strichS);
        int2 g0 = int2(gid) / p.strichS;
        bool nah = false;
        for (int dy = -rs; dy <= rs && !nah; ++dy) for (int dx = -rs; dx <= rs; ++dx) {
            uint2 o = uint2(clamp(g0.x + dx, 0, sw - 1), clamp(g0.y + dy, 0, sh - 1));
            if (strich.read(o).r > 0.5) { nah = true; break; }
        }
        if (nah) {
            float3 d = abs(neuRGB.read(gid).rgb - altRGB.read(gid).rgb);
            if (max(d.x, max(d.y, d.z)) < p.strichStill) b = p.strichW;
        }
    }
    bin.write(float4(b), gid);
}

// HUD vor der Zwischenbildberechnung herausfüllen (PushOverlayFill): maskierte Pixel bekommen den nächsten
// unmaskierten Hintergrund aus 8 Richtungen (gewichtet 1/Abstand). Bewegungsschätzung und Verschiebung
// sehen das HUD dann gar nicht – es kann weder Vektoren verfälschen noch mitgezogen werden.
kernel void hudFuellen(texture2d<float, access::read> rgb [[texture(0)]],
                       texture2d<float, access::read> luma [[texture(1)]],
                       texture2d<float, access::read> bin [[texture(2)]],
                       texture2d<float, access::write> rgbF [[texture(3)]],
                       texture2d<float, access::write> lumaF [[texture(4)]],
                       constant int& reich [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    int w = int(rgb.get_width()), h = int(rgb.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    if (bin.read(gid).r < 0.5) { rgbF.write(float4(rgb.read(gid).rgb, 1.0), gid); lumaF.write(luma.read(gid), gid); return; }
    const int2 richt[8] = { int2(1,0), int2(-1,0), int2(0,1), int2(0,-1), int2(1,1), int2(-1,-1), int2(1,-1), int2(-1,1) };
    float3 sc = float3(0.0); float sl = 0.0, sw = 0.0;
    for (int r = 0; r < 8; ++r) {
        for (int k = 1; k <= reich; ++k) {
            int2 q = int2(gid) + richt[r] * k;
            if (q.x < 0 || q.y < 0 || q.x >= w || q.y >= h) break;
            if (bin.read(uint2(q)).r < 0.5) {
                float g = 1.0 / float(k);
                sc += rgb.read(uint2(q)).rgb * g; sl += luma.read(uint2(q)).r * g; sw += g;
                break;
            }
        }
    }
    if (sw > 0.0) { rgbF.write(float4(sc / sw, 1.0), gid); lumaF.write(float4(sl / sw), gid); }
    else { rgbF.write(float4(rgb.read(gid).rgb, 1.0), gid); lumaF.write(luma.read(gid), gid); }
}

// --- Vorwärts-Splatting (SPLAT, Versuch 25.11., wie FSR3-Zwischenbild / NvOFFRUC, Vorrang umgekehrt) ---
// Jeder Block beider Felder wird an seinen Ort zur Zeit t geworfen (A-Blöcke: pos + t·v, B-Blöcke: pos − (1−t)·v).
// Treffen sich mehrere, gewinnt der mit dem größten Schlüssel: Vorrang = Abweichung von der Kamerabewegung G1
// (Vordergrund, im Third-Person-Schwenk steht die Figur, der Hintergrund läuft), mal Verlässlichkeit. So schlägt
// der stehende Kopf den Hintergrund, der „durch ihn hindurch“ zu beiden echten Bildern passt. Wo kein A-Block
// landet, ist die Stelle aufgedeckt (nur B zeigt sie), wo kein B-Block landet, verdeckt (nur A).
struct SplatParam { int2 bloecke; int2 groesse; float block; float t; float skala; float R; int richtung; int global; int asym; float nullAb;
                   float konAbs; float konRel; int nachbar; int fuss; int dil; int norm; int nahR; int randSplat; };
// Gegenprobe: am anderen Ende muss das Gegenfeld −v zeigen (bester der 3x3 Blöcke dort; an Bewegungskanten wäre die
// bilineare Probe ein Gemisch). Sonst Zufallstreffer auf glatter Fläche (Wolke, Himmel) oder verdeckter Inhalt.
inline bool splatStimmig(texture2d<float, access::read> gegen, constant SplatParam& p, int richtung, int2 b, float2 v) {
    if (p.konAbs <= 0.0) return true;
    float2 pos = (float2(b) + 0.5) * p.block;
    float2 ende = richtung == 0 ? pos + v : pos - v;
    int2 c = int2(round(ende / p.block - 0.5));
    float inc = 1e9;
    for (int dy = -1; dy <= 1; ++dy) for (int dx = -1; dx <= 1; ++dx) {
        int2 q = clamp(c + int2(dx, dy), int2(0), p.bloecke - 1);
        float2 g = gegen.read(uint2(q)).xy;
        inc = min(inc, richtung == 0 ? length(g + v) : length(g - v));
    }
    return inc <= max(p.konAbs, p.konRel * length(v));
}
inline float2 splatRoh(float4 f, int richtung) { return richtung == 0 ? f.xy : -f.xy; }
kernel void splatNullen(device uint* a [[buffer(0)]], device uint* b [[buffer(1)]], constant uint& n [[buffer(2)]],
                        uint gid [[thread_position_in_grid]]) {
    if (gid < n) { a[gid] = 0u; b[gid] = 0u; }
}
// Je Block: wirksamer Vektor (vorwärts gerichtet) und Vorrang → eff (xy = Vektor, z = Vorrang, w = Fehler je Pixel);
// dann mit atomarem Maximum in die 5x5 Pixel um seinen Ort zur Zeit t werfen
kernel void splatFeld(texture2d<float, access::read> feld [[texture(0)]],
                      texture2d<float, access::read> gegen [[texture(1)]],
                      texture2d<float, access::write> eff [[texture(2)]],
                      device atomic_uint* buf [[buffer(0)]],
                      constant SplatParam& p [[buffer(1)]],
                      device const float4* global [[buffer(2)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (int(gid.x) >= p.bloecke.x || int(gid.y) >= p.bloecke.y) return;
    float2 g1 = p.global != 0 ? global[0].xy : float2(0.0);
    float4 f = feld.read(gid);
    float2 v = splatRoh(f, p.richtung);
    float z = f.z, w = f.w;
    bool unsinn = false;
    // GANZ (30.11.): Randläufer – das Ende des Vektors liegt ganz außerhalb des anderen Bilds (Mast läuft links hinaus).
    // Dort sind Blockfehler und Gegenprobe bedeutungslos (verglichen wird mit dem geklemmten Rand); verlässlich ist der
    // Block, wenn sich an seinem Ort überhaupt etwas bewegt (Fehler des Null-Vektors groß, keine glatte Fläche)
    bool randL = false;
    if (p.randSplat != 0) {
        float2 pos0 = (float2(gid) + 0.5) * p.block, voll = float2(p.groesse) / p.skala;
        float2 ende = p.richtung == 0 ? pos0 + v : pos0 - v;
        float rr = 0.5 * p.block;
        randL = length(v) > 8.0 && (any(ende < float2(-rr)) || any(ende > voll + rr)) && w > 12.0;
        // nur Vordergrund: was sich wie die Kamera bewegt (schneller Schwenk, neuer Inhalt am Rand), regelt schon die
        // Rand-Einseitigkeit der globalen Bewegung; als Randläufer würde es die Splat-Wahl am ganzen Rand an sich ziehen
        if (p.global != 0) randL = randL && length(v - global[0].xy) > max(16.0, 0.25 * length(v));
        if (p.randSplat == 4) randL = randL && p.richtung == 0;
        // nur ein zusammenhängendes Objekt: mindestens 2 der 4 Nachbarblöcke ziehen gleich (kein einzelner Ausreißer)
        if (randL && p.randSplat >= 2) {
            int n = 0;
            const int2 nb4[4] = { int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1) };
            for (int k = 0; k < 4; ++k) {
                int2 qn = clamp(int2(gid) + nb4[k], int2(0), p.bloecke - 1);
                float2 vn = splatRoh(feld.read(uint2(qn)), p.richtung);
                if (length(vn - v) < 4.0 + 0.1 * length(v)) n++;
            }
            randL = n >= 2;
        }
    }
    if (randL) { z = 0.0; }
    else if (w + p.nullAb < 0.8 * z) { v = float2(0.0); z = w; }               // Null erklärt besser (Haare, von der Glätte mitgezogen)
    else if ((z > 10.0 && z > 0.6 * w) || !splatStimmig(gegen, p, p.richtung, int2(gid), v)) unsinn = true;
    float prio = 0.0;
    if (unsinn) {
        // unerklärt/widersprüchlich (Verdeckung, Zufallstreffer): gehört zum Hintergrund – Bewegung des stimmigen
        // Nachbarn (5x5) nahe G1 (Parallaxe: naher Hintergrund läuft anders als G1), sonst G1; Vorrang 0
        float2 bv = g1; float bd = 1e9;
        if (p.nachbar != 0) {
            for (int dy = -2; dy <= 2; ++dy) for (int dx = -2; dx <= 2; ++dx) {
                if (dx == 0 && dy == 0) continue;
                int2 n = int2(gid) + int2(dx, dy);
                if (any(n < int2(0)) || any(n >= p.bloecke)) continue;
                float4 fn = feld.read(uint2(n));
                if (fn.z > 8.0 || fn.z > 0.6 * fn.w) continue;
                float2 vn = splatRoh(fn, p.richtung);
                float d = length(vn - g1);
                if (d >= bd) continue;
                if (!splatStimmig(gegen, p, p.richtung, n, vn)) continue;
                bd = d; bv = vn;
            }
        }
        v = bv;
    } else {
        float abw;
        if (p.asym != 0 && dot(g1, g1) > 1.0) {
            // Umkreisen der Figur: was sich weniger als G1 bewegt, ist näher an der Kamera; was sich mehr bewegt, liegt dahinter
            float gl = length(g1); float2 gr = g1 / gl;
            abw = length(float2(max(0.0, gl - dot(v, gr)), dot(v, float2(-gr.y, gr.x))));
        } else abw = length(v - g1);
        // norm: Abweichung relativ zur Kamerabewegung (stehende Figur = 1, Mast mit halber Parallaxe ≈ 0,5); sonst ab R gesättigt
        float nenner = p.norm != 0 ? max(length(g1), p.R) : p.R;
        prio = (1.0 - glatt(4.0, 10.0, z)) * saturate(abw / nenner);
    }
    eff.write(float4(v, prio, z), gid);
    float2 pos = (float2(gid) + 0.5) * p.block;
    float2 ziel = (p.richtung == 0 ? pos + p.t * v : pos - (1.0 - p.t) * v) * p.skala;
    uint prio10 = uint(round(1023.0 * prio));
    uint photo5 = uint(round(31.0 * (1.0 - saturate(z / 16.0))));
    uint idx = gid.y * uint(p.bloecke.x) + gid.x;
    uint key = ((prio10 << 21) | (photo5 << 16) | (idx & 0xFFFFu)) + 1u;
    int2 c = int2(floor(ziel));
    for (int dy = -p.fuss; dy <= p.fuss; ++dy) for (int dx = -p.fuss; dx <= p.fuss; ++dx) {
        int2 q = c + int2(dx, dy);
        if (q.x < 0 || q.y < 0 || q.x >= p.groesse.x || q.y >= p.groesse.y) continue;
        atomic_fetch_max_explicit(&buf[q.y * p.groesse.x + q.x], key, memory_order_relaxed);
    }
}
// Schlüssel → Vektor/Vorrang. Treffer-Code: 0,25·(Treffer im 3x3) + 0,25·(Treffer hier) + 0,5·(ganzes 3x3 getroffen),
// damit „verdeckt/aufgedeckt“ vorsichtig bleibt (diese Seite sicher getroffen, die andere sicher leer).
// Leere Stellen: Hintergrund-Treffer (kleinster Vorrang) der Nachbarn in Abstand 2 und 4, sonst G1.
inline float2 splatLesen(device const uint* buf, texture2d<float, access::read> eff, constant SplatParam& p, float2 g1,
                         int2 g, thread float& hit, thread float& prio) {
    int W = p.groesse.x, H = p.groesse.y;
    uint key = buf[g.y * W + g.x];
    int n = 0, nd = 0;
    for (int dy = -p.dil; dy <= p.dil; ++dy) for (int dx = -p.dil; dx <= p.dil; ++dx) {
        int2 q = clamp(g + int2(dx, dy), int2(0), int2(W - 1, H - 1));
        bool h = buf[q.y * W + q.x] != 0u;
        nd += h ? 1 : 0;
        if (abs(dx) <= 1 && abs(dy) <= 1) n += h ? 1 : 0;
    }
    // Lücken bis 2·dil Pixel (Risse zwischen Blöcken mit leicht verschiedenen Vektoren) zählen nicht als „leer“
    hit = 0.25 * float(nd > 0) + 0.25 * float(key != 0u) + 0.5 * float(n == 9);
    if (key != 0u) {
        uint idx = (key - 1u) & 0xFFFFu;
        float4 e = eff.read(uint2(idx % uint(p.bloecke.x), idx / uint(p.bloecke.x)));
        prio = e.z;
        return e.xy;
    }
    const int2 richt[8] = { int2(1,0), int2(-1,0), int2(0,1), int2(0,-1), int2(1,1), int2(-1,1), int2(1,-1), int2(-1,-1) };
    uint best = 0xFFFFFFFFu; uint bestKey = 0u;
    for (int rad = 2; rad <= 4; rad += 2) for (int d = 0; d < 8; ++d) {
        int2 q = g + richt[d] * rad;
        if (q.x < 0 || q.y < 0 || q.x >= W || q.y >= H) continue;
        uint kq = buf[q.y * W + q.x];
        if (kq == 0u) continue;
        uint k = kq - 1u;
        uint score = ((k >> 21) << 5) | (31u - ((k >> 16) & 31u));
        if (score < best) { best = score; bestKey = kq; }
    }
    prio = 0.0;
    if (bestKey == 0u) return g1;
    uint idx = (bestKey - 1u) & 0xFFFFu;
    return eff.read(uint2(idx % uint(p.bloecke.x), idx / uint(p.bloecke.x))).xy;
}
kernel void splatAufloesen(texture2d<float, access::read> effA [[texture(0)]],
                           texture2d<float, access::read> effB [[texture(1)]],
                           texture2d<float, access::write> sTex [[texture(2)]],
                           texture2d<float, access::write> sHit [[texture(3)]],
                           texture2d<float, access::write> sNah [[texture(4)]],
                           device const uint* bufA [[buffer(0)]],
                           device const uint* bufB [[buffer(1)]],
                           constant SplatParam& p [[buffer(2)]],
                           device const float4* global [[buffer(3)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (int(gid.x) >= p.groesse.x || int(gid.y) >= p.groesse.y) return;
    float2 g1 = p.global != 0 ? global[0].xy : float2(0.0);
    float hA, hB, pA, pB;
    float2 vA = splatLesen(bufA, effA, p, g1, int2(gid), hA, pA);
    float2 vB = splatLesen(bufB, effB, p, g1, int2(gid), hB, pB);
    sTex.write(float4(vA, vB), gid);
    sHit.write(float4(hA, hB, pA, pB), gid);
    // stärkster Vordergrund im Umkreis (für EINHYP: Splat-Gewinner nur nahe einer Figur, sonst das glatte Feld)
    if (p.nahR > 0) {
        const int2 richt[8] = { int2(1,0), int2(-1,0), int2(0,1), int2(0,-1), int2(1,1), int2(-1,1), int2(1,-1), int2(-1,-1) };
        uint m = 0u;
        int W = p.groesse.x, H = p.groesse.y;
        for (int ring = 0; ring <= 4; ++ring) for (int d = 0; d < (ring == 0 ? 1 : 8); ++d) {
            int2 q = clamp(int2(gid) + richt[d] * (ring * p.nahR / 4), int2(0), int2(W - 1, H - 1));
            uint ka = bufA[q.y * W + q.x], kb = bufB[q.y * W + q.x];
            if (ka != 0u) m = max(m, (ka - 1u) >> 21);
            if (kb != 0u) m = max(m, (kb - 1u) >> 21);
        }
        sNah.write(float4(float(m) / 1023.0), gid);
    }
}

kernel void vektorWahl(texture2d<float> LA [[texture(0)]],
                       texture2d<float> LB [[texture(1)]],
                       texture2d<float, access::read> fF [[texture(2)]],
                       texture2d<float, access::read> fK [[texture(3)]],
                       texture2d<float, access::write> wahl [[texture(4)]],
                       texture2d<float, access::write> unsRoh [[texture(5)]],
                       texture2d<float, access::read> sTex [[texture(6)]],
                       texture2d<float, access::read> sHit [[texture(7)]],
                       texture2d<float, access::read> kV [[texture(8)]],
                       constant WahlParam& p [[buffer(0)]],
                       device const float4* global [[buffer(1)]],
                       device const float4* stimmen [[buffer(2)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (float(gid.x) >= p.groesse.x || float(gid.y) >= p.groesse.y) return;
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 q = float2(gid) + 0.5;            // halbe Größe
    float2 pf = q * kVoll;                   // volle Größe
    float2 inv = 1.0 / p.groesse;
    float t = p.t;
    // Das Vorwärtsfeld hängt an A, das Rückwärtsfeld an B: Herkunftsort per Fixpunkt (2 Schritte)
    float2 bilF = feldAn(fF, p.bloecke, p.block, pf);
    float2 bilK = -feldAn(fK, p.bloecke, p.block, pf);
    if (p.splat < 2) {
        for (int it = 0; it < 2; ++it) {
            bilF = feldAn(fF, p.bloecke, p.block, pf - t * bilF);
            bilK = -feldAn(fK, p.bloecke, p.block, pf + (1.0 - t) * bilK);
        }
    }
    // Splat-Gewinner (SPLAT): Anker statt des Fixpunkts und eigener Kandidat
    float4 sv = float4(0.0), sh = float4(0.0);
    if (p.splat != 0) { sv = sTex.read(gid); sh = sHit.read(gid); }
    bool hA = sh.x > p.splatHitSchw, hB = sh.y > p.splatHitSchw;
    // Anker: 1 = jeder Treffer, 2 = nur Vordergrund-Treffer (Vorrang ≥ splatPrio), 0 = nie
    if (hA && (p.splatAnker == 1 || (p.splatAnker == 2 && sh.z >= p.splatPrio))) bilF = sv.xy;
    if (hB && (p.splatAnker == 1 || (p.splatAnker == 2 && sh.w >= p.splatPrio))) bilK = sv.zw;
    float2 ankF = pf - t * bilF, ankK = pf + (1.0 - t) * bilK;
    int2 iF = int2(round(clamp(ankF / p.block - 0.5, float2(0.0), float2(p.bloecke - 1))));
    int2 iK = int2(round(clamp(ankK / p.block - 0.5, float2(0.0), float2(p.bloecke - 1))));
    float2 bestF = float2(0.0), bestK = float2(0.0);
    float k0 = fensterSAD(LA, LB, lin, q, float2(0.0), float2(0.0), inv, p.abstand);
    float kF = k0 + p.lambda * (abs(bilF.x) + abs(bilF.y));
    float kK = k0 + p.lambda * (abs(bilK.x) + abs(bilK.y));
    float rF = k0, rK = k0, kG = 1e9;   // Rohkosten (ohne Glätte) der gewählten Vektoren, der globalen Bewegung G1
    for (int dj = -p.radius; dj <= p.radius; ++dj)
        for (int di = -p.radius; di <= p.radius; ++di) {
            int2 o = int2(di, dj) * p.schrittB;
            float2 v = fF.read(uint2(clamp(iF + o, int2(0), p.bloecke - 1))).xy;
            float k = fensterSAD(LA, LB, lin, q, kHalb * t * v, kHalb * (1.0 - t) * v, inv, p.abstand)
                    + p.lambda * (abs(v.x - bilF.x) + abs(v.y - bilF.y));
            float r = k - p.lambda * (abs(v.x - bilF.x) + abs(v.y - bilF.y));
            if (k < kF) { kF = k; bestF = v; rF = r; }
            v = -fK.read(uint2(clamp(iK + o, int2(0), p.bloecke - 1))).xy;
            r = fensterSAD(LA, LB, lin, q, kHalb * t * v, kHalb * (1.0 - t) * v, inv, p.abstand);
            k = r + p.lambda * (abs(v.x - bilK.x) + abs(v.y - bilK.y));
            if (k < kK) { kK = k; bestK = v; rK = r; }
        }
    // globale Bewegung als zusätzliche Kandidaten beider Hypothesen (Ausreißer im Feld ersetzen)
    if (p.global != 0) {
        float4 g = global[0];
        for (int m = 0; m < 2; ++m) {
            float2 v = m == 0 ? g.xy : g.zw;
            float2 qa = q - kHalb * t * v, qb = q + kHalb * (1.0 - t) * v;
            bool raus = any(qa < float2(-1.0)) || any(qa > p.groesse + 1.0) || any(qb < float2(-1.0)) || any(qb > p.groesse + 1.0);
            float ks = raus ? 5.0 * 8.0 / 255.0 : fensterSAD(LA, LB, lin, q, kHalb * t * v, kHalb * (1.0 - t) * v, inv, p.abstand);
            if (m == 0) kG = ks;
            float k = ks + p.lambda * (abs(v.x - bilF.x) + abs(v.y - bilF.y));
            if (k < kF) { kF = k; bestF = v; rF = ks; }
            k = ks + p.lambda * (abs(v.x - bilK.x) + abs(v.y - bilK.y));
            if (k < kK) { kK = k; bestK = v; rK = ks; }
        }
    }
    // VK (GTA6-9): Bewegung des vorigen Paars (P→A) am Herkunftsort in A, konstant fortgesetzt – Drei-Bild-Spur als Kandidat
    // (dünne Vordergrund-Stücke, die das Blockfeld des Paars verliert, hatten im vorigen Paar oft schon ihren Vektor)
    if (p.vk != 0.0) {
        for (int m = 0; m < 2; ++m) {
            float2 va = pf - t * (m == 0 ? bestF : bestK);
            float2 v = -p.vk * feldAn(kV, p.bloecke, p.block, va);
            float r = fensterSAD(LA, LB, lin, q, kHalb * t * v, kHalb * (1.0 - t) * v, inv, p.abstand);
            if (m == 0) { float k = r + p.lambda * (abs(v.x - bilF.x) + abs(v.y - bilF.y)); if (k < kF || r <= min(rF, p.vkTie)) { if (length(v - bestF) > 1.0 || k < kF) { kF = k; bestF = v; rF = r; } } }
            else        { float k = r + p.lambda * (abs(v.x - bilK.x) + abs(v.y - bilK.y)); if (k < kK || r <= min(rK, p.vkTie)) { if (length(v - bestK) > 1.0 || k < kK) { kK = k; bestK = v; rK = r; } } }
        }
    }
    // Splat-Gewinner als Kandidat ohne Bindung; bei Gleichstand gewinnt der Vordergrund (Vorrang ≥ splatPrio)
    if (hA) {
        float2 v = sv.xy;
        float r = fensterSAD(LA, LB, lin, q, kHalb * t * v, kHalb * (1.0 - t) * v, inv, p.abstand);
        float k = r + p.lambda * (abs(v.x - bilF.x) + abs(v.y - bilF.y));   // 0, wenn er selbst der Anker ist
        if (k < kF || (sh.z >= p.splatPrio && r <= rF + p.splatTie)) { kF = k; bestF = v; rF = r; }
    }
    if (hB) {
        float2 v = sv.zw;
        float r = fensterSAD(LA, LB, lin, q, kHalb * t * v, kHalb * (1.0 - t) * v, inv, p.abstand);
        float k = r + p.lambda * (abs(v.x - bilK.x) + abs(v.y - bilK.y));
        if (k < kK || (sh.w >= p.splatPrio && r <= rK + p.splatTie)) { kK = k; bestK = v; rK = r; }
    }
    // Verdeckung (SPLAT_VERD): aufgedeckt (nur B-Blöcke landen hier) hat die Vorwärts-Hypothese keine Quelle in A →
    // sie nimmt den B-Gewinner; verdeckt entsprechend die Rückwärts-Hypothese den A-Gewinner
    if ((p.splatVerd & 1) != 0) {
        if (sh.y > 0.75 && sh.x < 0.125) { bestF = sv.zw; rF = fensterSAD(LA, LB, lin, q, kHalb * t * bestF, kHalb * (1.0 - t) * bestF, inv, p.abstand); }
        if (sh.x > 0.75 && sh.y < 0.125) { bestK = sv.xy; rK = fensterSAD(LA, LB, lin, q, kHalb * t * bestK, kHalb * (1.0 - t) * bestK, inv, p.abstand); }
    }
    // Vordergrund-Ausdehnung: Ränder einer Figur (Haare vor Himmel) tragen im Blockfeld oft die Hintergrundbewegung.
    // Der stärkste Vordergrund-Gewinner im Umkreis tritt an und gewinnt bei Gleichstand (reine Fensterkosten).
    if (p.splat != 0 && p.splatAus > 0.0) {
        const int2 richt[8] = { int2(1,0), int2(-1,0), int2(0,1), int2(0,-1), int2(1,1), int2(-1,1), int2(1,-1), int2(-1,-1) };
        float bpA = 0.0, bpB = 0.0; float2 fgA = float2(0.0), fgB = float2(0.0);
        int2 gr = int2(p.groesse) - 1;
        for (int ring = 1; ring <= 3; ++ring) {
            int rad = max(1, int(round(p.splatAus * kHalb * float(ring) / 3.0)));
            for (int d = 0; d < 8; ++d) {
                uint2 qq = uint2(clamp(int2(gid) + richt[d] * rad, int2(0), gr));
                float4 h = sHit.read(qq);
                if (h.x > 0.75 && h.z > bpA) { bpA = h.z; fgA = sTex.read(qq).xy; }
                if (h.y > 0.75 && h.w > bpB) { bpB = h.w; fgB = sTex.read(qq).zw; }
            }
        }
        // nur wo diese Seite selbst getroffen ist (nicht in Verdeckungen) und der Kandidat wirklich passt:
        // in verdeckten Flächen passt keine Hypothese, dort wäre „Gleichstand“ bedeutungslos
        if (hA && bpA >= p.splatPrio && length(fgA - bestF) > 2.0) {
            float r = fensterSAD(LA, LB, lin, q, kHalb * t * fgA, kHalb * (1.0 - t) * fgA, inv, p.abstand);
            if (r <= rF + p.splatTie && r <= p.splatAusMax) { bestF = fgA; rF = r; }
        }
        if (hB && bpB >= p.splatPrio && length(fgB - bestK) > 2.0) {
            float r = fensterSAD(LA, LB, lin, q, kHalb * t * fgB, kHalb * (1.0 - t) * fgB, inv, p.abstand);
            if (r <= rK + p.splatTie && r <= p.splatAusMax) { bestK = fgB; rK = r; }
        }
    }
    // FEINSUCHE (aus v2): ±1 und ±½ Wahl-Pixel um die gewählten Vektoren, kleine Strafe je Schritt (nur wo es nicht schon passt)
    if (p.fein != 0) {
        const int2 nb8[8] = { int2(1,0), int2(-1,0), int2(0,1), int2(0,-1), int2(1,1), int2(-1,1), int2(1,-1), int2(-1,-1) };
        for (int h = 0; h < 2; ++h) {
            float2 bv = h == 0 ? bestF : bestK; float br = h == 0 ? rF : rK;
            if (br <= p.feinAb) continue;
            float bc = br; float2 c0 = bv;
            for (int st = 0; st < 2; ++st) {
                float sw = (st == 0 ? 1.0 : 0.5) / kHalb; float pen = st == 0 ? p.feinLam : 0.5 * p.feinLam;
                float2 cs = c0;
                for (int k = 0; k < 8; ++k) {
                    float2 v = cs + float2(nb8[k]) * sw;
                    float r = fensterSAD(LA, LB, lin, q, kHalb * t * v, kHalb * (1.0 - t) * v, inv, p.abstand);
                    if (r + pen < bc) { bc = r + pen; br = r; bv = v; }
                }
                c0 = bv;
            }
            if (h == 0) { bestF = bv; rF = br; } else { bestK = bv; rK = br; }
        }
    }
    wahl.write(float4(bestF, bestK), gid);
    // Sicherheit: (1) Restfehler – passt keine der drei Hypothesen (Vorwärts, Rückwärts, Null), ist
    // die Stelle neu entstanden oder verformt (Funken, Staub, Blitz, drehende Karte);
    // (2) Widerspruch – der gewählte Vektor wird vom Feld der Gegenrichtung am anderen Ende nicht
    // bestätigt (Zufallstreffer auf glatten Flächen). Null-Vektor mit kleinem Fehler ist immer sicher.
    float kMin = min(k0, min(rF, rK)) * 0.2;   // je Fensterpunkt
    float incF = length(bestF + feldAn(fK, p.bloecke, p.block, pf + (1.0 - t) * bestF));
    float incK = length(bestK - feldAn(fF, p.bloecke, p.block, pf - t * bestK));
    float inc = rF <= rK ? max(0.0, incF - p.inkRel * length(bestF)) : max(0.0, incK - p.inkRel * length(bestK));
    // der Widerspruch zählt nur, wo der Null-Vektor auch nicht passt
    float uInc = glattW(p.inkAb, p.inkBis, inc) * glattW(7.0 / 255.0, 14.0 / 255.0, k0 * 0.2);
    // Anteil des Stillstand-Fehlers, den die Bewegung erklärt: neuer/verformter Inhalt erklärt kaum
    // etwas (kMin ≈ k0), ein Schwenk mit Restfehler (Unschärfe, Perspektive) sehr viel (kMin ≪ k0)
    float erkl = 1.0 - kMin / max(k0 * 0.2, 1e-4);
    float unerkl = 1.0 - glattW(p.erklAb, p.erklBis, erkl);
    float uKost = glattW(p.kostenAb, p.kostenBis, kMin) * unerkl;
    // Beim Kameraschwenk (mit Parallaxe: nahe Flächen viel schneller als die globale Bewegung) ist ein
    // unverschobenes echtes Bild viel schlechter als die Schätzung und der Widerspruch meldet dort
    // Parallaxe statt Unsinn: Rückfall nur bei (fast) stehender Kamera (Schusswechsel, Deckung, HUD)
    if (p.global != 0) {
        float4 g = global[0];
        // G2 zählt nur, wenn ihr ein nennenswerter Teil des Bilds folgt (sonst sind es Splitter/Partikel)
        // „Kamera steht“: G1 klein UND ein Großteil des Bilds folgt ihr (sonst chaotischer Schwenk
        // mit Parallaxe, in dem keine einzelne Bewegung dominiert)
        float4 st = stimmen[0];
        float steht = (1.0 - glattW(p.panAb, p.panBis, length(g.xy) * kHalb)) * glattW(p.s1Ab, p.s1Bis, st.x);
        float pan = max(1.0 - steht,
                        glattW(p.panAb, p.panBis, length(g.zw) * kHalb) * glattW(p.g2Ab, p.g2Bis, st.y));
        uKost *= 1.0 - pan;
        uInc *= 1.0 - pan;
    }
    float u = max(uKost, uInc);
    // Rückfall-Bewegung: globale Bewegung G1 statt Stillstand, wenn sie hier besser passt (Schwenk)
    float pref = p.global != 0 ? glattW(0.0, 4.0 / 255.0, (k0 - kG) * 0.2) : 0.0;
    unsRoh.write(float4(u, pref, 0.0, 0.0), gid);
}

// bildweite Summe nullen (im selben Rechen-Encoder statt eigenem Blit-Encoder: ein Encoder-Wechsel
// kostet bei heruntergetakteter GPU im 60-Hz-Takt mehrere ms Leerlauf)
kernel void summeNullen(device atomic_uint* summe [[buffer(0)]], uint gid [[thread_position_in_grid]]) {
    if (gid == 0) atomic_store_explicit(summe, 0u, memory_order_relaxed);
}

// Unsicherheit weich machen: 9x9-Mittel (auf 4K je Zelle 4 volle Pixel → 36 px), verstärkt, damit
// der Rückfall die unsichere Stelle sicher überdeckt und weich ausläuft. Dazu die bildweite Summe.
kernel void unsicherGlatt(texture2d<float> roh [[texture(0)]],
                          texture2d<float, access::write> aus [[texture(1)]],
                          device atomic_uint* summe [[buffer(0)]],
                          constant float& verst [[buffer(1)]],
                          uint2 gid [[thread_position_in_grid]],
                          uint spur [[thread_index_in_simdgroup]]) {
    // 9x9-Kastenmittel mit 5x5 bilinearen Proben: je Achse Texel 0 einzeln (Gewicht 1), die Paare 1|2 und
    // 3|4 je beidseitig als eine Probe in ihrer Mitte (Gewicht 2) – gleiches Ergebnis, ein Drittel der Lesezugriffe
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::pixel);
    int w = int(roh.get_width()), h = int(roh.get_height());
    bool drin = int(gid.x) < w && int(gid.y) < h;
    float m = 0.0;
    if (drin) {
        const float o[5] = {-3.5, -1.5, 0.0, 1.5, 3.5};
        const float g[5] = {2.0, 2.0, 1.0, 2.0, 2.0};
        float2 c = float2(gid) + 0.5;
        float2 sum = 0.0;
        for (int j = 0; j < 5; ++j)
            for (int i = 0; i < 5; ++i)
                sum += g[i] * g[j] * roh.sample(lin, c + float2(o[i], o[j])).rg;
        sum *= 1.0 / 81.0;
        m = saturate(sum.x * verst);
        m = m * m * (3.0 - 2.0 * m);
        aus.write(float4(m, sum.y, 0.0, 0.0), gid);
    }
    float s = simd_sum(m);
    if (spur == 0) atomic_fetch_add_explicit(summe, uint(round(s * 64.0)), memory_order_relaxed);
}

// 4K: Verfeinerung der Vektorwahl auf dem 2x2-Mittel (1920 breit). Wo die grobe Wahl (960 breit) in der
// 3x3-Nachbarschaft einig ist, wird sie übernommen; an Bewegungskanten (Figur vor Hintergrund, Laub, dünne
// Äste und Leitungen) tritt jeder Nachbarvektor je Hypothese je feinem Pixel gegeneinander an – die Kante
// sitzt dann auf 2 statt 4 volle Pixel genau. Kreuz mit Abstand 1 (fast je Pixel), leichte Bindung an den
// eigenen groben Vektor; passt der schon gut, wird nichts weiter geprüft.
struct VerfeinParam {
    float2 groesse;      // 1920er-Größe
    int2 grob;           // Größe der groben Wahl
    float t;
    float lambda;        // Bindung an den eigenen groben Vektor (je vollem Pixel)
    float abstand;       // Kreuz (1920er-Pixel)
    float einig;         // Streuung (volle Pixel, L1), bis zu der die grobe Wahl übernommen wird
    float doppelt;       // Kandidaten näher als das (volle Pixel, L1) an einem schon geprüften entfallen
    float gut;           // Kosten des eigenen Vektors, unter denen nichts anderes geprüft wird
};

kernel void wahlVerfeinern(texture2d<float> LA [[texture(0)]],
                           texture2d<float> LB [[texture(1)]],
                           texture2d<float, access::read> grob [[texture(2)]],
                           texture2d<float, access::write> wahl [[texture(3)]],
                           constant VerfeinParam& p [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    // ein Thread je grobem Pixel, schreibt dessen 2x2 feine Pixel: die 3x3-Nachbarschaft ist für alle vier gleich
    if (int(gid.x) >= p.grob.x || int(gid.y) >= p.grob.y) return;
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    int2 c = int2(gid);
    float4 v[9];
    v[0] = grob.read(gid);
    float sF = 0.0, sK = 0.0;
    int m = 1;
    for (int dj = -1; dj <= 1; ++dj)
        for (int di = -1; di <= 1; ++di) {
            if (di == 0 && dj == 0) continue;
            float4 w = grob.read(uint2(clamp(c + int2(di, dj), int2(0), p.grob - 1)));
            float2 dF = w.xy - v[0].xy, dK = w.zw - v[0].zw;
            sF = max(sF, abs(dF.x) + abs(dF.y)); sK = max(sK, abs(dK.x) + abs(dK.y));
            v[m++] = w;
        }
    uint2 f0 = gid * 2u;
    uint2 fg = uint2(p.groesse);
    if (sF <= p.einig && sK <= p.einig) {
        for (uint k = 0; k < 4; ++k) {
            uint2 f = f0 + uint2(k & 1u, k >> 1);
            if (all(f < fg)) wahl.write(v[0], f);
        }
        return;
    }
    // fast gleiche Kandidaten (≤ p.doppelt volle Pixel) nur einmal prüfen: spart die meisten Proben im Laub
    bool nF[9], nK[9];
    for (int a = 0; a < 9; ++a) {
        bool dF = false, dK = false;
        for (int b = 0; b < a; ++b) {
            float2 eF = abs(v[b].xy - v[a].xy), eK = abs(v[b].zw - v[a].zw);
            dF = dF || (nF[b] && eF.x + eF.y <= p.doppelt);
            dK = dK || (nK[b] && eK.x + eK.y <= p.doppelt);
        }
        nF[a] = (a == 0 || sF > p.einig) && !dF;
        nK[a] = (a == 0 || sK > p.einig) && !dK;
    }
    float2 inv = 1.0 / p.groesse;
    float t = p.t;
    for (uint k = 0; k < 4; ++k) {
        uint2 f = f0 + uint2(k & 1u, k >> 1);
        if (any(f >= fg)) continue;
        float2 q = float2(f) + 0.5;
        float2 bestF = v[0].xy, bestK = v[0].zw;
        float kF = 1e30, kK = 1e30;
        for (int a = 0; a < 9; ++a) {
            // passt der eigene grobe Vektor hier schon gut, bleibt er (spart die übrigen Proben)
            if (a == 1) { if (kF < p.gut) kF = -1.0; if (kK < p.gut) kK = -1.0; }
            if (nF[a] && kF >= 0.0) {
                float2 w = v[a].xy;
                float kk = fensterSAD(LA, LB, lin, q, 0.5 * t * w, 0.5 * (1.0 - t) * w, inv, p.abstand)
                         + p.lambda * (abs(w.x - v[0].x) + abs(w.y - v[0].y));
                if (kk < kF) { kF = kk; bestF = w; }
            }
            if (nK[a] && kK >= 0.0) {
                float2 w = v[a].zw;
                float kk = fensterSAD(LA, LB, lin, q, 0.5 * t * w, 0.5 * (1.0 - t) * w, inv, p.abstand)
                         + p.lambda * (abs(w.x - v[0].z) + abs(w.y - v[0].w));
                if (kk < kK) { kK = kk; bestK = w; }
            }
        }
        wahl.write(float4(bestF, bestK), f);
    }
}

// Catmull-Rom über 5 bilineare Proben (Ecken weggelassen): schärfer als bilinear, damit
// verschobene Bilder an Subpixel-Positionen nicht weichgezeichnet werden. pos in Pixeln.
inline float3 scharf(texture2d<float> T, sampler s, float2 pos, float2 inv) {
    float2 sp = pos - 0.5;
    float2 tc = floor(sp) + 0.5;
    float2 f = sp - floor(sp);
    float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
    float2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
    float2 w3 = f * f * (-0.5 + 0.5 * f);
    float2 w12 = w1 + w2;
    float2 o12 = w2 / w12;
    float2 p0 = (tc - 1.0) * inv, p3 = (tc + 2.0) * inv, p12 = (tc + o12) * inv;
    float3 r = T.sample(s, float2(p12.x, p0.y)).rgb * (w12.x * w0.y)
             + T.sample(s, float2(p0.x, p12.y)).rgb * (w0.x * w12.y)
             + T.sample(s, p12).rgb * (w12.x * w12.y)
             + T.sample(s, float2(p3.x, p12.y)).rgb * (w3.x * w12.y)
             + T.sample(s, float2(p12.x, p3.y)).rgb * (w12.x * w3.y);
    float n = w12.x * w0.y + w0.x * w12.y + w12.x * w12.y + w3.x * w12.y + w12.x * w3.y;
    return max(r / n, float3(0.0));
}

// Kontrast der Luma (halbe Größe) an pos (normiert): größter Unterschied der Mitte zu den 4 Nachbarn, 0..1
inline float kontrastAn(texture2d<float> L, float2 pos) {
    constexpr sampler nah(filter::nearest, address::clamp_to_edge, coord::normalized);
    float2 d = 1.0 / float2(L.get_width(), L.get_height());
    float c = L.sample(nah, pos).r;
    float k = max(max(abs(L.sample(nah, pos + float2(d.x, 0)).r - c), abs(L.sample(nah, pos - float2(d.x, 0)).r - c)),
                  max(abs(L.sample(nah, pos + float2(0, d.y)).r - c), abs(L.sample(nah, pos - float2(0, d.y)).r - c)));
    return k * (255.0 / 219.0);
}

// --- Vektorfeld glätten (eigene Ergänzung 24.11., gegen Zacken und Löcher; Vergleich im Prüfstand) ---
// Gewichteter Medoid im 3x3-Umfeld: jeder Vektor wird durch den Nachbarvektor ersetzt, der allen ähnlich hellen
// Nachbarn am nächsten liegt. Vereinzelte Zufallstreffer auf glatten Flächen verschwinden, Bewegungskanten bleiben,
// weil Nachbarn mit anderer Helligkeit kaum zählen. Im letzten Durchgang zusätzlich die Fensterkosten der Ergebnisse
// (Vorwärts, Rückwärts, Null) für ruhigere Mischgewichte im Zwischenbild.
struct GlattParam { float t; float skala; float abstand; float sigma; int kosten; };
kernel void wahlGlaetten(texture2d<float> LA [[texture(0)]],
                         texture2d<float> LB [[texture(1)]],
                         texture2d<float, access::read> ein [[texture(2)]],
                         texture2d<float, access::write> aus [[texture(3)]],
                         texture2d<float, access::write> kost [[texture(4)]],
                         constant GlattParam& p [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    int w = int(ein.get_width()), h = int(ein.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 inv = 1.0 / float2(w, h);
    float2 q = float2(gid) + 0.5;
    float g0 = 0.5 * (LA.sample(lin, q * inv).r + LB.sample(lin, q * inv).r);
    float4 v[9]; float gw[9];
    int n = 0;
    for (int dy = -1; dy <= 1; ++dy) for (int dx = -1; dx <= 1; ++dx) {
        int2 c = clamp(int2(gid) + int2(dx, dy), int2(0), int2(w - 1, h - 1));
        v[n] = ein.read(uint2(c));
        float2 qc = float2(c) + 0.5;
        float d = (0.5 * (LA.sample(lin, qc * inv).r + LB.sample(lin, qc * inv).r) - g0) / p.sigma;
        gw[n] = exp(-d * d);
        n++;
    }
    // Abstandssummen je Kandidat über die symmetrische Matrix: jedes Paar einmal, je Kandidat dieselbe Reihenfolge
    // j = 0…8 wie bisher (der Eigenterm ist 0) – halb so viel Rechenarbeit, gleiches Ergebnis
    float sF0 = 0.0, sK0 = 0.0, sF1 = 0.0, sK1 = 0.0, sF2 = 0.0, sK2 = 0.0, sF3 = 0.0, sK3 = 0.0, sF4 = 0.0, sK4 = 0.0, sF5 = 0.0, sK5 = 0.0, sF6 = 0.0, sK6 = 0.0, sF7 = 0.0, sK7 = 0.0, sF8 = 0.0, sK8 = 0.0;
    { float dF = abs(v[0].x - v[1].x) + abs(v[0].y - v[1].y), dK = abs(v[0].z - v[1].z) + abs(v[0].w - v[1].w); sF0 += gw[1] * dF; sF1 += gw[0] * dF; sK0 += gw[1] * dK; sK1 += gw[0] * dK; }
    { float dF = abs(v[0].x - v[2].x) + abs(v[0].y - v[2].y), dK = abs(v[0].z - v[2].z) + abs(v[0].w - v[2].w); sF0 += gw[2] * dF; sF2 += gw[0] * dF; sK0 += gw[2] * dK; sK2 += gw[0] * dK; }
    { float dF = abs(v[0].x - v[3].x) + abs(v[0].y - v[3].y), dK = abs(v[0].z - v[3].z) + abs(v[0].w - v[3].w); sF0 += gw[3] * dF; sF3 += gw[0] * dF; sK0 += gw[3] * dK; sK3 += gw[0] * dK; }
    { float dF = abs(v[0].x - v[4].x) + abs(v[0].y - v[4].y), dK = abs(v[0].z - v[4].z) + abs(v[0].w - v[4].w); sF0 += gw[4] * dF; sF4 += gw[0] * dF; sK0 += gw[4] * dK; sK4 += gw[0] * dK; }
    { float dF = abs(v[0].x - v[5].x) + abs(v[0].y - v[5].y), dK = abs(v[0].z - v[5].z) + abs(v[0].w - v[5].w); sF0 += gw[5] * dF; sF5 += gw[0] * dF; sK0 += gw[5] * dK; sK5 += gw[0] * dK; }
    { float dF = abs(v[0].x - v[6].x) + abs(v[0].y - v[6].y), dK = abs(v[0].z - v[6].z) + abs(v[0].w - v[6].w); sF0 += gw[6] * dF; sF6 += gw[0] * dF; sK0 += gw[6] * dK; sK6 += gw[0] * dK; }
    { float dF = abs(v[0].x - v[7].x) + abs(v[0].y - v[7].y), dK = abs(v[0].z - v[7].z) + abs(v[0].w - v[7].w); sF0 += gw[7] * dF; sF7 += gw[0] * dF; sK0 += gw[7] * dK; sK7 += gw[0] * dK; }
    { float dF = abs(v[0].x - v[8].x) + abs(v[0].y - v[8].y), dK = abs(v[0].z - v[8].z) + abs(v[0].w - v[8].w); sF0 += gw[8] * dF; sF8 += gw[0] * dF; sK0 += gw[8] * dK; sK8 += gw[0] * dK; }
    { float dF = abs(v[1].x - v[2].x) + abs(v[1].y - v[2].y), dK = abs(v[1].z - v[2].z) + abs(v[1].w - v[2].w); sF1 += gw[2] * dF; sF2 += gw[1] * dF; sK1 += gw[2] * dK; sK2 += gw[1] * dK; }
    { float dF = abs(v[1].x - v[3].x) + abs(v[1].y - v[3].y), dK = abs(v[1].z - v[3].z) + abs(v[1].w - v[3].w); sF1 += gw[3] * dF; sF3 += gw[1] * dF; sK1 += gw[3] * dK; sK3 += gw[1] * dK; }
    { float dF = abs(v[1].x - v[4].x) + abs(v[1].y - v[4].y), dK = abs(v[1].z - v[4].z) + abs(v[1].w - v[4].w); sF1 += gw[4] * dF; sF4 += gw[1] * dF; sK1 += gw[4] * dK; sK4 += gw[1] * dK; }
    { float dF = abs(v[1].x - v[5].x) + abs(v[1].y - v[5].y), dK = abs(v[1].z - v[5].z) + abs(v[1].w - v[5].w); sF1 += gw[5] * dF; sF5 += gw[1] * dF; sK1 += gw[5] * dK; sK5 += gw[1] * dK; }
    { float dF = abs(v[1].x - v[6].x) + abs(v[1].y - v[6].y), dK = abs(v[1].z - v[6].z) + abs(v[1].w - v[6].w); sF1 += gw[6] * dF; sF6 += gw[1] * dF; sK1 += gw[6] * dK; sK6 += gw[1] * dK; }
    { float dF = abs(v[1].x - v[7].x) + abs(v[1].y - v[7].y), dK = abs(v[1].z - v[7].z) + abs(v[1].w - v[7].w); sF1 += gw[7] * dF; sF7 += gw[1] * dF; sK1 += gw[7] * dK; sK7 += gw[1] * dK; }
    { float dF = abs(v[1].x - v[8].x) + abs(v[1].y - v[8].y), dK = abs(v[1].z - v[8].z) + abs(v[1].w - v[8].w); sF1 += gw[8] * dF; sF8 += gw[1] * dF; sK1 += gw[8] * dK; sK8 += gw[1] * dK; }
    { float dF = abs(v[2].x - v[3].x) + abs(v[2].y - v[3].y), dK = abs(v[2].z - v[3].z) + abs(v[2].w - v[3].w); sF2 += gw[3] * dF; sF3 += gw[2] * dF; sK2 += gw[3] * dK; sK3 += gw[2] * dK; }
    { float dF = abs(v[2].x - v[4].x) + abs(v[2].y - v[4].y), dK = abs(v[2].z - v[4].z) + abs(v[2].w - v[4].w); sF2 += gw[4] * dF; sF4 += gw[2] * dF; sK2 += gw[4] * dK; sK4 += gw[2] * dK; }
    { float dF = abs(v[2].x - v[5].x) + abs(v[2].y - v[5].y), dK = abs(v[2].z - v[5].z) + abs(v[2].w - v[5].w); sF2 += gw[5] * dF; sF5 += gw[2] * dF; sK2 += gw[5] * dK; sK5 += gw[2] * dK; }
    { float dF = abs(v[2].x - v[6].x) + abs(v[2].y - v[6].y), dK = abs(v[2].z - v[6].z) + abs(v[2].w - v[6].w); sF2 += gw[6] * dF; sF6 += gw[2] * dF; sK2 += gw[6] * dK; sK6 += gw[2] * dK; }
    { float dF = abs(v[2].x - v[7].x) + abs(v[2].y - v[7].y), dK = abs(v[2].z - v[7].z) + abs(v[2].w - v[7].w); sF2 += gw[7] * dF; sF7 += gw[2] * dF; sK2 += gw[7] * dK; sK7 += gw[2] * dK; }
    { float dF = abs(v[2].x - v[8].x) + abs(v[2].y - v[8].y), dK = abs(v[2].z - v[8].z) + abs(v[2].w - v[8].w); sF2 += gw[8] * dF; sF8 += gw[2] * dF; sK2 += gw[8] * dK; sK8 += gw[2] * dK; }
    { float dF = abs(v[3].x - v[4].x) + abs(v[3].y - v[4].y), dK = abs(v[3].z - v[4].z) + abs(v[3].w - v[4].w); sF3 += gw[4] * dF; sF4 += gw[3] * dF; sK3 += gw[4] * dK; sK4 += gw[3] * dK; }
    { float dF = abs(v[3].x - v[5].x) + abs(v[3].y - v[5].y), dK = abs(v[3].z - v[5].z) + abs(v[3].w - v[5].w); sF3 += gw[5] * dF; sF5 += gw[3] * dF; sK3 += gw[5] * dK; sK5 += gw[3] * dK; }
    { float dF = abs(v[3].x - v[6].x) + abs(v[3].y - v[6].y), dK = abs(v[3].z - v[6].z) + abs(v[3].w - v[6].w); sF3 += gw[6] * dF; sF6 += gw[3] * dF; sK3 += gw[6] * dK; sK6 += gw[3] * dK; }
    { float dF = abs(v[3].x - v[7].x) + abs(v[3].y - v[7].y), dK = abs(v[3].z - v[7].z) + abs(v[3].w - v[7].w); sF3 += gw[7] * dF; sF7 += gw[3] * dF; sK3 += gw[7] * dK; sK7 += gw[3] * dK; }
    { float dF = abs(v[3].x - v[8].x) + abs(v[3].y - v[8].y), dK = abs(v[3].z - v[8].z) + abs(v[3].w - v[8].w); sF3 += gw[8] * dF; sF8 += gw[3] * dF; sK3 += gw[8] * dK; sK8 += gw[3] * dK; }
    { float dF = abs(v[4].x - v[5].x) + abs(v[4].y - v[5].y), dK = abs(v[4].z - v[5].z) + abs(v[4].w - v[5].w); sF4 += gw[5] * dF; sF5 += gw[4] * dF; sK4 += gw[5] * dK; sK5 += gw[4] * dK; }
    { float dF = abs(v[4].x - v[6].x) + abs(v[4].y - v[6].y), dK = abs(v[4].z - v[6].z) + abs(v[4].w - v[6].w); sF4 += gw[6] * dF; sF6 += gw[4] * dF; sK4 += gw[6] * dK; sK6 += gw[4] * dK; }
    { float dF = abs(v[4].x - v[7].x) + abs(v[4].y - v[7].y), dK = abs(v[4].z - v[7].z) + abs(v[4].w - v[7].w); sF4 += gw[7] * dF; sF7 += gw[4] * dF; sK4 += gw[7] * dK; sK7 += gw[4] * dK; }
    { float dF = abs(v[4].x - v[8].x) + abs(v[4].y - v[8].y), dK = abs(v[4].z - v[8].z) + abs(v[4].w - v[8].w); sF4 += gw[8] * dF; sF8 += gw[4] * dF; sK4 += gw[8] * dK; sK8 += gw[4] * dK; }
    { float dF = abs(v[5].x - v[6].x) + abs(v[5].y - v[6].y), dK = abs(v[5].z - v[6].z) + abs(v[5].w - v[6].w); sF5 += gw[6] * dF; sF6 += gw[5] * dF; sK5 += gw[6] * dK; sK6 += gw[5] * dK; }
    { float dF = abs(v[5].x - v[7].x) + abs(v[5].y - v[7].y), dK = abs(v[5].z - v[7].z) + abs(v[5].w - v[7].w); sF5 += gw[7] * dF; sF7 += gw[5] * dF; sK5 += gw[7] * dK; sK7 += gw[5] * dK; }
    { float dF = abs(v[5].x - v[8].x) + abs(v[5].y - v[8].y), dK = abs(v[5].z - v[8].z) + abs(v[5].w - v[8].w); sF5 += gw[8] * dF; sF8 += gw[5] * dF; sK5 += gw[8] * dK; sK8 += gw[5] * dK; }
    { float dF = abs(v[6].x - v[7].x) + abs(v[6].y - v[7].y), dK = abs(v[6].z - v[7].z) + abs(v[6].w - v[7].w); sF6 += gw[7] * dF; sF7 += gw[6] * dF; sK6 += gw[7] * dK; sK7 += gw[6] * dK; }
    { float dF = abs(v[6].x - v[8].x) + abs(v[6].y - v[8].y), dK = abs(v[6].z - v[8].z) + abs(v[6].w - v[8].w); sF6 += gw[8] * dF; sF8 += gw[6] * dF; sK6 += gw[8] * dK; sK8 += gw[6] * dK; }
    { float dF = abs(v[7].x - v[8].x) + abs(v[7].y - v[8].y), dK = abs(v[7].z - v[8].z) + abs(v[7].w - v[8].w); sF7 += gw[8] * dF; sF8 += gw[7] * dF; sK7 += gw[8] * dK; sK8 += gw[7] * dK; }
    float2 vF = v[4].xy, vK = v[4].zw;
    float bF = sF4, bK = sK4;
    if (sF0 < bF) { bF = sF0; vF = v[0].xy; }  if (sK0 < bK) { bK = sK0; vK = v[0].zw; }
    if (sF1 < bF) { bF = sF1; vF = v[1].xy; }  if (sK1 < bK) { bK = sK1; vK = v[1].zw; }
    if (sF2 < bF) { bF = sF2; vF = v[2].xy; }  if (sK2 < bK) { bK = sK2; vK = v[2].zw; }
    if (sF3 < bF) { bF = sF3; vF = v[3].xy; }  if (sK3 < bK) { bK = sK3; vK = v[3].zw; }
    if (sF5 < bF) { bF = sF5; vF = v[5].xy; }  if (sK5 < bK) { bK = sK5; vK = v[5].zw; }
    if (sF6 < bF) { bF = sF6; vF = v[6].xy; }  if (sK6 < bK) { bK = sK6; vK = v[6].zw; }
    if (sF7 < bF) { bF = sF7; vF = v[7].xy; }  if (sK7 < bK) { bK = sK7; vK = v[7].zw; }
    if (sF8 < bF) { bF = sF8; vF = v[8].xy; }  if (sK8 < bK) { bK = sK8; vK = v[8].zw; }
    aus.write(float4(vF, vK), gid);
    if (p.kosten != 0) {
        // Widerspruch (für „Kombiniert“): mittlere Abweichung der ähnlich hellen Nachbarn vom gewählten Vektor, volle Pixel.
        // Glatte Bewegung ≈ 0, Lamellen/Gitter (Nachbarn rasten auf verschiedene Perioden ein) groß.
        float sw = 0.0, dF = 0.0, dK = 0.0;
        for (int j = 0; j < 9; ++j) {
            sw += gw[j];
            dF += gw[j] * (abs(v[j].x - vF.x) + abs(v[j].y - vF.y));
            dK += gw[j] * (abs(v[j].z - vK.x) + abs(v[j].w - vK.y));
        }
        float widerspruch = max(dF, dK) / max(sw, 1e-3);
        float t = p.t;
        float eF = fensterSAD(LA, LB, lin, q, p.skala * t * vF, p.skala * (1.0 - t) * vF, inv, p.abstand) * 0.2;
        float eK = fensterSAD(LA, LB, lin, q, p.skala * t * vK, p.skala * (1.0 - t) * vK, inv, p.abstand) * 0.2;
        float e0 = fensterSAD(LA, LB, lin, q, float2(0.0), float2(0.0), inv, p.abstand) * 0.2;
        kost.write(float4(eF, eK, e0, widerspruch), gid);
    }
}

// --- VORNE (Nov. 2026, Nutzer: „Masten/Kabel zerfallen, Himmel scheint durch“): Vordergrund-Vorrang in der Vektorwahl ---
// Vor einfarbigem Himmel erklärt der Hintergrundvektor die Stelle eines schnellen Masts genauso gut wie der Mastvektor
// (beide Enden zeigen Himmel bzw. beide Mast). Entscheidet nur der Inhalt: zeigen zwei gleich gut passende Vektoren
// VERSCHIEDENES (Mast vs. Himmel), ist der Inhalt, der sich schneller als die Kamera bewegt (G1), vorne – er schiebt
// sich vor den Hintergrund. Kandidaten kommen aus Nachbarn in 8 Richtungen und 3 Abständen (Mastteile, die schon
// richtig gewählt sind, setzen sich so entlang des Objekts fort; zweimal hintereinander = Löcher schließen).
// Wo beide Vektoren dasselbe zeigen (Himmel neben dem Mast), ändert sich nichts.
struct VorneParam { float t; float skala; float abstand; float tie; float absMax; float dMin; float vMin; int3 dist; int global; };
kernel void wahlVorne(texture2d<float> LA [[texture(0)]],
                      texture2d<float> LB [[texture(1)]],
                      texture2d<float, access::read> ein [[texture(2)]],
                      texture2d<float, access::write> aus [[texture(3)]],
                      constant VorneParam& p [[buffer(0)]],
                      device const float4* global [[buffer(1)]],
                      uint2 gid [[thread_position_in_grid]]) {
    int w = int(ein.get_width()), h = int(ein.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    float4 cur = ein.read(gid);
    float2 G = p.global != 0 ? global[0].xy : float2(0.0);
    const int2 richt[8] = { int2(1,0), int2(-1,0), int2(0,1), int2(0,-1), int2(1,1), int2(-1,1), int2(1,-1), int2(-1,-1) };
    // die zwei „schnellsten“ (gegen G1) verschiedenen Nachbarvektoren
    float s1 = -1.0, s2 = -1.0; float2 c1 = float2(0.0), c2 = float2(0.0);
    int2 gr = int2(w - 1, h - 1);
    for (int ring = 0; ring < 3; ++ring) {
        int d = ring == 0 ? p.dist.x : (ring == 1 ? p.dist.y : p.dist.z);
        for (int k = 0; k < 8; ++k) {
            float4 n = ein.read(uint2(clamp(int2(gid) + richt[k] * d, int2(0), gr)));
            for (int m = 0; m < 2; ++m) {
                float2 c = m == 0 ? n.xy : n.zw;
                float s = length(c - G);
                if (s > s1) { if (length(c - c1) > p.vMin) { s2 = s1; c2 = c1; } s1 = s; c1 = c; }
                else if (s > s2 && length(c - c1) > p.vMin) { s2 = s; c2 = c; }
            }
        }
    }
    float sF = length(cur.xy - G), sK = length(cur.zw - G);
    if (s1 <= min(sF, sK) + p.vMin) { aus.write(cur, gid); return; }
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 inv = 1.0 / float2(w, h);
    float2 q = float2(gid) + 0.5;
    float t = p.t, sk = p.skala;
    // Inhalt, den ein Vektor an diese Stelle bringt (Mittel beider Enden)
    #define VORNE_INHALT(v) (0.5 * (LA.sample(lin, (q - sk * t * (v)) * inv).r + LB.sample(lin, (q + sk * (1.0 - t) * (v)) * inv).r))
    #define VORNE_SAD(v) fensterSAD(LA, LB, lin, q, sk * t * (v), sk * (1.0 - t) * (v), inv, p.abstand)
    float rF = VORNE_SAD(cur.xy), rK = length(cur.zw - cur.xy) < 0.25 ? rF : VORNE_SAD(cur.zw);
    float iF = VORNE_INHALT(cur.xy), iK = VORNE_INHALT(cur.zw);
    float4 out = cur;
    for (int c = 0; c < 2; ++c) {
        float2 v = c == 0 ? c1 : c2;
        float s = c == 0 ? s1 : s2;
        if (s < 0.0) break;
        bool fF = s > sF + p.vMin, fK = s > sK + p.vMin;
        if (!fF && !fK) continue;
        float r = VORNE_SAD(v);
        if (r > p.absMax) continue;
        float iv = VORNE_INHALT(v);
        if (fF && r <= rF + p.tie && abs(iv - iF) >= p.dMin) { out.xy = v; rF = r; iF = iv; sF = s; }
        if (fK && r <= rK + p.tie && abs(iv - iK) >= p.dMin) { out.zw = v; rK = r; iK = iv; sK = s; }
    }
    #undef VORNE_INHALT
    #undef VORNE_SAD
    aus.write(out, gid);
}

// --- DÜNN (GTA6-6, Versuch DS): dünne Vordergrund-Strukturen (Gewehrlauf vor Haar, v1780) ---
// Am Zwischenbild-Ort ist die Wahl mehrdeutig: der Haar-Vektor passt dort so gut wie der Laufvektor (Haar liegt in A und B
// frei). Am HERKUNFTSORT in A (bzw. B) ist sie eindeutig: ein Pixel auf dem Lauf passt nur mit dem Laufvektor, der Haar-Vektor
// trifft in B Haar. Verdeckungsbeleg = der Blockvektor scheitert auf der Struktur, ein anderer Kandidat erklärt sie → die
// Struktur bewegt sich anders als die Fläche dahinter und liegt vorn (sie verdeckt; was hinter ihr liegt, scheitert).
// Kantenpaar (in einer von 4 Richtungen beidseitig ≥ kon heller/dunkler innerhalb wMax) → Kandidaten entlang der Struktur
// (Blockvektoren in Strukturrichtung, 3x3 Blöcke, G1/G2) + Feinsuche, Fehler NUR auf 5 Strukturpixeln (Maske entlang der
// Struktur) → Pixel einzeln an den Zwischenbild-Ort werfen (atomares Maximum, Güte vor Vektor).
struct DuennParam { int2 groesse; int2 bloecke; float block; float t; float skala; int richtung; float kon; int wMax;
                    float gut; float marge; float vMin; int ringe; int global; int fuss; float symMax; float abstand; int diag; int ns; float rel; int nurQuer; int beide; int lang; float seite; float pGut; };
// Kantenpaar-Stärke in Richtung n (> 0 heller Grat, < 0 dunkler Grat)
inline float duennGrat(texture2d<float> L, int2 g, int2 n, int wMax, int2 gr) {
    float c = L.read(uint2(clamp(g, int2(0), gr))).r;
    float h1 = -1.0, h2 = -1.0, d1 = -1.0, d2 = -1.0;
    for (int w = 1; w <= wMax; ++w) {
        float l = L.read(uint2(clamp(g - n * w, int2(0), gr))).r, r = L.read(uint2(clamp(g + n * w, int2(0), gr))).r;
        h1 = max(h1, c - l); h2 = max(h2, c - r); d1 = max(d1, l - c); d2 = max(d2, r - c);
    }
    float hs = min(h1, h2), ds = min(d1, d2);
    return hs >= ds ? hs : -ds;
}
inline float duennFehler(texture2d<float> L, texture2d<float> O, sampler s, float2 q, float2 tn, float2 d, float2 inv) {
    float e = 0.0;
    for (int k = -2; k <= 2; ++k) { float2 a = q + float(k) * tn; e += abs(L.sample(s, a * inv).r - O.sample(s, (a + d) * inv).r); }
    return e;
}
kernel void duennSplat(texture2d<float> L [[texture(0)]],
                       texture2d<float> O [[texture(1)]],
                       texture2d<float, access::read> fE [[texture(2)]],
                       device atomic_uint* buf [[buffer(0)]],
                       constant DuennParam& p [[buffer(1)]],
                       device const float4* global [[buffer(2)]],
                       texture2d<float, access::write> dg [[texture(3)]],
                       texture2d<float> LP [[texture(4)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (int(gid.x) >= p.groesse.x || int(gid.y) >= p.groesse.y) return;
    bool dz = p.diag != 0 && p.richtung == 0;
    if (dz) dg.write(float4(0.0), gid);
    int2 g = int2(gid), gr = p.groesse - 1;
    float c = L.read(gid).r;
    const int2 nrm[4] = { int2(1, 0), int2(0, 1), int2(1, 1), int2(1, -1) };
    float best = 0.0; int bi = 0;
    for (int k = 0; k < 4; ++k) {
        float h1 = -1.0, h2 = -1.0, d1 = -1.0, d2 = -1.0;
        for (int w = 1; w <= p.wMax; ++w) {
            float l = L.read(uint2(clamp(g - nrm[k] * w, int2(0), gr))).r;
            float r = L.read(uint2(clamp(g + nrm[k] * w, int2(0), gr))).r;
            h1 = max(h1, c - l); h2 = max(h2, c - r); d1 = max(d1, l - c); d2 = max(d2, r - c);
        }
        float s = max(min(h1, h2), min(d1, d2));
        if (s > best) { best = s; bi = k; }
    }
    if (best < p.kon) return;
    if (p.lang > 0) {
        // dünne Struktur ist LANG: dasselbe Kantenpaar (Richtung, Vorzeichen) auch ±lang Pixel entlang der Struktur
        float2 tf = normalize(float2(-float(nrm[bi].y), float(nrm[bi].x)));
        int2 o = int2(round(tf * float(p.lang)));
        float sv = duennGrat(L, g, nrm[bi], p.wMax, gr) > 0.0 ? 1.0 : -1.0;
        float s1 = -1.0, s2 = -1.0;
        for (int k = 0; k < 4; ++k) {
            s1 = max(s1, sv * duennGrat(L, g + o, nrm[k], p.wMax, gr));
            s2 = max(s2, sv * duennGrat(L, g - o, nrm[k], p.wMax, gr));
        }
        if (s1 < 0.6 * p.kon || s2 < 0.6 * p.kon) return;
    }
    if (dz) dg.write(float4(0.2), gid);
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 inv = 1.0 / float2(p.groesse);
    float2 q = float2(gid) + 0.5;
    float2 n0 = float2(nrm[bi]);
    float2 tn = normalize(float2(-n0.y, n0.x));
    float sg = p.richtung == 0 ? 1.0 : -1.0;
    float2 posF = q / p.skala;
    float2 vE = sg * feldAn(fE, p.bloecke, p.block, posF);
    float eF = duennFehler(L, O, lin, q, tn, sg * p.skala * vE, inv);
    if (eF < 2.0 * p.marge) { if (dz) dg.write(float4(0.4), gid); return; }   // das Feld erklärt die Struktur schon
    if (p.seite > 0.0) {
        // Verdeckungsbeleg: NEBEN der Struktur (mindestens eine Seite) erklärt das Feld die Fläche – nur die Struktur scheitert.
        // Im Laub scheitert das Feld überall (keine zusammenhängende Fläche dahinter) → nichts tun
        float2 nq = n0 / length(n0) * float(p.wMax + 1);
        float es = min(duennFehler(L, O, lin, q + nq, tn, sg * p.skala * vE, inv), duennFehler(L, O, lin, q - nq, tn, sg * p.skala * vE, inv));
        if (es > p.seite) { if (dz) dg.write(float4(0.4), gid); return; }
    }
    float2 bv = vE; float be = eF;
    for (int k = -p.ringe; k <= p.ringe; ++k) for (int m = -1; m <= 1; ++m) {
        if (m != 0 && abs(k) > 1) continue;
        float2 pp = posF + tn * (float(k) * p.block) + float2(-tn.y, tn.x) * (float(m) * p.block);
        int2 b = clamp(int2(floor(pp / p.block)), int2(0), p.bloecke - 1);
        float2 v = sg * fE.read(uint2(b)).xy;
        float e = duennFehler(L, O, lin, q, tn, sg * p.skala * v, inv);
        if (e < be) { be = e; bv = v; }
    }
    if (p.global != 0) {
        float4 gg = global[0];
        float e = duennFehler(L, O, lin, q, tn, sg * p.skala * gg.xy, inv); if (e < be) { be = e; bv = gg.xy; }
        e = duennFehler(L, O, lin, q, tn, sg * p.skala * gg.zw, inv); if (e < be) { be = e; bv = gg.zw; }
    }
    // Suche quer zur Struktur (längs ist sie mehrdeutig): um den Feldvektor und den besten Kandidaten ±ns Wahl-Pixel
    if (p.ns > 0) {
        float2 c0[2] = { vE, bv };
        for (int j = 0; j < 2; ++j) {
            if (j == 1 && length(c0[1] - c0[0]) < 1.0) break;
            for (int k = -p.ns; k <= p.ns; ++k) {
                float2 v = c0[j] + n0 / length(n0) * (float(k) / p.skala);
                float e = duennFehler(L, O, lin, q, tn, sg * p.skala * v, inv);
                if (e < be) { be = e; bv = v; }
            }
        }
    }
    const int2 nb8[8] = { int2(1,0), int2(-1,0), int2(0,1), int2(0,-1), int2(1,1), int2(-1,1), int2(1,-1), int2(-1,-1) };
    float2 nn = n0 / length(n0);
    for (int st = 0; st < 3; ++st) {
        float sw = (st == 0 ? 2.0 : (st == 1 ? 1.0 : 0.5)) / p.skala;
        float2 c0 = bv;
        for (int k = 0; k < (p.nurQuer != 0 ? 2 : 8); ++k) {
            // nurQuer: längs der Struktur ist der Fehler blind (Blendenproblem) – nur quer verfeinern
            float2 v = p.nurQuer != 0 ? c0 + nn * (k == 0 ? sw : -sw) : c0 + float2(nb8[k]) * sw;
            float e = duennFehler(L, O, lin, q, tn, sg * p.skala * v, inv);
            if (e < be) { be = e; bv = v; }
        }
    }
    if (be > p.gut || be > p.rel * eF || eF - be < p.marge || length(bv - vE) < p.vMin) { if (dz) dg.write(float4(be > p.gut ? 0.6 : 0.8), gid); return; }
    // DS_P (GTA6-9): dritte Stütze – dieselbe Struktur muss mit dieser Bewegung (konstant fortgesetzt) auch im Vorbild P liegen
    // (Lauf/Mast laufen gleichmäßig weiter; Laub/Haar flackern und scheitern hier). Fehler wie oben (5 Punkte, mittelwertfrei nicht nötig).
    if (p.pGut > 0.0) {
        float2 dP = -(p.richtung == 0 ? 1.0 : 2.0) * p.skala * bv;
        float eP = duennFehler(L, LP, lin, q, tn, dP, inv);
        float ePE = duennFehler(L, LP, lin, q, tn, -(p.richtung == 0 ? 1.0 : 2.0) * p.skala * vE, inv);
        if (eP > p.pGut || eP > ePE) { if (dz) dg.write(float4(0.7), gid); return; }
    }
    if (dz) dg.write(float4(1.0), gid);
    float gq = saturate((eF - be) / (4.0 * p.marge));
    uint q6 = 1u + uint(round(62.0 * gq));
    uint vx = uint(clamp(round(bv.x * 2.0) + 4096.0, 0.0, 8191.0)), vy = uint(clamp(round(bv.y * 2.0) + 4096.0, 0.0, 8191.0));
    uint key = (q6 << 26) | (vx << 13) | vy;
    float2 ziel = q + (p.richtung == 0 ? p.t : -(1.0 - p.t)) * p.skala * bv;
    // Wurf als Band quer zur Struktur (±fuss) und ±1 längs: erkannt wird nur der Grat, die Struktur ist breiter
    for (int a = -1; a <= 1; ++a) for (int b = -p.fuss; b <= p.fuss; ++b) {
        int2 z = int2(floor(ziel + float(a) * tn + float(b) * nn));
        if (any(z < int2(0)) || any(z > gr)) continue;
        atomic_fetch_max_explicit(&buf[z.y * p.groesse.x + z.x], key, memory_order_relaxed);
    }
}
// Getroffene Wahl-Pixel: beide Hypothesen = Strukturvektor (wenn er dort auch symmetrisch passt); Maske für den Nachlauf
kernel void duennSetzen(texture2d<float> LA [[texture(0)]],
                        texture2d<float> LB [[texture(1)]],
                        texture2d<float, access::read_write> wahl [[texture(2)]],
                        texture2d<float, access::write> maske [[texture(3)]],
                        device const uint* bufA [[buffer(0)]],
                        device const uint* bufB [[buffer(1)]],
                        constant DuennParam& p [[buffer(2)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (int(gid.x) >= p.groesse.x || int(gid.y) >= p.groesse.y) return;
    uint i = gid.y * uint(p.groesse.x) + gid.x;
    uint k = max(bufA[i], bufB[i]);
    if (p.diag != 0) return;
    if (k == 0u) { maske.write(float4(0.0), gid); return; }
    float2 v = float2(float((k >> 13) & 8191u), float(k & 8191u)) * 0.5 - 2048.0;
    if (p.beide != 0) {
        // zwei unabhängige Belege: aus A UND aus B landet hier (±1) eine Struktur mit ähnlichem Vektor
        bool vonA = bufA[i] >= bufB[i];
        device const uint* g = vonA ? bufB : bufA;
        bool ok = false;
        int2 gr = p.groesse - 1;
        for (int dy = -1; dy <= 1 && !ok; ++dy) for (int dx = -1; dx <= 1; ++dx) {
            int2 z = clamp(int2(gid) + int2(dx, dy), int2(0), gr);
            uint kk = g[z.y * p.groesse.x + z.x];
            if (kk == 0u) continue;
            float2 w = float2(float((kk >> 13) & 8191u), float(kk & 8191u)) * 0.5 - 2048.0;
            if (length(w - v) <= 4.0 + 0.1 * length(v)) { ok = true; v = 0.5 * (v + w); break; }
        }
        if (!ok) { maske.write(float4(0.0), gid); return; }
    }
    if (p.symMax > 0.0) {
        constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
        float2 inv = 1.0 / float2(p.groesse), q = float2(gid) + 0.5;
        float r = fensterSAD(LA, LB, lin, q, p.skala * p.t * v, p.skala * (1.0 - p.t) * v, inv, p.abstand);
        if (r > p.symMax) { maske.write(float4(0.0), gid); return; }
    }
    wahl.write(float4(v, v), gid);
    maske.write(float4(1.0), gid);
}

// --- Zwischenbild: genauer Port von frame.frag, Werte 0..1 statt 0..255 ---
// --- WEICH (Runde 2): Hilfen ---
// Verdeckung UND Verlässlichkeit des Blocks am Herkunftsort (bilinear über die 4 nächsten Blöcke, wie verdecktAn)
inline float2 sichtAn(texture2d<float> f, int2 bl, float block, float2 pos, float2 v, float tol) {
    float2 g = clamp(pos / block - 0.5, float2(0.0), float2(bl - 1));
    int2 i0 = int2(g);
    int2 i1 = min(i0 + 1, bl - 1);
    float2 fr = g - float2(i0);
    float4 a = f.read(uint2(i0)), b = f.read(uint2(i1.x, i0.y)), c = f.read(uint2(i0.x, i1.y)), d = f.read(uint2(i1));
    float2 ra = float2(verdecktBlock(a, v, tol), a.z), rb = float2(verdecktBlock(b, v, tol), b.z);
    float2 rc = float2(verdecktBlock(c, v, tol), c.z), rd = float2(verdecktBlock(d, v, tol), d.z);
    return mix(mix(ra, rb, fr.x), mix(rc, rd, fr.x), fr.y);
}
// Gewichteter Median je Kanal, weich (IRLS, 3 Schritte): Ausreißer verlieren stetig Gewicht – keine harten Wechsel
// zwischen Kandidaten von Pixel zu Pixel
inline float3 medianWeich(thread const float3* v, thread const float* w, int n, float k) {
    float3 mu = float3(0.0); float sw = 0.0;
    for (int i = 0; i < n; ++i) { mu += w[i] * v[i]; sw += w[i]; }
    mu /= max(sw, 1e-6);
    for (int it = 0; it < 3; ++it) {
        float3 s = float3(0.0), sg = float3(0.0);
        for (int i = 0; i < n; ++i) { float3 g = w[i] / (abs(v[i] - mu) + k); s += g * v[i]; sg += g; }
        mu = s / max(sg, float3(1e-6));
    }
    return mu;
}

// SCHMIER (Nov. 2026, Nutzer: „Apple LL ist weicher, Kabel bleiben ganz“): wo kein Fenster die Stelle in A und B erklärt
// (kleinster Fensterfehler hoch) UND die gewählten Vektoren im Umfeld springen, zerfällt das Bild sonst in scharfkantige
// Block-Splitter (dünne, schnell bewegte Masten/Kabel, Figurkonturen). Dort wird im Nachlauf entlang der Bewegung
// verwischt (wie Bewegungsunschärfe): Kabel parallel zur Bewegung bleiben ganz, Flickengrenzen quer dazu verschwinden.
// Beide Maße sind räumlich weich (Fensterfehler bilinear, Streuung über Nachbarn) → gefederter Übergang.
inline float schmierGewicht(texture2d<float> kost, texture2d<float, access::read> wahl, float2 pp, float2 groesse,
                            float ab, float bis, float tv0, float sprung, thread float2& richtung) {
    richtung = float2(0.0);
    if (bis <= 0.0 || kost.get_width() <= 1 || wahl.get_width() <= 1) return 0.0;
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    float3 kw = kost.sample(lin, pp / groesse).rgb;
    float tr = hGlatt(ab, bis, min(kw.x, min(kw.y, kw.z)));
    if (tr < 0.001) return 0.0;
    float teiler = groesse.x / float(wahl.get_width());
    int2 wmax = int2(wahl.get_width() - 1, wahl.get_height() - 1);
    int2 wq = clamp(int2(pp / teiler), int2(0), wmax);
    int dq = max(1, int(round(sprung)));
    float4 m = wahl.read(uint2(wq));
    float sp = 0.0; float4 su = m;
    const int2 nb[8] = { int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1), int2(2, 0), int2(-2, 0), int2(0, 2), int2(0, -2) };
    for (int k = 0; k < 8; ++k) {
        float4 q = wahl.read(uint2(clamp(wq + nb[k] * dq, int2(0), wmax)));
        sp = max(sp, max(length(q.xy - m.xy), length(q.zw - m.zw)));
        su += q;
    }
    su /= 9.0;
    richtung = 0.5 * (su.xy + su.zw);
    float tv = tv0 + 0.1 * max(length(m.xy), length(m.zw));
    return tr * hGlatt(tv, 2.0 * tv, sp);
}

kernel void zwischenbild(texture2d<float> A [[texture(0)]],
                         texture2d<float> B [[texture(1)]],
                         texture2d<float> fF [[texture(2)]],
                         texture2d<float> fK [[texture(3)]],
                         texture2d<float> maske [[texture(4)]],
                         texture2d<float, access::write> ziel [[texture(5)]],
                         texture2d<float, access::read> wahl [[texture(6)]],
                         constant ZwischenParam& p [[buffer(0)]],
                         device const uint* zaehler [[buffer(1)]],
                         device const float4* global [[buffer(2)]],
                         texture2d<float> unsicher [[texture(7)]],
                         texture2d<float> stillVorher [[texture(9)]],
                         texture2d<float> kVorher [[texture(10)]],
                         device const uint* sprungZ [[buffer(5)]],
                         device const uint* summe [[buffer(3)]],
                         texture2d<float> mA [[texture(11)]],
                         texture2d<float> mB [[texture(12)]],
                         texture2d<float> lumA [[texture(13)]],
                         texture2d<float> Ao [[texture(14)]],
                         texture2d<float> Bo [[texture(15)]],
                         texture2d<float> binA [[texture(16)]],
                         texture2d<float> binB [[texture(17)]],
                         texture2d<float> lu [[texture(18)]],
                         texture2d<float> kost [[texture(19)]],
                         texture2d<float> hF [[texture(20)]],
                         texture2d<float> hK [[texture(21)]],
                         texture2d<float> splatHit [[texture(23)]],
                         texture2d<float> splatTex [[texture(24)]],
                         texture2d<float> splatNah [[texture(25)]],
                         texture2d<float> hS [[texture(27)]],
                         texture2d<float, access::write> zielEnd [[texture(26)]],
                         texture2d<float> dsMaskeZ [[texture(28), function_constant(kDuenn)]],
                         texture2d<float> Pv [[texture(29), function_constant(kVorbild)]],
                         device uint* weichKachel [[buffer(6)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (float(gid.x) >= p.groesse.x || float(gid.y) >= p.groesse.y) return;
    // WEICH direkt: jede Schreibstelle schreibt auch das fertige Bild (Alpha 1) ins Ziel
    #define ZSCHREIB(v_) do { float4 w_ = (v_); ziel.write(w_, gid); if (p.weichDirekt != 0) zielEnd.write(float4(w_.rgb, 1.0), gid); } while (0)
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    float t = p.t;
    int zeige = p.zeige;
    if (zeige < 0) {
        // Szenenwechsel direkt aus dem GPU-Zähler dieses Paars – kein Warten auf den Readback
        float grenze = float(p.n) * p.anteil;
        bool schnitt = float(zaehler[0]) > grenze || float(zaehler[1]) > grenze;
        if (t <= 0.0) zeige = 0;
        else if (t >= 1.0) zeige = 1;
        else if (schnitt) zeige = t < 0.5 ? 0 : 1;
    }
    if (zeige >= 0) {
        ZSCHREIB(float4((zeige == 0 ? Ao : Bo).read(gid).rgb, p.schBis > 0.0 ? 3.0 : 1.0));   // Alpha ≥ 2: ruhig, nicht verwischen (echtes Bild)
        return;
    }
    float2 pp = float2(gid) + 0.5;
    float2 inv = 1.0 / p.groesse;
    // Vektoren aus der Vektorwahl (halbe Größe, je Zwischenbild neu für dieses t)
    float4 gw = wahl.read(min(gid / kTeiler, uint2(wahl.get_width() - 1, wahl.get_height() - 1)));
    float2 vf = gw.xy, vk = gw.zw;
    // Vorwärts-Splatting (SPLAT): Treffer-Masken und Gewinner (Raster der Vektorwahl)
    float4 sh = float4(0.0), sv = float4(0.0);
    if (p.splat != 0) {
        uint2 sg = uint2(splatHit.get_width(), splatHit.get_height());
        uint2 sq = min(uint2(pp * float2(sg) / p.groesse), sg - 1u);
        sh = splatHit.read(sq); sv = splatTex.read(sq);
    }
    // Eine Bewegung statt zwei (Versuch mit Apples Fluss, 24.11.): Mittel aus vorwärts und rückwärts, glatt aus dem Feld
    if (p.einHyp != 0) {
        float2 g = (feldAnS(fF, p.bloecke, p.block, pp) - feldAnS(fK, p.bloecke, p.block, pp)) * 0.5;
        // HALO (Variante): zweite Hypothese = Vektorwahl je Pixel (ungeglättet) – an Bewegungskanten liegt die geglättete
        // Bewegung zwischen Figur und Hintergrund
        vf = g; vk = g;
        if (p.halo != 0 && (p.haloS & 8) != 0 && p.bloecke.x > 1) {
            bool kante = true;
            if ((p.haloS & 16) != 0) {
                // nur an echten Bewegungskanten: am Ort liegt verlässlich eine andere Schicht als die geglättete Bewegung,
                // oder die geglättete Bewegung ist auf einer Seite verdeckt. Lamellen/Gitter (eine Bewegung) bleiben wellig.
                float2 pn;
                float4 sch = schichtAn(hF, hK, p.bloecke, p.block, pp, p.haloTol, g, g, pn);
                float sg = haloSeite(hF, hK, p.bloecke, p.block, pp, g, t, p.haloTol).x;
                kante = max(sch.w, abs(sg)) > 0.3;
            }
            if (kante) vk = gw.xy;
        }
        if (p.splatEin != 0 && max(sh.x, sh.y) > 0.75) {
            bool nimmA = sh.x > 0.75 && (sh.y < 0.75 || sh.z >= sh.w);
            float pr = nimmA ? sh.z : sh.w;
            float2 sg = nimmA ? sv.xy : sv.zw;
            if (p.splatEin == 3) vk = sg;                       // zwei Hypothesen: glattes Mittel und Splat-Gewinner
            else if (p.splatEin == 4) {
                // nur nahe einer Figur (stärkster Vorrang im Umkreis) oder in Verdeckungen; sonst bleibt das glatte Feld (Lamellen)
                uint2 sg2 = uint2(splatNah.get_width(), splatNah.get_height());
                float nah = splatNah.read(min(uint2(pp * float2(sg2) / p.groesse), sg2 - 1u)).r;
                bool verdeckung = (sh.x > 0.75 && sh.y < 0.125) || (sh.y > 0.75 && sh.x < 0.125);
                if (nah >= p.splatEinPrio || verdeckung) { vf = sg; vk = sg; }
            }
            else if (p.splatEin == 1 || pr >= 0.5) { vf = sg; vk = sg; }
        }
    }
    // Catmull-Rom statt bilinear: verschobene Bilder an Subpixel-Positionen werden sonst weich,
    // und zwei weiche, leicht versetzte Kopien sehen wie eine Doppelkontur aus
    float3 a1 = scharf(A, lin, pp - t * vf, inv), b1 = scharf(B, lin, pp + (1.0 - t) * vf, inv);
    float3 a2, b2;
    // 4K: beide Hypothesen gleich (Schwenk, globale Bewegung) → gleiche Abtastung nur einmal
    if (kUnter != 0 && all(vk == vf)) { a2 = a1; b2 = b1; }
    else { a2 = scharf(A, lin, pp - t * vk, inv); b2 = scharf(B, lin, pp + (1.0 - t) * vk, inv); }
    float3 a0 = A.read(gid).rgb, b0 = B.read(gid).rgb;
    const float3 a1o = a1, b1o = b1, a2o = a2, b2o = b2, a0o = a0, b0o = b0;   // WEICH: Proben vor allen Entscheidungen
    float e1 = dot(abs(a1 - b1), float3(1.0 / 3.0));
    float e2 = dot(abs(a2 - b2), float3(1.0 / 3.0));
    float e0 = dot(abs(a0 - b0), float3(1.0 / 3.0));
    // Lichtwechsel (Taschenlampe, Flackern, Mündungsfeuer): für die Einseitigkeit zählt der Fehler nach Abzug des
    // örtlichen Helligkeitsunterschieds (grobe Luma an beiden Herkunftsorten). Passt die Struktur, wird mit t
    // überblendet, statt die Helligkeit des näheren Bilds zu nehmen. Die Gewichte bleiben beim echten Fehler.
    float e1k = e1, e2k = e2, e0k = e0;
    if (p.ekomp != 0) {
        const float s_ = 255.0 / 219.0;
        float d1 = (mA.sample(lin, (pp - t * vf) * inv).r - mB.sample(lin, (pp + (1.0 - t) * vf) * inv).r) * s_;
        float d2 = (mA.sample(lin, (pp - t * vk) * inv).r - mB.sample(lin, (pp + (1.0 - t) * vk) * inv).r) * s_;
        float d0 = (mA.sample(lin, pp * inv).r - mB.sample(lin, pp * inv).r) * s_;
        e1k = dot(abs(a1 - b1 - d1), float3(1.0 / 3.0));
        e2k = dot(abs(a2 - b2 - d2), float3(1.0 / 3.0));
        e0k = dot(abs(a0 - b0 - d0), float3(1.0 / 3.0));
    }
    // Aus dem Bild hinaus/herein: liegt eine Seite außerhalb und folgt der Vektor der globalen
    // Bewegung, nur die andere Seite nehmen (geklemmter Rand wäre ein falscher Vergleich)
    if (p.global != 0 || p.randAlle != 0) {
        float4 g = global[0];
        float2 lo = float2(-1.0), hi = p.groesse + 1.0;
        for (int h = 0; h < 2; ++h) {
            float2 v = h == 0 ? vf : vk;
            bool nahG = p.global != 0 && min(length(v - g.xy), length(v - g.zw)) <= 4.0 * kVollFeld;
            if (!nahG && p.randAlle == 0) continue;
            float2 pa = pp - t * v, pb = pp + (1.0 - t) * v;
            bool aRaus = any(pa < lo) || any(pa > hi), bRaus = any(pb < lo) || any(pb > hi);
            if (aRaus == bRaus) continue;
            const float kEin = 4.0 / 255.0;
            if (h == 0) { if (bRaus) b1 = a1; else a1 = b1; e1 = kEin; }
            else        { if (bRaus) b2 = a2; else a2 = b2; e2 = kEin; }
        }
    }
    // HALO (25.11.): Sichtbarkeit je Hypothese – ist ihr Inhalt in A verdeckt (Figur davor), nur B nehmen und
    // umgekehrt (wie beim Bildrand). Bisher nahm jeder einseitige Rückfall das zeitlich nähere Bild – bei t = 0,5
    // immer A, auch im frei werdenden Streifen neben der Figur, den es nur in B gibt (Geisterkopf daneben).
    float naeher = t <= 0.5 ? 0.0 : 1.0;
    float sd1 = naeher, sd2 = naeher, sh1 = 0.0, sh2 = 0.0, oM = 0.0;
    if (p.halo != 0 && p.bloecke.x > 1 && (p.haloAus & 1) == 0) {
        const float kEin = 4.0 / 255.0;
        float2 r1 = haloSeite(hF, hK, p.bloecke, p.block, pp, vf, t, p.haloTol);
        float2 r2 = all(vk == vf) ? r1 : haloSeite(hF, hK, p.bloecke, p.block, pp, vk, t, p.haloTol);
        sh1 = r1.x; sh2 = r2.x; oM = max(r1.y, r2.y);
        // nur wo die Hypothese zweiseitig NICHT passt: passen A und B zusammen, ist dort nichts verdeckt
        if ((p.haloS & 1) != 0) { sh1 *= glatt(p.einAb, p.einBis, e1k); sh2 *= glatt(p.einAb, p.einBis, e2k); }
        if (sh1 > 0.0) { a1 = mix(a1, b1, sh1); } else if (sh1 < 0.0) { b1 = mix(b1, a1, -sh1); }
        if (sh2 > 0.0) { a2 = mix(a2, b2, sh2); } else if (sh2 < 0.0) { b2 = mix(b2, a2, -sh2); }
        if ((p.haloS & 2) == 0) {
            e1 = mix(e1, kEin, abs(sh1)); e1k = mix(e1k, kEin, abs(sh1));
            e2 = mix(e2, kEin, abs(sh2)); e2k = mix(e2k, kEin, abs(sh2));
        }
        sd1 = mix(naeher, sh1 > 0.0 ? 1.0 : 0.0, min(1.0, 4.0 * abs(sh1)));
        sd2 = mix(naeher, sh2 > 0.0 ? 1.0 : 0.0, min(1.0, 4.0 * abs(sh2)));
    }
    // Verdeckt (nur A-Blöcke landen hier) / aufgedeckt (nur B-Blöcke): Hypothesen nahe der Hintergrundbewegung
    // (G1 oder der Lückenfüller der fehlenden Seite) nehmen nur die Seite, die den Hintergrund zeigt
    float verd = p.splat == 1 && sh.x > 0.75 && sh.y < 0.125 ? 1.0 : 0.0, aufg = p.splat == 1 && sh.y > 0.75 && sh.x < 0.125 ? 1.0 : 0.0;
    bool o1 = false, o2 = false, o0 = false;
    if (verd > 0.5 || aufg > 0.5) {
        float2 g1 = p.global != 0 ? global[0].xy : float2(0.0);
        float2 bgv = verd > 0.5 ? sv.zw : sv.xy;
        const float kEin = 4.0 / 255.0;
        bool nimmA = verd > 0.5;
        if (p.splatFuell != 0) {
            // hart: die sichtbare Seite mit ihrem eigenen Splat-Vektor (verdeckt: A-Block, aufgedeckt: B-Block)
            float2 v = nimmA ? sv.xy : sv.zw;
            float3 f = nimmA ? scharf(A, lin, pp - t * v, inv) : scharf(B, lin, pp + (1.0 - t) * v, inv);
            vf = v; vk = v;
            a1 = f; b1 = f; a2 = f; b2 = f;
            e1 = kEin; e2 = kEin; e1k = kEin; e2k = kEin; o1 = true; o2 = true;
        }
        float2 sicht = nimmA ? sv.xy : sv.zw;   // Gewinner der sichtbaren Seite
        for (int h = 0; h < 3; ++h) {
            float2 v = h == 0 ? vf : (h == 1 ? vk : float2(0.0));
            float dbg = min(length(v - g1), length(v - bgv));
            if ((p.splatVerd & 2) != 0) dbg = min(dbg, length(v - sicht));
            if (dbg > 16.0 + 0.1 * length(v)) continue;
            if (h == 0)      { if (nimmA) b1 = a1; else a1 = b1; e1 = min(e1, kEin); e1k = min(e1k, kEin); o1 = true; }
            else if (h == 1) { if (nimmA) b2 = a2; else a2 = b2; e2 = min(e2, kEin); e2k = min(e2k, kEin); o2 = true; }
            else             { if (nimmA) b0 = a0; else a0 = b0; e0 = min(e0, kEin); e0k = min(e0k, kEin); o0 = true; }
        }
    }
    // GANZ (30.11.): Randläufer. Wirft ein Feld hierher einen Vordergrund-Block, dessen anderes Ende außerhalb des Bilds
    // liegt (Mast läuft links hinaus: nur in A zu sehen), gibt es ihn nur auf dieser Seite – einseitig mit seinem Vektor,
    // und der Hintergrund, der in A und B am selben Ort frei liegt (Null-Vektor, Himmel-Treffer), darf nicht darüber
    bool randW = false;
    if (p.splat != 0 && p.ganzRand != 0 && p.ganzRand != 3) {
        float2 lo = float2(-2.0), hi = p.groesse + 2.0;
        float2 uA = sv.xy, uB = sv.zw;
        bool rA = sh.x > 0.74 && sh.z >= 0.3 && length(uA) > 8.0 && (any(pp + (1.0 - t) * uA < lo) || any(pp + (1.0 - t) * uA > hi));
        bool rB = sh.y > 0.74 && sh.w >= 0.3 && length(uB) > 8.0 && (any(pp - t * uB < lo) || any(pp - t * uB > hi));
        if (rA && rB) { if (sh.z >= sh.w) rB = false; else rA = false; }
        if (p.gzDiag == 3) { ZSCHREIB(float4(rA ? 1.0 : 0.0, rB ? 1.0 : 0.0, saturate(length(uB) / 1024.0), 1.0)); return; }
        if (rA || rB) {
            // erklärt schon eine zweiseitige Bewegung die Stelle mit Struktur (Fenster, Ziegel: beim schnellen Schwenk kommt
            // neuer Inhalt herein, der hier aber in A und B zu sehen ist), nichts ändern – nur Glattes (Himmel „durch“ den
            // hinauslaufenden Mast) ist kein Beleg
            for (int h = 0; h < 2; ++h) {
                float2 v = h == 0 ? vf : vk;
                float ev = dot(abs((h == 0 ? a1o : a2o) - (h == 0 ? b1o : b2o)), float3(1.0 / 3.0));
                if (p.ganzTex != 0 && ev < 10.0 / 255.0 && kontrastAn(lumA, (pp - t * v) * inv) > 0.05) { rA = false; rB = false; }
            }
        }
        if (rA || rB) {
            float2 u = rA ? uA : uB;
            float3 f = rA ? scharf(A, lin, pp - t * u, inv) : scharf(B, lin, pp + (1.0 - t) * u, inv);
            vf = u; vk = u;
            a1 = f; b1 = f; a2 = f; b2 = f;
            const float kEin = 4.0 / 255.0;
            e1 = kEin; e2 = kEin; e1k = kEin; e2k = kEin; o1 = true; o2 = true;
            randW = true;
        }
    }
    // Gewichte 1/(e+8)² (in 0..1: 8/255) – etwas weicher als das Original (4), gemessen besser.
    // Dritte Hypothese ist der Null-Vektor (stehende Pixel, und wo beide Vektoren nicht passen).
    // Kein Rückfall bei Verdeckung: das „nähere echte Bild“ war mit dem oft falschen Vektor
    // verschoben und hat im Messstand PSNR, Kanten und Ghosting verschlechtert.
    const float k8 = p.gewK;
    // Fensterkosten (eigene Ergänzung 24.11.): Gewichte aus Pixel- und Fensterfehler gemischt – sonst springen
    // einzelne Pixel zwischen den Hypothesen hin und her (Zacken, Löcher in frei werdenden Flächen)
    float e1g = e1, e2g = e2, e0g = e0;
    float3 kw = float3(0.0);
    if (kost.get_width() > 1) {
        kw = kost.sample(lin, pp * inv).rgb;
        e1g = 0.5 * (e1 + kw.x); e2g = 0.5 * (e2 + kw.y); e0g = 0.5 * (e0 + kw.z);
        // verdeckte Hypothese: der Fensterfehler beider Seiten sagt dort nichts (eine Seite ist die Figur)
        if (p.halo != 0) { e1g = mix(e1g, e1, abs(sh1)); e2g = mix(e2g, e2, abs(sh2)); }
    }
    // HALO Vordergrund-Vorrang: erklärt die stehende Schicht die Stelle in A und B (Pixel und Fenster) so gut wie
    // die Bewegungen, liegt sie vorn – sichtbar in A und B am selben Ort heißt sichtbar dazwischen. Dann den
    // Hintergrund, der „durch“ die Figur hindurch zufällig passt, nicht über sie legen (Kopf voller Himmel/Dach).
    float nullVorn = 0.0;
    float2 v0 = float2(0.0);   // Vektor der dritten Hypothese (Null oder Schicht am Ort)
    float3 schPen = float3(0.0);   // Strafe je Hypothese (vf, vk, Null) aus der Schicht am Ort
    if (p.halo != 0 && (p.haloAus & 2) == 0 && p.haloFg == 1) {
        float kz = kost.get_width() > 1 ? kw.z : e0;
        nullVorn = hGlatt(p.haloZp + 3.0 / 255.0, p.haloZp, e0g - min(e1g, e2g)) * (1.0 - hGlatt(8.0 / 255.0, 16.0 / 255.0, kz));
    }
    if (p.halo != 0 && (p.haloAus & 2) == 0 && p.haloFg == 2 && p.bloecke.x > 1) {
        // Schicht am Ort (beide Felder, neu geprüfte Blöcke): trägt keine Hypothese ihren Vektor (Kopf bewegt sich mit
        // +4 px, beide Hypothesen tragen den Hintergrund), wird die dritte Hypothese diese Schicht statt Null
        float2 pn;
        float4 sch = schichtAn(hF, hK, p.bloecke, p.block, pp, p.haloTol, vf, vk, pn);
        schPen = float3(sch.w, pn.x, pn.y);
        if (sch.z > 0.3 && min(sch.w, pn.x) > 0.5 * sch.z && length(sch.xy) > 0.75) {
            float2 u = sch.xy; v0 = u;
            a0 = scharf(A, lin, pp - t * u, inv); b0 = scharf(B, lin, pp + (1.0 - t) * u, inv);
            e0 = dot(abs(a0 - b0), float3(1.0 / 3.0)); e0k = e0; e0g = e0;
            schPen.z = 0.0;
        }
        nullVorn = sch.z * (1.0 - hGlatt(0.3, 0.6, schPen.z / max(sch.z, 1e-3)));   // die dritte Hypothese ist die Schicht
    }
    if (o1) e1g = min(e1g, 4.0 / 255.0);
    if (o2) e2g = min(e2g, 4.0 / 255.0);
    if (o0) e0g = min(e0g, 4.0 / 255.0);
    // FP (GTA6-9): Freilegung aus dem Vorbild P. Erklärt keine Hypothese die Stelle in A und B, kann ihr Inhalt in einem der
    // beiden Bilder verdeckt sein. Die Spur einer Hypothese rückwärts bis P (konstante Bewegung) zeigt, welche Seite stimmt:
    // passt P zu B, nicht zu A, war der Inhalt vorher und nachher frei und nur in A verdeckt → nur B (umgekehrt nur A).
    // Gewählt wird nur eine Seite, die zur Farbe in B (bzw. A) an der Zielstelle passt; P selbst geht nicht ins Bild ein.
    float tpPen[3] = { 0.0, 0.0, 0.0 };
    if (kVorbild && (p.fpSt > 0.0 || p.tpSt > 0.0)) {
        float emn = min(e1g, min(e2g, e0g));
        float frei = p.fpSt > 0.0 ? hGlatt(p.fpAb, 2.0 * p.fpAb, emn) : 0.0;
        bool tpAn = p.tpSt > 0.0 && length(vf - vk) >= 2.0 && max(e1, e2) < 2.0 * p.tpAb;
        if (frei > 0.001 || tpAn) {
            const float kEin = 4.0 / 255.0;
            float2 lo = float2(-1.0), hi = p.groesse + 1.0;
            float ePAh[3] = { 1.0, 1.0, 1.0 };
            for (int h = 0; h < 3; ++h) {
                if (h == 2 && !(frei > 0.001)) continue;
                float2 v = h == 0 ? vf : (h == 1 ? vk : v0);
                // P-Ort: konstante Bewegung (FP_R ≥ 0) oder über das Rückwärtsfeld des vorigen Paars (A→P, hängt an A; FP_R < 0)
                float2 pa = pp - t * v;
                float2 xp = p.fpR >= 0.0 ? pa - p.fpR * v : pa + feldAnS(kVorher, p.bloecke, p.block, pa);
                if (any(xp < lo) || any(xp > hi)) continue;
                float3 ah = h == 0 ? a1 : (h == 1 ? a2 : a0), bh = h == 0 ? b1 : (h == 1 ? b2 : b0);
                float3 pc = Pv.sample(lin, xp * inv).rgb;
                float ePB = dot(abs(pc - bh), float3(1.0 / 3.0)), ePA = dot(abs(pc - ah), float3(1.0 / 3.0));
                ePAh[h] = ePA;
                if (!(frei > 0.001)) continue;
                float okB = (p.fpModus & 1) != 0 ? (1.0 - hGlatt(p.fpGut, 2.0 * p.fpGut, ePB)) * hGlatt(p.fpGut, 2.0 * p.fpGut, ePA) : 0.0;
                float okA = (p.fpModus & 2) != 0 ? (1.0 - hGlatt(p.fpGut, 2.0 * p.fpGut, ePA)) * hGlatt(p.fpGut, 2.0 * p.fpGut, ePB) : 0.0;
                float s = frei * p.fpSt * max(okA, okB);
                if (s < 0.001) continue;
                bool nachB = okB >= okA;
                float en = max(kEin, nachB ? ePB : ePA);
                if (h == 0) { if (nachB) a1 = mix(a1, b1, s); else b1 = mix(b1, a1, s); e1 = mix(e1, min(e1, en), s); e1g = mix(e1g, min(e1g, en), s); e1k = mix(e1k, min(e1k, en), s); sd1 = mix(sd1, nachB ? 1.0 : 0.0, s); }
                else if (h == 1) { if (nachB) a2 = mix(a2, b2, s); else b2 = mix(b2, a2, s); e2 = mix(e2, min(e2, en), s); e2g = mix(e2g, min(e2g, en), s); e2k = mix(e2k, min(e2k, en), s); sd2 = mix(sd2, nachB ? 1.0 : 0.0, s); }
                else { if (nachB) a0 = mix(a0, b0, s); else b0 = mix(b0, a0, s); e0 = mix(e0, min(e0, en), s); e0g = mix(e0g, min(e0g, en), s); e0k = mix(e0k, min(e0k, en), s); }
            }
            // TP: passen zwei verschiedene Hypothesen beide (A und B), aber nur eine setzt die Spur bis P fort, verliert die andere
            if (tpAn) {
                float p1 = 1.0 - hGlatt(p.tpAb, 2.0 * p.tpAb, e1), p2 = 1.0 - hGlatt(p.tpAb, 2.0 * p.tpAb, e2);
                float d = ePAh[0] - ePAh[1];
                float st = p.tpSt * p1 * p2 * hGlatt(0.25 * p.tpD, p.tpD, abs(d));
                if (d > 0.0) tpPen[0] = st; else tpPen[1] = st;
            }
        }
    }
    float w1 = pow(k8 / (e1g + k8), p.gewPot);
    float w2 = pow(k8 / (e2g + k8), p.gewPot);
    float w0 = pow(k8 / (e0g + k8), p.gewPot);
    if (kVorbild) { w1 *= 1.0 - tpPen[0]; w2 *= 1.0 - tpPen[1]; }
    if (randW) w0 = 0.0;
    // „Valid-Warp“ (wie DLSSG-Transfusion bei PushFPS): passt eine Bewegungs-Hypothese gut, das stehende Bild
    // (Null-Vektor) nicht einmischen – sonst liegt auf glatten/verwischten Flächen eine stehende Kopie = Schmieren.
    // Gemessen: Zwischenbilder in ruhigen Szenen schärfer (0,82 → 0,85 der echten), andere Aufnahme 1,005 → 0,967 % Geister.
    // DS: dünne Vordergrund-Struktur hier gesetzt (Herkunftsort-Beleg) – die Schicht am Ort (Blockfeld = Fläche dahinter)
    // und VORNE dürfen sie nicht überstimmen, die dritte Hypothese (Fläche) fast nicht einmischen
    bool dsHier = false;
    if (kDuenn) {
        uint2 dsg = uint2(dsMaskeZ.get_width(), dsMaskeZ.get_height());
        dsHier = dsMaskeZ.read(min(gid / kTeiler, dsg - 1u)).r > 0.5;
        if (dsHier) { nullVorn = 0.0; schPen = float3(0.0); w0 *= 0.05; }
    }
    if (p.validW > 0.0) {
        float thr = p.validW * max(dot(a0, float3(0.333)), 0.6);
        float bewegt = glatt(0.02, 0.04, max(length(vf), length(vk)) * 0.25);
        bewegt *= 1.0 - nullVorn;
        w0 *= 1.0 - bewegt * (1.0 - glatt(0.6 * thr, thr, min(e1, e2)));
    }
    if (p.halo != 0 && p.haloFg == 2) {
        w1 *= 1.0 - 0.9 * schPen.x; w2 *= 1.0 - 0.9 * schPen.y; w0 *= 1.0 - 0.9 * schPen.z;
    }
    if (p.halo != 0) {
        if (p.haloFg == 1) { w1 *= 1.0 - 0.8 * nullVorn; w2 *= 1.0 - 0.8 * nullVorn; }
        // gleiche Hypothese nicht doppelt zählen (sonst zwei Stimmen für den Hintergrund gegen eine für die Figur)
        if (length(vf - vk) < 2.0 && (p.haloAus & 4) == 0) w2 = 0.0;
    }
    // VORNE (Nov. 2026): passen zwei Hypothesen beide (A und B zeigen je dasselbe), zeigen aber VERSCHIEDENES (Mast gegen
    // Himmel), ist die schneller als die Kamera (G1) bewegte vorn: sie ist dazwischen sichtbar, der Hintergrund „passt“
    // nur, weil er dort in A und B (vor und nach dem Mast) frei liegt. Die langsamere verliert ihr Gewicht.
    float vnNull = 0.0;
    if (p.vnAn != 0 && !o1 && !o2 && !o0 && !dsHier) {
        float2 g1 = p.global != 0 ? global[0].xy : float2(0.0);
        float3 ci[3] = { mix(a1, b1, t), mix(a2, b2, t), mix(a0, b0, t) };
        float ei[3] = { e1, e2, e0 };
        // der Null-Vektor ist im Schwenk (Kamera bewegt sich) nie vorn: passt er, dann nur, weil der Himmel/die glatte Fläche
        // in A und B am selben Ort frei liegt (stehendes HUD hat seinen eigenen Schutz)
        float s0 = length(v0) < 0.5 && length(g1) > 2.0 * p.vnV ? -1e3 : length(v0 - g1);
        float si[3] = { length(vf - g1), length(vk - g1), s0 };
        float pi[3] = { 1.0 - hGlatt(p.vnE0, p.vnE1, e1), 1.0 - hGlatt(p.vnE0, p.vnE1, e2), 1.0 - hGlatt(p.vnE0, p.vnE1, e0) };
        float st[3] = { 0.0, 0.0, 0.0 };
        for (int i = 0; i < 3; ++i) for (int j = 0; j < 3; ++j) {
            if (i == j || si[i] <= si[j] + p.vnV || pi[i] <= 0.0 || pi[j] <= 0.0) continue;
            float d = maxKanal(abs(ci[i] - ci[j]));
            st[j] = max(st[j], pi[i] * pi[j] * hGlatt(p.vnD, 2.0 * p.vnD, d) * (ei[i] <= ei[j] + p.vnE1 ? 1.0 : 0.0));
        }
        // nie alle Gewichte auf 0 (validW kann w0, die Doppelzählung w2 schon genullt haben)
        float n1 = w1 * (1.0 - st[0]), n2 = w2 * (1.0 - st[1]), n0 = w0 * (1.0 - st[2]);
        if (n1 + n2 + n0 > 1e-3 * (w1 + w2 + w0)) { w1 = n1; w2 = n2; w0 = n0; } else st[2] = 0.0;
        vnNull = st[2];
        if (p.vnAn == 2) { ZSCHREIB(float4(st[0], st[1], st[2], 1.0)); return; }
    }
    if (p.gzDiag == 1) { float s_ = w1 + w2 + w0; ZSCHREIB(float4(w1 / s_, w2 / s_, w0 / s_, 1.0)); return; }
    if (p.gzDiag == 2) { ZSCHREIB(float4(8.0 * e1, 8.0 * e2, 8.0 * e0, 1.0)); return; }
    // Passt eine Hypothese schlecht (A und B sind dort verschieden), gäbe das Überblenden zwei
    // halbdurchsichtige Kopien (Doppelkontur). Dann weich zu einer Seite hin: ein scharfes, eher leicht
    // falsch platziertes Bild ist fürs Auge ruhiger als zwei halbe.
    float seite = t <= 0.5 ? 0.0 : 1.0;
    if (verd > 0.5) { seite = 0.0; sd1 = 0.0; sd2 = 0.0; } else if (aufg > 0.5) { seite = 1.0; sd1 = 1.0; sd2 = 1.0; }
    if ((p.weich & 2) != 0 && kost.get_width() > 1) {
        // WEICH: Einseitigkeit aus dem Fensterfehler (räumlich glatt) statt aus dem Pixelfehler – sonst wechseln einzelne
        // Pixel hart zwischen „nähere Seite“ und Mittel. Entschiedene Verdeckung (SPLAT) bleibt.
        if (!o1) e1k = kw.x;
        if (!o2) e2k = kw.y;
        if (!o0) e0k = kw.z;
    }
    float t1 = mix(t, sd1, p.einseitig * glatt(p.einAb, p.einBis, e1k));
    float t2 = mix(t, sd2, p.einseitig * glatt(p.einAb, p.einBis, e2k));
    float t0 = mix(t, seite, p.einseitig * glatt(p.einAb, p.einBis, e0k));
    float3 c = (mix(a1, b1, t1) * w1 + mix(a2, b2, t2) * w2 + mix(a0, b0, t0) * w0) / (w1 + w2 + w0);
    // HALO=2: bleibt die Entscheidung offen (keine Hypothese passt, keine Seite klar verdeckt), weicher Rückfall
    // auf den Median aus (A-Probe, B-Probe, stehendes Mittel) der besten Hypothese (robuste Bewegungskompensation
    // nach Ojo/de Haan): ein plausibles Pixel statt eines zerrissenen Splitters
    if (p.halo >= 2) {
        float emin = min(e1, min(e2, e0));
        float g = hGlatt(p.haloFb, 2.0 * p.haloFb + 2.0 / 255.0, emin) * (1.0 - hGlatt(0.2, 0.4, max(abs(sh1), abs(sh2))));
        if (g > 0.001) {
            bool h1 = e1 <= e2;
            float3 ab = h1 ? a1 : a2, bb = h1 ? b1 : b2, m0 = 0.5 * (a0 + b0);
            float3 med = max(min(ab, bb), min(max(ab, bb), m0));
            c = mix(c, med, g);
        }
    }
    if (p.lueckeAn != 0) {
        float4 l = lu.read(min(gid / kTeiler, uint2(lu.get_width() - 1, lu.get_height() - 1)));
        // HALO: Füllgewicht weich (bilinear) statt in 2x2-Stufen, Vektor/Seite vom stärksten der 4 Nachbarn
        if (p.halo != 0 && (p.haloS & 4) != 0) {
            float2 lq = pp / float(kTeiler) - 0.5;
            int2 l0 = int2(floor(lq)); float2 lf = lq - float2(l0);
            int2 lmax = int2(lu.get_width() - 1, lu.get_height() - 1);
            float4 q00 = lu.read(uint2(clamp(l0, int2(0), lmax))), q10 = lu.read(uint2(clamp(l0 + int2(1, 0), int2(0), lmax)));
            float4 q01 = lu.read(uint2(clamp(l0 + int2(0, 1), int2(0), lmax))), q11 = lu.read(uint2(clamp(l0 + int2(1, 1), int2(0), lmax)));
            float lw = mix(mix(q00.w, q10.w, lf.x), mix(q01.w, q11.w, lf.x), lf.y);
            l = q00; if (q10.w > l.w) l = q10; if (q01.w > l.w) l = q01; if (q11.w > l.w) l = q11;
            l.w = lw;
        }
        float lz = verd > 0.5 ? 0.0 : (aufg > 0.5 ? 1.0 : l.z);
        if ((p.weich & 4) != 0) {
            // WEICH: die Füllungen der 4 Nachbarn bilinear mischen (Vektor UND Seite) statt den stärksten zu nehmen –
            // wo sie sich einig sind, bleibt es scharf; wo nicht, ein schwacher Geist statt eines Splitters
            float2 lq = pp / float(kTeiler) - 0.5;
            int2 l0 = int2(floor(lq)); float2 lf = lq - float2(l0);
            int2 lmax = int2(lu.get_width() - 1, lu.get_height() - 1);
            float3 fs = float3(0.0); float fw = 0.0, lw = 0.0;
            for (int k = 0; k < 4; ++k) {
                int2 o = int2(k & 1, k >> 1);
                float4 q = lu.read(uint2(clamp(l0 + o, int2(0), lmax)));
                float wb = (o.x ? lf.x : 1.0 - lf.x) * (o.y ? lf.y : 1.0 - lf.y);
                lw += wb * q.w;
                if (q.w * wb < 0.002) continue;
                float qz = verd > 0.5 ? 0.0 : (aufg > 0.5 ? 1.0 : q.z);
                float3 f = float3(0.0);
                if (qz < 0.999) f += (1.0 - qz) * A.sample(lin, (pp - t * q.xy) * inv).rgb;
                if (qz > 0.001) f += qz * B.sample(lin, (pp + (1.0 - t) * q.xy) * inv).rgb;
                fs += wb * q.w * f; fw += wb * q.w;
            }
            if (fw > 0.001) c = mix(c, fs / fw, lw);
        }
        else if (l.w > 0.001) c = mix(c, lz < 0.5 ? scharf(A, lin, pp - t * l.xy, inv) : scharf(B, lin, pp + (1.0 - t) * l.xy, inv), l.w);
    }
    // WEICH (Runde 2, robuste Bewegungskompensation nach Ojo/de Haan; so scheitern auch ML-Zwischenbilder): wo die Bewegung
    // nicht verlässlich ist, weich scheitern – ein schwacher Geist / eine Verwischung statt verschobener, scharfkantiger Splitter.
    // (Der Median-Rückfall bei hohem kleinstem Fehler steckt schon in HALO=2; WEICH ergänzt, was dort durchrutscht.)
    float weichT = 0.0, dgDop = 0.0;
    float vsFg = 0.0;   // VORDERGRUND-SCHUTZ Bit 8: RUHE hier kürzer (Alpha + 4)
    float schF = 1.0;   // SCHMIER erlaubt (HUD, Minikarte, Rückfall/Sprung aufs echte Bild: nein)
    if (p.weich != 0) {
        float wsum = w1 + w2 + w0;
        bool h1 = w1 >= w2;
        float2 vb = h1 ? vf : vk;
        bool sicht = p.halo != 0 && p.bloecke.x > 1;
        // Zufallstreffer: die stärkste Bewegung passt (kleiner Fehler), obwohl ihre Probe in A oder B verlässlich etwas
        // anderes zeigt (Hintergrundvektor „durch“ Mast in A und Kopf in B, beide zufällig gleich dunkel) → dunkle Splitter
        // neben der Figur. Dann ein robustes Mittel aus Kandidaten, die verlässlich sichtbar sind.
        // Nur wo es etwas ausmacht: die Proben der Bewegung unterscheiden sich deutlich vom stehenden Mittel (auf glatten
        // Flächen – Himmel, Straße – sähe jeder Kandidat gleich aus; dort weder rechnen noch weichzeichnen)
        float3 m0 = 0.5 * (a0o + b0o);
        float3 abw = max(abs((h1 ? a1o : a2o) - m0), abs((h1 ? b1o : b2o) - m0));
        float vorher = hGlatt(6.0 / 255.0, 16.0 / 255.0, max(abw.r, max(abw.g, abw.b))) * hGlatt(0.2, 0.4, max(w1, w2) / wsum);
        if ((p.weich & 1) != 0 && sicht && vorher > 0.001) {
            float tol = p.haloTol + 0.1 * length(vb);
            float2 sa = sichtAn(hF, p.bloecke, p.block, pp - t * vb, vb, tol), sb = sichtAn(hK, p.bloecke, p.block, pp + (1.0 - t) * vb, vb, tol);
            dgDop = saturate(p.weichDop * max(sa.x, sb.x) * max(w1, w2) / wsum) * vorher;
            if (dgDop > 0.001) {
                float3 v[6]; float w[6]; int n = 0;
                v[n] = h1 ? a1o : a2o; w[n] = 1.0 - sa.x; n++;
                v[n] = h1 ? b1o : b2o; w[n] = 1.0 - sb.x; n++;
                v[n] = m0; w[n] = 1.0; n++;                         // stehendes Mittel (Figur bleibt scharf)
                v[n] = c; w[n] = 1.0; n++;                          // bisheriges Ergebnis
                if (p.global != 0) {
                    // Hintergrund mit der Kamerabewegung G1, je Seite nach Sichtbarkeit gewichtet (nicht doppelt, wenn ≈ vb)
                    float2 g1 = global[0].xy;
                    float tg = p.haloTol + 0.1 * length(g1), dd = hGlatt(4.0, 12.0, length(g1 - vb));
                    float2 ga = sichtAn(hF, p.bloecke, p.block, pp - t * g1, g1, tg), gb = sichtAn(hK, p.bloecke, p.block, pp + (1.0 - t) * g1, g1, tg);
                    v[n] = scharf(A, lin, pp - t * g1, inv); w[n] = (1.0 - ga.x) * dd; n++;
                    v[n] = scharf(B, lin, pp + (1.0 - t) * g1, inv); w[n] = (1.0 - gb.x) * dd; n++;
                }
                c = mix(c, medianWeich(v, w, n, 4.0 / 255.0), dgDop);
            }
        }
        // Unruhe-Band für den Nachlauf (weichFilter): kein Fenster erklärt die Stelle in A und B (Verdeckung beim Schwenk) …
        if ((p.weich & 8) != 0) {
            float km = kost.get_width() > 1 ? min(kw.x, min(kw.y, kw.z)) : min(e1, min(e2, e0));
            float tr = hGlatt(p.weichAb, p.weichBis, km);
            if ((p.weich & 16) != 0 && tr > 0.001) {
                // … und nur wo die gewählten Vektoren im Umfeld springen: Splitter entstehen an Vektorsprüngen, ein einheitlich
                // verschobenes Stück bleibt scharf und plausibel
                int2 wmax = int2(wahl.get_width() - 1, wahl.get_height() - 1);
                int2 wq = min(int2(gid / kTeiler), wmax);
                int dq = max(1, int(round(p.weichSprung)));
                float4 m = wahl.read(uint2(wq));
                float sp = 0.0;
                const int2 nb[4] = { int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1) };
                for (int k = 0; k < 4; ++k) {
                    float4 q = wahl.read(uint2(clamp(wq + nb[k] * dq, int2(0), wmax)));
                    sp = max(sp, max(length(q.xy - m.xy), length(q.zw - m.zw)));
                }
                float tv = 8.0 + 0.1 * max(length(m.xy), length(m.zw));
                tr *= hGlatt(tv, 2.0 * tv, sp);
            }
            weichT = max(tr, dgDop);
        }
    }
    // VORDERGRUND-SCHUTZ (aus v2: „sicherer Vordergrund bleibt scharf“, „sieht A/B diese Bewegung?“): werfen beide Felder
    // stimmig dieselbe, von der Kamera abweichende Bewegung hierher, ist die Stelle eine ganze Figur vorn – nicht nachweichen
    // (sonst wird eine verformte Figur beim Schwenk zur Geisterfigur)
    if (p.vs != 0 && p.bloecke.x > 1) {
        // gewählte Bewegung dieser Stelle; „sieht A/B sie?“ = das Feld am Herkunftsort in A (vorwärts) bzw. am Ziel in B
        // (rückwärts) zeigt dieselbe Bewegung; Vordergrund = deutlich von der Kamerabewegung G1 abweichend
        float2 v = w1 >= w2 ? vf : vk;
        float lv = length(v);
        float2 fa = feldAnS(fF, p.bloecke, p.block, pp - t * v), fk = -feldAnS(fK, p.bloecke, p.block, pp + (1.0 - t) * v);
        float t0 = 2.0 + 0.05 * lv, t1 = 6.0 + 0.15 * lv;
        float sA = 1.0 - hGlatt(t0, t1, length(fa - v)), sB = 1.0 - hGlatt(t0, t1, length(fk - v));
        float2 g1 = p.global != 0 ? global[0].xy : float2(0.0);
        float prio = length(v - g1) / max(length(g1), p.vsP);
        float fg = sA * sB * hGlatt(0.3, 0.5, prio);
        if ((p.vs & 4) != 0) { ZSCHREIB(float4(sA * sB, hGlatt(0.3, 0.5, prio), fg, 1.0)); return; }
        if ((p.vs & 1) != 0 && fg > 0.5) schF = 0.0;
        if ((p.vs & 8) != 0 && fg > 0.5) vsFg = 1.0;
        if ((p.vs & 2) != 0) weichT *= 1.0 - p.vsW * fg;
    }
    if (p.weichDiag == 1) { ZSCHREIB(float4(weichT, dgDop, 0.0, 1.0)); return; }
    if (p.haloDiag == 1) { ZSCHREIB(float4(sh1 > 0.0 ? sh1 : 0.0, sh1 < 0.0 ? -sh1 : 0.0, nullVorn, 1.0)); return; }
    if (p.haloDiag == 4) { ZSCHREIB(float4(schPen.x, schPen.y, nullVorn, 1.0)); return; }
    if (p.haloDiag == 5 && p.bloecke.x > 1) {
        int2 bi = clamp(int2(pp / p.block), int2(0), p.bloecke - 1);
        float4 a = hF.read(uint2(bi)), b = hK.read(uint2(bi));
        ZSCHREIB(float4(a.z, b.z, 1.0 - hGlatt(8.0, 16.0, length(a.xy - b.xy)), 1.0)); return;
    }
    if (p.haloDiag == 6 && p.bloecke.x > 1) {
        int2 bi = clamp(int2(pp / p.block), int2(0), p.bloecke - 1);
        float4 a = hF.read(uint2(bi)), b = hK.read(uint2(bi));
        ZSCHREIB(float4(saturate(-a.x / 512.0 + 0.5), saturate(-b.x / 512.0 + 0.5), saturate(-a.y / 512.0 + 0.5), 1.0)); return;
    }
    if (p.haloDiag == 3) {
        float4 l = lu.read(min(gid / kTeiler, uint2(lu.get_width() - 1, lu.get_height() - 1)));
        float2 g1 = p.global != 0 ? global[0].xy : float2(0.0);
        if (gid.y < 8) ZSCHREIB(float4(saturate(-g1.x / 512.0 + 0.5), saturate(-g1.y / 512.0 + 0.5), 0.0, 1.0));
        else ZSCHREIB(float4(saturate(-vf.x / 512.0 + 0.5), saturate(-vk.x / 512.0 + 0.5), l.w > 0.01 ? saturate(-l.x / 512.0 + 0.5) : 0.0, 1.0));
        return;
    }
    if (p.haloDiag == 7 || p.haloDiag == 8) {
        // GTA6-5 Diagnose: Vektoren relativ zu G1, ±128 volle Pixel (7: vf.x, vf.y, vk.x; 8: vk.y, Gewicht w0, Gewicht w1)
        float2 g1 = p.global != 0 ? global[0].xy : float2(0.0);
        float s_ = w1 + w2 + w0;
        if (p.haloDiag == 7) ZSCHREIB(float4(saturate((vf - g1) / 256.0 + 0.5), saturate((vk.x - g1.x) / 256.0 + 0.5), 1.0));
        else ZSCHREIB(float4(saturate((vk.y - g1.y) / 256.0 + 0.5), w0 / s_, w1 / s_, 1.0));
        return;
    }
    if (p.haloDiag == 2) { float4 l = lu.read(min(gid / kTeiler, uint2(lu.get_width() - 1, lu.get_height() - 1))); ZSCHREIB(float4(l.w * (1.0 - l.z), l.w * l.z, oM, 1.0)); return; }
    // Geister-Sperre: erklärt keine der drei Hypothesen die Stelle (A und B passen bei keiner zusammen),
    // erzeugt das gewichtete Mischen mehrere halbdurchsichtige Kopien an verschiedenen Orten = Ghosting.
    // Dann keine Mischung mehr: eine einzige scharfe Quelle (beste Hypothese von der näheren Seite)
    // oder – Stufe Maximal – das nähere echte Bild unverschoben.
    if (p.ghArt != 0) {
        float emin = min(e1, min(e2, e0));
        float g = glatt(p.ghAb, p.ghBis, emin);
        if (g > 0.001) {
            bool nimmA = t <= 0.5;
            float3 best;
            if (e1 <= e2 && e1 <= e0) best = (p.halo != 0 ? sd1 < 0.5 : nimmA) ? a1 : b1;
            else if (e2 <= e0)        best = (p.halo != 0 ? sd2 < 0.5 : nimmA) ? a2 : b2;
            else                      best = nimmA ? a0 : b0;
            float3 ersatz = p.ghArt == 2 ? (nimmA ? a0 : b0) : best;
            c = mix(c, ersatz, g);
            if (p.diag != 0) c = mix(c, float3(0.0, 0.0, 1.0), 0.5 * g);
        }
    }
    // Sicherheits-Rückfall: wo die Bewegung unsicher ist, statt eines geisternden Gemischs das zeitlich
    // nähere echte Bild (bei 0,5 A), unverschoben bzw. mit der globalen Bewegung, wenn die dort passt.
    // Ist ein großer Teil des Bilds unsicher, fällt das ganze Bild weich zurück.
    if (p.rueck != 0) {
        float2 us = unsicher.sample(lin, pp * inv).rg;
        float mittel = float(summe[0]) / 64.0 / p.zellen;
        float u = max(us.r, glatt(p.bildAb, p.bildBis, mittel));
        if (u > 0.002) {
            bool nimmA = t <= 0.5;
            float3 fb = nimmA ? a0 : b0;
            if (p.global != 0 && us.g > 0.01) {
                float2 g = global[0].xy;
                if (p.halo != 0) { float sg = haloSeite(hF, hK, p.bloecke, p.block, pp, g, t, p.haloTol).x; nimmA = sg > 0.2 ? false : (sg < -0.2 ? true : nimmA); }
                float3 fg = nimmA ? scharf(A, lin, pp - t * g, inv) : scharf(B, lin, pp + (1.0 - t) * g, inv);
                fb = mix(fb, fg, us.g);
            }
            c = mix(c, fb, u);
            weichT *= 1.0 - u;   // echtes Bild als Rückfall: nicht nachweichen
            if (p.schSperre & 1) schF *= 1.0 - u;
            if (p.diag != 0) c = mix(c, float3(1.0, 0.0, 0.0), 0.5 * u);
        }
    }
    // Sprung-Sperre: Menüauswahl, Symbole, eingeblendete Texte springen – das ist keine Bewegung. Steht die
    // Herkunft einer Bewegung in A (p − t·v) schon eine Weile still, „gleitet“ dort sonst ein zerrissener Balken
    // auf halbem Weg. Dann das zeitlich nähere echte Bild unverschoben (wie AMD „Repeat Frame“, nur örtlich).
    // Echte Bewegung (Auto, Kamera) war im Bild davor schon in Bewegung → kein Stillstand an der Herkunft.
    if (p.spAn != 0) {
        float2 q1 = (pp - t * vf) * inv, q2 = (pp - t * vk) * inv;
        float s1 = stillVorher.sample(lin, q1).r;
        float s2 = stillVorher.sample(lin, q2).r;
        // Bewegung dieser Stelle im vorigen Paar (Rückwärtsfeld A → A_vorher, am Ort in A): war sie dort schon
        // in Bewegung (dunkle Spielszene, in der der Helligkeitsvergleich „still“ meldet), ist es kein Sprung
        float m1 = p.spVorig != 0 ? 1.0 - glatt(p.spVAb, p.spVBis, length(feldAnS(kVorher, p.bloecke, p.block, pp - t * vf))) : 1.0;
        float m2 = p.spVorig != 0 ? 1.0 - glatt(p.spVAb, p.spVBis, length(feldAnS(kVorher, p.bloecke, p.block, pp - t * vk))) : 1.0;
        float j1 = glatt(p.spAb, p.spBis, s1) * glatt(p.spMinAb, p.spMinBis, length(vf)) * m1;
        float j2 = glatt(p.spAb, p.spBis, s2) * glatt(p.spMinAb, p.spMinBis, length(vk)) * m2;
        // Wechsel am selben Ort (Schrift tauscht, Balken taucht auf): stand die Stelle still, bewegte sich im
        // vorigen Paar nicht und ändert sich jetzt stark → nicht halb-halb überblenden
        float s0 = stillVorher.sample(lin, pp * inv).r;
        float m0 = p.spVorig != 0 ? 1.0 - glatt(p.spVAb, p.spVBis, length(feldAnS(kVorher, p.bloecke, p.block, pp))) : 1.0;
        float j0 = glatt(p.spAb, p.spBis, s0) * glatt(8.0 / 255.0, 20.0 / 255.0, e0) * m0;
        // meldet irgendeine Hypothese einen Sprung, gilt er (die Bedingungen Stillstand + keine Bewegung im
        // vorigen Paar sind streng genug, dass das im laufenden Spiel kaum vorkommt – gemessen neutral)
        // Bewegte Hypothesen sperren nur, wo die Stelle selbst gleich bleibt (Balken springt über ruhigen Hintergrund)
        // oder selbst stillsteht (Menü). Zieht dagegen eine Figur vor einfarbigem Nebel weg, ist die Herkunft im
        // Nebel nur scheinbar „still“ – das unverschobene A wäre dort die Figur selbst (dunkler Splitter an der
        // Kante). Ausnahme: Herkunft mit Kontur (HUD-Symbol vor bewegtem Hintergrund) bleibt gesperrt.
        if (p.spGate > 0.0) {
            float g_ = glatt(p.spGate, 2.0 * p.spGate, e0) * (1.0 - glatt(p.spAb, p.spBis, s0));
            if (g_ > 0.001) {
                j1 *= 1.0 - g_ * (1.0 - glatt(p.spKAb, p.spKBis, kontrastAn(lumA, q1)));
                j2 *= 1.0 - g_ * (1.0 - glatt(p.spKAb, p.spKBis, kontrastAn(lumA, q2)));
            }
        }
        float j = max(j0, max(j1, j2));
        // klar entscheiden statt halb mischen: halb A unverschoben + halb verschoben = Doppelkontur
        if (p.spHart != 0) j = glatt(0.4, 0.6, j);
        // springt ein großer Teil des Bilds, fährt die Kamera los – das ist echte Bewegung, keine UI
        float anteil = float(sprungZ[0]) / max(1.0, float(sprungZ[1]));
        j *= 1.0 - glatt(p.spAntAb, p.spAntBis, anteil);
        if (j > 0.001) c = mix(c, t <= 0.5 ? a0 : b0, j);
        weichT *= 1.0 - j;       // Sprung-Sperre (unverschobenes echtes Bild): nicht nachweichen
        if (p.schSperre & 2) schF *= 1.0 - j;
        if (p.diag != 0) c = mix(c, float3(0.0, 1.0, 0.0), 0.5 * j);
    }
    // HUD wieder einsetzen (PushOverlayCompose): A/B oben waren die HUD-freien Kopien. Auf der Maske von A oder B:
    // echtes HUD aus A/B nach t, plus der durchscheinende Anteil m des bewegten Hintergrunds (0 = deckendes HUD,
    // ~0,5 = halbdurchsichtig). m = Σ(A−B)·(fA−fB) / Σ|fA−fB|² über die maskierten Pixel im 5x5-Umfeld.
    if (p.hud != 0) {
        // nur Pixel, die über das ganze Paar A→B stillstehen (Maske von B): stillstehende Welt, in die gleich etwas
        // hineinläuft, ist in B nicht mehr still und bleibt normale Bewegung
        // VORNE: nur über die feste Zone erkannt (stillstehender Himmel/glatte Fläche in der Ecke, kein HUD-Umriss) und
        // ein bewegter Vordergrund passt dort klar besser als „stillstehend“ → der Mast ist vorn, nicht das „HUD“
        float binW = binB.read(gid).r;
        // GANZ (30.11.): die feste Zone (0,75) erkennt „HUD“ nur daran, dass A und B am Ort gleich sind – das trifft auch
        // glatten Himmel, über den ein schneller Mast HINWEG läuft (in keinem echten Bild steht er dort, auf halbem Weg
        // schon). Werfen beide Felder an diese Stelle stimmig dieselbe, von der Kamera abweichende Bewegung, liegt dort
        // ein bewegtes Objekt vorn – keine Zonen-Sperre (genaue HUD-Maske 1,0 bleibt unberührt)
        bool zonFrei = false;
        if (binW < 0.9 && p.splat != 0 && p.ganzZone != 0) {
            bool fA = sh.x > 0.74 && sh.z > 0.3, fB = sh.y > 0.74 && sh.w > 0.3;
            if (p.ganzZone == 1 && fA && fB) {
                float2 u = 0.5 * (sv.xy + sv.zw);
                float tu = 4.0 + 0.1 * length(u);
                zonFrei = length(sv.xy - sv.zw) < tu && min(length(vf - u), length(vk - u)) < tu && min(e1, e2) < 12.0 / 255.0;
            } else if (p.ganzZone == 2 && (fA || fB)) {
                // lockerer: irgendein von der Kamera abweichend bewegter Block landet hier und eine Bewegung passt
                zonFrei = min(e1, e2) < 12.0 / 255.0 && max(length(vf), length(vk)) > 8.0;
            }
            if (randW) zonFrei = true;
        }
        // UT (GTA6-8): 0,4 = Strich/Schrift (nicht herausgefüllt, Bewegungsschätzung sieht ihn weiter) → A/B nach t einsetzen
        if (binW > 0.3 && binW < 0.5) {
            weichT = 0.0; schF = 0.0;
            c = mix(Ao.read(gid).rgb, Bo.read(gid).rgb, t);
        } else if (binW > 0.5 && !(binW < 0.9 && (vnNull > 0.2 || zonFrei))) {
            weichT = 0.0; schF = 0.0;
            int w = int(p.groesse.x), h = int(p.groesse.y);
            float zaehl = 0.0, nenn = 0.0;
            for (int dy = -2; dy <= 2; ++dy) for (int dx = -2; dx <= 2; ++dx) {
                int xx = int(gid.x) + dx, yy = int(gid.y) + dy;
                if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
                uint2 q = uint2(xx, yy);
                if (binB.read(q).r < 0.5) continue;
                float3 d = Ao.read(q).rgb - Bo.read(q).rgb, df = A.read(q).rgb - B.read(q).rgb;
                zaehl += dot(d, df); nenn += dot(df, df);
            }
            float m = p.hudFuell != 0 ? clamp(zaehl / (nenn + 1e-4), 0.0, 1.0) : 0.0;
            c = mix(Ao.read(gid).rgb, Bo.read(gid).rgb, t) + m * (c - mix(a0, b0, t));
        }
    }
    // Minikarte: weicher Bereich, ganzes Intervall aus A (PushFPS EffectExclusion) – kein Sprung bei t = 0,5
    if (p.karteAn != 0) {   // 1 = echtes Bild A, 2 = A und B überblendet (flüssiger, rotierende Karte doppelt)
        // innen ganz A, der weiche Übergang liegt außen um den Bereich (keine halb gemischte Kartenkante)
        float d = min(min(pp.x - p.karteX0, p.karteX1 - pp.x), min(pp.y - p.karteY0, p.karteY1 - pp.y));
        float g = glatt(-p.karteRand, 0.0, d);
        if (g > 0.0) c = mix(c, p.karteAn == 2 ? mix(Ao.read(gid).rgb, Bo.read(gid).rgb, t) : Ao.read(gid).rgb, g);
        weichT *= 1.0 - g; schF *= 1.0 - g;
    }
    if (p.splatDiag == 1) c = float3(sh.x, sh.y, max(sh.z, sh.w));
    else if (p.splatDiag == 2) c = float3(saturate(length(sv.xy) / 64.0), saturate(length(sv.zw) / 64.0), 0.0);
    else if (p.splatDiag == 3) c = float3(saturate(length(vf) / 64.0), saturate(length(vk) / 64.0), 0.0);
    else if (p.splatDiag == 4) {
        float gr = dot(c, float3(0.3, 0.5, 0.2)) * 0.6;
        float vd = sh.x > 0.75 && sh.y < 0.125 ? 1.0 : 0.0, af = sh.y > 0.75 && sh.x < 0.125 ? 1.0 : 0.0;
        c = float3(gr) + float3(vd, af, 0.0) * 0.6;
    }
    // WEICH-Nachlauf: Alpha = 1 − Unruhe (alle anderen Schreibstellen schreiben 1 = ruhig); ohne Nachlauf ist weichT 0
    if (p.weichDirekt != 0) {
        zielEnd.write(float4(c, 1.0), gid);
        // Kachel markieren (Schwelle etwas unter der des Nachlaufs, der je Pixel genau prüft)
        bool markiere = weichT > 0.0015;
        // SCHMIER: Kachel-Markierung nur an jedem 4. Pixel je Richtung prüfen (Gewicht ist räumlich weich, Umfeld ±20 px)
        if (!markiere && p.schBis > 0.0 && ((gid.x | gid.y) & 3u) == 0u) { float2 sr; markiere = schmierGewicht(kost, wahl, pp, p.groesse, p.schAb, p.schBis, p.schTv, p.schSprung, sr) > 0.0015; }
        // RUHE: jede Kachel mit Bewegung (der Nachlauf entscheidet je Pixel)
        if (!markiere && p.ruMark > 0.0 && ((gid.x | gid.y) & 3u) == 0u) markiere = max(length(gw.xy), length(gw.zw)) > p.ruMark;
        if (markiere) weichKachel[(gid.y >> 4) * uint(p.kachelnX) + (gid.x >> 4)] = 1u;
    }
    // Alpha = 1 − Unruhe; + 2 = SCHMIER hier gesperrt
    ziel.write(float4(c, 1.0 - weichT + (schF < 0.5 && p.schBis > 0.0 ? 2.0 : 0.0) + (vsFg > 0.5 && schF >= 0.5 && p.schBis > 0.0 ? 4.0 : 0.0)), gid);
}

// WEICH-Nachlauf (Runde 2): im Unruhe-Band Splitter weich auslaufen lassen. Nur Nachbarn, die selbst unruhig sind, tragen
// bei – die stehende Figur und sicher erklärter Hintergrund bluten nicht hinein, ihre Kanten bleiben scharf. 16 Proben auf
// zwei Ringen (R/2, R), robustes Mittel (IRLS): Ausreißer-Splitter zählen weniger als bei einem reinen Weichzeichner.
struct WeichFParam { float R; float staerke; int2 groesse; int art; int direkt; int kachelnX;
    float schAb, schBis, schTv, schSprung, schSt, schL, schLmax, schIso, schFb, t;
    float ruL, ruMax, ruIso, ruTv, ruAb; float vsRu;
    float ruG, ruGAb, ruGBis; float ruK, ruKAb, ruKBis;
    float flR, flAb, flBis, flC; float ruC;
    float ruF, ruB, ruBAb, ruBBis, ruBIso; float ruHi, ruGR; float ruZ, ruZAb, ruZBis, ruZR;
    float mgR, mgAb, mgBis, mgC, mgSt, mgAnt, mgS; int mgV; float mgWAb, mgWBis, mgBl, mgRand; float dsSchutz; int mgkAn; };   // MG (GTA6-4): weicher Geist in großen unerklärten Gebieten   // GTA6-2: ruF = RUHE-Anteil ohne Bedarf aus RU_N (30-FPS-Spiel), ruB = Splitter-Detektor   // FLICKEN (GTA6, 1.12.): Radius (volle Pixel, 0 = aus), Fensterfehler ab/bis (0..1)   // GTA6 (1.12.): RUHE-Bewegungsunschärfe nur wo nötig (ruG = Anteil ohne Bedarf, 1 = wie vorher)
kernel void weichFlagNullen(device uint* f [[buffer(0)]], constant uint& n [[buffer(1)]], uint gid [[thread_position_in_grid]]) {
    if (gid < n) f[gid] = 0u;
}
// RU_K (GTA6, 1.12.): Kanten-Probe ohne Referenz – Kantenstärke (Luma, |dx| + |dy|, Abstand 1 px) des fertigen Bilds gegen die
// der Herkunftsstellen in A und B. Eine Kante, die in keinem echten Bild da ist, ist ein Flicken/Splitter → dort RUHE voll.
inline float kantL(texture2d<float> t, float2 pp, float2 inv) {
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    const float3 lw = float3(0.2126, 0.7152, 0.0722);
    float l = dot(t.sample(lin, (pp + float2(-1, 0)) * inv).rgb, lw), r = dot(t.sample(lin, (pp + float2(1, 0)) * inv).rgb, lw);
    float o = dot(t.sample(lin, (pp + float2(0, -1)) * inv).rgb, lw), u = dot(t.sample(lin, (pp + float2(0, 1)) * inv).rgb, lw);
    return abs(r - l) + abs(u - o);
}
kernel void weichFilter(texture2d<float> roh [[texture(0)]],
                        texture2d<float, access::write> ziel [[texture(1)]],
                        texture2d<float, access::read> wahl [[texture(2)]],
                        texture2d<float> kost [[texture(3)]],
                        texture2d<float> fA [[texture(4)]],
                        texture2d<float> fB [[texture(5)]],
                        constant WeichFParam& p [[buffer(0)]],
                        device const uint* weichKachel [[buffer(1)]],
                        texture2d<float> dsMaske [[texture(6)]],
                        texture2d<float> mgkG [[texture(7)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (int(gid.x) >= p.groesse.x || int(gid.y) >= p.groesse.y) return;
    // direkt: ruhige Kacheln und ruhige Pixel stehen schon fertig im Ziel
    if (p.direkt != 0 && weichKachel[(gid.y >> 4) * uint(p.kachelnX) + (gid.x >> 4)] == 0u) return;
    float4 m = roh.read(gid);
    bool vorn = m.a > 3.5;                // VORDERGRUND-SCHUTZ: sicherer Vordergrund → RUHE kürzer (wie v2: × 0,2)
    if (vorn) m.a -= 4.0;
    bool schGesperrt = m.a > 1.5;
    if (schGesperrt) m.a -= 2.0;
    float u = 1.0 - m.a;
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 inv0 = 1.0 / float2(p.groesse);
    float2 pp0 = float2(gid) + 0.5;
    // DS (GTA6-6): dünne Vordergrund-Struktur – Splitter-Weichung/Schmieren dort nicht, RUHE wie Vordergrund (kurz)
    float dsS = 0.0;
    if (p.dsSchutz < 0.0) {
        float d = dsMaske.read(uint2(pp0 * float2(dsMaske.get_width(), dsMaske.get_height()) * inv0)).r;
        float3 f = d > 0.9 ? float3(1, 0, 0) : (d > 0.7 ? float3(1, 1, 0) : (d > 0.5 ? float3(0, 0, 1) : (d > 0.3 ? float3(0, 1, 0) : (d > 0.1 ? float3(0, 1, 1) : m.rgb))));
        ziel.write(float4(mix(m.rgb, f, d > 0.1 ? 0.7 : 0.0), 1.0), gid); return;
    }
    if (p.dsSchutz > 0.0) {
        constexpr sampler linM(filter::linear, address::clamp_to_edge, coord::normalized);
        dsS = p.dsSchutz * dsMaske.sample(linM, pp0 * inv0).r;
        u *= 1.0 - saturate(dsS);
        if (dsS > 0.25) vorn = true;
    }
    float2 sr;
    float sg = p.schSt > 0.0 && !schGesperrt ? saturate(p.schSt * schmierGewicht(kost, wahl, pp0, float2(p.groesse), p.schAb, p.schBis, p.schTv, p.schSprung, sr)) : 0.0;
    sg *= 1.0 - saturate(dsS);
    float3 basisC = m.rgb;
    if (sg > 0.002) {
        // entlang der Bewegung verwischen (Dreieck, 9 Proben), Länge mit der Bewegung, plus etwas rundum gegen Treppen
        float lv = length(sr);
        float L = clamp(p.schL * lv, 2.0, p.schLmax);
        float2 d = lv > 0.5 ? sr / lv : float2(1.0, 0.0);
        float3 acc = float3(0.0); float aw = 0.0;
        for (int k = -4; k <= 4; ++k) {
            float wk = 5.0 - abs(float(k));
            acc += wk * roh.sample(lin, (pp0 + d * (float(k) / 8.0) * L) * inv0).rgb; aw += wk;
        }
        float3 bl = acc / aw;
        if (p.schIso > 0.0) {
            float2 n = float2(-d.y, d.x) * p.schIso;
            float3 q = roh.sample(lin, (pp0 + n) * inv0).rgb + roh.sample(lin, (pp0 - n) * inv0).rgb;
            bl = (bl * 2.0 + q) * 0.25;
        }
        if (p.schFb > 0.0 && fA.get_width() > 1) {
            // zerrissen → zusätzlich die beidseitige Überblendung mit der mittleren Umfeld-Bewegung (zusammenhängend wie Apple LL)
            float3 fb = mix(fA.sample(lin, (pp0 - p.t * sr) * inv0).rgb, fB.sample(lin, (pp0 + (1.0 - p.t) * sr) * inv0).rgb, p.t);
            bl = mix(bl, fb, p.schFb);
        }
        basisC = mix(m.rgb, bl, sg);
    }
    // RUHE (Nutzer 30.11.: „lieber wellig, etwas unscharf als Pixel“): in Bewegung wie eine Kamera-Bewegungsunschärfe
    // entlang der örtlichen Bewegung verwischen (Länge ∝ |v|), und wo die Vektoren im Umfeld springen (Flicken-, Blockgrenzen,
    // zerrissene Konturen) zusätzlich rundum weich. Stillstand, HUD/Schrift (Sperre) und echte Bilder bleiben scharf.
    float ru = 0.0;
    if (p.ruL > 0.0 && !schGesperrt && wahl.get_width() > 1) {
        float teiler = float(p.groesse.x) / float(wahl.get_width());
        int2 wmax = int2(wahl.get_width() - 1, wahl.get_height() - 1);
        float2 q = pp0 / teiler - 0.5; int2 q0 = int2(floor(q)); float2 f = q - float2(q0);
        float4 v00 = wahl.read(uint2(clamp(q0, int2(0), wmax))), v10 = wahl.read(uint2(clamp(q0 + int2(1, 0), int2(0), wmax)));
        float4 v01 = wahl.read(uint2(clamp(q0 + int2(0, 1), int2(0), wmax))), v11 = wahl.read(uint2(clamp(q0 + int2(1, 1), int2(0), wmax)));
        float4 vm = mix(mix(v00, v10, f.x), mix(v01, v11, f.x), f.y);
        float2 v = 0.5 * (vm.xy + vm.zw);
        // Streuung im Umfeld (±2 Zellen): Vektorsprung = mögliche Naht/Flicken
        float sp = 0.0;
        const int2 nb[4] = { int2(2, 0), int2(-2, 0), int2(0, 2), int2(0, -2) };
        for (int k = 0; k < 4; ++k) {
            float4 w4 = wahl.read(uint2(clamp(q0 + nb[k], int2(0), wmax)));
            sp = max(sp, length(0.5 * (w4.xy + w4.zw) - v) + 0.5 * length((w4.xy - w4.zw) - (vm.xy - vm.zw)));
        }
        float lv = length(v);
        float tv = p.ruTv + 0.1 * lv;
        float naht = smoothstep(tv, 2.0 * tv, sp);
        // RU_G (GTA6, 1.12.): wo das Fenster die Stelle in A und B gut erklärt und die Vektoren nicht springen, ist der Warp
        // genau – dort keine (bzw. nur ruG) Bewegungsunschärfe; sonst wurde jeder Schwenk ganzflächig weich (30-FPS-Spiele: |v| doppelt)
        float bedarf = 1.0;
        float lo = p.ruG * p.ruF;   // Anteil ohne Bedarf
        float sb = 0.0;
        // GTA6-2 Splitter-Detektor (RU_B): GERADE, neue Stufe im Zwischenbild (Block-/Kachelgrenze, Mosaik) – Stufe quer auf 3 Zeilen
        // (±2 px) durchgehend (Minimum), abzüglich der Kante an den Herkunftsstellen in A und B. Zoom/Laub (Fenster passt nur
        // ungefähr, Warp aber richtig) erzeugt keine geraden neuen Stufen → bleibt scharf.
        if (p.ruB > 0.0 && lo < 0.999 && fA.get_width() > 1) {
            const float3 lw = float3(0.2126, 0.7152, 0.0722);
            float sx = 1e3, sy = 1e3;
            for (int k = -1; k <= 1; ++k) {
                float o = 2.0 * float(k);
                sx = min(sx, abs(dot(roh.sample(lin, (pp0 + float2(1, o)) * inv0).rgb - roh.sample(lin, (pp0 + float2(-1, o)) * inv0).rgb, lw)));
                sy = min(sy, abs(dot(roh.sample(lin, (pp0 + float2(o, 1)) * inv0).rgb - roh.sample(lin, (pp0 + float2(o, -1)) * inv0).rgb, lw)));
            }
            float gQ = max(kantL(fA, pp0 - p.t * v, inv0), kantL(fB, pp0 + (1.0 - p.t) * v, inv0));
            sb = hGlatt(p.ruBAb, p.ruBBis, max(sx, sy) - p.ruB * gQ);
        }
        if (lo < 0.999) {
            float3 kw = kost.sample(lin, pp0 * inv0).rgb;
            float eg = min(kw.x, min(kw.y, kw.z));
            // RU_GR (GTA6-2): Fensterfehler über das weite Umfeld (±R) mitteln – Fehlstellen (Busch, Hund, Tür) sind großflächig
            if (p.ruGR > 0.0) {
                const float2 o4[4] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1) };
                for (int k = 0; k < 4; ++k) { float3 kq = kost.sample(lin, (pp0 + o4[k] * p.ruGR) * inv0).rgb; eg += min(kq.x, min(kq.y, kq.z)); }
                eg *= 0.2;
            }
            // RU_C: Fehler am örtlichen Kontrast messen – Laub, Kies, Gesichter bei Zoom (Fenster passt nur ungefähr, Warp sieht aber
            // richtig aus) bleiben scharf; glatte Flächen mit Splittern (Himmel am Mast) behalten die Unschärfe
            if (p.ruC > 0.0 && eg > p.ruGAb) eg /= 1.0 + kantL(roh, pp0, inv0) / p.ruC;
            float gb = p.ruGAb < 0.99 ? hGlatt(p.ruGAb, p.ruGBis, eg) : 0.0;
            if (p.ruK > 0.0 && fA.get_width() > 1) {
                float gO = kantL(roh, pp0, inv0);
                float gQ = max(kantL(fA, pp0 - p.t * v, inv0), kantL(fB, pp0 + (1.0 - p.t) * v, inv0));
                gb = max(gb, hGlatt(p.ruKAb, p.ruKBis, gO - p.ruK * gQ));
            }
            bedarf = mix(lo, p.ruHi, max(max(naht, gb), sb));
        }
        float L = min(p.ruL * lv, p.ruMax) * bedarf * (vorn ? p.vsRu : 1.0);   // ruHi > 1: an Fehlstellen länger als vorher
        if (vorn) naht *= p.vsRu;
        // RU_Z (GTA6-3, 1.12.): Maßstab/Zoom. Der Fensterfehler vergleicht ein Fenster mit EINEM Vektor – bei Kamerafahrt/Zoom ändert
        // sich der Vektor im Fenster (Maßstab 0,95–1,05), das Fenster passt nur ungefähr, obwohl der Warp stimmt. Hier: Fenstervergleich
        // mit dem glatten Feld je Probe (bilinear, d. h. lokal affin) an 5 Stellen (±ruZR). Passen A und B so zusammen UND ist das
        // Zwischenbild genau diese glatte Verformung (keine Block-/Flickenwahl, die abweicht), ist es scharf und richtig → RUHE aus.
        if (p.ruZ > 0.0 && fA.get_width() > 1 && L + naht > 0.0) {
            const float3 lw = float3(0.2126, 0.7152, 0.0722);
            const float2 o5[5] = { float2(0, 0), float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1) };
            float ez = 0.0, dz = 0.0;
            for (int k = 0; k < 5; ++k) {
                float2 pk = pp0 + o5[k] * p.ruZR;
                float2 qk = pk / teiler - 0.5; int2 k0 = int2(floor(qk)); float2 fk = qk - float2(k0);
                float4 c00 = wahl.read(uint2(clamp(k0, int2(0), wmax))), c10 = wahl.read(uint2(clamp(k0 + int2(1, 0), int2(0), wmax)));
                float4 c01 = wahl.read(uint2(clamp(k0 + int2(0, 1), int2(0), wmax))), c11 = wahl.read(uint2(clamp(k0 + int2(1, 1), int2(0), wmax)));
                float4 ck = mix(mix(c00, c10, fk.x), mix(c01, c11, fk.x), fk.y);
                float2 vv = 0.5 * (ck.xy + ck.zw);
                float3 wa = fA.sample(lin, (pk - p.t * vv) * inv0).rgb, wb = fB.sample(lin, (pk + (1.0 - p.t) * vv) * inv0).rgb;
                ez += abs(dot(wa - wb, lw));
                dz += abs(dot(roh.sample(lin, pk * inv0).rgb - mix(wa, wb, p.t), lw));
            }
            float z = (1.0 - hGlatt(p.ruZAb, p.ruZBis, 0.2 * ez)) * (1.0 - hGlatt(p.ruZAb, p.ruZBis, 0.2 * dz));
            L *= 1.0 - p.ruZ * z; naht *= 1.0 - p.ruZ * z;
        }
        naht = max(naht, sb * p.ruBIso * (vorn ? p.vsRu : 1.0));
        ru = smoothstep(p.ruAb, 2.0 * p.ruAb, max(L, naht * p.ruIso * 2.0));
        if (ru > 0.002) {
            float2 d = lv > 0.5 ? v / lv : float2(1.0, 0.0);
            float Le = max(L, naht * p.ruIso * 2.0);
            float3 acc = float3(0.0); float aw = 0.0;
            for (int k = -3; k <= 3; ++k) {
                float wk = 4.0 - abs(float(k));
                acc += wk * roh.sample(lin, (pp0 + d * (float(k) / 6.0) * Le) * inv0).rgb; aw += wk;
            }
            float3 bl = acc / aw;
            float ri = p.ruIso * naht;
            if (ri > 0.25) {
                float2 n = float2(-d.y, d.x) * ri;
                float3 qq = roh.sample(lin, (pp0 + n) * inv0).rgb + roh.sample(lin, (pp0 - n) * inv0).rgb;
                bl = (bl * 2.0 + qq) * 0.25;
            }
            basisC = mix(basisC, bl, ru);
        }
    }
    // FLICKEN (GTA6, 1.12.): wo im weiten Umfeld KEIN Fenster die Stelle in A und B erklärt (große Verdeckung: Türrahmen,
    // Säule, Figur dicht vor der Kamera, oft mit Tiefenunschärfe), setzt die Wahl ein Mosaik aus Blöcken zusammen (harte Pixel).
    // Dort weich auflösen (Scheibe, 2 Ringe): lieber unscharf als Blockkanten. Fehler räumlich gemittelt (5 Proben ± R).
    float fl = 0.0;
    if (p.flR > 0.0 && !schGesperrt && kost.get_width() > 1) {
        float e = 0.0;
        const float2 o5[5] = { float2(0, 0), float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1) };
        for (int k = 0; k < 5; ++k) { float3 kw = kost.sample(lin, (pp0 + o5[k] * p.flR) * inv0).rgb; e += min(kw.x, min(kw.y, kw.z)); }
        e *= 0.2;
        // Laub/feine Muster: hoher Fehler trotz teils richtiger Teile – Fehler am örtlichen Kontrast messen (glatte, unscharfe
        // Verdeckung wie ein Türrahmen bleibt hoch, Laub sinkt)
        if (p.flC > 0.0 && e > 0.5 * p.flAb) {
            float c = 0.0;
            for (int k = 0; k < 5; ++k) c += kantL(roh, pp0 + o5[k] * (0.5 * p.flR), inv0);
            e /= 1.0 + 0.2 * c / p.flC;
        }
        fl = hGlatt(p.flAb, p.flBis, e);
        if (fl > 0.002) {
            // Nachbarn mit Sperre (HUD/Minikarte/echtes Bild: Alpha-Kennung + 2) zählen nicht – sonst bluten HUD-Füllwerte hinein
            float3 acc = m.rgb; float aw = 1.0;
            for (int k = 0; k < 16; ++k) {
                float a = float(k) * 0.392699;
                float2 q = pp0 + float2(cos(a), sin(a)) * ((k & 1) != 0 ? p.flR : 0.45 * p.flR);
                float4 sq = roh.read(uint2(clamp(int2(q), int2(0), p.groesse - 1)));
                float aq = sq.a > 3.5 ? sq.a - 4.0 : sq.a;
                float wq = (aq > 1.5 ? 0.0 : 1.0) * ((k & 1) != 0 ? 0.7 : 1.0);
                acc += wq * sq.rgb; aw += wq;
            }
            basisC = mix(basisC, acc / aw, fl);
        }
    }
    // MG (GTA6-4, 2.12.): GROSSES zusammenhängendes Gebiet, in dem keine Hypothese passt (Tür/Rahmen dicht vor der Kamera, Bewegung
    // außerhalb der Suchweite oder aus dem Bild hinaus) → die Wahl setzt ein Block-Mosaik zusammen (harte Pixel). Dort wie Apple einen
    // weichen Geist: A und B mit einer glatten Bewegung überblenden. Gebiet = Anteil der Proben auf zwei Ringen (R/2, R) + Mitte, deren
    // Fensterfehler – geteilt durch die örtliche Textur der Quellen – hoch ist. Laub/Kies (hoher Fehler, aber viel Textur und nur
    // stellenweise) bleiben unberührt; die Gebietskante ist durch die Ringproben von selbst weich.
    float mg = 0.0;
    if (p.mgR > 0.0 && !schGesperrt && kost.get_width() > 1 && fA.get_width() > 1) {
        const float2 o5[5] = { float2(0, 0), float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1) };
        float e5 = 0.0;
        for (int k = 0; k < 5; ++k) { float3 kw = kost.sample(lin, (pp0 + o5[k] * p.mgR) * inv0).rgb; e5 += min(kw.x, min(kw.y, kw.z)); }
        if (e5 * 0.2 > 0.5 * p.mgAb) {
            const float3 lw = float3(0.2126, 0.7152, 0.0722);
            float hoch = 0.0, hwS = 0.0, heS = 0.0; float2 vs = float2(0.0); float nv = 0.0;
            float teilerW = float(p.groesse.x) / float(wahl.get_width());
            const float2 r9[9] = { float2(0, 0), float2(1, 0), float2(0.3536, 0.3536), float2(0, 1), float2(-0.3536, 0.3536),
                                   float2(-1, 0), float2(-0.3536, -0.3536), float2(0, -1), float2(0.3536, -0.3536) };
            for (int k = 0; k < 9; ++k) {
                float2 pk = pp0 + r9[k] * p.mgR;
                float4 kw4 = kost.sample(lin, pk * inv0); float3 kw = kw4.rgb;
                float e = min(kw.x, min(kw.y, kw.z));
                float hw = hGlatt(p.mgWAb, p.mgWBis, kw4.w);   // Widerspruch: Nachbarvektoren chaotisch (Mosaik auf glatter Fläche)
                hwS += hw;
                float he = 0.0;
                if (e > p.mgAb) {   // Textur nur, wo der Fehler überhaupt hoch ist (3 Proben, Abstand mgS)
                    float2 pa = pk * inv0;
                    float l0 = dot(fA.sample(lin, pa).rgb, lw);
                    float tx = 2.0 * (abs(dot(fA.sample(lin, pa + float2(p.mgS, 0.0) * inv0).rgb, lw) - l0) + abs(dot(fA.sample(lin, pa + float2(0.0, p.mgS) * inv0).rgb, lw) - l0));
                    he = hGlatt(p.mgAb, p.mgBis, e / (1.0 + tx / p.mgC));
                }
                heS += he;
                hoch += max(he, hw);
                if (p.mgV == 1 && k > 0) {
                    float4 w4 = wahl.read(uint2(clamp(int2(pk / teilerW), int2(0), int2(wahl.get_width() - 1, wahl.get_height() - 1))));
                    vs += 0.5 * (w4.xy + w4.zw); nv += 1.0;
                }
            }
            mg = p.mgSt * smoothstep(p.mgAnt, 1.0, hoch / 9.0);
            // Bildrand: dort fehlt das Gegenstück immer (Schwenk schiebt neuen Inhalt herein) – das macht schon der Randschutz
            if (p.mgRand > 0.0) { float2 rd = min(pp0, float2(p.groesse) - pp0); mg *= smoothstep(0.0, p.mgRand * p.mgR, min(rd.x, rd.y)); }
            if (p.mgV == 9) { ziel.write(float4(heS / 9.0, hwS / 9.0, mg, 1.0), gid); return; }
            if (mg > 0.002) {
                float2 v = nv > 0.0 ? vs / nv : float2(0.0);
                // weich: 4 Proben (±mgBl/2 diagonal) je Bild – Geistkanten ohne harte Stufen
                float3 ga = float3(0.0), gb = float3(0.0); float gs = 0.0;
                for (int k = 0; k < 4; ++k) {
                    float wq = 1.0;
                    float2 o = float2((k & 1) != 0 ? 0.5 : -0.5, (k & 2) != 0 ? 0.5 : -0.5) * p.mgBl;
                    ga += wq * fA.sample(lin, (pp0 + o - p.t * v) * inv0).rgb; gb += wq * fB.sample(lin, (pp0 + o + (1.0 - p.t) * v) * inv0).rgb; gs += wq;
                }
                ga /= gs; gb /= gs;
                basisC = mix(basisC, mix(ga, gb, p.t), mg);
                u *= 1.0 - mg;
            }
        }
    }
    // MGK (GTA6-7): Gebiet aus dem Feld-Widerspruch (eigene kleine Durchgänge je Block, mgkWiderspruch/mgkGebiet) – gleicher weicher Geist
    if (p.mgkAn != 0 && !schGesperrt && fA.get_width() > 1) {
        float gk = saturate(mgkG.sample(lin, pp0 * inv0).r);
        if (gk > 0.002) {
            float3 ga = float3(0.0), gb = float3(0.0);
            for (int k = 0; k < 4; ++k) {
                float2 o = float2((k & 1) != 0 ? 0.5 : -0.5, (k & 2) != 0 ? 0.5 : -0.5) * p.mgBl;
                ga += fA.sample(lin, (pp0 + o) * inv0).rgb; gb += fB.sample(lin, (pp0 + o) * inv0).rgb;
            }
            basisC = mix(basisC, mix(ga, gb, p.t) * 0.25, gk);
            u *= 1.0 - gk; mg = max(mg, gk);
        }
    }
    if (u < 0.002) { if (p.direkt == 0 || sg > 0.002 || ru > 0.002 || fl > 0.002 || mg > 0.002) ziel.write(float4(basisC, 1.0), gid); return; }
    const float2 ring1[8] = { float2(1, 0), float2(0.7071, 0.7071), float2(0, 1), float2(-0.7071, 0.7071),
                              float2(-1, 0), float2(-0.7071, -0.7071), float2(0, -1), float2(0.7071, -0.7071) };
    const float2 ring2[8] = { float2(0.9239, 0.3827), float2(0.3827, 0.9239), float2(-0.3827, 0.9239), float2(-0.9239, 0.3827),
                              float2(-0.9239, -0.3827), float2(-0.3827, -0.9239), float2(0.3827, -0.9239), float2(0.9239, -0.3827) };
    float2 inv = 1.0 / float2(p.groesse);
    float2 pp = float2(gid) + 0.5;
    float3 v[17]; float w[17];
    v[0] = m.rgb; w[0] = 1.0;
    float3 r = m.rgb; float sw = 1.0;
    for (int k = 0; k < 8; ++k) {
        float4 q1 = roh.sample(lin, (pp + ring1[k] * (0.5 * p.R)) * inv);
        float4 q2 = roh.sample(lin, (pp + ring2[k] * p.R) * inv);
        float a1_ = q1.a > 3.5 ? q1.a - 4.0 : q1.a, a2_ = q2.a > 3.5 ? q2.a - 4.0 : q2.a;   // + 4 = Vordergrund
        a1_ = a1_ > 1.5 ? a1_ - 2.0 : a1_; a2_ = a2_ > 1.5 ? a2_ - 2.0 : a2_;               // + 2 = SCHMIER-Sperre
        float g1 = saturate(1.0 - a1_), g2 = 0.6 * saturate(1.0 - a2_);
        v[1 + 2 * k] = q1.rgb; w[1 + 2 * k] = g1; v[2 + 2 * k] = q2.rgb; w[2 + 2 * k] = g2;
        r += g1 * q1.rgb + g2 * q2.rgb; sw += g1 + g2;
    }
    r /= sw;
    if (p.art != 0) {
        for (int it = 0; it < 2; ++it) {
            float3 s2 = float3(0.0), g2 = float3(0.0);
            for (int i = 0; i < 17; ++i) { float3 g = w[i] / (abs(v[i] - r) + 6.0 / 255.0); s2 += g * v[i]; g2 += g; }
            r = s2 / max(g2, float3(1e-6));
        }
    }
    ziel.write(float4(mix(basisC, r, saturate(u * p.staerke)), 1.0), gid);
}
// MGK (GTA6-7, 1.12.): weicher Geist auch dort, wo das Fenster passt, die Felder sich aber widersprechen (Tür v12380 oben: glatte
// Türfläche passt mit falschem Vektor auf glatten Grund – Fensterfehler niedrig, dunkle Brocken). Je Block: Vorwärtsvektor und der
// Rückwärtsvektor an seinem Ziel heben sich nicht auf (oder Ziel außerhalb des Bilds) = Widerspruch. Gebiet: Anteil widersprüchlicher
// Proben auf zwei Ringen (wie MG) – Figurkanten (schmales Band) und Laub (stellenweise) erreichen den Anteil nicht.
struct MgkParam { int2 bloecke; float block; float c0; float c1; float2 groesse; float R; float ant; float rand; float t; float bl; float st; float dAb; float dBis; };
kernel void mgkWiderspruch(texture2d<float, access::read> fF [[texture(0)]],
                           texture2d<float, access::read> fK [[texture(1)]],
                           texture2d<float, access::write> inc [[texture(2)]],
                           texture2d<float> A [[texture(3)]], texture2d<float> B [[texture(4)]],
                           constant MgkParam& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (int(gid.x) >= p.bloecke.x || int(gid.y) >= p.bloecke.y) return;
    float2 pos = (float2(gid) + 0.5) * p.block;
    // nur wo sich am Ort etwas ändert (A ≠ B ohne Bewegung): ruhige/glatte Flächen haben oft zufällige Felder, sind aber kein Problem
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    const float3 lw = float3(0.2126, 0.7152, 0.0722);
    float dab = 0.0;
    for (int k = 0; k < 4; ++k) {
        float2 q = (pos + float2((k & 1) != 0 ? 0.25 : -0.25, (k & 2) != 0 ? 0.25 : -0.25) * p.block) / p.groesse;
        dab += abs(dot(A.sample(lin, q).rgb - B.sample(lin, q).rgb, lw));
    }
    float bew = smoothstep(p.dAb, p.dBis, 0.25 * dab);
    if (bew < 0.01) { inc.write(float4(0.0), gid); return; }
    float2 vF = fF.read(gid).xy, vK2 = fK.read(gid).xy;
    float2 zF = pos + vF, zK = pos + vK2;
    bool raus = any(zF < float2(0.0)) || any(zF > p.groesse) || any(zK < float2(0.0)) || any(zK > p.groesse);
    float2 vK = feldAn(fK, p.bloecke, p.block, zF), vF2 = feldAn(fF, p.bloecke, p.block, zK);
    float s = max(length(vF + vK) / (1.0 + 0.1 * length(vF)), length(vK2 + vF2) / (1.0 + 0.1 * length(vK2)));
    inc.write(float4(bew * (raus ? 1.0 : smoothstep(p.c0, p.c1, s))), gid);
}
kernel void mgkGebiet(texture2d<float> inc [[texture(0)]],
                      texture2d<float, access::write> geb [[texture(1)]],
                      constant MgkParam& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (int(gid.x) >= p.bloecke.x || int(gid.y) >= p.bloecke.y) return;
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 pos = (float2(gid) + 0.5) * p.block, inv = 1.0 / p.groesse;
    const float2 r9[9] = { float2(0, 0), float2(1, 0), float2(0.3536, 0.3536), float2(0, 1), float2(-0.3536, 0.3536),
                           float2(-1, 0), float2(-0.3536, -0.3536), float2(0, -1), float2(0.3536, -0.3536) };
    float h = 0.0;
    for (int k = 0; k < 9; ++k) h += inc.sample(lin, (pos + r9[k] * p.R) * inv).r;
    float g = smoothstep(p.ant, 1.0, h / 9.0);
    float2 rd = min(pos, p.groesse - pos);
    if (p.rand > 0.0) g *= smoothstep(0.0, p.rand * p.R, min(rd.x, rd.y));
    geb.write(float4(g * p.st), gid);
}
// DETAIL-RÜCKGEWINNUNG (GTA6-7, 1.12.): Zwischenbilder waren im echten Ablauf weicher als die echten Bilder (RUHE, Mischen
// zweier Kornmuster) -> im 30/60-Wechsel „Pumpen“ (scharf-weich-scharf). Eigener kleiner Durchgang nach dem Nachlauf, nur am
// eigenen Pixel des Ziels (in place): wo A und B entlang des gewählten Vektors übereinstimmen (5 Proben, Konsens) UND das Zwischenbild
// diesen Inhalt zeigt (Abstand zum Ziel klein), Detail aus dem näheren echten Bild zurück: T = Tiefpass(A,B gemischt) + Detail(näheres).
// Echte Bilder werden nie verändert (nur Zwischenbilder).
struct DetailParam { float t; float st; float cAb; float cBis; float mT; float mK; float vk; float vMin; int2 groesse; int seite; float lpR; float kAb; float kBis; float vMax; };
kernel void detailRueck(texture2d<float, access::read_write> ziel [[texture(0)]],
                        texture2d<float> A [[texture(1)]],
                        texture2d<float> B [[texture(2)]],
                        texture2d<float, access::read> wahl [[texture(3)]],
                        texture2d<float> kost [[texture(4)]],
                        constant DetailParam& p [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (int(gid.x) >= p.groesse.x || int(gid.y) >= p.groesse.y) return;
    float2 pp = float2(gid) + 0.5;
    float teiler = float(p.groesse.x) / float(wahl.get_width());
    uint2 wq = min(uint2(pp / teiler), uint2(wahl.get_width() - 1, wahl.get_height() - 1));
    float4 w4 = wahl.read(wq);
    if (length(w4.xy - w4.zw) > p.vk) return;          // zwei Hypothesen (Kante/Verdeckung): nichts tun
    float2 v = 0.5 * (w4.xy + w4.zw);
    float lv = length(v);
    if (lv < p.vMin) return;                            // Stillstand: Zwischenbild ist schon scharf
    // sehr schnelle Bewegung: das Spiel verwischt selbst (Bewegungsunschärfe), Fehlgriffe wären Geister -> ausblenden
    float wv = p.vMax > 0.0 ? 1.0 - smoothstep(p.vMax, 2.0 * p.vMax, lv) : 1.0;
    if (wv < 0.01) return;
    constexpr sampler lin(filter::linear, address::clamp_to_edge, coord::normalized);
    const float3 lw = float3(0.2126, 0.7152, 0.0722);
    float2 inv = 1.0 / float2(p.groesse);
    // Fensterfehler der Wahl: erklärt das Fenster die Stelle nicht (Laub, Kies, Verdeckung), bleibt das Zwischenbild wie es ist
    float wk = 1.0;
    if (p.kBis > 0.0 && kost.get_width() > 1) { float3 kw = kost.sample(lin, pp * inv).rgb; wk = 1.0 - smoothstep(p.kAb, p.kBis, min(kw.x, min(kw.y, kw.z))); if (wk < 0.01) return; }
    float2 pa = pp - p.t * v, pb = pp + (1.0 - p.t) * v;
    const float2 o4[4] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1) };
    float3 a0 = A.sample(lin, pa * inv).rgb, b0 = B.sample(lin, pb * inv).rgb;
    float3 sa = float3(0.0), sbb = float3(0.0);
    float ec = abs(dot(a0 - b0, lw)), ka = 0.0, kb = 0.0;
    for (int k = 0; k < 4; ++k) {
        float3 ak = A.sample(lin, (pa + o4[k] * p.lpR) * inv).rgb, bk = B.sample(lin, (pb + o4[k] * p.lpR) * inv).rgb;
        sa += ak; sbb += bk; ec += abs(dot(ak - bk, lw));
        ka += abs(dot(ak - a0, lw)); kb += abs(dot(bk - b0, lw));
    }
    float3 lpa = (a0 + sa) * 0.2, lpb = (b0 + sbb) * 0.2;
    // Konsens: mittlerer Luma-Unterschied der 5 Proben; Korn/Rauschen unterscheidet sich je Bild -> Tiefpass-Unterschied stärker gewichtet
    float e = 0.5 * ec * 0.2 + abs(dot(lpa - lpb, lw));
    float wc = 1.0 - smoothstep(p.cAb, p.cBis, e);
    if (wc < 0.01) return;
    bool nimmA = p.seite == 0 ? p.t <= 0.5 : p.seite == 1;
    float3 nah = nimmA ? a0 : b0, lpn = nimmA ? lpa : lpb;
    float3 T = p.seite == 3 ? mix(a0, b0, p.t) : mix(lpa, lpb, p.t) + (nah - lpn);
    float4 m = ziel.read(gid);
    // zeigt das Zwischenbild diesen Inhalt? (sonst: HUD, Geist, anderer Vordergrund – nicht anfassen)
    float kon = 0.25 * (nimmA ? ka : kb);
    float dm = abs(dot(m.rgb - T, lw));
    float tol = p.mT + p.mK * kon;
    float wm = 1.0 - smoothstep(tol, 2.0 * tol, dm);
    float w = saturate(p.st * wc * wm * wk * wv);
    if (w > 0.002) ziel.write(float4(mix(m.rgb, T, w), m.a), gid);
}
"""

// Spiegel der Metal-Structs (gleiche Reihenfolge und Ausrichtung)
private struct BewegungParam {
    var groesse: SIMD2<Int32>
    var bloecke: SIMD2<Int32>
    var elternBloecke: SIMD2<Int32>
    var vorigBloecke: SIMD2<Int32>
    var vorigBlock: Float
    var skala: Float
    var lambda: Float
    var bereich: Int32
    var groebste: Int32
    var feinste: Int32
    var vorigGueltig: Int32
    var durchgang: Int32 = 0
    var schritt: Int32 = 8
    var globalPlatz: Int32 = -1
    var vorz: Float = 1
    var lambdaGlobal: Float = 0
    var kameraBonus: Float = Zwischenbild.kameraBonus
    var kameraAbs: Float = Zwischenbild.kameraAbs
    var richtGlaette: Int32 = Zwischenbild.richtGlaette ? 1 : 0
    var zeit: Int32 = 0
    var zeitRueck: Int32 = 0
    var zeitAlt: Int32 = 0
    var zeitBeschl: Float = Zwischenbild.zeitBeschl
    var zeitLam: Float = Zwischenbild.zeitLam
    var zeitKappe: Float = Zwischenbild.zeitKappe
    var zeitK0: Float = Zwischenbild.zeitK0
    var zeitK1: Float = Zwischenbild.zeitK1
    var gVorPlatz: Int32 = -1
}

private struct ZwischenParam {
    var groesse: SIMD2<Float>
    var bloecke: SIMD2<Int32>
    var block: Float
    var t: Float
    var hud: Int32
    var zeige: Int32
    var n: UInt32
    var anteil: Float
    var global: Int32 = 0
    var einseitig: Float = 0
    var einAb: Float = 0
    var einBis: Float = 1
    var gewK: Float = 8.0 / 255
    var gewPot: Float = 2
    var rueck: Int32 = 0
    var bildAb: Float = 0.3
    var bildBis: Float = 0.5
    var zellen: Float = 1
    var diag: Int32 = 0
    var ghAb: Float = 1
    var ghBis: Float = 2
    var ghArt: Int32 = 0
    var spAn: Int32 = 0
    var spAb: Float = 0.3
    var spBis: Float = 0.5
    var spMinAb: Float = 3
    var spMinBis: Float = 8
    var spVAb: Float = 1.5
    var spVBis: Float = 4
    var spVorig: Int32 = 0
    var spHart: Int32 = 1
    var spAntAb: Float = 0.15
    var spAntBis: Float = 0.3
    var validW: Float = 0
    var ekomp: Int32 = 0
    var spGate: Float = 0
    var spKAb: Float = 4.0 / 255
    var spKBis: Float = 10.0 / 255
    var karteX0: Float = 0, karteY0: Float = 0, karteX1: Float = 0, karteY1: Float = 0
    var karteRand: Float = 8
    var karteAn: Int32 = 0
    var hudFuell: Int32 = 0
    var lueckeAn: Int32 = 0
    var randAlle: Int32 = 0
    var einHyp: Int32 = Zwischenbild.eineBewegung ? 1 : 0
    var halo: Int32 = Int32(Zwischenbild.halo)
    var haloTol: Float = Zwischenbild.haloTol
    var haloZp: Float = Zwischenbild.haloZp
    var haloDiag: Int32 = Int32(Zwischenbild.haloDiag)
    var haloAus: Int32 = Int32(Zwischenbild.haloAus)
    var haloS: Int32 = Int32(Zwischenbild.haloS)
    var haloFg: Int32 = Int32(Zwischenbild.haloFg)
    var haloFb: Float = Zwischenbild.haloFb
    var splat: Int32 = 0
    var splatDiag: Int32 = 0
    var splatEin: Int32 = 0
    var splatFuell: Int32 = 0
    var splatVerd: Int32 = 0
    var splatEinPrio: Float = Zwischenbild.splatEinPrio
    var weich: Int32 = Int32(Zwischenbild.weich)
    var weichAb: Float = Zwischenbild.weichAb
    var weichBis: Float = Zwischenbild.weichBis
    var weichDop: Float = Zwischenbild.weichDop
    var weichSprung: Float = 3
    var weichDiag: Int32 = Int32(Zwischenbild.weichDiag)
    var weichDirekt: Int32 = 0
    var kachelnX: Int32 = 0
    var schAb: Float = 0
    var schBis: Float = 0
    var schTv: Float = 8
    var schSprung: Float = 3
    var schSperre: Int32 = Int32(ProcessInfo.processInfo.environment["SCH_SPERRE"] ?? "") ?? 0
    var vnAn: Int32 = Zwischenbild.vorneBild ? (ProcessInfo.processInfo.environment["VB"] == "2" ? 2 : 1) : 0
    var vnE0: Float = Zwischenbild.vorneE0
    var vnE1: Float = Zwischenbild.vorneE1
    var vnD: Float = Zwischenbild.vorneBildD
    var vnV: Float = Zwischenbild.vorneV
    var ruMark: Float = 0
    var gzDiag: Int32 = Int32(ProcessInfo.processInfo.environment["GZ_DIAG"] ?? "") ?? 0
    var ganzZone: Int32 = Int32(ProcessInfo.processInfo.environment["GANZ_ZONE"] ?? "") ?? 1
    var ganzRand: Int32 = Zwischenbild.ganzRand
    var ganzTex: Int32 = Int32(ProcessInfo.processInfo.environment["GANZ_TEX"] ?? "") ?? 0
    var vs: Int32 = Int32(ProcessInfo.processInfo.environment["VS"] ?? "") ?? 0
    var vsW: Float = Float(ProcessInfo.processInfo.environment["VS_W"] ?? "") ?? 1
    var vsP: Float = Float(ProcessInfo.processInfo.environment["VS_P"] ?? "") ?? 8
    var fpSt: Float = 0
    var fpAb: Float = Zwischenbild.fpAb
    var fpGut: Float = Zwischenbild.fpGut
    var fpR: Float = Zwischenbild.fpR
    var fpModus: Int32 = Zwischenbild.fpModus
    var tpSt: Float = 0
    var tpAb: Float = Zwischenbild.tpAb
    var tpD: Float = Zwischenbild.tpD
}
private struct MgkParamS { var bloecke: SIMD2<Int32>; var block: Float; var c0: Float; var c1: Float; var groesse: SIMD2<Float>; var R: Float; var ant: Float; var rand: Float; var t: Float; var bl: Float; var st: Float; var dAb: Float = Zwischenbild.mgkDAb; var dBis: Float = Zwischenbild.mgkDBis }
private struct DetailParamS { var t: Float; var st: Float; var cAb: Float; var cBis: Float; var mT: Float; var mK: Float; var vk: Float; var vMin: Float; var groesse: SIMD2<Int32>; var seite: Int32; var lpR: Float; var kAb: Float; var kBis: Float; var vMax: Float = 0 }
private struct WeichFParamS { var R: Float; var staerke: Float; var groesse: SIMD2<Int32>; var art: Int32; var direkt: Int32 = 0; var kachelnX: Int32 = 0
    var schAb: Float = 0; var schBis: Float = 0; var schTv: Float = 8; var schSprung: Float = 3; var schSt: Float = 0; var schL: Float = 0.5; var schLmax: Float = 24; var schIso: Float = 0; var schFb: Float = 0; var t: Float = 0.5
    var ruL: Float = 0; var ruMax: Float = 0; var ruIso: Float = 0; var ruTv: Float = 4; var ruAb: Float = 1
    var vsRu: Float = Float(ProcessInfo.processInfo.environment["VS_RU"] ?? "") ?? 0.2
    var ruG: Float = Zwischenbild.ruG; var ruGAb: Float = Zwischenbild.ruGAb; var ruGBis: Float = Zwischenbild.ruGBis
    var ruK: Float = Zwischenbild.ruK; var ruKAb: Float = Zwischenbild.ruKAb; var ruKBis: Float = Zwischenbild.ruKBis
    var flR: Float = 0; var flAb: Float = Zwischenbild.flAb; var flBis: Float = Zwischenbild.flBis; var flC: Float = Zwischenbild.flC
    var ruC: Float = Zwischenbild.ruC
    var ruF: Float = 1; var ruB: Float = Zwischenbild.ruB; var ruBAb: Float = Zwischenbild.ruBAb; var ruBBis: Float = Zwischenbild.ruBBis; var ruBIso: Float = Zwischenbild.ruBIso
    var ruHi: Float = Zwischenbild.ruHi; var ruGR: Float = 0
    var ruZ: Float = Zwischenbild.ruZ; var ruZAb: Float = Zwischenbild.ruZAb; var ruZBis: Float = Zwischenbild.ruZBis; var ruZR: Float = 2
    var mgR: Float = 0; var mgAb: Float = Zwischenbild.mgAb; var mgBis: Float = Zwischenbild.mgBis; var mgC: Float = Zwischenbild.mgC; var mgSt: Float = Zwischenbild.mgSt
    var mgAnt: Float = Zwischenbild.mgAnt; var mgS: Float = 1; var mgV: Int32 = Zwischenbild.mgV; var mgWAb: Float = 1e9; var mgWBis: Float = 2e9; var mgBl: Float = 0; var mgRand: Float = Zwischenbild.mgRand; var dsSchutz: Float = 0; var mgkAn: Int32 = 0 }
private struct KgParam { var bloecke: SIMD2<Int32>; var groesse: SIMD2<Int32>; var schritt: Int32; var skala: Float; var vz: Float
    var rel: Float = Zwischenbild.kgRel; var abs: Float = Zwischenbild.kgAbs; var sMin: Float = Zwischenbild.kgSMin; var sigma: Float = Zwischenbild.kgSigma
    var tol: Float = Zwischenbild.kgTol; var ringe: Int32 = Zwischenbild.kgRinge; var marg: Float = Zwischenbild.kgMarg; var fein: Int32 = Zwischenbild.kgFein
    var sMinN: Float = Zwischenbild.kgSMinN; var fb: Float = Zwischenbild.kgFB; var blockVoll: Float = 16
    var koh: Float = Zwischenbild.kgKoh; var aniso: Float = Zwischenbild.kgAniso; var ringPot: Float = Zwischenbild.kgRingPot; var trel: Float = Zwischenbild.kgTRel; var zMax: Float = Zwischenbild.kgZMax; var gMin: Float = Zwischenbild.kgGMin }
private struct HaloRelParam { var bloecke: SIMD2<Int32>; var block: Float; var vz: Float; var tol: Float }
private struct SchichtParamS { var bloecke: SIMD2<Int32>; var tol0: Float }
private struct HaloNeuParam { var bloecke: SIMD2<Int32>; var groesse: SIMD2<Int32>; var schritt: Int32; var skala: Float; var vz: Float; var dicht: Int32 = Int32(Zwischenbild.haloDicht) }
private struct LueckeParam {
    var voll: SIMD2<Float>; var teiler: Float; var t: Float; var thr: Float; var distW: Float
    var halo: Int32 = 0; var tol: Float = 8; var bloecke: SIMD2<Int32> = SIMD2(1, 1); var block: Float = 16; var gw: Float = 0.25; var glob: Int32 = 0; var gv: Float = Zwischenbild.haloGv
}
private struct SplatParam { var bloecke: SIMD2<Int32>; var groesse: SIMD2<Int32>; var block: Float; var t: Float; var skala: Float; var R: Float; var richtung: Int32; var global: Int32; var asym: Int32; var nullAb: Float; var konAbs: Float; var konRel: Float; var nachbar: Int32; var fuss: Int32; var dil: Int32; var norm: Int32; var nahR: Int32; var randSplat: Int32 = Zwischenbild.ganzRand }
private struct GlattParam { var t: Float; var skala: Float; var abstand: Float; var sigma: Float; var kosten: Int32 }
private struct RegelParam { var groesse: SIMD2<Int32>; var bloecke: SIMD2<Int32>; var schritt: Int32; var skala: Float; var lambda: Float; var kappe: Float; var sigma: Float; var paritaet: Int32 }
private struct WahlWeichParamS { var rad: Int32; var schritt: Int32; var tv0: Float; var tvRel: Float; var staerke: Float; var art: Int32 }
private struct WeichParamS { var bloecke: SIMD2<Int32>; var rad: Int32; var sigma: Float; var robust: Float }
private struct FremdParam { var bloecke: SIMD2<Int32>; var block: Float; var skala: Float; var vorz: Float; var wert: Float }
private struct ReparaturParam { var bloecke: SIMD2<Int32>; var block: Float; var vorz: Float; var tolAbs: Float; var tolRel: Float; var globalAn: Int32; var durchgang: Int32 }

private struct VorneParam {
    var t: Float; var skala: Float; var abstand: Float; var tie: Float; var absMax: Float; var dMin: Float; var vMin: Float
    var dist: SIMD3<Int32>; var global: Int32
}
private struct DuennParamS {
    var groesse: SIMD2<Int32>; var bloecke: SIMD2<Int32>; var block: Float; var t: Float; var skala: Float; var richtung: Int32
    var kon: Float; var wMax: Int32; var gut: Float; var marge: Float; var vMin: Float; var ringe: Int32; var global: Int32
    var fuss: Int32; var symMax: Float; var abstand: Float; var diag: Int32 = Zwischenbild.dsDiag; var ns: Int32 = Zwischenbild.dsNs; var rel: Float = Zwischenbild.dsRel; var nurQuer: Int32 = Zwischenbild.dsQuer; var beide: Int32 = Zwischenbild.dsBeide; var lang: Int32 = Zwischenbild.dsLang; var seite: Float = Zwischenbild.dsSeite; var pGut: Float = 0
}

private struct VerfeinParam {
    var groesse: SIMD2<Float>
    var grob: SIMD2<Int32>
    var t: Float
    var lambda: Float
    var abstand: Float
    var einig: Float
    var doppelt: Float
    var gut: Float
}

private struct WahlParam {
    var groesse: SIMD2<Float>
    var bloecke: SIMD2<Int32>
    var block: Float
    var t: Float
    var lambda: Float
    var abstand: Float
    var radius: Int32
    var schrittB: Int32
    var global: Int32
    var kostenAb: Float
    var kostenBis: Float
    var inkAb: Float
    var inkBis: Float
    var inkRel: Float
    var erklAb: Float
    var erklBis: Float
    var g2Ab: Float
    var g2Bis: Float
    var s1Ab: Float
    var s1Bis: Float
    var panAb: Float
    var panBis: Float
    var splat: Int32 = 0
    var splatTie: Float = Zwischenbild.splatTie
    var splatPrio: Float = Zwischenbild.splatPrio
    var splatAnker: Int32 = Zwischenbild.splatAnker
    var splatAus: Float = Zwischenbild.splatAus
    var splatAusMax: Float = Zwischenbild.splatAusMax
    var splatHitSchw: Float = Zwischenbild.splatHitSchw
    var splatVerd: Int32 = Zwischenbild.splatVerd
    var fein: Int32 = Zwischenbild.feinSuche
    var feinAb: Float = Zwischenbild.feinAb
    var feinLam: Float = Zwischenbild.feinLam
    var vk: Float = 0
    var vkTie: Float = Zwischenbild.vkTie
}


final class Zwischenbild: @unchecked Sendable {
    // Einstellungen wie MotionSettings / InterpolateSettings (Fehler in 0..1 statt 0..255)
    private let bereich: Int32 = 16                  // auf der 1/16-Ebene = ±256 volle Pixel
    private let glaette: Float = 3
    private let glaetteGrob: Float = 3
    private let zweiterDurchgang = 0b111             // Bitmaske je Ebene (Bit 0 = Ebene 1): 1/4 und 1/8
    private let schrittFein = 4                      // Blockabstand der feinsten Ebene (überlappend)
    // Szenenwechsel ab 30 % unerklärter Blöcke (vorher 50 %): die größere Suche findet auch bei
    // fremden Bildern öfter einen Scheintreffer (Testschnitt q1 43 %, echtes Spiel höchstens 11–15 %)
    private let schnittAnteil: Float = 0.3
    private let wahlLambda: Float = Float(ProcessInfo.processInfo.environment["WL"] ?? "") ?? 0.025   // Bindung der Vektorwahl an den bilinearen Vektor
    private let wahlAbstand: Float = 3               // Kreuz der Vektorwahl (halbe Pixel), 4K
    // bis 2560 breit enger: die Wahl folgt der Bildkante statt einem 12-px-Kreuz (Kanten-Geister GTA VI 33,2 → 33,0 %,
    // andere Aufnahme 14,7 → 14,4 %; Schärfe unverändert, 1,0 wäre noch etwas besser, macht Laub aber weicher)
    private let wahlAbstandFein: Float = 1.5
    // Dez. 2026 (Prüfstand fg_qualitaet, echte Spielbilder gegen das echte Mittelbild): 2 statt 1 Kandidat je Seite +
    // ohne Feld-Reparatur: PSNR in Bewegung +0,12 dB (1080p) / +0,09 dB (4K), Schlieren −0,02; GPU +0,1 ms (4K)
    private let wahlRadius: Int32 = Int32(ProcessInfo.processInfo.environment["WR"] ?? "") ?? 2   // Kandidaten je Seite …
    private let wahlSchritt: Int32 = 4               // … im Abstand von 4 Blöcken (= 32 volle Pixel)
    // Globale Kamerabewegung (zwei häufigste Vektoren beider Richtungen) als Kandidat in jedem Block,
    // in der Vektorwahl und für Inhalt, der beim Schwenk aus dem Bild läuft
    private let globaleBewegung = true
    private let globalBisEbene = 4                   // geschätzt auf 1/16 (auch 1/8 kostet +0,4/+1,1 ms bei kaum Gewinn)
    private let grobZweimal = false                  // 2. Grob-Durchgang mit Glätte zur globalen Bewegung: kein Gewinn
    private let glaetteGlobal: Float = 10
    // Gegen Doppelkonturen: Hypothesen mit großem Fehler weich einseitig (3..10/255), härtere Gewichte (k/(e+k))^3,5
    // (mit Catmull-Rom-Abtastung gemessen; ^4 senkt Doppelkonturen weiter, kostet aber mehr Ghosting)
    private let einseitig: Float = 1
    private let einAb: Float = 3.0 / 255
    private let einBis: Float = 10.0 / 255
    private let gewK: Float = 8.0 / 255
    private let gewPot: Float = 3.5
    // Sicherheits-Rückfall (gegen Ghosting bei Funken, Staub, Blitzen, drehender Minikarte)
    static var rueckfall = true
    static var diagnoseMaske = false             // nur Tests: Rückfall-Bereiche rot
    static var kostenAb: Float = 10.0 / 255, kostenBis: Float = 22.0 / 255
    static var inkAb: Float = 24, inkBis: Float = 48, inkRel: Float = 0.6
    static var erklAb: Float = 0.5, erklBis: Float = 0.8
    static var verstaerkung: Float = 4
    static var g2Ab: Float = 0.15, g2Bis: Float = 0.30
    static var s1Ab: Float = 0.35, s1Bis: Float = 0.55
    static var panAb: Float = 2, panBis: Float = 6
    static var bildAb: Float = 0.30, bildBis: Float = 0.50
    /// Schmier-Schutz: 0 normal, 1 stark, 2 maximal – je höher, desto früher wird bei unsicherer
    /// Bewegung das nähere echte Bild gezeigt (weniger Schmieren, dafür dort etwas weniger flüssig)
    static func setzeSchmierSchutz(_ stufe: Int) {
        let st = max(0, min(2, stufe))
        let f: Float = [1, 0.65, 0.4][st]
        kostenAb = 10.0 / 255 * f; kostenBis = 22.0 / 255 * f
        inkAb = 24 * f; inkBis = 48 * f
        bildAb = [0.30, 0.20, 0.12][st]; bildBis = [0.50, 0.35, 0.25][st]
        // Maximal mit „näheres Bild unverschoben“ war im Bildvergleich schlechter (Löcher, Zacken) → überall Art 1
        ghArt = st == 0 ? 0 : 1
        // Normal = ohne Rückfall zum unverschobenen Bild: das Mischen mit dem Bild an alter Stelle macht Doppelkanten
        // und weiche Zwischenbilder (wie bei DLSS-G, das PushFPS genau dagegen patcht). Gemessen GTA VI 8,11 → 7,93 %
        // Geister, andere Aufnahme 1,044 → 1,005 %, Menüs unverändert 0. Stark/Maximal schalten die Rückfälle zu.
        rueckfall = st > 0
        ghAb = [16.0, 9.0, 5.0][st] / 255; ghBis = [34.0, 22.0, 14.0][st] / 255
    }
    /// Geister-Sperre (siehe Kernel); über Umgebungsvariablen im Messstand überschreibbar
    static var ghArt: Int32 = 1, ghAb: Float = 16.0 / 255, ghBis: Float = 34.0 / 255
    /// Sprung-Sperre (Menüauswahl, eingeblendete Elemente): Stillstand an der Herkunft 0,3..0,5 ≈ 6..11 stille Bilder
    static var sprungSperre = true
    // HUD-Schutz-Varianten (Messstand: Umgebungsvariable HUD_V, z. B. "fb0,w0,m0")
    static let hudV = ProcessInfo.processInfo.environment["HUD_V"] ?? ""
    static var hudFuellBewegung = !hudV.contains("fb0")   // Bewegungsschätzung auf HUD-freier Luma
    static var hudWeich = !hudV.contains("w0")            // weicher Rückfall bei Kartenrauschen
    static var hudMitte = !hudV.contains("m0")            // Fadenkreuz-Zone ohne Anlaufzeit
    static var hudFuellen = !hudV.contains("f0")          // HUD herausfüllen + Overlay-Compose (sonst: Sperre mit A)
    static var hudZonen = !hudV.contains("z0")            // feste HUD-Zonen (GTA-Spielbild des Nutzers), genaue Maske dort
    static var luecke = !hudV.contains("l0")              // Auffüllen frei werdender Flächen (FlowFill)
    static var randAlle = !hudV.contains("r0")            // Bildrand für jeden Vektor einseitig (4K-Aufnahme 7,53 → 7,47 %)
    static var lueckeThr: Float = Float(ProcessInfo.processInfo.environment["L_THR"] ?? "") ?? 16.0 / 255
    static var lueckeDist: Float = Float(ProcessInfo.processInfo.environment["L_DIST"] ?? "") ?? 0.3 / 255
    static var spAb: Float = 0.06, spBis: Float = 0.18, spMinAb: Float = 3, spMinBis: Float = 8
    static var spVAb: Float = 1.5, spVBis: Float = 4
    static var spHart = false
    static var spAntAb: Float = 0.15, spAntBis: Float = 0.3
    static var validW: Float = 0.2
    /// Sprung-Sperre der bewegten Hypothesen nur bis |A−B| = 16/255 an der Stelle (außer still oder HUD-Kontur), 0 = wie früher
    static var spGate: Float = 16.0 / 255
    /// Vektorfeld glätten + Fensterkosten für die Gewichte (eigene Ergänzung 24.11.); Prüfstand: VG=0 / FG=0 schaltet ab
    static var vektorGlaetten = ProcessInfo.processInfo.environment["VG"] != "0"
    // VORNE (Nov. 2026): Vordergrund-Vorrang in der Vektorwahl (Durchgänge 0 = aus); Schwellen: Fensterkosten (Summe 5 Punkte),
    // Inhaltsunterschied (Luma 0..1), Mindestvorsprung (volle Pixel); Abstände der Nachbarn in 1080p-Pixeln
    static var vorneBild = ProcessInfo.processInfo.environment["VB"] != "0"
    static var vorneE0: Float = Float(ProcessInfo.processInfo.environment["VB_E0"] ?? "").map { $0 / 255 } ?? 6.0 / 255
    static var vorneE1: Float = Float(ProcessInfo.processInfo.environment["VB_E1"] ?? "").map { $0 / 255 } ?? 14.0 / 255
    static var vorneBildD: Float = Float(ProcessInfo.processInfo.environment["VB_D"] ?? "").map { $0 / 255 } ?? 64.0 / 255
    static var vorneN = Int(ProcessInfo.processInfo.environment["VN"] ?? "") ?? 0
    static var vorneTie: Float = Float(ProcessInfo.processInfo.environment["VN_TIE"] ?? "") ?? 0.06
    static var vorneMax: Float = Float(ProcessInfo.processInfo.environment["VN_MAX"] ?? "") ?? 0.15
    static var vorneD: Float = Float(ProcessInfo.processInfo.environment["VN_D"] ?? "") ?? 0.08
    static var vorneV: Float = Float(ProcessInfo.processInfo.environment["VN_V"] ?? "") ?? 3
    static var vorneAbst: SIMD3<Float> = {
        let t = (ProcessInfo.processInfo.environment["VN_R"] ?? "").split(separator: ",").compactMap { Float($0) }
        return t.count == 3 ? SIMD3(t[0], t[1], t[2]) : SIMD3(6, 16, 32)
    }()
    static var fensterGewichte = ProcessInfo.processInfo.environment["FG"] != "0"
    static var glattSigma: Float = Float(ProcessInfo.processInfo.environment["VG_SIGMA"] ?? "") ?? 0.04
    /// Zusammenhängendes Feld je Ebene (eigene Ergänzung 24.11.) – am Prüfstand ohne messbare Wirkung (Lamellen 10,93 → 10,91),
    /// deshalb aus; Prüfstand: RL_N=4 schaltet ein
    static var regelDurchgaenge = Int(ProcessInfo.processInfo.environment["RL_N"] ?? "") ?? 0
    static var regelLambda: Float = Float(ProcessInfo.processInfo.environment["RL_L"] ?? "") ?? 2
    static var regelKappe: Float = Float(ProcessInfo.processInfo.environment["RL_T"] ?? "") ?? 4
    static var regelSigma: Float = Float(ProcessInfo.processInfo.environment["RL_S"] ?? "") ?? 0.06
    /// gröbere Ebenen bis einschließlich dieser auch (1 = halb … 4 = sechzehntel); 0 = nur die feinste
    static var regelGrobBis = Int(ProcessInfo.processInfo.environment["RL_E"] ?? "") ?? 0
    /// Wiederholmuster: Kamerabewegung bevorzugen, wenn fast so gut (eigene Ergänzung 24.11.); Prüfstand: KB=0 schaltet ab
    static var kameraBonus: Float = Float(ProcessInfo.processInfo.environment["KB"] ?? "") ?? 0
    /// Richtungsabhängige Glätte gegen das Blendenproblem bei Streifen (eigene Ergänzung 24.11.); Prüfstand: RG=0 schaltet ab
    static var richtGlaette = ProcessInfo.processInfo.environment["RG"] != "0"
    static var kameraAbs: Float = Float(ProcessInfo.processInfo.environment["KBA"] ?? "") ?? 1.0
    /// Feld-Reparatur per Gegenprobe A↔B (eigene Ergänzung 24.11.); Prüfstand: FR=0 schaltet ab
    static var eineBewegung = ProcessInfo.processInfo.environment["EINHYP"] == "1"
    static var feldReparatur = ProcessInfo.processInfo.environment["FR"] == "1"   // Dez. 2026: aus (siehe wahlRadius)
    /// Sichtbarkeits-Mischung (HALO, 25.11.): 0 aus (wie bisher). 1 = Blöcke je Paar neu geprüft + Gegenprobe, Vordergrund-Vorrang
    /// (Schicht am Ort aus beiden Feldern), Lücken-Füllung entlang der Kamerabewegung mit Seite aus der Sichtbarkeit, weiches
    /// Füllgewicht. 2 = zusätzlich weicher Median-Rückfall, wo nichts passt. Gemessen am besten mit EINHYP=0 („genau“).
    static let halo = Int(ProcessInfo.processInfo.environment["HALO"] ?? "") ?? 2   // 25.11.: Standard an (Schwenks)
    static let haloTol = max(0.5, Float(ProcessInfo.processInfo.environment["HALO_TOL"] ?? "") ?? 8)
    static let haloZp = Float(ProcessInfo.processInfo.environment["HALO_ZP"] ?? "").map { $0 / 255 } ?? 2.0 / 255
    static let haloDiag = Int(ProcessInfo.processInfo.environment["HALO_DIAG"] ?? "") ?? 0
    static let haloFg = Int(ProcessInfo.processInfo.environment["HALO_FG"] ?? "") ?? 2
    static let haloDicht = Int(ProcessInfo.processInfo.environment["HALO_DICHT"] ?? "") ?? 0   // 1 = 8x8 statt 4x4 Punkte: gleiche Güte, +0,2 ms (1080p)
    static let haloGv = Float(ProcessInfo.processInfo.environment["HALO_GV"] ?? "") ?? 0.5
    static let haloFb = Float(ProcessInfo.processInfo.environment["HALO_FB"] ?? "").map { $0 / 255 } ?? 12.0 / 255
    /// Bits: 1 Seitenprobe nur wo die Hypothese nicht passt, 2 ohne Fehler-Aufwertung, 4 Lücken-Gewicht weich (Standard 7);
    /// 8 (+16) nur Versuch für „wellig“: zweite Hypothese aus der Vektorwahl (bringt Flecken auf Lamellen zurück – verworfen)
    static let haloS = Int(ProcessInfo.processInfo.environment["HALO_S"] ?? "") ?? 7
    /// Bits: 1 Seitenprobe im Zwischenbild aus, 2 Vordergrund-Vorrang aus, 4 Doppelstimmen-Sperre aus. Standard 5: Seitenprobe
    /// und Doppelstimmen-Sperre im Zwischenbild gemessen neutral bis leicht schlechter – die Seitenprobe wirkt über die Lücken-Füllung
    static let haloAus = Int(ProcessInfo.processInfo.environment["HALO_AUS"] ?? "") ?? 5
    static let haloGw = Float(ProcessInfo.processInfo.environment["HALO_GW"] ?? "") ?? 0.25
    /// Vorwärts-Splatting beider Felder mit Vorrang „Abweichung von der Kamera = Vordergrund“ (Versuch 25.11.);
    /// Prüfstand: SPLAT=1 (Gewinner als Kandidat/Anker + Verdeckungs-Seitenwahl), SPLAT=2 (dazu ohne Fixpunkt), 0/leer = aus
    // GANZ (30.11.): Objekte, die aus dem Bild hinaus-/hereinlaufen (Randläufer), über das Splatting einseitig zeichnen
    static let ganzRand = Int32(ProcessInfo.processInfo.environment["GANZ_RAND"] ?? "") ?? 4
    static let splatModus = Int(ProcessInfo.processInfo.environment["SPLAT"] ?? "") ?? 1   // 25.11.: Standard an (Schwenks)
    static let splatR = Float(ProcessInfo.processInfo.environment["SPLAT_R"] ?? "") ?? 32
    static let splatDiag = Int32(ProcessInfo.processInfo.environment["SPLAT_DIAG"] ?? "") ?? 0
    static let splatTie = Float(ProcessInfo.processInfo.environment["SPLAT_TIE"] ?? "") ?? 0.03
    static let splatPrio = Float(ProcessInfo.processInfo.environment["SPLAT_PRIO"] ?? "") ?? 0.3
    static let splatAsym = Int32(ProcessInfo.processInfo.environment["SPLAT_ASYM"] ?? "") ?? 0
    static let splatNullAb = Float(ProcessInfo.processInfo.environment["SPLAT_NULL"] ?? "") ?? 2
    static let splatEin = Int32(ProcessInfo.processInfo.environment["SPLAT_EIN"] ?? "") ?? 3
    static let splatMaske = (ProcessInfo.processInfo.environment["SPLAT_MASKE"] ?? "1") != "0"
    static let splatAnker = Int32(ProcessInfo.processInfo.environment["SPLAT_ANKER"] ?? "") ?? 2
    static let splatAus = Float(ProcessInfo.processInfo.environment["SPLAT_AUS"] ?? "") ?? 32
    static let splatAusMax = Float(ProcessInfo.processInfo.environment["SPLAT_AUSMAX"] ?? "") ?? 0.15
    static let splatFuell = Int32(ProcessInfo.processInfo.environment["SPLAT_FUELL"] ?? "") ?? 0
    static let splatHitSchw = Float(ProcessInfo.processInfo.environment["SPLAT_HIT"] ?? "") ?? 0.75
    static let splatNachbar = Int32(ProcessInfo.processInfo.environment["SPLAT_NB"] ?? "") ?? 1
    static let splatFuss = Int32(ProcessInfo.processInfo.environment["SPLAT_FP"] ?? "") ?? 2
    static let splatNorm = Int32(ProcessInfo.processInfo.environment["SPLAT_NORM"] ?? "") ?? 1
    /// EINHYP + SPLAT_EIN=4: Umkreis (volle Pixel), in dem ein Vordergrund (Vorrang ≥ SPLAT_EINPRIO) den Splat-Gewinner einschaltet
    static let splatNahR = Float(ProcessInfo.processInfo.environment["SPLAT_NAHR"] ?? "") ?? 64
    static let splatEinPrio = Float(ProcessInfo.processInfo.environment["SPLAT_EINPRIO"] ?? "") ?? 0.6
    /// Weiches Scheitern (WEICH, Runde 2, 25.11., Standard an): wo die Bewegung beim schnellen Schwenk nicht verlässlich ist, ein
    /// schwacher Geist / eine Verwischung statt harter Splitter (wie NVIDIA-Zwischenbilder scheitern). 0 = aus; 1 = Standard (= Bits 27):
    /// 1 Zufallstreffer → robuster Median (sichtbare Kandidaten), 2 Einseitigkeit aus dem Fensterfehler, 8 Nachlauf im
    /// Unruhe-Band (eigener Durchgang), 16 Nachlauf nur an Vektorsprüngen. Bit 4 (Lücken-Füllung der 4 Nachbarn gemischt)
    /// nur Versuch: am Prüfstand ohne messbaren Gewinn, kostet 4K +0,4 ms
    static let weich: Int = { let w = Int(ProcessInfo.processInfo.environment["WEICH"] ?? "") ?? 1; return w == 1 ? 27 : w }()
    static let weichAb = Float(ProcessInfo.processInfo.environment["WEICH_AB"] ?? "").map { $0 / 255 } ?? 4.0 / 255
    static let weichBis = Float(ProcessInfo.processInfo.environment["WEICH_BIS"] ?? "").map { $0 / 255 } ?? 12.0 / 255
    static let weichDop = Float(ProcessInfo.processInfo.environment["WEICH_DOP"] ?? "") ?? 1
    static let weichR = Float(ProcessInfo.processInfo.environment["WEICH_R"] ?? "") ?? 6        // Nachlauf-Radius (volle Pixel bei 1080p)
    static let weichSt = Float(ProcessInfo.processInfo.environment["WEICH_ST"] ?? "") ?? 1
    static let weichArt = Int(ProcessInfo.processInfo.environment["WEICH_ART"] ?? "") ?? 1     // Nachlauf: 0 Mittel, 1 robustes Mittel
    static let weichSprungPx = Float(ProcessInfo.processInfo.environment["WEICH_SPRUNG"] ?? "") ?? 6  // Nachbarabstand (volle Pixel bei 1080p)
    static let weichDiag = Int(ProcessInfo.processInfo.environment["WEICH_DIAG"] ?? "") ?? 0
    static var weichNachlauf: Bool { (weich & 8) != 0 }
    static let splatDil = Int32(ProcessInfo.processInfo.environment["SPLAT_DIL"] ?? "") ?? 1
    static let splatVerd = Int32(ProcessInfo.processInfo.environment["SPLAT_VERD"] ?? "") ?? 0
    /// FEINSUCHE (v1plus, Baustein aus Built-in v2): je Pixel der Vektorwahl beide gewählten Vektoren um ±1 und ±½ Wahl-Pixel
    /// nachsuchen – verformte Figuren (Kleidung, Arme) passen genauer, der Nachlauf hält sie dann nicht mehr für „unerklärt“
    static let feinSuche = Int32(ProcessInfo.processInfo.environment["FS"] ?? "") ?? 0
    static let feinAb = Float(ProcessInfo.processInfo.environment["FS_AB"] ?? "").map { $0 / 255 } ?? 10.0 / 255
    static let feinLam = Float(ProcessInfo.processInfo.environment["FS_L"] ?? "").map { $0 / 255 } ?? 2.0 / 255
    static let splatWahl = (ProcessInfo.processInfo.environment["SPLAT_WAHL"] ?? "1") != "0"
    /// Gegenprobe beim Werfen: Toleranz in Blockgrößen (0 = aus) und Anteil der Vektorlänge
    static let splatKon = Float(ProcessInfo.processInfo.environment["SPLAT_KON"] ?? "") ?? 1
    static let splatKonRel = Float(ProcessInfo.processInfo.environment["SPLAT_KONREL"] ?? "") ?? 0.15
    /// KGLATT (Runde 2, 25.11., Standard an): kantenerhaltende Regelung der Felder gegen Flecken auf Wiederholmustern (Lamellen,
    /// Streifen) und Splitter beim schnellen Schwenk. KGLATT=0 aus (wie bisher, bitgleich). 1 = (a) Vektormedian statt Median je
    /// Komponente, (b) KG_N Durchgänge Perioden-Regelung der Felder (unter fast gleich guten Vektoren den mit dem meisten
    /// Rückhalt in der Umgebung, Gegenprobe beider Felder, Streifen anisotrop, danach Mittel innerhalb derselben Bewegung) –
    /// nur auf texturierten Blöcken und nur bei schneller Kamerabewegung. Die KG_*-Werte nur Prüfstand.
    static let kglatt = Int(ProcessInfo.processInfo.environment["KGLATT"] ?? "") ?? 1
    static let kgVM = (ProcessInfo.processInfo.environment["KG_VM"] ?? "1") != "0"          // (a) Vektormedian
    static let kgN = Int(ProcessInfo.processInfo.environment["KG_N"] ?? "") ?? 3              // (b) Durchgänge (4: kaum besser, +0,1 ms; 2: etwas weniger Wirkung)
    static let kgRel = Float(ProcessInfo.processInfo.environment["KG_REL"] ?? "") ?? 0.25     // Ersatz darf so viel schlechter passen (Anteil …
    static let kgAbs = Float(ProcessInfo.processInfo.environment["KG_ABS"] ?? "") ?? 2        // … plus 0..255 je Punkt)
    static let kgZMax = Float(ProcessInfo.processInfo.environment["KG_ZMAX"] ?? "") ?? 1e9    // eigener Blockfehler (0..255), ab dem nichts geändert wird
    static let kgGMin = Float(ProcessInfo.processInfo.environment["KG_GMIN"] ?? "") ?? 8      // nur ab dieser Kamerabewegung |G1| (Pixel bei 1080p)
    static let kgSMin = Float(ProcessInfo.processInfo.environment["KG_SMIN"] ?? "") ?? 10     // Mindest-Streuung (0..255): schwach texturierte Blöcke unberührt (4: Kerbe im Hochhaus, Haken in der Wolke)
    static let kgSMinN = Float(ProcessInfo.processInfo.environment["KG_SMINN"] ?? "") ?? 0.3  // Stimmgewicht einfarbiger Nachbarn
    static let kgSigma = Float(ProcessInfo.processInfo.environment["KG_SIG"] ?? "") ?? 16     // Helligkeitsähnlichkeit der Nachbarn (0..255)
    static let kgTol = Float(ProcessInfo.processInfo.environment["KG_TOL"] ?? "") ?? 2        // „dieselbe Bewegung“: Pixel der Schätzebene …
    static let kgTRel = Float(ProcessInfo.processInfo.environment["KG_TREL"] ?? "") ?? 0.05   // … plus Anteil der Vektorlänge
    static let kgRinge = Int32(ProcessInfo.processInfo.environment["KG_RINGE"] ?? "") ?? 5    // Ringe 1, 2, 4, 8, 16 Blöcke (je 8 Nachbarn)
    static let kgRingPot = Float(ProcessInfo.processInfo.environment["KG_RPOT"] ?? "") ?? 0.5 // Ringgewicht = Abstand^pot (fernere Ringe zählen mehr)
    static let kgMarg = Float(ProcessInfo.processInfo.environment["KG_MARG"] ?? "") ?? 0.15   // nötiger Vorsprung an Rückhalt
    static let kgFB = Float(ProcessInfo.processInfo.environment["KG_FB"] ?? "") ?? 1          // Gewicht der Gegenprobe
    static let kgFein = Int32(ProcessInfo.processInfo.environment["KG_FEIN"] ?? "") ?? 1      // Mittel innerhalb der gewählten Bewegung
    static let kgAniso = Float(ProcessInfo.processInfo.environment["KG_ANISO"] ?? "") ?? 1    // Streifen: Längsanteil zählt kaum
    static let kgKoh = Float(ProcessInfo.processInfo.environment["KG_KOH"] ?? "") ?? 0.6      // Kohärenz, ab der ein Block als Streifen gilt
    private var pVMedian: MTLComputePipelineState?, pKgStat: MTLComputePipelineState?, pKgRegel: MTLComputePipelineState?
    private var kgStatTex: [MTLTexture] = []
    private static let ebenen = 4        // halb, viertel, achtel, sechzehntel (Ebene 1…4)
    private static let zaehlerPlaetze = 8 // Ring, damit Paare im Flug sich nicht überschreiben

    private let device: MTLDevice
    private let pKopie: MTLComputePipelineState
    private let pHalb, pBewegung, pGrob, pMedian, pHudZustand, pHudMaske, pGlobal: MTLComputePipelineState
    private let pZwischen, pWahl: [MTLComputePipelineState]   // [Untersetzung 0/1; pZwischen 2 = 4K mit verfeinerter Wahl]
    private let pGlatt, pNull: MTLComputePipelineState
    private let summe: MTLBuffer          // bildweite Summe der Unsicherheit (×64)
    private let sprungZ: MTLBuffer        // [springende Blöcke, alle Blöcke] des aktuellen Paars
    private let pSprungNull, pSprungZaehl: MTLComputePipelineState
    private var unsRoh: MTLTexture?, unsGlatt: MTLTexture?
    private let zaehler: MTLBuffer
    private let globalPuffer: MTLBuffer   // [Wechsel][Platz 0…ebenen] float4 (G1, G2) in vollen Pixeln
    private let stimmenPuffer: MTLBuffer  // gleiche Plätze: (Anteil G1, Anteil G2, |G1|, |G2|)
    private var globalGueltig = false
    private let leer: MTLTexture   // Platzhalter für ungenutzte Bindungen
    private var pDetail: MTLComputePipelineState?          // DTR (GTA6-7)
    private var pStrich: MTLComputePipelineState?          // UT (GTA6-8)
    private var strichTex: MTLTexture?, strichS = 1
    private var pMgkW: MTLComputePipelineState?, pMgkG: MTLComputePipelineState?   // MGK (GTA6-7)
    private var mgkTex: [MTLTexture] = []
    private var pWeichFilter: MTLComputePipelineState?   // WEICH-Nachlauf
    private var weichRoh: MTLTexture?                    // WEICH: Zwischenbild vor dem Nachlauf (Alpha = 1 − Unruhe)
    private var pWeichNull: MTLComputePipelineState?
    private var weichKachel: MTLBuffer?                  // WEICH direkt: 1 je 16x16-Kachel mit Unruhe
    static let weichDirekt = (ProcessInfo.processInfo.environment["WEICH_DIREKT"] ?? "1") != "0"

    // Größenabhängige Texturen
    private var breite = 0, hoehe = 0
    // Über 2560 breit (4K) läuft die ganze Bewegungsschätzung (Pyramide, Felder, globale Bewegung,
    // Vektorwahl, HUD-Schutz) auf dem 2x2-Mittel der Luma – wie bei einer Quelle halber Größe; nur das
    // Zwischenbild selbst tastet RGB in voller Größe ab. Vektoren bleiben in vollen Pixeln.
    private static let untersetzenAb = 2560
    private var unter = 0
    private var basis: [MTLTexture] = []             // [Platz] 2x2-Mittel der Luma (nur bei unter = 1)
    // 4K: grobe Vektorwahl auf 960 breit, danach Verfeinerung an Bewegungskanten auf 1920 breit (wahlVerfeinern)
    private var verfeinern: Bool { unter != 0 }
    private var wahlGrob: MTLTexture?
    private let verfLambda: Float = 0.03
    private let verfAbstand: Float = 1
    private let verfEinig: Float = 0.5
    private let verfDoppelt: Float = 0.5
    private let verfGut: Float = 20.0 / 255
    private var pVerfein: MTLComputePipelineState!
    private var ebenenGroesse: [SIMD2<Int32>] = []   // Index 0 = Ebene 1
    private var ebenenBloecke: [SIMD2<Int32>] = []
    private var pyramide: [[MTLTexture]] = []        // [Platz][Ebene-1]
    private var rgbKopie: [MTLTexture] = []          // eigene Kopien von A und B
    private var gitter: [[MTLTexture]] = []          // [Richtung][Ebene-1] ganzzahlige Vektoren
    private var erstGitter: [[MTLTexture]] = []      // [Richtung][Ebene-1] erster Durchgang
    private var roh: [MTLTexture] = []               // [Richtung] feinste Ebene vor dem Median
    private var felder: [[MTLTexture]] = []          // [Richtung][Wechsel] fertige Felder
    private var hudStill: [MTLTexture] = [], hudHeld: [MTLTexture] = []
    private var hudMaskeTex: MTLTexture?
    // HUD-Schutz in voller Auflösung: Zustand (Wechsel), Maske, binäre Masken und HUD-freie Kopien je Platz
    private var hudZ: [MTLTexture] = [], hudMV: MTLTexture?, hudBin: [MTLTexture] = [], fuell: [MTLTexture] = [], lumaF: MTLTexture?
    private var hudZWechsel = 0
    private var hudVollFrisch = true
    private var hudBilder = 0                         // echte Bilder seit dem letzten Zurücksetzen (Masken von A und B gültig ab 2)
    private var pLuecke: MTLComputePipelineState!, lueckeTex: MTLTexture?
    private var pWahlWeich: MTLComputePipelineState?
    private var pGlaett: MTLComputePipelineState!, wahlTmp: MTLTexture?, wahlKost: MTLTexture?
    private var pVorne: MTLComputePipelineState?
    private var pDuennSplat: MTLComputePipelineState?, pDuennSetzen: MTLComputePipelineState?
    private var duennA: MTLBuffer?, duennB: MTLBuffer?, duennMaske: MTLTexture?
    private var pReparatur: MTLComputePipelineState!, pFeldKopie: MTLComputePipelineState!, pRegeln: MTLComputePipelineState!, pFremd: MTLComputePipelineState!
    private var reparatur: [[MTLTexture]] = [], verdeckt: [[MTLTexture]] = []   // [Richtung][Wechsel]
    private var weich: [[MTLTexture]] = []          // [Richtung][Durchgang] geglättete Felder (wellig)
    private var pWeich: MTLComputePipelineState!
    // Vorwärts-Splatting: Schlüssel-Puffer (A-/B-Blöcke) auf dem Raster der Vektorwahl, Ergebnis und rohe Felder (vor der Reparatur)
    private var pSplatNull: MTLComputePipelineState!, pSplatFeld: MTLComputePipelineState!, pSplatAufl: MTLComputePipelineState!
    private var splatA: MTLBuffer?, splatB: MTLBuffer?, splatTex: MTLTexture?, splatHit: MTLTexture?, splatNah: MTLTexture?
    private var felderRoh: [[MTLTexture]] = []      // [Richtung][Wechsel]
    private var splatEff: [MTLTexture] = []          // [Richtung] wirksamer Vektor, Vorrang, Fehler je Block
    /// „Wellig statt Punkte“: geglättetes Feld + eine Bewegung je Pixel (Umgebung WELLIG=0 aus, WR = Radius, WS = Stärke, WRO = robust)
    // WAHL-WEICH (Nov. 2026): Vektoren der Wahl in streuenden Bereichen weich mitteln (keine Block-Splitter an Masten/Kabeln)
    static let schAb = Float(ProcessInfo.processInfo.environment["SCH_AB"] ?? "").map { $0 / 255 } ?? 1.0 / 255
    static let schBis = Float(ProcessInfo.processInfo.environment["SCH_BIS"] ?? "").map { $0 / 255 } ?? 4.0 / 255
    static let schTv = Float(ProcessInfo.processInfo.environment["SCH_TV"] ?? "") ?? 2      // volle Pixel bei 1080p
    static let schSprungPx = Float(ProcessInfo.processInfo.environment["SCH_SPRUNG"] ?? "") ?? 10
    static let schSt = Float(ProcessInfo.processInfo.environment["SCH"] ?? "") ?? 1   // Prüfstand Nov. 2026: Fremdkanten 1,38 → 1,08, PSNR-Bew +0,15 dB
    static let schL = Float(ProcessInfo.processInfo.environment["SCH_L"] ?? "") ?? 1
    static let schLmax = Float(ProcessInfo.processInfo.environment["SCH_LMAX"] ?? "") ?? 24  // volle Pixel bei 1080p
    static let schFb = Float(ProcessInfo.processInfo.environment["SCH_FB"] ?? "") ?? 0
    static let schIso = Float(ProcessInfo.processInfo.environment["SCH_ISO"] ?? "") ?? 0
    /// RUHE (30.11., Nutzer: „keine Pixel – lieber wellig, etwas unscharf“): Bewegungsunschärfe + Naht-Weichzeichner im Nachlauf.
    /// Stufen RUHE=0 aus, 1 leicht, 2 mittel (Standard), 3 stark (Schwenks deutlich unscharf); RU_L/RU_MAX/RU_ISO/RU_TV/RU_AB überschreiben (volle Pixel bei 1080p).
    static let ruhe = Int(ProcessInfo.processInfo.environment["RUHE"] ?? "") ?? 2   // Standard mittel: Prüfstand 30.11. Fremdkanten 1080p 1,26 → 0,62 (Apple 0,87), PSNR +0,2 dB, 4K +0,2 ms
    static let ruStufe: (l: Float, mx: Float, iso: Float, tv: Float) = [(0, 0, 0, 4), (0.25, 8, 1.0, 4), (0.4, 14, 1.5, 3), (0.6, 20, 2.0, 2)][max(0, min(3, ruhe))]
    static let ruL = Float(ProcessInfo.processInfo.environment["RU_L"] ?? "") ?? ruStufe.l
    static let ruMax = Float(ProcessInfo.processInfo.environment["RU_MAX"] ?? "") ?? ruStufe.mx
    static let ruIso = Float(ProcessInfo.processInfo.environment["RU_ISO"] ?? "") ?? ruStufe.iso
    static let ruTv = Float(ProcessInfo.processInfo.environment["RU_TV"] ?? "") ?? ruStufe.tv
    static let ruAb = Float(ProcessInfo.processInfo.environment["RU_AB"] ?? "") ?? 1
    /// RU_G (GTA6, 1.12.): Bewegungsunschärfe von RUHE nur, wo kein Fenster die Stelle erklärt (Fensterfehler RU_GAB…RU_GBIS /255) oder
    /// die Vektoren springen; sonst Anteil RU_G (1 = wie vorher, überall).
    static let ruG = Float(ProcessInfo.processInfo.environment["RU_G"] ?? "") ?? 1
    static let ruGAb = Float(ProcessInfo.processInfo.environment["RU_GAB"] ?? "").map { $0 / 255 } ?? 1.0 / 255
    static let ruGBis = Float(ProcessInfo.processInfo.environment["RU_GBIS"] ?? "").map { $0 / 255 } ?? 4.0 / 255
    /// RU_K: Kanten-Probe (neue Kante im Zwischenbild, die A und B an der Herkunftsstelle nicht haben) als weiterer Bedarf; RU_K = Faktor
    /// für die Herkunfts-Kante (0 = aus), RU_KAB/RU_KBIS Überschuss in /255
    static let ruK = Float(ProcessInfo.processInfo.environment["RU_K"] ?? "") ?? 0
    /// RU_C: Fensterfehler für RU_G am örtlichen Kontrast (Luma |dx|+|dy|) teilen: e / (1 + k / RU_C); 0 = aus
    static let ruC = Float(ProcessInfo.processInfo.environment["RU_C"] ?? "") ?? 0
    /// FLICKEN (GTA6, 1.12.): großflächig unerklärte Stellen (Verdeckung) weich statt Block-Mosaik; FL = Radius volle Pixel bei 1080p (0 = aus)
    static let flR = Float(ProcessInfo.processInfo.environment["FL"] ?? "") ?? 0
    /// MG (GTA6-4): weicher Geist (A/B überblenden) in großen unerklärten Gebieten; MG = Ringradius volle Pixel bei 1080p (0 = aus),
    /// Standard AN seit GTA6-4 (MG=90, MG_ANT=0,4, MG_BL=12): Tür v12380 +0,3 dB, BK −40 %, GH −40 %; übrige Sätze gleich, 4K +0,03 ms
    /// (Tür-Bild 4K +0,6 ms). MG_WAB > 0: zusätzlich Vektor-Widerspruch als Kriterium (geprüft: mehr Geist an Figuren -> aus).
    /// MG_AB/MG_BIS Fehler /255 (nach Textur-Teilung), MG_C Textur (Luma |dx|+|dy|) für halben Fehler, MG_ANT Anteil hoher Proben ab dem
    /// es einsetzt (voll bei 100 %), MG_ST Stärke, MG_V 1 = mittlere Ring-Bewegung statt Null
    static let mgR = Float(ProcessInfo.processInfo.environment["MG"] ?? "") ?? 90
    static let mgAb = Float(ProcessInfo.processInfo.environment["MG_AB"] ?? "").map { $0 / 255 } ?? 10.0 / 255
    static let mgBis = Float(ProcessInfo.processInfo.environment["MG_BIS"] ?? "").map { $0 / 255 } ?? 20.0 / 255
    static let mgC = Float(ProcessInfo.processInfo.environment["MG_C"] ?? "") ?? 0.05
    static let mgSt = Float(ProcessInfo.processInfo.environment["MG_ST"] ?? "") ?? 1
    static let mgAnt = Float(ProcessInfo.processInfo.environment["MG_ANT"] ?? "") ?? 0.4
    static let mgV = Int32(ProcessInfo.processInfo.environment["MG_V"] ?? "") ?? 0
    static let mgRand = Float(ProcessInfo.processInfo.environment["MG_RAND"] ?? "") ?? 1
    static let mgBl = Float(ProcessInfo.processInfo.environment["MG_BL"] ?? "") ?? 12
    static let mgWAb = Float(ProcessInfo.processInfo.environment["MG_WAB"] ?? "") ?? 0
    static let mgWBis = Float(ProcessInfo.processInfo.environment["MG_WBIS"] ?? "") ?? 48
    static let flAb = Float(ProcessInfo.processInfo.environment["FL_AB"] ?? "").map { $0 / 255 } ?? 8.0 / 255
    static let flBis = Float(ProcessInfo.processInfo.environment["FL_BIS"] ?? "").map { $0 / 255 } ?? 20.0 / 255
    static let flC = Float(ProcessInfo.processInfo.environment["FL_C"] ?? "") ?? 0.05   // Kontrast (Luma |dx|+|dy|), ab dem der Fehler halbiert zählt
    static let ruKAb = Float(ProcessInfo.processInfo.environment["RU_KAB"] ?? "").map { $0 / 255 } ?? 6.0 / 255
    static let ruKBis = Float(ProcessInfo.processInfo.environment["RU_KBIS"] ?? "").map { $0 / 255 } ?? 20.0 / 255
    /// RU_N (GTA6-2, 1.12.): RUHE-Länge an die Bewegung je Ausgabeschritt koppeln – auf 16,7 ms normiert: ein 30-FPS-Spiel hat je
    /// Paar die doppelte Bewegung und wurde doppelt so lang verwischt. Faktor = min(1, 1,05 · 16,7 ms / Spielbild-Abstand) (60 FPS → 1,
    /// unverändert; 30 FPS → 0,53). RU_N = 0 aus, RU_NM = 1 auch die Obergrenze (RU_MAX) mitskalieren.
    static let ruN = Float(ProcessInfo.processInfo.environment["RU_N"] ?? "") ?? 0
    static let ruNM = Float(ProcessInfo.processInfo.environment["RU_NM"] ?? "") ?? 1
    /// RU_B (GTA6-2): Splitter-Detektor als RUHE-Bedarf – Faktor für die Herkunfts-Kante (0 = aus), RU_BAB/RU_BBIS Überschuss /255,
    /// RU_BI = Anteil der Rundum-Weichung (wie an Vektorsprüngen) an erkannten Splittern
    /// RU_HI: RUHE-Länge an Stellen mit Bedarf (1 = wie vorher); RU_GR: Fensterfehler über ±RU_GR volle Pixel (1080p) mitteln (0 = nur hier)
    static let ruHi = Float(ProcessInfo.processInfo.environment["RU_HI"] ?? "") ?? 1
    static let ruGR = Float(ProcessInfo.processInfo.environment["RU_GR"] ?? "") ?? 0
    /// RU_Z (GTA6-3): RUHE aus, wo das glatte (lokal affine) Feld A und B erklärt und das Zwischenbild genau diese Verformung ist
    /// (Zoom/Kamerafahrt); RU_Z = Stärke (0 = aus), RU_ZAB/RU_ZBIS mittlerer Luma-Fehler /255, RU_ZR Probenabstand (volle Pixel 1080p)
    static let ruZEnv = Float(ProcessInfo.processInfo.environment["RU_Z"] ?? "")
    static var ruZ: Float { ruZEnv ?? (detail == 1 ? 1 : 0) }
    /// Einstellung „Detail“ (Smoothness › Fine-tuning, 1.12.): 0 Soft (wie bisher, bitgleich), 1 Sharp = RU_Z=1.
    /// RU_N mit dazu geprüft (GTA6 30 fps, PAAR_MS 33,3): +0,09 dB, aber HartT/GH/BK über Apple-Niveau -> nicht in Sharp.
    /// Wird je Paar gelesen (live); RU_Z aus der Umgebung überschreibt (Prüfstand). FG_DETAIL setzt den Startwert.
    static var detail: Int = Int(ProcessInfo.processInfo.environment["FG_DETAIL"] ?? "") ?? 0
    /// DTR (GTA6-7): Detail-Rückgewinnung in Zwischenbildern (eigener Durchgang detailRueck) – Stärke (0 = aus);
    /// DTR_CAB/DTR_CBIS Konsens-Fehler /255, DTR_MT/DTR_MK Abstand Ziel–Vorlage (abs /255, rel. zum Kontrast), DTR_VK Hypothesen-
    /// Abstand (px 1080p), DTR_VMIN Mindestbewegung (px 1080p), DTR_SEITE 0 näheres Bild, 1 A, 2 B; DTR_LP Tiefpass-Radius (px 1080p)
    static let dtrEnv = Float(ProcessInfo.processInfo.environment["DTR"] ?? "")
    static var dtr: Float { dtrEnv ?? 0 }
    static let dtrCAb = Float(ProcessInfo.processInfo.environment["DTR_CAB"] ?? "").map { $0 / 255 } ?? 3.0 / 255
    static let dtrCBis = Float(ProcessInfo.processInfo.environment["DTR_CBIS"] ?? "").map { $0 / 255 } ?? 8.0 / 255
    static let dtrMT = Float(ProcessInfo.processInfo.environment["DTR_MT"] ?? "").map { $0 / 255 } ?? 6.0 / 255
    static let dtrMK = Float(ProcessInfo.processInfo.environment["DTR_MK"] ?? "") ?? 1.0
    static let dtrVK = Float(ProcessInfo.processInfo.environment["DTR_VK"] ?? "") ?? 1.0
    static let dtrVMin = Float(ProcessInfo.processInfo.environment["DTR_VMIN"] ?? "") ?? 0.5
    static let dtrSeite = Int32(ProcessInfo.processInfo.environment["DTR_SEITE"] ?? "") ?? 0
    static let dtrLP = Float(ProcessInfo.processInfo.environment["DTR_LP"] ?? "") ?? 1.0
    /// MGK (GTA6-7): weicher Geist über Feld-Widerspruch (Vor-/Rückvektor heben sich nicht auf) in großen Gebieten; Stärke (0 = aus),
    /// MGK_C0/MGK_C1 Widerspruch (px, relativ 1 + 0,1·|v|), MGK_ANT Anteil widersprüchlicher Ringproben, Ring = MG (volle Pixel 1080p)
    /// UT (GTA6-8): Schrift-/Strichschutz (Kernel strichKern + hudBinaer): 0 aus, 1 an (Maske 0,4: nur Einsetzen, nicht
    /// herausgefüllt), 2 wie HUD (1,0: auch herausgefüllt – verwischt Schrift auf halbdurchsichtigen Tafeln); UT_D Strichabstand (volle Pixel bei 1080p), UT_STILL A/B-Gleichheit /255, UT_K0/UT_K1 Gratkontrast /255,
    /// UT_RAND Umriss-Erweiterung /255 (A/B-Gleichheit dort)
    static let ut = Int(ProcessInfo.processInfo.environment["UT"] ?? "") ?? 1   // GTA6-8: Standard an
    static let utD = Float(ProcessInfo.processInfo.environment["UT_D"] ?? "") ?? 1
    static let utStill = Float(ProcessInfo.processInfo.environment["UT_STILL"] ?? "").map { $0 / 255 } ?? 10.0 / 255
    static let utK0 = Float(ProcessInfo.processInfo.environment["UT_K0"] ?? "").map { $0 / 255 } ?? 40.0 / 255
    static let utK1 = Float(ProcessInfo.processInfo.environment["UT_K1"] ?? "").map { $0 / 255 } ?? 80.0 / 255
    static let utRand = Float(ProcessInfo.processInfo.environment["UT_RAND"] ?? "").map { $0 / 255 } ?? 24.0 / 255
    static let mgk = Float(ProcessInfo.processInfo.environment["MGK"] ?? "") ?? 1
    /// FP (GTA6-9): Freilegung aus dem Vorbild P (Bild vor A, dritter Ring-Platz) – Stärke (0 = aus); FP_AB kleinster Fehler aller
    /// Hypothesen /255 (unerklärt ab), FP_GUT P passt zu einer Seite /255, FP_R Abstand P→A relativ zu A→B, FP_M Bit 1 B-Seite, Bit 2 A-Seite
    static let fp = Float(ProcessInfo.processInfo.environment["FP"] ?? "") ?? 0
    static let fpAb = Float(ProcessInfo.processInfo.environment["FP_AB"] ?? "").map { $0 / 255 } ?? 8.0 / 255
    static let fpGut = Float(ProcessInfo.processInfo.environment["FP_GUT"] ?? "").map { $0 / 255 } ?? 6.0 / 255
    static let fpR = Float(ProcessInfo.processInfo.environment["FP_R"] ?? "") ?? 1
    static let fpModus = Int32(ProcessInfo.processInfo.environment["FP_M"] ?? "") ?? 1
    /// TP (GTA6-9): Drei-Bild-Spur bei Gleichstand zweier verschiedener Hypothesen – Stärke (0 = aus); TP_AB „passt“ /255, TP_D /255
    static let tp = Float(ProcessInfo.processInfo.environment["TP"] ?? "") ?? 0
    static let tpAb = Float(ProcessInfo.processInfo.environment["TP_AB"] ?? "").map { $0 / 255 } ?? 6.0 / 255
    static let tpD = Float(ProcessInfo.processInfo.environment["TP_D"] ?? "").map { $0 / 255 } ?? 12.0 / 255
    static var vorbildAn: Bool { fp > 0 || tp > 0 }
    /// VK (GTA6-9): Bewegung P→A (Rückwärtsfeld des vorigen Paars am Herkunftsort in A) als Kandidat der Vektorwahl; Faktor (0 = aus),
    /// VK_TIE: gewinnt bei Gleichstand bis zu diesen Fensterkosten (Summe 5 Punkte, /255; 0 = nur wenn besser)
    static let vk = Float(ProcessInfo.processInfo.environment["VK"] ?? "") ?? 0
    // GTA6-10 Zeitvorhersage aus P (ZT: Bit 0 Kandidat, Bit 1 Bonus; ZTG: Kamera des vorigen Paars als Kandidat)
    static let zeitModus = Int32(ProcessInfo.processInfo.environment["ZT"] ?? "") ?? 0
    static let zeitGlobal = ProcessInfo.processInfo.environment["ZTG"] == "1"
    static let zeitBeschl = Float(ProcessInfo.processInfo.environment["ZT_B"] ?? "") ?? 0
    static let zeitLam = Float(ProcessInfo.processInfo.environment["ZT_L"] ?? "") ?? 0.3
    static let zeitKappe = Float(ProcessInfo.processInfo.environment["ZT_K"] ?? "") ?? 4
    static let zeitK0 = Float(ProcessInfo.processInfo.environment["ZT_K0"] ?? "") ?? 6
    static let zeitK1 = Float(ProcessInfo.processInfo.environment["ZT_K1"] ?? "") ?? 20
    static let zeitSchnitt = ProcessInfo.processInfo.environment["ZT_S"] != "0"
    static let vkTie = Float(ProcessInfo.processInfo.environment["VK_TIE"] ?? "").map { $0 / 255 } ?? 0
    static let mgkC0 = Float(ProcessInfo.processInfo.environment["MGK_C0"] ?? "") ?? 3
    static let mgkC1 = Float(ProcessInfo.processInfo.environment["MGK_C1"] ?? "") ?? 10
    static let mgkAnt = Float(ProcessInfo.processInfo.environment["MGK_ANT"] ?? "") ?? 0.75
    static let mgkDAb = Float(ProcessInfo.processInfo.environment["MGK_DAB"] ?? "").map { $0 / 255 } ?? 12.0 / 255
    static let mgkDBis = Float(ProcessInfo.processInfo.environment["MGK_DBIS"] ?? "").map { $0 / 255 } ?? 30.0 / 255
    static let mgkR = Float(ProcessInfo.processInfo.environment["MGK_R"] ?? "") ?? 90
    static let dtrVMax = Float(ProcessInfo.processInfo.environment["DTR_VMAX"] ?? "") ?? 0
    static let dtrKAb = Float(ProcessInfo.processInfo.environment["DTR_KAB"] ?? "").map { $0 / 255 } ?? 1.5 / 255
    static let dtrKBis = Float(ProcessInfo.processInfo.environment["DTR_KBIS"] ?? "").map { $0 / 255 } ?? 4.0 / 255
    /// 2 = Auto (GTA6-7, Option, nicht in der Oberfläche): Sharp, wenn das Spiel ≤ 40 FPS liefert (Spielbild-Abstand ≥ 25 ms,
    /// Rückweg ≤ 23 ms), sonst Soft. Folge-Messung: bei 30-FPS-Spielen pumpt Soft stark (Schärfe Zwischenbild/echt 56 %), Sharp ~80 % wie Apple.
    static func setzeDetail(_ v: Int) { detail = max(0, min(2, v)) }
    static let ruZAb = Float(ProcessInfo.processInfo.environment["RU_ZAB"] ?? "").map { $0 / 255 } ?? 3.0 / 255
    static let ruZBis = Float(ProcessInfo.processInfo.environment["RU_ZBIS"] ?? "").map { $0 / 255 } ?? 8.0 / 255
    static let ruZR = Float(ProcessInfo.processInfo.environment["RU_ZR"] ?? "") ?? 2
    static let ruB = Float(ProcessInfo.processInfo.environment["RU_B"] ?? "") ?? 0
    /// DS (GTA6-6, Versuch): dünne Vordergrund-Strukturen je Pixel am Herkunftsort wählen und werfen (0 = aus, 1 = vor dem Glätten,
    /// 2 = nach dem Glätten); DS_KON Kantenpaar-Kontrast /255, DS_W halbe Breite (Wahl-Pixel), DS_GUT/DS_MARGE Fehler (Summe 5 Punkte) /255,
    /// DS_RINGE Blöcke entlang der Struktur je Seite, DS_FUSS Wurf-Radius, DS_SYM symmetrische Gegenprobe (Summe 5) /255 (0 = aus),
    /// DS_SCHUTZ Nachlauf-Schutz auf der Maske (0 = aus)
    static let ds = Int(ProcessInfo.processInfo.environment["DS"] ?? "") ?? 0
    static let dsKon = Float(ProcessInfo.processInfo.environment["DS_KON"] ?? "").map { $0 / 255 } ?? 20.0 / 255
    static let dsW = Int32(ProcessInfo.processInfo.environment["DS_W"] ?? "") ?? 4
    static let dsGut = Float(ProcessInfo.processInfo.environment["DS_GUT"] ?? "").map { $0 / 255 } ?? 130.0 / 255
    static let dsMarge = Float(ProcessInfo.processInfo.environment["DS_MARGE"] ?? "").map { $0 / 255 } ?? 60.0 / 255
    static let dsRinge = Int32(ProcessInfo.processInfo.environment["DS_RINGE"] ?? "") ?? 6
    static let dsFuss = Int32(ProcessInfo.processInfo.environment["DS_FUSS"] ?? "") ?? 2
    static let dsSym = Float(ProcessInfo.processInfo.environment["DS_SYM"] ?? "").map { $0 / 255 } ?? 0
    static let dsSchutz = Float(ProcessInfo.processInfo.environment["DS_SCHUTZ"] ?? "") ?? 0
    static let dsDiag = Int32(ProcessInfo.processInfo.environment["DS_DIAG"] ?? "") ?? 0
    static let dsNs = Int32(ProcessInfo.processInfo.environment["DS_NS"] ?? "") ?? 24
    static let dsRel = Float(ProcessInfo.processInfo.environment["DS_REL"] ?? "") ?? 0.35
    static let dsQuer = Int32(ProcessInfo.processInfo.environment["DS_QUER"] ?? "") ?? 1
    static let dsBeide = Int32(ProcessInfo.processInfo.environment["DS_BEIDE"] ?? "") ?? 0
    static let dsLang = Int32(ProcessInfo.processInfo.environment["DS_LANG"] ?? "") ?? 3
    /// DS_P (GTA6-9): Vorbild P als dritte Stütze der dünnen Strukturen – Fehlergrenze (Summe 5 Punkte) /255 (0 = aus)
    static let dsP = Float(ProcessInfo.processInfo.environment["DS_P"] ?? "").map { $0 / 255 } ?? 0
    static let dsSeite = Float(ProcessInfo.processInfo.environment["DS_SEITE"] ?? "").map { $0 / 255 } ?? 50.0 / 255
    static let ruBAb = Float(ProcessInfo.processInfo.environment["RU_BAB"] ?? "").map { $0 / 255 } ?? 8.0 / 255
    static let ruBBis = Float(ProcessInfo.processInfo.environment["RU_BBIS"] ?? "").map { $0 / 255 } ?? 24.0 / 255
    static let ruBIso = Float(ProcessInfo.processInfo.environment["RU_BI"] ?? "") ?? 0
    static let ruNRef = Double(ProcessInfo.processInfo.environment["RU_NREF"] ?? "") ?? 1.05 * 1000.0 / 60.0
    /// Spielbild-Abstand fest vorgeben (Prüfstand, ms); nil = gemessen (Median der letzten Abstände zwischen neuesBild-Aufrufen)
    var paarMsFest: Double? = nil
    private var bildAbstaende: [Double] = []
    private var letzteBildZeit: Double = 0
    private var autoScharf = false
    /// RU_Z für dieses Paar (Detail Soft/Sharp/Auto)
    var ruZJetzt: Float {
        if let e = Zwischenbild.ruZEnv { return e }
        switch Zwischenbild.detail {
        case 1: return 1
        case 2:
            var ms = paarMsFest ?? 0
            if paarMsFest == nil, bildAbstaende.count >= 3 { let s = bildAbstaende.sorted(); ms = s[s.count / 2] * 1000 }
            if ms >= 25 { autoScharf = true } else if ms <= 23 { autoScharf = false }
            return autoScharf ? 1 : 0
        default: return 0
        }
    }
    /// Faktor für die RUHE-Länge (1 = 60-FPS-Fall)
    var ruheFaktor: Float {
        guard Zwischenbild.ruN > 0 else { return 1 }
        var ms = paarMsFest ?? 0
        if paarMsFest == nil {
            guard bildAbstaende.count >= 3 else { return 1 }
            let s = bildAbstaende.sorted(); ms = s[s.count / 2] * 1000
        }
        guard ms > 1 else { return 1 }
        let k = Float(min(1, max(0.3, Zwischenbild.ruNRef / ms)))
        return 1 - Zwischenbild.ruN * (1 - k)
    }
    static let wwAn = Int(ProcessInfo.processInfo.environment["WW"] ?? "") ?? 0
    static let wwRad = Int32(ProcessInfo.processInfo.environment["WW_R"] ?? "") ?? 3
    static let wwSchritt = Int32(ProcessInfo.processInfo.environment["WW_S"] ?? "") ?? 2
    static let wwTv = Float(ProcessInfo.processInfo.environment["WW_TV"] ?? "") ?? 3
    static let wwRel = Float(ProcessInfo.processInfo.environment["WW_REL"] ?? "") ?? 0.1
    static let wwSt = Float(ProcessInfo.processInfo.environment["WW_ST"] ?? "") ?? 1
    static let wwArt = Int32(ProcessInfo.processInfo.environment["WW_ART"] ?? "") ?? 0
    static var wellig = (ProcessInfo.processInfo.environment["WELLIG"] ?? "1") != "0"
    static let wRad = Int32(ProcessInfo.processInfo.environment["WR2"] ?? "") ?? 3
    static let wSigma = Float(ProcessInfo.processInfo.environment["WS"] ?? "") ?? 2.0
    static let wRobust = Float(ProcessInfo.processInfo.environment["WRO"] ?? "") ?? 0
    static let wDurch = Int(ProcessInfo.processInfo.environment["WD"] ?? "") ?? 4
    private static let reparaturDurchgaenge = Int(ProcessInfo.processInfo.environment["FR_N"] ?? "") ?? 1
    private var pHudZV: MTLComputePipelineState!, pHudMV: MTLComputePipelineState!, pHudBin: MTLComputePipelineState!, pHudFuell: MTLComputePipelineState!
    /// Minikarte (GTA-Lage unten links): 0 = normal berechnet (flüssig), 1 = echtes Bild A (30 FPS), 2 = überblendet
    var minikarte = 0
    private var wahlTex: MTLTexture?

    // Zustand
    private var platzB = 0            // Pyramide/RGB-Platz des neuesten echten Bilds
    // GTA6-9: Ring mit drei Plätzen (P = Bild vor A, A, B) für RGB-Kopie, Pyramide und Basis; reihum B = k, A = k−1, P = k−2 (mod 3).
    // HUD-Masken und HUD-freie Kopien braucht nur das Paar: zwei Plätze, Zuordnung je Ring-Platz in hudPlatz.
    private var hudPlatz = [0, 1, 0]
    private var bilderSeitReset = 0
    private var platzAJetzt: Int { (platzB + 2) % 3 }
    private var platzP: Int { (platzB + 1) % 3 }
    /// Vorbild P gültig: P, A, B seit dem letzten Zurücksetzen eingespeist
    var vorbildGueltig: Bool { bilderSeitReset >= 3 && paarBereit }
    private var hatBild = false
    private var paarBereit = false
    private var feldWechsel = 0       // welches der beiden Felder gerade aktuell ist
    private var feldBloecke = SIMD2<Int32>(0, 0)
    private var feldBlock: Float = 16
    private var vorigGueltig = false
    private var zaehlerPlatz = 0
    private var hudWechsel = 0
    private var hudFrisch = true
    private var hudMaskeGueltig = false

    private let sperre = NSLock()
    private var _szenenwechsel = false
    private var generation = 0

    var hudSchutz = true { didSet { if !hudSchutz { hudFrisch = true; hudMaskeGueltig = false; hudVollFrisch = true; hudBilder = 0 } } }
    /// 0 schnell (Vektoren aus der Viertelgröße), 1 ausgewogen (halbe Größe)
    var qualitaet = 1 { didSet { if qualitaet != oldValue { vorigGueltig = false } } }
    /// Lastregler (metalbild.swift): Sparstufe, vom Aufrufer nur zwischen zwei Bildern unter seiner Zwischenbild-Sperre gesetzt.
    /// 0 = alles an, 1 = Vektoren aus der Viertelgröße (spart am meisten: 4K −2,3 ms je Paar, Fehler gleich), 2 = + ohne
    /// WEICH-Nachlauf, 3 = + ohne Splat, 4 = + ohne Halo, 5 = + ohne KGLATT. Stufe 1 und 5 (und Halo-Vorbereitung) wirken ab
    /// dem nächsten Paar (neuesBild), 2–4 ab dem nächsten Zwischenbild.
    var laufStufe = 0
    /// Qualität, mit der die Felder des aktuellen Paars gerechnet wurden (Halo-Vorbereitung muss dieselbe Ebene nehmen)
    private var qPaar = 1

    var bereit: Bool { paarBereit }
    var szenenwechsel: Bool { sperre.lock(); defer { sperre.unlock() }; return _szenenwechsel }

    init?(device: MTLDevice) {
        self.device = device
        // Messstand: Schmier-Schutz-Stufe über HUD_V „s1“/„s2“
        if Zwischenbild.hudV.contains("s1") { Zwischenbild.setzeSchmierSchutz(1) }
        if Zwischenbild.hudV.contains("s2") { Zwischenbild.setzeSchmierSchutz(2) }
        guard let lib = try? device.makeLibrary(source: zwischenbildQuelle, options: nil) else { return nil }
        func pipe(_ name: String) -> MTLComputePipelineState? {
            guard let f = lib.makeFunction(name: name) else { return nil }
            return try? device.makeComputePipelineState(function: f)
        }
        func pipeU(_ name: String, _ u: Int32, _ fein: Int32 = 0) -> MTLComputePipelineState? {
            let cv = MTLFunctionConstantValues()
            var w = u, f = fein, dsC: Int32 = Zwischenbild.ds != 0 ? 1 : 0, vbC: Int32 = Zwischenbild.vorbildAn ? 1 : 0
            cv.setConstantValue(&w, type: .int, index: 0)
            cv.setConstantValue(&f, type: .int, index: 1)
            cv.setConstantValue(&dsC, type: .int, index: 2)
            cv.setConstantValue(&vbC, type: .int, index: 3)
            guard let f = try? lib.makeFunction(name: name, constantValues: cv) else { return nil }
            return try? device.makeComputePipelineState(function: f)
        }
        func pipeZ(_ name: String) -> MTLComputePipelineState? {
            let cv = MTLFunctionConstantValues(); var z: Int32 = (Zwischenbild.zeitModus != 0 || Zwischenbild.zeitGlobal) ? 1 : 0
            cv.setConstantValue(&z, type: .int, index: 4)
            guard let f = try? lib.makeFunction(name: name, constantValues: cv) else { return nil }
            return try? device.makeComputePipelineState(function: f)
        }
        guard let a = pipe("halbieren"), let b = pipeZ("bewegung"), let c = pipe("feldMedian"),
              let g = pipeZ("grobSuche"), let d = pipe("hudZustand"), let e = pipe("hudMaske"), let f0 = pipeU("zwischenbild", 0), let f1 = pipeU("zwischenbild", 1), let f2 = pipeU("zwischenbild", 1, 1),
              let w0 = pipeU("vektorWahl", 0), let w1 = pipeU("vektorWahl", 1),
              let gs = pipe("globalSchaetzen"), let kp = pipe("rgbKopieren"), let ug = pipe("unsicherGlatt"), let un = pipe("summeNullen"),
              let su = device.makeBuffer(length: 16, options: .storageModeShared),
              let sb = device.makeBuffer(length: 16 * 2 * (Zwischenbild.ebenen + 1), options: .storageModeShared),
              let gp = device.makeBuffer(length: 16 * 2 * (Zwischenbild.ebenen + 1), options: .storageModePrivate),
              let z = device.makeBuffer(length: 16 * Zwischenbild.zaehlerPlaetze, options: .storageModeShared),
              let spn = pipe("sprungNullen"), let spz = pipe("sprungZaehlen"),
              let spb = device.makeBuffer(length: 16, options: .storageModeShared)
        else { return nil }
        pSprungNull = spn; pSprungZaehl = spz; sprungZ = spb
        memset(spb.contents(), 0, 16)
        pHalb = a; pBewegung = b; pGrob = g; pMedian = c; pHudZustand = d; pHudMaske = e; pZwischen = [f0, f1, f2]; pWahl = [w0, w1]
        pGlobal = gs; pKopie = kp; globalPuffer = gp; pGlatt = ug; pNull = un; summe = su; stimmenPuffer = sb
        memset(sb.contents(), 0, sb.length)
        memset(su.contents(), 0, su.length)
        guard let vf = pipe("wahlVerfeinern"), let hz = pipe("hudZustandVoll"), let hm = pipe("hudMaskeVoll"),
              let hb = pipe("hudBinaer"), let hf = pipe("hudFuellen"), let lk = pipe("luecke"), let gl = pipe("wahlGlaetten"),
              let rp = pipe("feldReparatur"), let fk = pipe("feldKopieren"), let rg = pipe("feldRegeln"), let ff = pipe("feldFremd"), let fw = pipe("feldWeich") else { return nil }
        pWeich = fw
        if Zwischenbild.halo != 0 { pHaloSchicht = pipe("haloSchicht"); if pHaloSchicht == nil { return nil } }
        if Zwischenbild.halo != 0 { guard let hr = pipe("haloRel"), let hn = pipe("haloNeu"), let hs = pipe("haloNeuSimd") else { return nil }; pHaloRel = hr; pHaloNeu = hn; pHaloNeuSimd = hs }
        guard let sn = pipe("splatNullen"), let sf = pipe("splatFeld"), let sa = pipe("splatAufloesen") else { return nil }
        pSplatNull = sn; pSplatFeld = sf; pSplatAufl = sa
        if Zwischenbild.kglatt != 0 {
            guard let vm = pipe("feldVektorMedian"), let ks = pipe("kgStat"), let kr = pipe("kgRegel") else { return nil }
            pVMedian = vm; pKgStat = ks; pKgRegel = kr
        }
        pLuecke = lk; pGlaett = gl; pReparatur = rp; pFeldKopie = fk; pRegeln = rg; pFremd = ff
        if Zwischenbild.weichNachlauf { guard let wf = pipe("weichFilter"), let wn = pipe("weichFlagNullen") else { return nil }; pWeichFilter = wf; pWeichNull = wn }
        pVorne = pipe("wahlVorne")
        pDetail = pipe("detailRueck")
        if Zwischenbild.mgk > 0 { pMgkW = pipe("mgkWiderspruch"); pMgkG = pipe("mgkGebiet") }
        if Zwischenbild.ut != 0 { pStrich = pipe("strichKern"); if pStrich == nil { return nil } }
        if Zwischenbild.ds != 0 { pDuennSplat = pipe("duennSplat"); pDuennSetzen = pipe("duennSetzen"); if pDuennSplat == nil || pDuennSetzen == nil { return nil } }
        pWahlWeich = pipe("wahlWeichen"); pVerfein = vf; pHudZV = hz; pHudMV = hm; pHudBin = hb; pHudFuell = hf
        zaehler = z
        memset(z.contents(), 0, z.length)
        let ld = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 1, height: 1, mipmapped: false)
        ld.usage = [.shaderRead, .shaderWrite]
        ld.storageMode = .private
        guard let l = device.makeTexture(descriptor: ld) else { return nil }
        leer = l
    }

    private var felderSeitReset = 0
    func zuruecksetzen() {
        felderSeitReset = 0
        bilderSeitReset = 0
        hatBild = false
        paarBereit = false
        vorigGueltig = false
        hudFrisch = true
        hudMaskeGueltig = false
        hudBilder = 0; hudVollFrisch = true
        sperre.lock(); _szenenwechsel = false; generation += 1; sperre.unlock()
    }

    private func textur(_ fmt: MTLPixelFormat, _ w: Int, _ h: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: max(1, w), height: max(1, h), mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    // Alle Texturen einmal je Größe – im laufenden Betrieb wird nichts angelegt
    private func anlegen(_ w: Int, _ h: Int) -> Bool {
        breite = 0; hoehe = 0
        zuruecksetzen()
        var gr: [SIMD2<Int32>] = [], bl: [SIMD2<Int32>] = []
        var lw = w, lh = h
        unter = w > Zwischenbild.untersetzenAb ? 1 : 0
        basis = []
        if unter != 0 {
            lw = (lw + 1) / 2; lh = (lh + 1) / 2
            guard let b0 = textur(.r8Unorm, lw, lh), let b1 = textur(.r8Unorm, lw, lh), let b2 = textur(.r8Unorm, lw, lh) else { return false }
            basis = [b0, b1, b2]   // GTA6-9: dritter Platz (Vorbild P)
        }
        for _ in 0..<Zwischenbild.ebenen {
            lw = (lw + 1) / 2; lh = (lh + 1) / 2
            gr.append(SIMD2(Int32(lw), Int32(lh)))
            bl.append(SIMD2(Int32((lw + 7) / 8), Int32((lh + 7) / 8)))
        }
        ebenenGroesse = gr; ebenenBloecke = bl
        var pyr: [[MTLTexture]] = [], rgb: [MTLTexture] = []
        for _ in 0..<3 {   // GTA6-9: Ring P, A, B (Platz-Rotation, keine Kopie)
            var ebenen: [MTLTexture] = []
            for g in gr { guard let t = textur(.r8Unorm, Int(g.x), Int(g.y)) else { return false }; ebenen.append(t) }
            pyr.append(ebenen)
            guard let r = textur(unter != 0 ? .rgb10a2Unorm : .rgba16Float, w, h) else { return false }
            rgb.append(r)
        }
        var git: [[MTLTexture]] = [], eg: [[MTLTexture]] = [], rh: [MTLTexture] = [], fe: [[MTLTexture]] = []
        var rep: [[MTLTexture]] = [], vd: [[MTLTexture]] = []
        for _ in 0..<2 {
            var g: [MTLTexture] = [], e: [MTLTexture] = []
            for eg2 in gr {
                // Platz für Blockabstand 4 (feinste Ebene), sonst wird nur der vordere Teil benutzt
                let bx = Int(eg2.x + 3) / 4, by = Int(eg2.y + 3) / 4
                guard let t = textur(.rgba32Float, bx, by), let t2 = textur(.rgba32Float, bx, by) else { return false }
                g.append(t); e.append(t2)
            }
            git.append(g); eg.append(e)
            // Feinste Ebene höchstens die halbe Größe → Felder in deren Blockzahl
            // Feinste Ebene höchstens die halbe Größe mit Blockabstand 4 → Felder in deren Blockzahl
            let fx = Int(gr[0].x + 3) / 4, fy = Int(gr[0].y + 3) / 4
            guard let r = textur(.rgba32Float, fx, fy),
                  let f0 = textur(.rgba32Float, fx, fy),
                  let f1 = textur(.rgba32Float, fx, fy) else { return false }
            rh.append(r); fe.append([f0, f1])
            guard let rp0 = textur(.rgba32Float, fx, fy), let rp1 = textur(.rgba32Float, fx, fy),
                  let vd0 = textur(.r8Unorm, fx, fy), let vd1 = textur(.r8Unorm, fx, fy) else { return false }
            rep.append([rp0, rp1]); vd.append([vd0, vd1])
        }
        var st: [MTLTexture] = [], he: [MTLTexture] = []
        for _ in 0..<2 {
            guard let s = textur(.r16Float, Int(gr[0].x), Int(gr[0].y)),
                  let hh = textur(.r16Float, Int(gr[0].x), Int(gr[0].y)) else { return false }
            st.append(s); he.append(hh)
        }
        guard let m = textur(.r16Float, Int(gr[0].x), Int(gr[0].y)),
              let wt = verfeinern ? textur(.rgba16Float, basis[0].width, basis[0].height)
                                      : textur(.rgba16Float, Int(gr[0].x), Int(gr[0].y)) else { return false }
        wahlTex = wt
        lueckeTex = textur(.rgba16Float, wt.width, wt.height)
        wahlTmp = textur(.rgba16Float, wt.width, wt.height)
        wahlKost = textur(.rgba16Float, wt.width, wt.height)
        duennA = nil; duennB = nil; duennMaske = nil
        if Zwischenbild.ds != 0 {
            duennA = device.makeBuffer(length: wt.width * wt.height * 4, options: .storageModePrivate)
            duennB = device.makeBuffer(length: wt.width * wt.height * 4, options: .storageModePrivate)
            duennMaske = textur(.r8Unorm, wt.width, wt.height)
        }
        wahlGrob = verfeinern ? textur(.rgba16Float, Int(gr[0].x), Int(gr[0].y)) : nil
        guard let ur = textur(.rg16Float, Int(gr[0].x), Int(gr[0].y)),
              let ugl = textur(.rg16Float, Int(gr[0].x), Int(gr[0].y)) else { return false }
        unsRoh = ur; unsGlatt = ugl
        var hz: [MTLTexture] = [], hb: [MTLTexture] = [], fu: [MTLTexture] = []
        for _ in 0..<2 {
            // Zustand in 8 Bit je Kanal (Stillstand-Schritte 0,06 und Kontrast 0..1 reichen) – 4K: viermal weniger Speicherverkehr
            guard let a = textur(.rgba8Unorm, w, h), let b = textur(.r8Unorm, w, h),
                  let c = textur(unter != 0 ? .rgb10a2Unorm : .rgba16Float, w, h) else { return false }
            hz.append(a); hb.append(b); fu.append(c)
        }
        guard let mv = textur(.r8Unorm, w, h), let lf = textur(.r8Unorm, w, h) else { return false }
        hudZ = hz; hudBin = hb; fuell = fu; hudMV = mv; lumaF = lf
        strichS = h > 1440 ? 2 : 1
        strichTex = Zwischenbild.ut != 0 ? textur(.r8Unorm, (w + strichS - 1) / strichS, (h + strichS - 1) / strichS) : nil
        pyramide = pyr; rgbKopie = rgb; gitter = git; erstGitter = eg; roh = rh; felder = fe
        weich = []
        for r in 0..<2 {
            guard let a = textur(.rgba32Float, fe[r][0].width, fe[r][0].height), let b = textur(.rgba32Float, fe[r][0].width, fe[r][0].height) else { return false }
            weich.append([a, b])
        }
        reparatur = rep; verdeckt = vd
        kgStatTex = []
        if Zwischenbild.kglatt != 0 {
            for r in 0..<2 { guard let t = textur(.rgba32Float, fe[r][0].width, fe[r][0].height) else { return false }; kgStatTex.append(t) }
        }
        felderRoh = []; splatEff = []; splatA = nil; splatB = nil; splatTex = nil; splatHit = nil
        if Zwischenbild.splatModus != 0 {
            let sw = Int(gr[0].x), sh = Int(gr[0].y)
            guard let ba = device.makeBuffer(length: sw * sh * 4, options: .storageModePrivate),
                  let bb = device.makeBuffer(length: sw * sh * 4, options: .storageModePrivate),
                  let st2 = textur(.rgba16Float, sw, sh), let sh2 = textur(.rgba8Unorm, sw, sh) else { return false }
            splatA = ba; splatB = bb; splatTex = st2; splatHit = sh2
            splatNah = textur(.r8Unorm, sw, sh)
            for r in 0..<2 {
                guard let a = textur(.rgba32Float, fe[r][0].width, fe[r][0].height), let b = textur(.rgba32Float, fe[r][0].width, fe[r][0].height) else { return false }
                felderRoh.append([a, b])
                guard let e = textur(.rgba32Float, fe[r][0].width, fe[r][0].height) else { return false }
                splatEff.append(e)
            }
        }
        hudStill = st; hudHeld = he; hudMaskeTex = m
        weichRoh = nil
        if Zwischenbild.weichNachlauf { guard let t = textur(.rgba16Float, w, h) else { return false }; weichRoh = t }
        weichKachel = Zwischenbild.weichNachlauf ? device.makeBuffer(length: max(4, ((w + 15) / 16) * ((h + 15) / 16) * 4), options: .storageModePrivate) : nil
        breite = w; hoehe = h
        return true
    }

    /// DS (GTA6-6): dünne Vordergrund-Strukturen aus A und B einzeln an den Zwischenbild-Ort werfen und in die Wahl setzen
    private func duennAnwenden(_ enc: MTLComputeCommandEncoder, _ wt: MTLTexture, _ phase: Float) {
        guard let ba = duennA, let bb = duennB, let dm = duennMaske, let ps = pDuennSplat, let pz = pDuennSetzen else { return }
        let la = verfeinern ? basis[(platzB + 2) % 3] : pyramide[(platzB + 2) % 3][0]
        let lb = verfeinern ? basis[platzB] : pyramide[platzB][0]
        let ab = verfeinern ? verfAbstand : (unter != 0 ? wahlAbstand : wahlAbstandFein)
        var nn = UInt32(wt.width * wt.height)
        enc.setComputePipelineState(pSplatNull)
        enc.setBuffer(ba, offset: 0, index: 0); enc.setBuffer(bb, offset: 0, index: 1)
        enc.setBytes(&nn, length: 4, index: 2)
        enc.dispatchThreads(MTLSize(width: Int(nn), height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
        var dp = DuennParamS(groesse: SIMD2(Int32(wt.width), Int32(wt.height)), bloecke: feldBloecke, block: feldBlock, t: phase,
                             skala: Float(wt.width) / Float(breite), richtung: 0, kon: Zwischenbild.dsKon, wMax: Zwischenbild.dsW,
                             gut: Zwischenbild.dsGut, marge: Zwischenbild.dsMarge, vMin: 2 * Float(hoehe) / 1080, ringe: Zwischenbild.dsRinge,
                             global: globalGueltig ? 1 : 0, fuss: Zwischenbild.dsFuss, symMax: Zwischenbild.dsSym, abstand: ab)
        enc.setBuffer(globalPuffer, offset: feldWechsel * 16 * (Zwischenbild.ebenen + 1), index: 2)
        for r in 0..<2 {
            dp.richtung = Int32(r)
            enc.setTexture(r == 0 ? la : lb, index: 0); enc.setTexture(r == 0 ? lb : la, index: 1)
            enc.setTexture(felder[r][feldWechsel], index: 2)
            enc.setBuffer(r == 0 ? ba : bb, offset: 0, index: 0)
            enc.setTexture(dm, index: 3)
            let lp = verfeinern ? basis[platzP] : pyramide[platzP][0]
            enc.setTexture(vorbildGueltig && Zwischenbild.dsP > 0 ? lp : leer, index: 4)
            dp.pGut = vorbildGueltig ? Zwischenbild.dsP : 0
            enc.setBytes(&dp, length: MemoryLayout<DuennParamS>.stride, index: 1)
            dispatch(enc, ps, wt.width, wt.height)
        }
        enc.setTexture(la, index: 0); enc.setTexture(lb, index: 1); enc.setTexture(wt, index: 2); enc.setTexture(dm, index: 3)
        enc.setBuffer(ba, offset: 0, index: 0); enc.setBuffer(bb, offset: 0, index: 1)
        enc.setBytes(&dp, length: MemoryLayout<DuennParamS>.stride, index: 2)
        dispatch(enc, pz, wt.width, wt.height)
    }

    private func dispatch(_ enc: MTLComputeCommandEncoder, _ p: MTLComputePipelineState, _ w: Int, _ h: Int, tg: Int = 16) {
        enc.setComputePipelineState(p)
        enc.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: tg, height: tg, depth: 1))
    }

    // Reihenfolge der Durchläufe einer Ebene: gröbste Ebene mit zweitem Durchgang erst beide
    // Richtungen einmal (dann globale Schätzung), sonst je Richtung alle Durchgänge
    private func durchlaeufe(zwei: Bool, grob: Bool) -> [(Int, Int)] {
        if !zwei { return [(0, 0), (0, 1)] }
        return grob ? [(0, 0), (0, 1), (1, 0), (1, 1)] : [(0, 0), (1, 0), (0, 1), (1, 1)]
    }

    /// Zusammenhängendes Feld: Schachbrett-Durchgänge (siehe Kernel feldRegeln)
    private func regeln(_ enc: MTLComputeCommandEncoder, a: MTLTexture, b: MTLTexture, feld: MTLTexture,
                        groesse: SIMD2<Int32>, bloecke: SIMD2<Int32>, schritt: Int32, skala: Float) {
        enc.setComputePipelineState(pRegeln)
        enc.setTexture(a, index: 0); enc.setTexture(b, index: 1); enc.setTexture(feld, index: 2)
        for d in 0..<(2 * Zwischenbild.regelDurchgaenge) {
            var rp = RegelParam(groesse: groesse, bloecke: bloecke, schritt: schritt, skala: skala, lambda: Zwischenbild.regelLambda,
                                kappe: Zwischenbild.regelKappe, sigma: Zwischenbild.regelSigma, paritaet: Int32(d & 1))
            enc.setBytes(&rp, length: MemoryLayout<RegelParam>.stride, index: 0)
            enc.dispatchThreads(MTLSize(width: Int(bloecke.x), height: Int(bloecke.y), depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
    }

    private func schaetzeGlobal(_ enc: MTLComputeCommandEncoder, _ f: MTLTexture, _ k: MTLTexture, _ li: Int, _ level: Int, _ basis: Int) {
        var bl = ebenenBloecke[li]
        var sk = Float(1 << (level + unter))
        var pl = Int32(level)
        enc.setComputePipelineState(pGlobal)
        enc.setTexture(f, index: 0)
        enc.setTexture(k, index: 1)
        enc.setBytes(&bl, length: MemoryLayout<SIMD2<Int32>>.stride, index: 0)
        enc.setBuffer(globalPuffer, offset: basis, index: 1)
        enc.setBytes(&sk, length: 4, index: 2)
        enc.setBytes(&pl, length: 4, index: 3)
        enc.setBuffer(stimmenPuffer, offset: basis, index: 4)
        enc.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
    }

    func neuesBild(luma: MTLTexture, rgb: MTLTexture, in cb: MTLCommandBuffer) {
        let w = luma.width, h = luma.height
        guard w >= 64, h >= 64, rgb.width == w, rgb.height == h else { return }
        if w != breite || h != hoehe { guard anlegen(w, h) else { return } }

        // Spielbild-Abstand für RU_N (nur echte, neue Bilder kommen hier an; Pausen > 0,2 s zählen nicht)
        let jetztT = ProcessInfo.processInfo.systemUptime
        if letzteBildZeit > 0 { let d = jetztT - letzteBildZeit; if d > 0.004 && d < 0.2 { bildAbstaende.append(d); if bildAbstaende.count > 9 { bildAbstaende.removeFirst() } } }
        letzteBildZeit = jetztT
        let platzA = platzB
        let neu = (platzB + 1) % 3
        let paar = hatBild
        let hn = paar ? 1 - hudPlatz[platzA] : 0   // HUD-Platz von B (A behält seinen)
        hudPlatz[neu] = hn
        let ha = hudPlatz[platzA]
        let slot = (zaehlerPlatz + 1) % Zwischenbild.zaehlerPlaetze

        // Eigene RGB-Kopie: der Aufrufer darf seine Textur für das nächste Bild wiederverwenden
        // (bei 4K im Rechenkern in 10 Bit gewandelt, sonst unverändert kopiert)
        let kopierenGPU = rgbKopie[neu].pixelFormat != rgb.pixelFormat
        guard let blit = cb.makeBlitCommandEncoder() else { return }
        if !kopierenGPU {
            blit.copy(from: rgb, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                      sourceSize: MTLSize(width: w, height: h, depth: 1),
                      to: rgbKopie[neu], destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        }
        if paar { blit.fill(buffer: zaehler, range: (slot * 16)..<(slot * 16 + 16), value: 0) }
        blit.endEncoding()

        guard let enc = cb.makeComputeCommandEncoder() else { return }
        if kopierenGPU {
            enc.setTexture(rgb, index: 0); enc.setTexture(rgbKopie[neu], index: 1)
            dispatch(enc, pKopie, w, h)
        }
        // HUD-Schutz in voller Auflösung, vor der Pyramide: Zustand → Maske → binär → HUD herausfüllen
        var quelle: MTLTexture = luma
        if hudSchutz, let mv = hudMV, let lf = lumaF {
            var erstes: Int32 = (hudVollFrisch || !paar) ? 1 : (Zwischenbild.hudWeich ? -1 : 0)
            let alt = hudZWechsel, nu = 1 - hudZWechsel
            enc.setTexture(rgbKopie[neu], index: 0)
            enc.setTexture(paar ? rgbKopie[platzA] : rgbKopie[neu], index: 1)
            enc.setTexture(hudZ[alt], index: 2); enc.setTexture(hudZ[nu], index: 3)
            enc.setBytes(&erstes, length: 4, index: 0)
            dispatch(enc, pHudZV, w, h)
            // Fadenkreuz-Zone: Quadrat 400 px bei 2160 Zeilen in der Bildmitte (PushOverlay)
            let seite = Float(400 * h) / 2160
            var mitte = !Zwischenbild.hudMitte ? SIMD4<Float>(0, 0, 0, 0) : SIMD4<Float>(Float(w) / 2 - seite / 2, Float(h) / 2 - seite / 2, Float(w) / 2 + seite / 2, Float(h) / 2 + seite / 2)
            enc.setTexture(hudZ[nu], index: 0); enc.setTexture(mv, index: 1)
            enc.setBytes(&mitte, length: 16, index: 0)
            dispatch(enc, pHudMV, w, h)
            // Verbreitern nur im Messstand (HUD_V „g1“): wächst sonst in bewegte Nachbarn hinein → Doppelkonturen
            var wachsen = Int32(Zwischenbild.hudV.contains("g1") ? max(1, min(4, Int((3.0 * Double(h) / 2160).rounded()))) : 0)
            let strichAn = paar && pStrich != nil && strichTex != nil
            if strichAn, let ps = pStrich, let st = strichTex {
                var sp = (Int32(max(1, (Zwischenbild.utD * Float(h) / 1080).rounded())), Zwischenbild.utStill, Zwischenbild.utK0, Zwischenbild.utK1, Int32(strichS))
                enc.setTexture(rgbKopie[neu], index: 0); enc.setTexture(rgbKopie[platzA], index: 1); enc.setTexture(st, index: 2)
                enc.setTexture(luma, index: 3)
                enc.setBytes(&sp, length: 20, index: 0)
                dispatch(enc, ps, st.width, st.height)
            }
            var bp = (wachsen, Int32(Zwischenbild.hudZonen ? 1 : 0), Int32(max(1, 2 * h / 2160)), Int32(strichAn ? 1 : 0),
                      Float(Zwischenbild.ut == 2 ? 1.0 : 0.4), Zwischenbild.utRand, Int32(strichS))
            enc.setTexture(mv, index: 0); enc.setTexture(hudBin[hn], index: 1)
            enc.setTexture(rgbKopie[neu], index: 2); enc.setTexture(paar ? rgbKopie[platzA] : rgbKopie[neu], index: 3)
            enc.setTexture(strichAn ? strichTex! : mv, index: 4)
            enc.setBytes(&bp, length: 28, index: 0)
            dispatch(enc, pHudBin, w, h)
            var reich = Int32(max(4, min(32, Int((24.0 * Double(h) / 2160).rounded()))))
            enc.setTexture(rgbKopie[neu], index: 0); enc.setTexture(luma, index: 1); enc.setTexture(hudBin[hn], index: 2)
            enc.setTexture(fuell[hn], index: 3); enc.setTexture(lf, index: 4)
            enc.setBytes(&reich, length: 4, index: 0)
            dispatch(enc, pHudFuell, w, h)
            hudZWechsel = nu
            hudBilder = erstes != 1 ? hudBilder + 1 : 1
            hudVollFrisch = false
            if Zwischenbild.hudFuellBewegung { quelle = lf }
        } else { hudBilder = 0 }
        // Pyramide halb → viertel → achtel
        if unter != 0 {
            let b = basis[neu]
            enc.setTexture(quelle, index: 0); enc.setTexture(b, index: 1)
            dispatch(enc, pHalb, b.width, b.height)
            quelle = b
        }
        for l in 0..<Zwischenbild.ebenen {
            let z = pyramide[neu][l]
            enc.setTexture(quelle, index: 0); enc.setTexture(z, index: 1)
            dispatch(enc, pHalb, z.width, z.height)
            quelle = z
        }
        // HUD-freie Kopie von A mit der Maske von B neu (beide Seiten des Paars mit derselben Maske)
        if hudSchutz && paar && hudBilder >= 2, let lf = lumaF {
            var reich = Int32(max(4, min(32, Int((24.0 * Double(h) / 2160).rounded()))))
            enc.setTexture(rgbKopie[platzA], index: 0); enc.setTexture(luma, index: 1); enc.setTexture(hudBin[hn], index: 2)
            enc.setTexture(fuell[ha], index: 3); enc.setTexture(lf, index: 4)
            enc.setBytes(&reich, length: 4, index: 0)
            dispatch(enc, pHudFuell, w, h)
        }

        var neuesFeld = false
        var n: UInt32 = 0
        if paar {
            // Qualität nur an der Paargrenze wechseln: andere Blockgröße → altes Feld nicht als Vorhersage, vorige Felder ungültig
            let qJetzt = (qualitaet <= 0 || laufStufe >= 1) ? 0 : 1
            if qJetzt != qPaar { qPaar = qJetzt; vorigGueltig = false; felderSeitReset = 0 }
            let feinste = qPaar <= 0 ? 2 : 1
            let groebste = Zwischenbild.ebenen
            let wechsel = 1 - feldWechsel
            let sf = Int32(schrittFein)
            let gf = ebenenGroesse[feinste - 1]
            let bloeckeFein = SIMD2<Int32>((gf.x + sf - 1) / sf, (gf.y + sf - 1) / sf)
            n = UInt32(bloeckeFein.x) * UInt32(bloeckeFein.y)
            let globalBasis = wechsel * 16 * (Zwischenbild.ebenen + 1)
            var globalDa = false
            // GTA6-10: Zeitvorhersage aus dem vorigen Paar (P→A); nach Szenenschnitt im vorigen Paar zurückgesetzt
            sperre.lock(); let schnittVorher = _szenenwechsel; sperre.unlock()
            let zeitOk = Zwischenbild.zeitModus != 0 && vorigGueltig && felderSeitReset >= 1 && !(Zwischenbild.zeitSchnitt && schnittVorher)
            let zeitAltOk = zeitOk && felderSeitReset >= 2
            let gVorOk = Zwischenbild.zeitGlobal && vorigGueltig && globalGueltig && !(Zwischenbild.zeitSchnitt && schnittVorher)
            let globalBasisVor = feldWechsel * 16 * (Zwischenbild.ebenen + 1)
            // Ebene für Ebene beide Richtungen, danach die globale Bewegung aus beiden zusammen
            for level in stride(from: groebste, through: feinste, by: -1) {
                let li = level - 1
                let istFein = level == feinste, istGrob = level == groebste
                let zwei = istGrob ? (globaleBewegung && grobZweimal) : (zweiterDurchgang >> li) & 1 != 0
                let bloeckeHier = istFein ? bloeckeFein : ebenenBloecke[li]
                for (d, richtung) in durchlaeufe(zwei: zwei, grob: istGrob) {
                    let (pa, pb) = richtung == 0 ? (platzA, neu) : (neu, platzA)
                    if istGrob && d == 1 && richtung == 0 { schaetzeGlobal(enc, erstGitter[0][li], erstGitter[1][li], li, level, globalBasis) }
                    do {
                        let letzter = d == (zwei ? 1 : 0)
                        var pr = BewegungParam(
                            groesse: ebenenGroesse[li], bloecke: bloeckeHier,
                            elternBloecke: istGrob ? SIMD2(1, 1) : ebenenBloecke[li + 1],
                            vorigBloecke: vorigGueltig ? feldBloecke : SIMD2(1, 1),
                            vorigBlock: feldBlock, skala: Float(1 << (level + unter)), lambda: istGrob ? glaetteGrob : glaette,
                            bereich: bereich, groebste: istGrob ? 1 : 0, feinste: istFein && letzter ? 1 : 0,
                            vorigGueltig: vorigGueltig ? 1 : 0, durchgang: Int32(d), schritt: istFein ? sf : 8,
                            globalPlatz: istGrob ? (d == 1 ? Int32(level) : -1) : (globalDa && globaleBewegung ? Int32(level + 1) : -1),
                            vorz: richtung == 0 ? 1 : -1, lambdaGlobal: glaetteGlobal)
                        if zeitOk {
                            pr.zeit = Zwischenbild.zeitModus; pr.zeitRueck = Int32(richtung); pr.zeitAlt = zeitAltOk ? 1 : 0
                        }
                        if gVorOk {
                            // vorige Kamera: auf der gröbsten Ebene im ersten Durchgang, sonst neben der aktuellen globalen Bewegung
                            pr.gVorPlatz = istGrob ? (d == 0 ? Int32(level) : -1) : pr.globalPlatz
                        }
                        enc.setTexture(pyramide[pa][li], index: 0)
                        enc.setTexture(pyramide[pb][li], index: 1)
                        enc.setTexture(istGrob ? leer : gitter[richtung][li + 1], index: 2)
                        enc.setTexture(vorigGueltig ? felder[richtung][feldWechsel] : leer, index: 3)
                        let ziel = !letzter ? erstGitter[richtung][li] : (istFein ? roh[richtung] : gitter[richtung][li])
                        enc.setTexture(ziel, index: 4)
                        enc.setTexture(d == 1 ? erstGitter[richtung][li] : leer, index: 5)
                        enc.setTexture(zeitOk ? felder[1][feldWechsel] : leer, index: 6)
                        enc.setTexture(zeitAltOk ? felder[1][wechsel] : leer, index: 7)
                        enc.setBytes(&pr, length: MemoryLayout<BewegungParam>.stride, index: 0)
                        enc.setBuffer(globalPuffer, offset: globalBasis, index: 1)
                        enc.setBuffer(globalPuffer, offset: globalBasisVor, index: 2)
                        if istGrob {
                            enc.setComputePipelineState(pGrob)
                            enc.dispatchThreadgroups(MTLSize(width: Int(ebenenBloecke[li].x), height: Int(ebenenBloecke[li].y), depth: 1),
                                                     threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
                        } else {
                            enc.setComputePipelineState(pBewegung)
                            enc.dispatchThreads(MTLSize(width: Int(bloeckeHier.x) * 32, height: Int(bloeckeHier.y), depth: 1),
                                                threadsPerThreadgroup: MTLSize(width: 32, height: 4, depth: 1))
                        }
                    }
                }
                // Zusammenhängendes Feld auf dieser Ebene (die feinste kommt nach dem Median dran)
                if !istFein && Zwischenbild.regelDurchgaenge > 0 && level <= Zwischenbild.regelGrobBis {
                    for richtung in 0..<2 {
                        let (pa, pb) = richtung == 0 ? (platzA, neu) : (neu, platzA)
                        regeln(enc, a: pyramide[pa][li], b: pyramide[pb][li], feld: gitter[richtung][li],
                               groesse: ebenenGroesse[li], bloecke: ebenenBloecke[li], schritt: 8, skala: 1)
                    }
                }
                if !istFein && globaleBewegung && level >= globalBisEbene {
                    schaetzeGlobal(enc, gitter[0][li], gitter[1][li], li, level, globalBasis)
                    globalDa = true
                }
            }
            let kgAn = Zwischenbild.kglatt != 0 && laufStufe < 5 && kgStatTex.count == 2
            for richtung in 0..<2 {
                var bl = bloeckeFein
                let pm = kgAn && Zwischenbild.kgVM ? pVMedian! : pMedian
                enc.setComputePipelineState(pm)
                enc.setTexture(roh[richtung], index: 0)
                enc.setTexture(felder[richtung][wechsel], index: 1)
                enc.setBytes(&bl, length: MemoryLayout<SIMD2<Int32>>.stride, index: 0)
                enc.setBuffer(zaehler, offset: slot * 16 + richtung * 4, index: 1)
                dispatch(enc, pm, Int(bl.x), Int(bl.y), tg: 8)
            }
            // KGLATT: Perioden-Regelung (Ping-Pong über den Reparatur-Speicher, der erst danach gebraucht wird)
            if kgAn && reparatur.count == 2 && globalDa {
                let li = feinste - 1
                let n = Zwischenbild.kgN
                var kps: [KgParam] = []
                for richtung in 0..<2 {
                    let pa = richtung == 0 ? platzA : neu
                    var kp = KgParam(bloecke: bloeckeFein, groesse: ebenenGroesse[li], schritt: sf, skala: Float(1 << (feinste + unter)),
                                     vz: richtung == 0 ? 1 : -1)
                    kp.blockVoll = Float(schrittFein << (feinste + unter))
                    kp.gMin = Zwischenbild.kgGMin * Float(hoehe) / 1080
                    kps.append(kp)
                    enc.setBytes(&kp, length: MemoryLayout<KgParam>.stride, index: 0)
                    enc.setTexture(pyramide[pa][li], index: 0); enc.setTexture(kgStatTex[richtung], index: 1)
                    dispatch(enc, pKgStat!, Int(bloeckeFein.x), Int(bloeckeFein.y), tg: 8)
                }
                enc.setBuffer(globalPuffer, offset: globalBasis, index: 1)
                // je Durchgang erst vorwärts (Gegenprobe gegen das bisherige Rückwärtsfeld), dann rückwärts gegen das neue Vorwärtsfeld
                func stand(_ r: Int, _ d: Int) -> MTLTexture { d < 0 ? felder[r][wechsel] : reparatur[r][d % 2] }
                for d in 0..<n {
                    for richtung in 0..<2 {
                        let (pa, pb) = richtung == 0 ? (platzA, neu) : (neu, platzA)
                        var kp = kps[richtung]
                        enc.setBytes(&kp, length: MemoryLayout<KgParam>.stride, index: 0)
                        enc.setTexture(kgStatTex[richtung], index: 2)
                        enc.setTexture(pyramide[pa][li], index: 3); enc.setTexture(pyramide[pb][li], index: 4)
                        enc.setTexture(stand(richtung, d - 1), index: 0)
                        enc.setTexture(reparatur[richtung][d % 2], index: 1)
                        enc.setTexture(richtung == 0 ? stand(1, d - 1) : stand(0, d), index: 5)
                        dispatch(enc, pKgRegel!, Int(bloeckeFein.x), Int(bloeckeFein.y), tg: 8)
                    }
                }
                for richtung in 0..<2 where n > 0 {
                    enc.setTexture(reparatur[richtung][(n - 1) % 2], index: 0); enc.setTexture(felder[richtung][wechsel], index: 1)
                    dispatch(enc, pFeldKopie, Int(bloeckeFein.x), Int(bloeckeFein.y), tg: 8)
                }
            }
            // Splat: Felder nach dem Median, vor Regeln/Reparatur sichern (deren Ersatzvektoren sollen nicht mitgeworfen werden)
            if felderRoh.count == 2 {
                for richtung in 0..<2 {
                    enc.setTexture(felder[richtung][wechsel], index: 0); enc.setTexture(felderRoh[richtung][wechsel], index: 1)
                    dispatch(enc, pFeldKopie, Int(bloeckeFein.x), Int(bloeckeFein.y), tg: 8)
                }
            }
            // Zusammenhängendes Feld auf der feinsten Ebene (vor der Reparatur: die Reparatur entscheidet zuletzt)
            if Zwischenbild.regelDurchgaenge > 0 {
                for richtung in 0..<2 {
                    let (pa, pb) = richtung == 0 ? (platzA, neu) : (neu, platzA)
                    regeln(enc, a: pyramide[pa][feinste - 1], b: pyramide[pb][feinste - 1], feld: felder[richtung][wechsel],
                           groesse: ebenenGroesse[feinste - 1], bloecke: bloeckeFein, schritt: sf, skala: Float(1 << (feinste + unter)))
                }
            }
            // Feld-Reparatur: Gegenprobe beider Felder, dann zurück in die Felder
            if Zwischenbild.feldReparatur && reparatur.count == 2 {
                let blk = Float(schrittFein << (feinste + unter))
                let n = max(1, Zwischenbild.reparaturDurchgaenge)
                for richtung in 0..<2 {
                    for d in 0..<n {
                        var rp = ReparaturParam(bloecke: bloeckeFein, block: blk, vorz: richtung == 0 ? 1 : -1,
                                                tolAbs: blk * 0.5, tolRel: 0.15, globalAn: globalDa ? 1 : 0, durchgang: Int32(d))
                        enc.setTexture(d == 0 ? felder[richtung][wechsel] : reparatur[richtung][(d - 1) % 2], index: 0)
                        enc.setTexture(felder[1 - richtung][wechsel], index: 1)   // Gegenprobe immer gegen das ungeänderte Feld
                        enc.setTexture(reparatur[richtung][d % 2], index: 2)
                        enc.setTexture(verdeckt[richtung][d % 2], index: 3)
                        enc.setTexture(verdeckt[richtung][(d + 1) % 2], index: 4)
                        enc.setBytes(&rp, length: MemoryLayout<ReparaturParam>.stride, index: 0)
                        enc.setBuffer(globalPuffer, offset: globalBasis, index: 1)
                        dispatch(enc, pReparatur, Int(bloeckeFein.x), Int(bloeckeFein.y), tg: 8)
                    }
                }
                for richtung in 0..<2 {
                    enc.setTexture(reparatur[richtung][(n - 1) % 2], index: 0); enc.setTexture(felder[richtung][wechsel], index: 1)
                    dispatch(enc, pFeldKopie, Int(bloeckeFein.x), Int(bloeckeFein.y), tg: 8)
                }
            }
            globalGueltig = globalDa
            feldWechsel = wechsel
            feldBloecke = bloeckeFein
            feldBlock = Float(schrittFein << (feinste + unter))
            vorigGueltig = true
            neuesFeld = true
            felderSeitReset += 1
        }

        // HUD-Schutz auf der halben Größe: Zustand fortschreiben, dann Maske
        if Zwischenbild.sprungSperre {
            let erstesBild = hudFrisch || !paar
            var erstes: Int32 = erstesBild ? 1 : 0
            let alt = hudWechsel, nu = 1 - hudWechsel
            let g = ebenenGroesse[0]
            enc.setTexture(pyramide[neu][0], index: 0)
            enc.setTexture(paar ? pyramide[platzA][0] : pyramide[neu][0], index: 1)
            enc.setTexture(hudStill[alt], index: 2); enc.setTexture(hudHeld[alt], index: 3)
            enc.setTexture(hudStill[nu], index: 4); enc.setTexture(hudHeld[nu], index: 5)
            enc.setBytes(&erstes, length: 4, index: 0)
            dispatch(enc, pHudZustand, Int(g.x), Int(g.y))
            hudWechsel = nu
            hudFrisch = false
        }
        // Sprung-Anteil dieses Paars zählen (blockweise, ohne Rücklesen)
        if Zwischenbild.sprungSperre && hudStill.count == 2 && paar && felderSeitReset >= 1 {
            enc.setBuffer(sprungZ, offset: 0, index: 0)
            enc.setComputePipelineState(pSprungNull)
            enc.dispatchThreads(MTLSize(width: 2, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 2, height: 1, depth: 1))
            var zp = (feldBloecke, feldBlock, Zwischenbild.spAb, Zwischenbild.spBis, Zwischenbild.spMinAb, Zwischenbild.spMinBis,
                      Zwischenbild.spVAb, Zwischenbild.spVBis, Int32(felderSeitReset >= 2 ? 1 : 0))
            enc.setTexture(felder[0][feldWechsel], index: 0)
            enc.setTexture(felderSeitReset >= 2 ? felder[1][1 - feldWechsel] : leer, index: 1)
            enc.setTexture(hudStill[1 - hudWechsel], index: 2)
            enc.setBytes(&zp, length: MemoryLayout.size(ofValue: zp), index: 1)
            dispatch(enc, pSprungZaehl, Int(feldBloecke.x), Int(feldBloecke.y))
        }
        enc.endEncoding()

        if neuesFeld {
            zaehlerPlatz = slot
            // Readback nur für die Anzeige nach außen; der Kernel liest den Zähler selbst
            let z = zaehler, grenze = Float(n) * schnittAnteil
            sperre.lock(); let gen = generation; sperre.unlock()
            cb.addCompletedHandler { [weak self] _ in
                let p = z.contents().advanced(by: slot * 16).assumingMemoryBound(to: UInt32.self)
                let schnitt = Float(p[0]) > grenze || Float(p[1]) > grenze
                guard let self else { return }
                self.sperre.lock()
                if gen == self.generation { self._szenenwechsel = schnitt }
                self.sperre.unlock()
            }
        }
        platzB = neu
        bilderSeitReset += 1
        hatBild = true
        paarBereit = paar
        fremdGesetzt = false
        paarZaehler += 1
        neuT = CACurrentMediaTime()
        // HALO je Paar gleich hier (gleiche Daten wie beim ersten Zwischenbild), nicht im Darstellungs-Befehlspuffer
        if Zwischenbild.haloVorab && Zwischenbild.halo != 0 && laufStufe < 4 && paarBereit && felder.count == 2 { haloVorbereiten(cb) }
    }

    /// Fensterkosten + Widerspruch (w, volle Pixel) des zuletzt gerechneten Zwischenbilds – für „Kombiniert“
    /// Prüfstand: gewählte Vektoren (Vorwärts xy, Rückwärts zw; volle Pixel) des letzten Zwischenbilds
    func wahlZumPruefen() -> MTLTexture? { wahlTex }
    func widerspruchKarte() -> MTLTexture? { paarBereit && Zwischenbild.vektorGlaetten ? wahlKost : nil }

    /// Fremdes Bewegungsfeld (Apple VTOpticalFlow) statt der eigenen Blocksuche für das aktuelle Paar übernehmen.
    /// `vorwaerts`: Fluss A→B (an A), `rueckwaerts`: Fluss B→A (an B), beide rg16Float in Fluss-Pixeln;
    /// `skala` = volle Pixel je Fluss-Pixel (4K-Bild, 1080p-Fluss → 2). Nach neuesBild(B) im selben Befehlspuffer aufrufen.
    /// `skala` = volle Pixel je Rasterpunkt des Flusses (Abtastung), `wert` = volle Pixel je Fluss-Einheit
    private(set) var fremdGesetzt = false
    /// Apple-Verfahren: neues Paar da, Apples Bewegung dafür noch nicht (ohne Sperre gelesen – nur ein Hinweis)
    var wartetAufFremd: Bool { Zwischenbild.eineBewegung && paarBereit && !fremdGesetzt }
    private var mitFremd = 0, ohneFremd = 0
    private var neuT = 0.0, fremdDt: [Double] = [], zeichnDt: [Double] = []
    private var letzteFremd = 0.025
    /// Apple: wie viel früher (s) das Zwischenbild gezeichnet wird, als Apples Bewegung da ist (positiv = zu früh), geglättet
    private(set) var appleFehlt = 0.0
    func fremdesFeld(vorwaerts: MTLTexture, rueckwaerts: MTLTexture, skala: Float, wert: Float, vorz: Float = 1, in cb: MTLCommandBuffer) {
        guard paarBereit, felder.count == 2, reparatur.count == 2, let enc = cb.makeComputeCommandEncoder() else { return }
        fremdGesetzt = true
        haloFuerPaar = -1
        letzteFremd = CACurrentMediaTime() - neuT
        fremdDt.append(letzteFremd)
        for richtung in 0..<2 {
            var fp = FremdParam(bloecke: feldBloecke, block: feldBlock, skala: skala, vorz: vorz, wert: wert)
            // über den Reparatur-Speicher, dann zurück (lesen und schreiben im selben Feld geht nicht)
            enc.setComputePipelineState(pFremd)
            enc.setTexture(richtung == 0 ? vorwaerts : rueckwaerts, index: 0)
            enc.setTexture(felder[richtung][feldWechsel], index: 1)
            enc.setTexture(reparatur[richtung][0], index: 2)
            enc.setBytes(&fp, length: MemoryLayout<FremdParam>.stride, index: 0)
            enc.dispatchThreads(MTLSize(width: Int(feldBloecke.x), height: Int(feldBloecke.y), depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            enc.setComputePipelineState(pFeldKopie)
            enc.setTexture(reparatur[richtung][0], index: 0); enc.setTexture(felder[richtung][feldWechsel], index: 1)
            enc.dispatchThreads(MTLSize(width: Int(feldBloecke.x), height: Int(feldBloecke.y), depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        enc.endEncoding()
    }

    private var welligAktiv: Bool { Zwischenbild.wellig && Zwischenbild.eineBewegung && !fremdGesetzt && weich.count == 2 && Zwischenbild.wDurch >= 1 }
    private var weichFuerPaar = -1, paarZaehler = 0
    private var haloFuerPaar = -1, haloRelTex: [MTLTexture] = [], haloNeuTex: [MTLTexture] = [], pHaloRel: MTLComputePipelineState!, pHaloNeu: MTLComputePipelineState!
    private var haloSchichtTex: MTLTexture?, pHaloSchicht: MTLComputePipelineState?
    private var pHaloNeuSimd: MTLComputePipelineState?
    /// HALO-Vorbereitung je Paar gleich in neuesBild (HALO_VORAB=0: wie bisher im ersten Zwischenbild), SIMD-Fassung (HALO_SIMD=0: alt)
    static let haloVorab = (ProcessInfo.processInfo.environment["HALO_VORAB"] ?? "1") != "0"
    static let haloSimd = (ProcessInfo.processInfo.environment["HALO_SIMD"] ?? "1") != "0"


    /// HALO-Vorbereitung je Paar: Blöcke neu prüfen (haloNeu) und Verlässlichkeit per Gegenprobe (haloRel)
    private func haloVorbereiten(_ cb: MTLCommandBuffer) {
        guard let enc = cb.makeComputeCommandEncoder() else { return }
            haloFuerPaar = paarZaehler
            let fw = felder[0][feldWechsel].width, fh = felder[0][feldWechsel].height
            if haloRelTex.count != 2 || haloRelTex[0].width != fw || haloRelTex[0].height != fh {
                haloRelTex = (0..<2).compactMap { _ in textur(.rgba32Float, fw, fh) }
                haloSchichtTex = textur(.rgba32Float, fw, fh)
                haloNeuTex = (0..<2).compactMap { _ in textur(.rgba32Float, fw, fh) }
            }
            if haloRelTex.count == 2 && haloNeuTex.count == 2 {
                let li = qPaar <= 0 ? 1 : 0
                let platzA = (platzB + 2) % 3
                let simd = Zwischenbild.haloSimd && pHaloNeuSimd != nil
                enc.setComputePipelineState(simd ? pHaloNeuSimd! : pHaloNeu)
                for r in 0..<2 {
                    var np = HaloNeuParam(bloecke: feldBloecke, groesse: ebenenGroesse[li], schritt: Int32(schrittFein),
                                          skala: Float(1 << (li + 1 + unter)), vz: r == 0 ? 1 : -1)
                    enc.setTexture(felder[r][feldWechsel], index: 0)
                    enc.setTexture(pyramide[r == 0 ? platzA : platzB][li], index: 1)
                    enc.setTexture(pyramide[r == 0 ? platzB : platzA][li], index: 2)
                    enc.setTexture(haloNeuTex[r], index: 3)
                    enc.setBytes(&np, length: MemoryLayout<HaloNeuParam>.stride, index: 0)
                    if simd {
                        enc.dispatchThreadgroups(MTLSize(width: Int(feldBloecke.x), height: Int(feldBloecke.y), depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
                    } else {
                        enc.dispatchThreads(MTLSize(width: Int(feldBloecke.x), height: Int(feldBloecke.y), depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                    }
                }
                enc.setComputePipelineState(pHaloRel)
                for r in 0..<2 {
                    var hp = HaloRelParam(bloecke: feldBloecke, block: feldBlock, vz: r == 0 ? 1 : -1, tol: Zwischenbild.haloTol)
                    enc.setTexture(haloNeuTex[r], index: 0); enc.setTexture(haloNeuTex[1 - r], index: 1)
                    enc.setTexture(haloRelTex[r], index: 2)
                    enc.setBytes(&hp, length: MemoryLayout<HaloRelParam>.stride, index: 0)
                    enc.dispatchThreads(MTLSize(width: Int(feldBloecke.x), height: Int(feldBloecke.y), depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                }
                if let hs = haloSchichtTex, let ps = pHaloSchicht {
                    var sp = SchichtParamS(bloecke: feldBloecke, tol0: Zwischenbild.haloTol)
                    enc.setComputePipelineState(ps)
                    enc.setTexture(haloRelTex[0], index: 0); enc.setTexture(haloRelTex[1], index: 1); enc.setTexture(hs, index: 2)
                    enc.setBytes(&sp, length: MemoryLayout<SchichtParamS>.stride, index: 0)
                    enc.dispatchThreads(MTLSize(width: Int(feldBloecke.x), height: Int(feldBloecke.y), depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                }
            }
            enc.endEncoding()
    }

    func zwischenbild(phase t: Float, ziel: MTLTexture, in cb: MTLCommandBuffer) {
        guard hatBild, ziel.width == breite, ziel.height == hoehe else { return }
        // wellig: Felder des Paars einmal glätten (Gauß, wDurch Durchgänge, abwechselnd in weich[r][0/1])
        if welligAktiv && paarBereit && weichFuerPaar != paarZaehler, let enc = cb.makeComputeCommandEncoder() {
            weichFuerPaar = paarZaehler
            var wp = WeichParamS(bloecke: feldBloecke, rad: Zwischenbild.wRad, sigma: Zwischenbild.wSigma, robust: Zwischenbild.wRobust)
            enc.setComputePipelineState(pWeich)
            enc.setBytes(&wp, length: MemoryLayout<WeichParamS>.stride, index: 0)
            for r in 0..<2 {
                for d in 0..<Zwischenbild.wDurch {
                    enc.setTexture(d == 0 ? felder[r][feldWechsel] : weich[r][(d - 1) % 2], index: 0)
                    enc.setTexture(weich[r][d % 2], index: 1)
                    enc.dispatchThreads(MTLSize(width: Int(feldBloecke.x), height: Int(feldBloecke.y), depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                }
            }
            enc.endEncoding()
        }
        if Zwischenbild.halo != 0 && laufStufe < 4 && paarBereit && haloFuerPaar != paarZaehler, felder.count == 2 { haloVorbereiten(cb) }
        // Halo-Vorbereitung gilt je Paar: wurde sie für dieses Paar (Lastregler-Stufe ≥ 3) ausgelassen, nicht mit alten Blöcken mischen
        let haloAn = Zwischenbild.halo != 0 && laufStufe < 4 && paarBereit && haloRelTex.count == 2 && haloFuerPaar == paarZaehler
        if Zwischenbild.eineBewegung {
            if fremdGesetzt { mitFremd += 1 } else { ohneFremd += 1 }
            let d = CACurrentMediaTime() - neuT
            zeichnDt.append(d)
            // Ziel: 3 ms nach Apples Bewegung zeichnen (die des vorigen Paars als Schätzung, wenn diese noch fehlt)
            let soll = (fremdGesetzt ? (fremdDt.last ?? letzteFremd) : max(letzteFremd, d + 0.002)) + 0.003
            appleFehlt = appleFehlt * 0.8 + (soll - d) * 0.2
            if mitFremd + ohneFremd >= 1800 {
                let f = fremdDt.sorted(), z = zeichnDt.sorted()
                protokoll("Apple-Bewegung: \(mitFremd) Zwischenbilder mit Apples Bewegung, \(ohneFremd) noch ohne (zu früh); ab neuem Bild: Bewegung da Median \(f.isEmpty ? -1 : Int(f[f.count / 2] * 1000)) ms (\(f.count)×), gezeichnet Median \(Int(z[z.count / 2] * 1000)) ms, min \(Int(z[0] * 1000)), max \(Int(z[z.count - 1] * 1000))")
                mitFremd = 0; ohneFremd = 0; fremdDt = []; zeichnDt = []
            }
        }
        let rueck = Zwischenbild.rueckfall && paarBereit && unsGlatt != nil
        guard let enc = cb.makeComputeCommandEncoder() else { return }
        if rueck {
            enc.setComputePipelineState(pNull)
            enc.setBuffer(summe, offset: 0, index: 0)
            enc.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        }
        let platzA = paarBereit ? (platzB + 2) % 3 : platzB
        let a = rgbKopie[platzA], b = rgbKopie[platzB]
        let hudAn = hudSchutz && hudBilder >= 2 && fuell.count == 2
        let karteR = Float(2 * hoehe) / 2160   // 2 px wie PushFPS (breiter mischt bewegte Welt um die Karte ein)
        let phase = t.isFinite ? min(max(t, 0), 1) : 0
        var pr = ZwischenParam(
            groesse: SIMD2(Float(breite), Float(hoehe)), bloecke: paarBereit ? feldBloecke : SIMD2(1, 1),
            block: feldBlock, t: phase,
            hud: hudAn ? 1 : 0,
            // ohne Paar: neuestes echtes Bild zeigen
            zeige: paarBereit ? -1 : 1,
            n: UInt32(feldBloecke.x) * UInt32(feldBloecke.y), anteil: schnittAnteil,
            global: paarBereit && globalGueltig ? 1 : 0,
            einseitig: einseitig, einAb: einAb, einBis: einBis, gewK: gewK, gewPot: gewPot,
            rueck: rueck ? 1 : 0, bildAb: Zwischenbild.bildAb, bildBis: Zwischenbild.bildBis,
            zellen: Float(ebenenGroesse.first.map { Int($0.x) * Int($0.y) } ?? 1),
            diag: Zwischenbild.diagnoseMaske ? 1 : 0,
            ghAb: Zwischenbild.ghAb, ghBis: Zwischenbild.ghBis, ghArt: Zwischenbild.ghArt,
            spAn: Zwischenbild.sprungSperre && hudStill.count == 2 && !hudFrisch ? 1 : 0,
            spAb: Zwischenbild.spAb, spBis: Zwischenbild.spBis, spMinAb: Zwischenbild.spMinAb, spMinBis: Zwischenbild.spMinBis,
            spVAb: Zwischenbild.spVAb, spVBis: Zwischenbild.spVBis, spVorig: felderSeitReset >= 2 ? 1 : 0, spHart: Zwischenbild.spHart ? 1 : 0,
            spAntAb: Zwischenbild.spAntAb, spAntBis: Zwischenbild.spAntBis, validW: Zwischenbild.validW,
            ekomp: paarBereit ? 1 : 0, spGate: Zwischenbild.spGate,
            karteX0: Float(breite) * 0.012, karteY0: Float(hoehe) * 0.72,
            karteX1: Float(breite) * 0.012 + Float(breite) * 0.19, karteY1: Float(hoehe) * 0.98,
            karteRand: max(2, karteR), karteAn: paarBereit ? Int32(minikarte) : 0,
            hudFuell: hudAn && Zwischenbild.hudFuellen ? 1 : 0,
            lueckeAn: paarBereit && Zwischenbild.luecke && lueckeTex != nil ? 1 : 0,
            randAlle: paarBereit && Zwischenbild.randAlle ? 1 : 0)
        pr.vnV = Zwischenbild.vorneV * Float(hoehe) / 1080
        // Splat nur im genauen Modus (mit „wellig“ bringt er Flecken/Treppen auf Lamellen, Prüfstand 25.11.)
        let splatAn = laufStufe < 3 && paarBereit && !fremdGesetzt && !Zwischenbild.eineBewegung && felderRoh.count == 2 && splatA != nil
        if splatAn, let ba = splatA, let bb = splatB, let st2 = splatTex, let sh2 = splatHit {
            // Splat je Zwischenbild (t ändert sich): Puffer nullen → beide Felder werfen → auflösen
            let g = ebenenGroesse[0]
            var nn = UInt32(Int(g.x) * Int(g.y))
            enc.setComputePipelineState(pSplatNull)
            enc.setBuffer(ba, offset: 0, index: 0); enc.setBuffer(bb, offset: 0, index: 1)
            enc.setBytes(&nn, length: 4, index: 2)
            enc.dispatchThreads(MTLSize(width: Int(nn), height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
            var sp = SplatParam(bloecke: feldBloecke, groesse: g, block: feldBlock, t: phase, skala: Float(g.x) / Float(breite),
                                R: Zwischenbild.splatR, richtung: 0, global: globalGueltig ? 1 : 0, asym: Zwischenbild.splatAsym,
                                nullAb: Zwischenbild.splatNullAb, konAbs: Zwischenbild.splatKon * feldBlock, konRel: Zwischenbild.splatKonRel,
                                nachbar: Zwischenbild.splatNachbar, fuss: max(Zwischenbild.splatFuss, Int32((feldBlock * Float(g.x) / Float(breite) / 2).rounded(.up))), dil: Zwischenbild.splatDil, norm: Zwischenbild.splatNorm,
                                nahR: Zwischenbild.eineBewegung && Zwischenbild.splatEin == 4 ? Int32((Zwischenbild.splatNahR * Float(g.x) / Float(breite)).rounded()) : 0)
            let gOff = feldWechsel * 16 * (Zwischenbild.ebenen + 1)
            for r in 0..<2 {
                sp.richtung = Int32(r)
                enc.setTexture(felderRoh[r][feldWechsel], index: 0)
                enc.setTexture(felderRoh[1 - r][feldWechsel], index: 1)
                enc.setTexture(splatEff[r], index: 2)
                enc.setBuffer(r == 0 ? ba : bb, offset: 0, index: 0)
                enc.setBytes(&sp, length: MemoryLayout<SplatParam>.stride, index: 1)
                enc.setBuffer(globalPuffer, offset: gOff, index: 2)
                dispatch(enc, pSplatFeld, Int(feldBloecke.x), Int(feldBloecke.y), tg: 8)
            }
            enc.setTexture(splatEff[0], index: 0); enc.setTexture(splatEff[1], index: 1)
            enc.setTexture(st2, index: 2); enc.setTexture(sh2, index: 3); enc.setTexture(splatNah ?? leer, index: 4)
            enc.setBuffer(ba, offset: 0, index: 0); enc.setBuffer(bb, offset: 0, index: 1)
            enc.setBytes(&sp, length: MemoryLayout<SplatParam>.stride, index: 2)
            enc.setBuffer(globalPuffer, offset: gOff, index: 3)
            dispatch(enc, pSplatAufl, Int(g.x), Int(g.y))
        }
        if paarBereit, let wt = wahlTex {
            let g = ebenenGroesse[0]
            var wp = WahlParam(groesse: SIMD2(Float(g.x), Float(g.y)), bloecke: feldBloecke, block: feldBlock,
                               t: phase, lambda: wahlLambda / Float(1 << unter), abstand: unter != 0 ? wahlAbstand : wahlAbstandFein,
                               radius: wahlRadius, schrittB: wahlSchritt,
                               global: globalGueltig ? 1 : 0,
                               kostenAb: Zwischenbild.kostenAb, kostenBis: Zwischenbild.kostenBis,
                               inkAb: Zwischenbild.inkAb, inkBis: Zwischenbild.inkBis, inkRel: Zwischenbild.inkRel,
                               erklAb: Zwischenbild.erklAb, erklBis: Zwischenbild.erklBis,
                               g2Ab: Zwischenbild.g2Ab, g2Bis: Zwischenbild.g2Bis,
                               s1Ab: Zwischenbild.s1Ab, s1Bis: Zwischenbild.s1Bis,
                               panAb: Zwischenbild.panAb, panBis: Zwischenbild.panBis)
            wp.splat = splatAn && Zwischenbild.splatWahl ? Int32(Zwischenbild.splatModus) : 0
            enc.setTexture(splatAn ? splatTex! : leer, index: 6)
            enc.setTexture(splatAn ? splatHit! : leer, index: 7)
            let vkOk = Zwischenbild.vk != 0 && felderSeitReset >= 2 && vorigGueltig
            enc.setTexture(vkOk ? felder[1][1 - feldWechsel] : leer, index: 8)
            wp.vk = vkOk ? Zwischenbild.vk : 0
            enc.setTexture(pyramide[(platzB + 2) % 3][0], index: 0)
            enc.setTexture(pyramide[platzB][0], index: 1)
            enc.setTexture(felder[0][feldWechsel], index: 2)
            enc.setTexture(felder[1][feldWechsel], index: 3)
            enc.setTexture(verfeinern ? wahlGrob! : wt, index: 4)
            enc.setTexture(unsRoh ?? leer, index: 5)
            enc.setBytes(&wp, length: MemoryLayout<WahlParam>.stride, index: 0)
            enc.setBuffer(globalPuffer, offset: feldWechsel * 16 * (Zwischenbild.ebenen + 1), index: 1)
            enc.setBuffer(stimmenPuffer, offset: feldWechsel * 16 * (Zwischenbild.ebenen + 1), index: 2)
            dispatch(enc, pWahl[unter], Int(g.x), Int(g.y))
            if rueck, let ur = unsRoh, let ugl = unsGlatt {
                enc.setTexture(ur, index: 0); enc.setTexture(ugl, index: 1)
                enc.setBuffer(summe, offset: 0, index: 0)
                var vs = Zwischenbild.verstaerkung
                enc.setBytes(&vs, length: 4, index: 1)
                dispatch(enc, pGlatt, Int(g.x), Int(g.y))
            }
            if verfeinern {
                var vp = VerfeinParam(groesse: SIMD2(Float(basis[0].width), Float(basis[0].height)), grob: g, t: phase,
                                      lambda: verfLambda, abstand: verfAbstand, einig: verfEinig,
                                      doppelt: verfDoppelt, gut: verfGut)
                enc.setTexture(basis[(platzB + 2) % 3], index: 0)
                enc.setTexture(basis[platzB], index: 1)
                enc.setTexture(wahlGrob!, index: 2)
                enc.setTexture(wt, index: 3)
                enc.setBytes(&vp, length: MemoryLayout<VerfeinParam>.stride, index: 0)
                dispatch(enc, pVerfein, Int(g.x), Int(g.y))
            }
            // VORNE: Vordergrund-Vorrang (vor dem Glätten; gerade Zahl Durchgänge endet wieder in wt)
            if Zwischenbild.vorneN > 0, let tmp = wahlTmp, let pv = pVorne {
                let la = verfeinern ? basis[(platzB + 2) % 3] : pyramide[(platzB + 2) % 3][0]
                let lb = verfeinern ? basis[platzB] : pyramide[platzB][0]
                let ab = verfeinern ? verfAbstand : (unter != 0 ? wahlAbstand : wahlAbstandFein)
                let zelle = Float(breite) / Float(wt.width), hs = Float(hoehe) / 1080
                let d = Zwischenbild.vorneAbst * hs / zelle
                var vp = VorneParam(t: phase, skala: Float(wt.width) / Float(breite), abstand: ab, tie: Zwischenbild.vorneTie,
                                    absMax: Zwischenbild.vorneMax, dMin: Zwischenbild.vorneD, vMin: Zwischenbild.vorneV * hs,
                                    dist: SIMD3(Int32(max(1, d.x.rounded())), Int32(max(1, d.y.rounded())), Int32(max(1, d.z.rounded()))),
                                    global: globalGueltig ? 1 : 0)
                enc.setTexture(la, index: 0); enc.setTexture(lb, index: 1)
                enc.setBytes(&vp, length: MemoryLayout<VorneParam>.stride, index: 0)
                enc.setBuffer(globalPuffer, offset: feldWechsel * 16 * (Zwischenbild.ebenen + 1), index: 1)
                let n = Zwischenbild.vorneN
                for i in 0..<n {
                    enc.setTexture(i % 2 == 0 ? wt : tmp, index: 2); enc.setTexture(i % 2 == 0 ? tmp : wt, index: 3)
                    dispatch(enc, pv, wt.width, wt.height)
                }
                if n % 2 == 1 { enc.setTexture(tmp, index: 0); enc.setTexture(wt, index: 1); dispatch(enc, pFeldKopie, wt.width, wt.height) }
            }
            if Zwischenbild.ds == 1 { duennAnwenden(enc, wt, phase) }
            // Vektorfeld glätten (2 Durchgänge, der zweite schreibt die Fensterkosten)
            if Zwischenbild.vektorGlaetten, let tmp = wahlTmp, let ko = wahlKost {
                let la = verfeinern ? basis[(platzB + 2) % 3] : pyramide[(platzB + 2) % 3][0]
                let lb = verfeinern ? basis[platzB] : pyramide[platzB][0]
                let ab = verfeinern ? verfAbstand : (unter != 0 ? wahlAbstand : wahlAbstandFein)
                for durchgang in 0..<2 {
                    var gp = GlattParam(t: phase, skala: Float(wt.width) / Float(breite), abstand: ab,
                                        sigma: Zwischenbild.glattSigma, kosten: durchgang == 1 ? 1 : 0)
                    enc.setTexture(la, index: 0); enc.setTexture(lb, index: 1)
                    enc.setTexture(durchgang == 0 ? wt : tmp, index: 2)
                    enc.setTexture(durchgang == 0 ? tmp : wt, index: 3)
                    enc.setTexture(ko, index: 4)
                    enc.setBytes(&gp, length: MemoryLayout<GlattParam>.stride, index: 0)
                    dispatch(enc, pGlaett, wt.width, wt.height)
                }
            }
            if Zwischenbild.ds == 2 { duennAnwenden(enc, wt, phase) }
            if Zwischenbild.wwAn != 0, let tmp = wahlTmp, let pw = pWahlWeich {
                // Skalen in Rasterzellen der Wahl (bei 1080p 2 px je Zelle), Schwellen in vollen Pixeln bei 1080p
                let hs = Float(hoehe) / 1080
                var wp = WahlWeichParamS(rad: Zwischenbild.wwRad, schritt: max(1, Int32((Float(Zwischenbild.wwSchritt) * hs * Float(wt.height) / Float(hoehe) * 2).rounded())),
                                         tv0: Zwischenbild.wwTv * hs, tvRel: Zwischenbild.wwRel, staerke: Zwischenbild.wwSt, art: Zwischenbild.wwArt)
                enc.setTexture(wt, index: 0); enc.setTexture(tmp, index: 1)
                enc.setBytes(&wp, length: MemoryLayout<WahlWeichParamS>.stride, index: 0)
                dispatch(enc, pw, wt.width, wt.height)
                enc.setTexture(tmp, index: 0); enc.setTexture(wt, index: 1)
                dispatch(enc, pFeldKopie, wt.width, wt.height)
            }
        }
        if paarBereit && Zwischenbild.luecke, let wt = wahlTex, let lt = lueckeTex {
            var lp = LueckeParam(voll: SIMD2(Float(breite), Float(hoehe)), teiler: Float(breite) / Float(wt.width), t: phase,
                                 thr: Zwischenbild.lueckeThr, distW: Zwischenbild.lueckeDist)
            if haloAn {
                lp.halo = Int32(Zwischenbild.halo); lp.tol = Zwischenbild.haloTol
                lp.bloecke = feldBloecke; lp.block = feldBlock; lp.gw = Zwischenbild.haloGw; lp.glob = globalGueltig ? 1 : 0
            }
            enc.setBuffer(globalPuffer, offset: feldWechsel * 16 * (Zwischenbild.ebenen + 1), index: 1)
            enc.setTexture(pyramide[(platzB + 2) % 3][0], index: 0)
            enc.setTexture(pyramide[platzB][0], index: 1)
            enc.setTexture(wt, index: 2); enc.setTexture(lt, index: 3)
            enc.setTexture(haloAn ? haloRelTex[0] : leer, index: 4); enc.setTexture(haloAn ? haloRelTex[1] : leer, index: 5)
            enc.setTexture(haloAn ? (haloSchichtTex ?? leer) : leer, index: 6)
            enc.setBytes(&lp, length: MemoryLayout<LueckeParam>.stride, index: 0)
            dispatch(enc, pLuecke, wt.width, wt.height)
        }
        pr.splat = splatAn ? (Zwischenbild.splatMaske ? 1 : 2) : 0
        pr.splatDiag = splatAn ? Zwischenbild.splatDiag : 0
        pr.splatEin = splatAn ? Zwischenbild.splatEin : 0
        pr.splatFuell = splatAn ? Zwischenbild.splatFuell : 0
        pr.splatVerd = splatAn ? Zwischenbild.splatVerd : 0
        enc.setTexture(splatAn ? splatHit! : leer, index: 23)
        enc.setTexture(splatAn ? splatTex! : leer, index: 24)
        enc.setTexture(splatAn ? (splatNah ?? leer) : leer, index: 25)
        enc.setTexture(lueckeTex ?? leer, index: 18)
        enc.setTexture(paarBereit && Zwischenbild.vektorGlaetten && Zwischenbild.fensterGewichte ? (wahlKost ?? leer) : leer, index: 19)
        enc.setTexture(unsGlatt ?? leer, index: 7)
        enc.setBuffer(summe, offset: 0, index: 3)
        enc.setBuffer(sprungZ, offset: 0, index: 5)
        enc.setTexture(wahlTex ?? leer, index: 6)
        let mitFuell = hudAn && Zwischenbild.hudFuellen
        enc.setTexture(mitFuell ? fuell[hudPlatz[platzA]] : a, index: 0)
        enc.setTexture(mitFuell ? fuell[hudPlatz[platzB]] : b, index: 1)
        enc.setTexture(a, index: 14)
        enc.setTexture(b, index: 15)
        enc.setTexture(hudAn ? hudBin[hudPlatz[platzA]] : leer, index: 16)
        enc.setTexture(hudAn ? hudBin[hudPlatz[platzB]] : leer, index: 17)
        let wl = welligAktiv
        enc.setTexture(paarBereit ? (wl ? weich[0][(Zwischenbild.wDurch - 1) % 2] : felder[0][feldWechsel]) : leer, index: 2)
        enc.setTexture(paarBereit ? (wl ? weich[1][(Zwischenbild.wDurch - 1) % 2] : felder[1][feldWechsel]) : leer, index: 3)
        enc.setTexture(leer, index: 4)
        // HALO: Seitenprobe und Schicht am Ort auf den je Paar vorbereiteten Blöcken (ungeglättet, neu geprüft)
        enc.setTexture(haloAn ? haloRelTex[0] : leer, index: 20)
        enc.setTexture(haloAn ? (haloSchichtTex ?? leer) : leer, index: 27)
        if Zwischenbild.ds != 0 { enc.setTexture(paarBereit ? (duennMaske ?? leer) : leer, index: 28) }
        if Zwischenbild.vorbildAn {
            let pOk = vorbildGueltig
            enc.setTexture(pOk ? rgbKopie[platzP] : leer, index: 29)
            pr.fpSt = pOk ? Zwischenbild.fp : 0; pr.tpSt = pOk ? Zwischenbild.tp : 0
        }
        enc.setTexture(haloAn ? haloRelTex[1] : leer, index: 21)
        if !haloAn { pr.halo = 0 }
        enc.setTexture(hudStill.count == 2 ? hudStill[1 - hudWechsel] : leer, index: 9)
        enc.setTexture(paarBereit && felderSeitReset >= 2 ? felder[1][1 - feldWechsel] : leer, index: 10)
        // WEICH-Nachlauf: erst in eine eigene Textur (Alpha = Unruhe), dann im Unruhe-Band weich auslaufen lassen nach ziel
        let weichZiel: MTLTexture? = Zwischenbild.weichNachlauf && laufStufe < 2 && paarBereit && pWeichFilter != nil ? weichRoh : nil
        if weichZiel == nil { pr.weich &= ~Int32(8 | 16) }   // ohne Nachlauf bleibt Alpha 1
        enc.setTexture(weichZiel ?? ziel, index: 5)
        // WEICH direkt: nur mit rgba16Float-Ziel (gleiche Rundung wie die Zwischentextur) – dann gleiches Ergebnis
        let direkt = weichZiel != nil && Zwischenbild.weichDirekt && ziel.pixelFormat == .rgba16Float && weichKachel != nil && pWeichNull != nil
        let kx = Int32((breite + 15) / 16), kn = UInt32(Int(kx) * ((hoehe + 15) / 16))
        if direkt, let wk = weichKachel, let wn = pWeichNull {
            var nn = kn
            enc.setComputePipelineState(wn)
            enc.setBuffer(wk, offset: 0, index: 0); enc.setBytes(&nn, length: 4, index: 1)
            enc.dispatchThreads(MTLSize(width: Int(kn), height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
            pr.weichDirekt = 1; pr.kachelnX = kx
        }
        let schAn = weichZiel != nil && Zwischenbild.schSt > 0 && Zwischenbild.vektorGlaetten && wahlKost != nil
        let hs = Float(hoehe) / 1080
        let schSprung = max(1, (Zwischenbild.schSprungPx * hs / Float(breite / max(1, wahlTex?.width ?? breite))).rounded())
        if schAn { pr.schAb = Zwischenbild.schAb; pr.schBis = Zwischenbild.schBis; pr.schTv = Zwischenbild.schTv * hs; pr.schSprung = schSprung }
        let ruAn = schAn && Zwischenbild.ruL > 0
        let ruF = ruheFaktor
        if ruAn && direkt { pr.ruMark = 0.5 * Zwischenbild.ruAb * hs / max(Zwischenbild.ruL * (Zwischenbild.ruNM >= 2 ? 1 : ruF), 0.05) }
        enc.setTexture(direkt ? ziel : leer, index: 26)
        enc.setBuffer(weichKachel ?? summe, offset: 0, index: 6)
        // Vektorsprung-Probe: Nachbarabstand in Pixeln der Vektorwahl (Raster kTeiler = 2 in allen benutzten Varianten)
        pr.weichSprung = max(1, (Zwischenbild.weichSprungPx * Float(hoehe) / 1080 / 2).rounded())
        // grobe Luma (Viertel der Schätzebene) für den Helligkeitsausgleich, Schätzebene von A für den Kontrast der Herkunft
        enc.setTexture(paarBereit ? pyramide[(platzB + 2) % 3][1] : leer, index: 11)
        enc.setTexture(paarBereit ? pyramide[platzB][1] : leer, index: 12)
        enc.setTexture(paarBereit ? pyramide[(platzB + 2) % 3][0] : leer, index: 13)
        enc.setBytes(&pr, length: MemoryLayout<ZwischenParam>.stride, index: 0)
        enc.setBuffer(zaehler, offset: zaehlerPlatz * 16, index: 1)
        enc.setBuffer(globalPuffer, offset: feldWechsel * 16 * (Zwischenbild.ebenen + 1), index: 2)
        dispatch(enc, pZwischen[verfeinern ? 2 : unter], breite, hoehe, tg: 8)
        var mgkAn = false
        if Zwischenbild.mgk > 0 && weichZiel != nil && paarBereit && laufStufe < 2 && felder.count == 2, let pw = pMgkW, let pg = pMgkG {
            let bx = Int(feldBloecke.x), by = Int(feldBloecke.y)
            if mgkTex.first?.width != bx || mgkTex.first?.height != by {
                mgkTex = (0..<2).compactMap { _ in textur(.r16Float, bx, by) }
            }
            if mgkTex.count == 2 {
                let hs = Float(hoehe) / 1080
                var mp = MgkParamS(bloecke: feldBloecke, block: feldBlock, c0: Zwischenbild.mgkC0 * hs, c1: Zwischenbild.mgkC1 * hs,
                                   groesse: SIMD2(Float(breite), Float(hoehe)), R: Zwischenbild.mgkR * hs, ant: Zwischenbild.mgkAnt,
                                   rand: Zwischenbild.mgRand, t: phase, bl: Zwischenbild.mgBl * hs, st: Zwischenbild.mgk)
                enc.setBytes(&mp, length: MemoryLayout<MgkParamS>.stride, index: 0)
                enc.setTexture(felder[0][feldWechsel], index: 0); enc.setTexture(felder[1][feldWechsel], index: 1); enc.setTexture(mgkTex[0], index: 2)
                enc.setTexture(a, index: 3); enc.setTexture(b, index: 4)
                dispatch(enc, pw, bx, by, tg: 8)
                enc.setTexture(mgkTex[0], index: 0); enc.setTexture(mgkTex[1], index: 1)
                dispatch(enc, pg, bx, by, tg: 8)
                mgkAn = true
            }
        }
        if let roh = weichZiel, let wf = pWeichFilter {
            var fp = WeichFParamS(R: Zwischenbild.weichR * Float(hoehe) / 1080, staerke: Zwischenbild.weichSt,
                                  groesse: SIMD2(Int32(breite), Int32(hoehe)), art: Int32(Zwischenbild.weichArt),
                                  direkt: direkt ? 1 : 0, kachelnX: kx)
            if schAn {
                fp.schAb = Zwischenbild.schAb; fp.schBis = Zwischenbild.schBis; fp.schTv = Zwischenbild.schTv * hs; fp.schSprung = schSprung
                fp.schSt = Zwischenbild.schSt; fp.schL = Zwischenbild.schL; fp.schLmax = Zwischenbild.schLmax * hs; fp.schIso = Zwischenbild.schIso * hs
                fp.schFb = Zwischenbild.schFb; fp.t = phase
            }
            if schAn { fp.flR = Zwischenbild.flR * hs }
            if schAn && Zwischenbild.mgR > 0 { fp.mgR = Zwischenbild.mgR * hs; fp.mgS = max(1, hs); if Zwischenbild.mgWAb > 0 { fp.mgWAb = Zwischenbild.mgWAb * hs; fp.mgWBis = Zwischenbild.mgWBis * hs }; fp.mgBl = Zwischenbild.mgBl * hs }
            if ruAn {
                // RU_NM = 2: Faktor nur ohne Bedarf (Splitter/Vektorsprung/Fensterfehler behalten die volle Länge)
                if Zwischenbild.ruNM >= 2 { fp.ruL = Zwischenbild.ruL; fp.ruMax = Zwischenbild.ruMax * hs; fp.ruF = ruF }
                else { fp.ruL = Zwischenbild.ruL * ruF; fp.ruMax = Zwischenbild.ruMax * hs * (Zwischenbild.ruNM > 0 ? ruF : 1) }
                fp.ruGR = Zwischenbild.ruGR * hs
                fp.ruZR = Zwischenbild.ruZR * hs
                fp.ruIso = Zwischenbild.ruIso * hs
                fp.ruTv = Zwischenbild.ruTv * hs; fp.ruAb = Zwischenbild.ruAb * hs
            }
            let dsM = Zwischenbild.ds != 0 && (Zwischenbild.dsSchutz > 0 || Zwischenbild.dsDiag != 0) ? duennMaske : nil
            fp.dsSchutz = dsM != nil ? (Zwischenbild.dsDiag != 0 ? -1 : Zwischenbild.dsSchutz) : 0
            enc.setTexture(dsM ?? leer, index: 6)
            enc.setTexture(roh, index: 0); enc.setTexture(ziel, index: 1)
            enc.setTexture(schAn ? (wahlTex ?? leer) : leer, index: 2); enc.setTexture(schAn ? (wahlKost ?? leer) : leer, index: 3)
            fp.ruZ = ruZJetzt
            let quellen = schAn && (Zwischenbild.schFb > 0 || (ruAn && (Zwischenbild.ruK > 0 || Zwischenbild.ruB > 0) && (Zwischenbild.ruG < 0.999 || fp.ruF < 0.999)) || (ruAn && fp.ruZ > 0) || Zwischenbild.mgR > 0)
            enc.setTexture(quellen ? (mitFuell ? fuell[hudPlatz[platzA]] : a) : leer, index: 4)
            enc.setTexture(quellen ? (mitFuell ? fuell[hudPlatz[platzB]] : b) : leer, index: 5)
            fp.mgkAn = mgkAn && schAn ? 1 : 0
            enc.setTexture(mgkAn ? mgkTex[1] : leer, index: 7)
            if mgkAn && !schAn { fp.mgkAn = 0 }
            enc.setBytes(&fp, length: MemoryLayout<WeichFParamS>.stride, index: 0)
            enc.setBuffer(weichKachel ?? summe, offset: 0, index: 1)
            dispatch(enc, wf, breite, hoehe)
        }
        if Zwischenbild.dtr > 0 && paarBereit, let pd = pDetail, let wt = wahlTex {
            let hs = Float(hoehe) / 1080
            var dp = DetailParamS(t: phase, st: Zwischenbild.dtr, cAb: Zwischenbild.dtrCAb, cBis: Zwischenbild.dtrCBis, mT: Zwischenbild.dtrMT, mK: Zwischenbild.dtrMK,
                                  vk: Zwischenbild.dtrVK * hs, vMin: Zwischenbild.dtrVMin * hs, groesse: SIMD2(Int32(breite), Int32(hoehe)), seite: Zwischenbild.dtrSeite,
                                  lpR: max(1, (Zwischenbild.dtrLP * hs).rounded()), kAb: Zwischenbild.dtrKAb, kBis: Zwischenbild.dtrKBis)
            let kostDa = Zwischenbild.vektorGlaetten && wahlKost != nil
            if !kostDa { dp.kBis = 0 }
            dp.vMax = Zwischenbild.dtrVMax * hs
            enc.setTexture(kostDa ? wahlKost! : leer, index: 4)
            enc.setTexture(ziel, index: 0); enc.setTexture(mitFuell ? fuell[hudPlatz[platzA]] : a, index: 1); enc.setTexture(mitFuell ? fuell[hudPlatz[platzB]] : b, index: 2)
            enc.setTexture(wt, index: 3)
            enc.setBytes(&dp, length: MemoryLayout<DetailParamS>.stride, index: 0)
            dispatch(enc, pd, breite, hoehe)
        }
        enc.endEncoding()
    }

    /// Nur für Tests/Diagnose: mittlere Unsicherheit (Anteil im Rückfall) des letzten Zwischenbilds.
    func rueckfallAnteil() -> Float {
        guard let g = ebenenGroesse.first else { return 0 }
        return Float(summe.contents().assumingMemoryBound(to: UInt32.self)[0]) / 64 / Float(Int(g.x) * Int(g.y))
    }

    /// Nur für Tests/Diagnose: Stimmenanteile und Längen (volle Pixel) von G1/G2 des aktuellen Paars.
    /// Prüfstand: globale Bewegung (G1 xy, G2 zw; volle Pixel, vorwärts) des aktuellen Paars
    func globalZumPruefen() -> SIMD4<Float> {
        guard globalGueltig else { return .zero }
        return globalPuffer.contents().advanced(by: feldWechsel * 16 * (Zwischenbild.ebenen + 1)).assumingMemoryBound(to: SIMD4<Float>.self)[0]
    }
    func globaleStimmen() -> SIMD4<Float> {
        guard globalGueltig else { return .zero }
        return stimmenPuffer.contents().advanced(by: feldWechsel * 16 * (Zwischenbild.ebenen + 1)).assumingMemoryBound(to: SIMD4<Float>.self)[0]
    }

    /// Nur für Tests/Diagnose: aktuelles Feld (vx, vy, Kosten, Nullkosten je Pixel), Blockzahl, Blockgröße.
    /// Prüfstand GTA6-10: Rückwärtsfeld des vorigen Paars (A→P an A) – Grundlage der Zeitvorhersage
    func vorigesRueckfeldZumPruefen() -> (textur: MTLTexture, bloeckeX: Int, bloeckeY: Int, block: Int)? {
        guard paarBereit, felderSeitReset >= 2 else { return nil }
        return (felder[1][1 - feldWechsel], Int(feldBloecke.x), Int(feldBloecke.y), Int(feldBlock))
    }
    func feldZumPruefen(vorwaerts: Bool) -> (textur: MTLTexture, bloeckeX: Int, bloeckeY: Int, block: Int)? {
        guard paarBereit else { return nil }
        return (felder[vorwaerts ? 0 : 1][feldWechsel], Int(feldBloecke.x), Int(feldBloecke.y), Int(feldBlock))
    }
}
