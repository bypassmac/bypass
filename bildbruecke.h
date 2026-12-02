// Bildbrücke Bypass → Bypass Studio (29.11.2026) – gemeinsamer C-Teil beider Apps.
// Mach-Nachrichten im Bootstrap-Namensraum des Nutzers: Studio registriert den Empfangsport „local.bypass.studio.bruecke“,
// Bypass sucht ihn nur, solange Studio läuft. Bilder gehen als IOSurface-Mach-Port (nur beim ersten Auftreten einer Surface),
// Ton als Ring in gemeinsamem Speicher (mach_make_memory_entry_64, beim Leser nur lesend abgebildet).
// Alle Sende-Aufrufe mit Zeitgrenze – nie blockierend im Bildweg.
#ifndef BILDBRUECKE_H
#define BILDBRUECKE_H

#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <servers/bootstrap.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>

#define BB_DIENST "local.bypass.studio.bruecke"
#define BB_VERSION 1u
#define BB_TON_MAGIC 0x4e545942u   /* 'BYTN' */

enum {
    BB_HALLO = 1,      // B→S: Antwortport (port1, make-send), Ton-Ring (port2, Speicher-Eintrag), wert = Ringgröße in Byte
    BB_BILD = 2,       // B→S: info; port1 = IOSurface-Mach-Port (nur beim ersten Auftreten der Surface)
    BB_ZURUECK = 3,    // S→B: wert = Folgenummer, Bild ist in Studios eigenem Pool
    BB_FREIGEBEN = 4,  // B→S: bitte Karte/Quelle freigeben
    BB_FREI = 5,       // S→B: Quelle ist frei
    BB_ENDE = 6,       // B→S: Bypass endet
    BB_TSCHUESS = 7,   // S→B: Studio endet
    BB_WILLKOMMEN = 8, // S→B: hallo angenommen (wert = 1 Studio hielt eine eigene Quelle)
    BB_NEU = 9,        // S→B: wert = surfaceID – Studio kennt die Surface nicht (Speicher geleert), Port bitte noch einmal
    BB_TEST = 99       // nur Probe/Selbsttest
};

/// Quellart des Bilds
enum { BB_QUELLE_MAC = 0, BB_QUELLE_DIREKT = 1, BB_QUELLE_PS = 2, BB_QUELLE_XBOX = 3, BB_QUELLE_TEST = 4 };
/// Kurve / Primärfarben / Matrix (wie StudioFarbinfo)
enum { BB_KURVE_SDR = 0, BB_KURVE_PQ = 1, BB_KURVE_HLG = 2 };
enum { BB_PRIM_709 = 0, BB_PRIM_2020 = 1 };
enum { BB_MATRIX_709 = 0, BB_MATRIX_601 = 1, BB_MATRIX_2020 = 2 };

typedef struct {
    uint64_t folge;
    uint32_t surfaceID;       // IOSurfaceGetID in Bypass (Schlüssel für Studios Speicher)
    uint32_t breite, hoehe;
    uint32_t format;          // CVPixelFormatType
    int64_t ptsWert;          // CMTime der Host-Uhr
    int32_t ptsSkala;
    float fps;
    uint8_t kurve, primaer, matrix, begrenzt;
    uint8_t quelle, hatMastering, hatCLL, reserve;
    uint8_t mastering[24];
    uint8_t cll[4];
    char modus[32];
} bb_bild_info;

typedef struct {
    mach_msg_header_t kopf;
    mach_msg_body_t koerper;
    mach_msg_port_descriptor_t port1;
    mach_msg_port_descriptor_t port2;
    uint32_t art;
    uint32_t version;
    int32_t pid;
    uint32_t reserve;
    uint64_t wert;
    bb_bild_info info;
} bb_nachricht;

typedef struct {
    bb_nachricht n;
    mach_msg_audit_trailer_t trailer;
    uint8_t platz[64];
} bb_empfang;

/// Empfangsport anlegen und unter `name` registrieren (veraltet, aber ohne launchd-plist der einzige Weg – Probe B0 prüft ihn)
static inline kern_return_t bb_registrieren(const char *name, mach_port_t *empfang) {
    mach_port_t p = MACH_PORT_NULL;
    kern_return_t k = mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &p);
    if (k != KERN_SUCCESS) return k;
    k = mach_port_insert_right(mach_task_self(), p, p, MACH_MSG_TYPE_MAKE_SEND);
    if (k != KERN_SUCCESS) { mach_port_mod_refs(mach_task_self(), p, MACH_PORT_RIGHT_RECEIVE, -1); return k; }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    k = bootstrap_register(bootstrap_port, (char *)name, p);
