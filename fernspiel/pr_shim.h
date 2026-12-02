// SPDX-License-Identifier: AGPL-3.0-only
// Bypass ↔ libchiaki (chiaki-ng, AGPL-3.0): kleine C-Schicht, damit Swift keine großen Chiaki-Strukturen sieht.
// Alle Rückrufe kommen auf Chiakis eigenen Fäden; Puffer gelten nur während des Aufrufs.
#ifndef PR_SHIM_H
#define PR_SHIM_H

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

typedef void (*PRLogCb)(int stufe, const char *text, void *ctx);

/// einmal beim Start
int pr_init(void);
const char *pr_fehlertext(int code);

// MARK: Suche im Heimnetz
/// zustand: 1 = bereit, 2 = Ruhemodus, 0 = unbekannt
typedef void (*PRFundCb)(const char *adresse, const char *name, const char *host_id, int zustand, bool ps5,
                         const char *app_name, const char *systemversion, void *ctx);
/// Liste aller Konsolen bei jedem Durchgang (anzahl 0 = keine); einzelne Funde danach über cb
typedef void (*PRFundeFertigCb)(int anzahl, void *ctx);
void *pr_suche_start(PRFundCb cb, PRFundeFertigCb fertig, void *ctx, PRLogCb log, void *logctx);
void pr_suche_stop(void *suche);
/// Konsole aus dem Ruhemodus holen (regist_key: 16 Bytes, wie beim Koppeln erhalten)
int pr_wecken(const char *adresse, const uint8_t *regist_key16, bool ps5, PRLogCb log, void *logctx);

// MARK: Koppeln
/// ergebnis 0 = gekoppelt, 1 = fehlgeschlagen, 2 = abgebrochen
typedef void (*PRKoppelCb)(int ergebnis, const uint8_t *regist_key16, const uint8_t *rp_key16, uint32_t rp_key_type,
                           const uint8_t *mac6, const char *spitzname, int ziel, void *ctx);
/// adresse = IP der Konsole (oder Broadcast-Adresse mit broadcast = true), konto = 8 Bytes PSN-Konto-ID (little endian)
void *pr_koppeln_start(const char *adresse, bool broadcast, const uint8_t *konto8, uint32_t pin, bool ps5,
                       PRKoppelCb cb, void *ctx, PRLogCb log, void *logctx);
void pr_koppeln_ende(void *koppeln);

// MARK: Unterwegs (PSN)
/// Kennung dieses Geräts für den PSN-Login (muss beim Login als duid mitgegeben werden); out mind. 64 Bytes
int pr_client_duid(char *out, size_t groesse);
typedef void (*PRPsnGeraetCb)(const char *duid_hex, const char *name, bool ps5, bool remoteplay, void *ctx);
int pr_psn_geraete(const char *psn_token, bool ps5, PRPsnGeraetCb cb, void *ctx, PRLogCb log, void *logctx);
/// Loch durch die Router stanzen (Steuerverbindung); gibt einen Holepunch-Griff zurück oder NULL (blockiert, = neu + lauf)
void *pr_holepunch_start(const char *psn_token, const char *duid_hex, bool ps5, int *fehler, PRLogCb log, void *logctx);
/// abbrechbar in zwei Schritten: neu (schnell, kein Netz) → lauf (blockiert viele Sekunden; auf einem eigenen Faden).
/// pr_holepunch_abbrechen darf jederzeit von einem anderen Faden kommen; lauf kehrt dann mit Fehler zurück.
/// pr_holepunch_ende erst, wenn lauf zurück ist (oder lauf nie gestartet wurde).
void *pr_holepunch_neu(const char *psn_token, int *fehler, PRLogCb log, void *logctx);
int pr_holepunch_lauf(void *hp, const char *duid_hex, bool ps5);
void pr_holepunch_abbrechen(void *hp);
void pr_holepunch_ende(void *hp);

// MARK: Sitzung
typedef struct {
    uint32_t breite, hoehe, fps, bitrate_kbps;
    int codec;               // 0 H.264, 1 HEVC, 2 HEVC HDR
} PRVideo;

/// Ereignis-Arten für PREreignisCb
enum {
    PR_EREIGNIS_VERBUNDEN = 1,
    PR_EREIGNIS_PIN = 2,          // a = 1, wenn die vorige PIN falsch war
    PR_EREIGNIS_RUMBLE = 3,       // a = links (tief), b = rechts (hoch), 0…255
    PR_EREIGNIS_ENDE = 4,         // a = Grund, text = Klartext; b = 1 bei Fehler
    PR_EREIGNIS_TRIGGER = 5,      // a = Typ links, b = Typ rechts (Rohdaten in pr_trigger_daten)
    PR_EREIGNIS_LED = 6,          // a = 0xRRGGBB
    PR_EREIGNIS_SPIELER = 7,      // a = Spielernummer
    PR_EREIGNIS_HOLEPUNCH = 8,    // a = 1 fertig
    PR_EREIGNIS_SPITZNAME = 9,    // text
    PR_EREIGNIS_FEC = 10,         // a = Bildnummer, b = 1 IDR angefordert
    PR_EREIGNIS_GEKOPPELT = 11    // automatische Kopplung über PSN (Schlüssel in pr_letzte_kopplung)
};
typedef void (*PREreignisCb)(int art, int a, int b, const char *text, void *ctx);
/// Videodaten: Annex-B, Startcodes 00 00 00 01; erster Aufruf = VPS/SPS/PPS
typedef void (*PRVideoCb)(const uint8_t *daten, size_t laenge, int32_t verloren, bool repariert, void *ctx);
typedef void (*PRTonFormatCb)(uint32_t kanaele, uint32_t rate, void *ctx);
/// Ton: int16, verschachtelt; frames = Frames je Kanal (Kanäle aus PRTonFormatCb)
typedef void (*PRTonCb)(const int16_t *pcm, size_t frames, void *ctx);
/// DualSense-Haptik (PCM int16 Stereo 3 kHz) – optional
typedef void (*PRHaptikCb)(const uint8_t *daten, size_t laenge, void *ctx);

typedef struct PRSitzung PRSitzung;
/// holepunch = NULL im Heimnetz; sonst Griff aus pr_holepunch_start (die Sitzung übernimmt ihn)
PRSitzung *pr_sitzung_neu(const char *adresse, const uint8_t *regist_key16, const uint8_t *morning16, const uint8_t *konto8,
                          bool ps5, PRVideo video, void *holepunch,
                          PRVideoCb vcb, PRTonFormatCb tfcb, PRTonCb tcb, PRHaptikCb hcb, PREreignisCb ecb, void *ctx,
                          PRLogCb log, void *logctx, int *fehler);
int pr_sitzung_start(PRSitzung *s);
/// anhalten, warten, aufräumen, freigeben. Ab dem Aufruf gehen keine Rückrufe mehr an Swift (auch nicht das QUIT aus dem Anhalten).
void pr_sitzung_ende(PRSitzung *s);
/// Rückrufe ab sofort stumm schalten (ohne anzuhalten) – z. B. vor dem asynchronen pr_sitzung_ende
void pr_sitzung_stumm(PRSitzung *s);
int pr_sitzung_idr(PRSitzung *s);
int pr_sitzung_pin(PRSitzung *s, const char *pin);
int pr_sitzung_schlafen(PRSitzung *s);
/// Rohdaten der adaptiven Trigger (je 10 Bytes) aus dem letzten Ereignis
void pr_trigger_daten(PRSitzung *s, uint8_t *links10, uint8_t *rechts10);
/// Schlüssel einer automatischen PSN-Kopplung
bool pr_letzte_kopplung(PRSitzung *s, uint8_t *regist_key16, uint8_t *rp_key16);
/// gemessene Bitrate (Mbit/s)
double pr_sitzung_bitrate(PRSitzung *s);
/// Paketverlust der letzten 200 ms (0…1, Staukontrolle); -1 = keine Sitzung (RTT misst Chiaki ohne Senkusha nicht)
double pr_sitzung_verlust(PRSitzung *s);

/// Controller-Zustand (Knöpfe wie ChiakiControllerButton; Sticks −32768…32767; Trigger 0…255)
typedef struct {
    uint32_t knoepfe;
    uint8_t l2, r2;
    int16_t lx, ly, rx, ry;
    float gyro_x, gyro_y, gyro_z;
    float acc_x, acc_y, acc_z;
    float or_x, or_y, or_z, or_w;
    int8_t touch_id[2];      // −1 = nicht berührt
    uint16_t touch_x[2], touch_y[2];
} PRController;
int pr_sitzung_controller(PRSitzung *s, const PRController *c);
/// Bewegungssensor: Drehrate (rad/s) und Beschleunigung (g), Zeit in µs (läuft über); Lage rechnet Chiaki daraus
void pr_sitzung_bewegung(PRSitzung *s, float gx, float gy, float gz, float ax, float ay, float az, uint32_t zeit_us);

enum {
    PR_KNOPF_KREUZ = 1 << 0, PR_KNOPF_KREIS = 1 << 1, PR_KNOPF_QUADRAT = 1 << 2, PR_KNOPF_DREIECK = 1 << 3,
    PR_KNOPF_LINKS = 1 << 4, PR_KNOPF_RECHTS = 1 << 5, PR_KNOPF_HOCH = 1 << 6, PR_KNOPF_RUNTER = 1 << 7,
    PR_KNOPF_L1 = 1 << 8, PR_KNOPF_R1 = 1 << 9, PR_KNOPF_L3 = 1 << 10, PR_KNOPF_R3 = 1 << 11,
    PR_KNOPF_OPTIONS = 1 << 12, PR_KNOPF_SHARE = 1 << 13, PR_KNOPF_TOUCHPAD = 1 << 14, PR_KNOPF_PS = 1 << 15
};

#endif