#pragma clang diagnostic pop
    if (k != KERN_SUCCESS) {
        mach_port_deallocate(mach_task_self(), p);
        mach_port_mod_refs(mach_task_self(), p, MACH_PORT_RIGHT_RECEIVE, -1);
        return k;
    }
    // Warteschlange größer als Standard (5): Bilder + Ton-Steuerung + Rückmeldungen
    mach_port_limits_t lim = { .mpl_qlimit = 16 };
    mach_port_set_attributes(mach_task_self(), p, MACH_PORT_LIMITS_INFO, (mach_port_info_t)&lim, MACH_PORT_LIMITS_INFO_COUNT);
    *empfang = p;
    return KERN_SUCCESS;
}

/// anonymer Empfangsport (Antwortport von Bypass) mit eigenem Senderecht
static inline kern_return_t bb_port_anlegen(mach_port_t *empfang) {
    mach_port_t p = MACH_PORT_NULL;
    kern_return_t k = mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &p);
    if (k != KERN_SUCCESS) return k;
    mach_port_limits_t lim = { .mpl_qlimit = 16 };
    mach_port_set_attributes(mach_task_self(), p, MACH_PORT_LIMITS_INFO, (mach_port_info_t)&lim, MACH_PORT_LIMITS_INFO_COUNT);
    *empfang = p;
    return KERN_SUCCESS;
}

/// Empfangsrecht abgeben (Registrierung erlischt damit von selbst)
static inline void bb_port_freigeben(mach_port_t p) {
    if (p == MACH_PORT_NULL) return;
    mach_port_mod_refs(mach_task_self(), p, MACH_PORT_RIGHT_RECEIVE, -1);
    mach_port_deallocate(mach_task_self(), p);
}

static inline void bb_recht_freigeben(mach_port_t p) {
    if (p != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), p);
}

static inline kern_return_t bb_suchen(const char *name, mach_port_t *ziel) {
    return bootstrap_look_up(bootstrap_port, name, ziel);
}

/// Senden mit Zeitgrenze (0 = sofort zurück, wenn die Warteschlange voll ist). disp = MACH_MSG_TYPE_MOVE_SEND / COPY_SEND / MAKE_SEND
static inline kern_return_t bb_senden(mach_port_t ziel, uint32_t art, uint64_t wert,
                                      mach_port_t p1, mach_msg_type_name_t disp1,
                                      mach_port_t p2, mach_msg_type_name_t disp2,
                                      const bb_bild_info *info, uint32_t zeitMs) {
    bb_nachricht n;
    memset(&n, 0, sizeof(n));
    n.kopf.msgh_bits = MACH_MSGH_BITS_SET(MACH_MSG_TYPE_COPY_SEND, 0, 0, MACH_MSGH_BITS_COMPLEX);
    n.kopf.msgh_size = (mach_msg_size_t)sizeof(n);
    n.kopf.msgh_remote_port = ziel;
    n.kopf.msgh_local_port = MACH_PORT_NULL;
    n.kopf.msgh_id = (mach_msg_id_t)art;
    n.koerper.msgh_descriptor_count = 2;
    n.port1.name = p1; n.port1.disposition = p1 == MACH_PORT_NULL ? MACH_MSG_TYPE_COPY_SEND : disp1; n.port1.type = MACH_MSG_PORT_DESCRIPTOR;
    n.port2.name = p2; n.port2.disposition = p2 == MACH_PORT_NULL ? MACH_MSG_TYPE_COPY_SEND : disp2; n.port2.type = MACH_MSG_PORT_DESCRIPTOR;
    n.art = art; n.version = BB_VERSION; n.pid = (int32_t)getpid(); n.wert = wert;
    if (info) n.info = *info;
    return mach_msg(&n.kopf, MACH_SEND_MSG | MACH_SEND_TIMEOUT, (mach_msg_size_t)sizeof(n), 0, MACH_PORT_NULL, zeitMs, MACH_PORT_NULL);
}

/// Empfangen mit Zeitgrenze und Audit-Trailer (Absender-PID/Kennung prüfbar)
static inline kern_return_t bb_empfangen(mach_port_t port, bb_empfang *aus, uint32_t zeitMs) {
    memset(aus, 0, sizeof(*aus));
    return mach_msg(&aus->n.kopf,
                    MACH_RCV_MSG | MACH_RCV_TIMEOUT | MACH_RCV_TRAILER_TYPE(MACH_MSG_TRAILER_FORMAT_0) | MACH_RCV_TRAILER_ELEMENTS(MACH_RCV_TRAILER_AUDIT),
                    0, (mach_msg_size_t)sizeof(*aus), port, zeitMs, MACH_PORT_NULL);
}

/// PID des Absenders aus dem Audit-Trailer (audit_token_t val[5])
static inline int32_t bb_absender_pid(const bb_empfang *e) { return (int32_t)e->trailer.msgh_audit.val[5]; }
static inline audit_token_t bb_absender_token(const bb_empfang *e) { return e->trailer.msgh_audit; }

// MARK: Ton-Ring in gemeinsamem Speicher

typedef struct {
    uint32_t magic;
    uint32_t version;
    double rate;
    uint32_t kanaele;
    uint32_t kapazitaet;              // Frames, 2er-Potenz
    uint32_t generation;              // steigt bei Ratenwechsel (nur über __atomic)
    uint32_t reserve;
    uint64_t schreibPos;              // Frames gesamt (release, nur über __atomic)
    uint64_t hostZeit;                // mach_absolute_time des Frames bei schreibPos
    uint8_t platz[16];
} bb_ton_kopf;                        // 64 Byte, danach Float32 L/R verschränkt

static inline kern_return_t bb_speicher_anlegen(mach_vm_size_t groesse, mach_vm_address_t *adresse, mach_port_t *eintrag) {
    mach_vm_address_t a = 0;
    kern_return_t k = mach_vm_allocate(mach_task_self(), &a, groesse, VM_FLAGS_ANYWHERE);
    if (k != KERN_SUCCESS) return k;
    memory_object_size_t g = groesse;
    mach_port_t e = MACH_PORT_NULL;
    k = mach_make_memory_entry_64(mach_task_self(), &g, (memory_object_offset_t)a, VM_PROT_READ | VM_PROT_WRITE, &e, MACH_PORT_NULL);
    if (k != KERN_SUCCESS) { mach_vm_deallocate(mach_task_self(), a, groesse); return k; }
    *adresse = a; *eintrag = e;
    return KERN_SUCCESS;
}

/// beim Leser: nur lesend abbilden
static inline kern_return_t bb_speicher_abbilden(mach_port_t eintrag, mach_vm_size_t groesse, mach_vm_address_t *adresse) {
    *adresse = 0;
    return mach_vm_map(mach_task_self(), adresse, groesse, 0, VM_FLAGS_ANYWHERE, eintrag, 0, FALSE,
                       VM_PROT_READ, VM_PROT_READ, VM_INHERIT_NONE);
}

static inline void bb_speicher_freigeben(mach_vm_address_t a, mach_vm_size_t g) { if (a) mach_vm_deallocate(mach_task_self(), a, g); }

static inline void bb_ton_kopf_anlegen(bb_ton_kopf *k, double rate, uint32_t kapazitaet) {
    k->magic = BB_TON_MAGIC; k->version = BB_VERSION; k->rate = rate; k->kanaele = 2; k->kapazitaet = kapazitaet;
    __atomic_store_n(&k->generation, 1, __ATOMIC_RELAXED);
    __atomic_store_n(&k->hostZeit, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&k->schreibPos, 0, __ATOMIC_RELEASE);
}
static inline uint64_t bb_ton_pos(const bb_ton_kopf *k) { return __atomic_load_n(&k->schreibPos, __ATOMIC_ACQUIRE); }
static inline uint64_t bb_ton_zeit(const bb_ton_kopf *k) { return __atomic_load_n(&k->hostZeit, __ATOMIC_ACQUIRE); }
static inline uint32_t bb_ton_generation(const bb_ton_kopf *k) { return __atomic_load_n(&k->generation, __ATOMIC_ACQUIRE); }
static inline void bb_ton_rate_setzen(bb_ton_kopf *k, double rate) {
    k->rate = rate;
    __atomic_fetch_add(&k->generation, 1, __ATOMIC_RELEASE);
}
/// Frames schreiben (Daten zuerst, dann Position mit release)
static inline void bb_ton_schreiben(bb_ton_kopf *k, const float *lr, uint32_t frames, uint64_t hostZeit) {
    float *d = (float *)(k + 1);
    uint64_t p = __atomic_load_n(&k->schreibPos, __ATOMIC_RELAXED);
    uint32_t m = k->kapazitaet - 1;
    for (uint32_t i = 0; i < frames; i++) { uint32_t j = (uint32_t)((p + i) & m) * 2; d[j] = lr[i * 2]; d[j + 1] = lr[i * 2 + 1]; }
    __atomic_store_n(&k->hostZeit, hostZeit, __ATOMIC_RELAXED);
    __atomic_store_n(&k->schreibPos, p + frames, __ATOMIC_RELEASE);
}
/// ab `von` bis `bis` (Frames gesamt) nach `aus` lesen; gibt die Zahl gelesener Frames zurück
static inline uint32_t bb_ton_lesen(const bb_ton_kopf *k, uint64_t von, uint64_t bis, float *aus, uint32_t maxFrames) {
    const float *d = (const float *)(k + 1);
    uint32_t m = k->kapazitaet - 1;
    uint64_t n = bis > von ? bis - von : 0;
    if (n > maxFrames) n = maxFrames;
    for (uint64_t i = 0; i < n; i++) { uint32_t j = (uint32_t)((von + i) & m) * 2; aus[i * 2] = d[j]; aus[i * 2 + 1] = d[j + 1]; }
    return (uint32_t)n;
}

static inline const float *bb_ton_daten(const bb_ton_kopf *k) { return (const float *)(k + 1); }
static inline uint64_t bb_ton_bytes(uint32_t kapazitaet) { return sizeof(bb_ton_kopf) + (uint64_t)kapazitaet * 2 * sizeof(float); }

#endif
