// SPDX-License-Identifier: AGPL-3.0-only
// Bypass ↔ libchiaki (chiaki-ng v1.10.1, AGPL-3.0). Siehe pr_shim.h.
#include "pr_shim.h"

#include <chiaki/common.h>
#include <chiaki/log.h>
#include <chiaki/session.h>
#include <chiaki/regist.h>
#include <chiaki/discovery.h>
#include <chiaki/discoveryservice.h>
#include <chiaki/opusdecoder.h>
#include <chiaki/controller.h>
#include <chiaki/orientation.h>
#include <chiaki/remote/holepunch.h>

#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <stdatomic.h>

// MARK: Protokoll

typedef struct { PRLogCb cb; void *ctx; ChiakiLog log; } PRLog;

static void pr_log_cb(ChiakiLogLevel level, const char *msg, void *user) {
    PRLog *l = user;
    if (l && l->cb) l->cb((int)level, msg, l->ctx);
}
static void pr_log_init(PRLog *l, PRLogCb cb, void *ctx) {
    l->cb = cb; l->ctx = ctx;
    chiaki_log_init(&l->log, CHIAKI_LOG_ERROR | CHIAKI_LOG_WARNING | CHIAKI_LOG_INFO, pr_log_cb, l);
}

int pr_init(void) { return (int)chiaki_lib_init(); }
const char *pr_fehlertext(int code) { return chiaki_error_string((ChiakiErrorCode)code); }

// MARK: Suche

typedef struct {
    PRLog log;
    ChiakiDiscoveryService dienst;
    PRFundCb cb; PRFundeFertigCb fertig; void *ctx;
} PRSuche;

static void pr_suche_cb(ChiakiDiscoveryHost *hosts, size_t n, void *user) {
    PRSuche *s = user;
    for (size_t i = 0; i < n; i++) {
        ChiakiDiscoveryHost *h = &hosts[i];
        int zustand = h->state == CHIAKI_DISCOVERY_HOST_STATE_READY ? 1 : (h->state == CHIAKI_DISCOVERY_HOST_STATE_STANDBY ? 2 : 0);
        if (s->cb) s->cb(h->host_addr ? h->host_addr : "", h->host_name ? h->host_name : "", h->host_id ? h->host_id : "",
                         zustand, chiaki_discovery_host_is_ps5(h), h->running_app_name ? h->running_app_name : "",
                         h->system_version ? h->system_version : "", s->ctx);
    }
    if (s->fertig) s->fertig((int)n, s->ctx);
}

void *pr_suche_start(PRFundCb cb, PRFundeFertigCb fertig, void *ctx, PRLogCb log, void *logctx) {
    PRSuche *s = calloc(1, sizeof(PRSuche));
    if (!s) return NULL;
    pr_log_init(&s->log, log, logctx);
    s->cb = cb; s->fertig = fertig; s->ctx = ctx;
    ChiakiDiscoveryServiceOptions o; memset(&o, 0, sizeof(o));
    o.ping_ms = 500; o.ping_initial_ms = 500; o.hosts_max = 16; o.host_drop_pings = 3;
    o.cb = pr_suche_cb; o.cb_user = s;
    struct sockaddr_in alle; memset(&alle, 0, sizeof(alle));
    alle.sin_family = AF_INET; alle.sin_addr.s_addr = 0xffffffff;
    struct sockaddr_storage ziel; memset(&ziel, 0, sizeof(ziel)); memcpy(&ziel, &alle, sizeof(alle));
    o.send_addr = &ziel; o.send_addr_size = sizeof(alle);
    // zusätzlich die Broadcast-Adresse jedes Netzes (manche Router lassen 255.255.255.255 nicht durch)
    struct sockaddr_storage bc[16]; size_t nbc = 0;
    struct ifaddrs *ifa = NULL;
    if (getifaddrs(&ifa) == 0) {
        for (struct ifaddrs *i = ifa; i && nbc < 16; i = i->ifa_next) {
            if (!i->ifa_addr || i->ifa_addr->sa_family != AF_INET || !(i->ifa_flags & IFF_BROADCAST) || (i->ifa_flags & IFF_LOOPBACK) || !i->ifa_broadaddr) continue;
            // nur echte, laufende Netze (WLAN/Ethernet) – virtuelle Schnittstellen melden „Host is down“
            if (!(i->ifa_flags & IFF_UP) || !(i->ifa_flags & IFF_RUNNING) || (i->ifa_flags & IFF_POINTOPOINT)) continue;
            if (!strncmp(i->ifa_name, "awdl", 4) || !strncmp(i->ifa_name, "llw", 3) || !strncmp(i->ifa_name, "utun", 4) ||
                !strncmp(i->ifa_name, "bridge", 6) || !strncmp(i->ifa_name, "ap", 2) || !strncmp(i->ifa_name, "anpi", 4)) continue;
            memset(&bc[nbc], 0, sizeof(bc[nbc]));
            memcpy(&bc[nbc], i->ifa_broadaddr, sizeof(struct sockaddr_in));
            nbc++;
        }
        freeifaddrs(ifa);
    }
    o.broadcast_addrs = nbc ? bc : NULL; o.broadcast_num = nbc;
    ChiakiErrorCode e = chiaki_discovery_service_init(&s->dienst, &o, &s->log.log);
    if (e != CHIAKI_ERR_SUCCESS) { free(s); return NULL; }
    return s;
}

void pr_suche_stop(void *suche) {
    PRSuche *s = suche;
    if (!s) return;
    chiaki_discovery_service_fini(&s->dienst);
    free(s);
}

int pr_wecken(const char *adresse, const uint8_t *regist_key16, bool ps5, PRLogCb log, void *logctx) {
    PRLog l; pr_log_init(&l, log, logctx);
    char key[17]; memcpy(key, regist_key16, 16); key[16] = 0;
    size_t n = strnlen(key, 16);
    if (n == 0 || n > 8) return (int)CHIAKI_ERR_INVALID_DATA;
    char *ende = NULL;
    unsigned long long cred = strtoull(key, &ende, 16);
    if (!ende || *ende != 0) return (int)CHIAKI_ERR_INVALID_DATA;
    return (int)chiaki_discovery_wakeup(&l.log, NULL, adresse, (uint64_t)cred, ps5);
}

// MARK: Koppeln

typedef struct {
    PRLog log;
    ChiakiRegist regist;
    PRKoppelCb cb; void *ctx;
    char adresse[256];
    bool laeuft;
} PRKoppeln;

static void pr_koppeln_cb(ChiakiRegistEvent *ev, void *user) {
    PRKoppeln *k = user;
    if (!k->cb) return;
    if (ev->type == CHIAKI_REGIST_EVENT_TYPE_FINISHED_SUCCESS && ev->registered_host) {
        ChiakiRegisteredHost *h = ev->registered_host;
        char name[0x21]; memcpy(name, h->server_nickname, 0x20); name[0x20] = 0;
        k->cb(0, (const uint8_t *)h->rp_regist_key, h->rp_key, h->rp_key_type, h->server_mac, name, (int)h->target, k->ctx);
    } else {
        k->cb(ev->type == CHIAKI_REGIST_EVENT_TYPE_FINISHED_CANCELED ? 2 : 1, NULL, NULL, 0, NULL, "", 0, k->ctx);
    }
}

void *pr_koppeln_start(const char *adresse, bool broadcast, const uint8_t *konto8, uint32_t pin, bool ps5,
                       PRKoppelCb cb, void *ctx, PRLogCb log, void *logctx) {
    PRKoppeln *k = calloc(1, sizeof(PRKoppeln));
    if (!k) return NULL;
    pr_log_init(&k->log, log, logctx);
    k->cb = cb; k->ctx = ctx;
    snprintf(k->adresse, sizeof(k->adresse), "%s", adresse);
    ChiakiRegistInfo info; memset(&info, 0, sizeof(info));
    info.target = ps5 ? CHIAKI_TARGET_PS5_1 : CHIAKI_TARGET_PS4_10;
    info.host = k->adresse;
    info.broadcast = broadcast;
    info.psn_online_id = NULL;
    memcpy(info.psn_account_id, konto8, CHIAKI_PSN_ACCOUNT_ID_SIZE);
    info.pin = pin;
    info.console_pin = 0;
    info.holepunch_info = NULL;
    info.rudp = NULL;
    ChiakiErrorCode e = chiaki_regist_start(&k->regist, &k->log.log, &info, pr_koppeln_cb, k);
    if (e != CHIAKI_ERR_SUCCESS) { free(k); return NULL; }
    k->laeuft = true;
    return k;
}

void pr_koppeln_ende(void *koppeln) {
    PRKoppeln *k = koppeln;
    if (!k) return;
    if (k->laeuft) { chiaki_regist_stop(&k->regist); chiaki_regist_fini(&k->regist); }
    free(k);
}

// MARK: Unterwegs (PSN)

int pr_client_duid(char *out, size_t groesse) {
    size_t n = groesse;
    return (int)chiaki_holepunch_generate_client_device_uid(out, &n);
}

int pr_psn_geraete(const char *psn_token, bool ps5, PRPsnGeraetCb cb, void *ctx, PRLogCb log, void *logctx) {
    PRLog l; pr_log_init(&l, log, logctx);
    ChiakiHolepunchDeviceInfo *liste = NULL; size_t n = 0;
    ChiakiErrorCode e = chiaki_holepunch_list_devices(psn_token, ps5 ? CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5 : CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS4, &liste, &n, &l.log);
    if (e != CHIAKI_ERR_SUCCESS) return (int)e;
    for (size_t i = 0; i < n; i++) {
        char hex[65];
        for (int j = 0; j < 32; j++) snprintf(hex + 2 * j, 3, "%02x", liste[i].device_uid[j]);
        char name[33]; memcpy(name, liste[i].device_name, 32); name[32] = 0;
        if (cb) cb(hex, name, liste[i].type == CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5, liste[i].remoteplay_enabled, ctx);
    }
    if (liste) chiaki_holepunch_free_device_list(&liste);
    return 0;
}

typedef struct { PRLog log; ChiakiHolepunchSession hp; atomic_bool abbruch; } PRHolepunch;

static bool pr_hex(const char *hex, uint8_t *out, size_t n) {
    if (strlen(hex) != n * 2) return false;
    for (size_t i = 0; i < n; i++) {
        unsigned int v;
        if (sscanf(hex + 2 * i, "%2x", &v) != 1) return false;
        out[i] = (uint8_t)v;
    }
    return true;
}

void *pr_holepunch_neu(const char *psn_token, int *fehler, PRLogCb log, void *logctx) {
    PRHolepunch *h = calloc(1, sizeof(PRHolepunch));
    if (!h) { if (fehler) *fehler = (int)CHIAKI_ERR_MEMORY; return NULL; }
    pr_log_init(&h->log, log, logctx);
    atomic_init(&h->abbruch, false);
    h->hp = chiaki_holepunch_session_init(psn_token, &h->log.log);
    if (!h->hp) { free(h); if (fehler) *fehler = (int)CHIAKI_ERR_MEMORY; return NULL; }
    if (fehler) *fehler = 0;
    return h;
}

int pr_holepunch_lauf(void *hp, const char *duid_hex, bool ps5) {
    PRHolepunch *h = hp;
    if (!h || !h->hp) return (int)CHIAKI_ERR_INVALID_DATA;
    uint8_t duid[32];
    if (!pr_hex(duid_hex, duid, sizeof(duid))) return (int)CHIAKI_ERR_INVALID_DATA;
    // zwischen den Schritten auf Abbruch prüfen (Chiaki setzt sein eigenes Abbruch-Merkmal nach einem Abbruch zurück)
    #define PR_HP_SCHRITT(x) do { if (atomic_load(&h->abbruch)) return (int)CHIAKI_ERR_CANCELED; ChiakiErrorCode e_ = (x); \
        if (e_ != CHIAKI_ERR_SUCCESS) return (int)(atomic_load(&h->abbruch) ? CHIAKI_ERR_CANCELED : e_); } while (0)
    PR_HP_SCHRITT(chiaki_holepunch_upnp_discover(h->hp));
    PR_HP_SCHRITT(chiaki_holepunch_session_create(h->hp));
    PR_HP_SCHRITT(holepunch_session_create_offer(h->hp));
    PR_HP_SCHRITT(chiaki_holepunch_session_start(h->hp, duid, ps5 ? CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5 : CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS4));
    PR_HP_SCHRITT(chiaki_holepunch_session_punch_hole(h->hp, CHIAKI_HOLEPUNCH_PORT_TYPE_CTRL));
    #undef PR_HP_SCHRITT
    if (atomic_load(&h->abbruch)) return (int)CHIAKI_ERR_CANCELED;
    return 0;
}

void *pr_holepunch_start(const char *psn_token, const char *duid_hex, bool ps5, int *fehler, PRLogCb log, void *logctx) {
    PRHolepunch *h = pr_holepunch_neu(psn_token, fehler, log, logctx);
    if (!h) return NULL;
    int e = pr_holepunch_lauf(h, duid_hex, ps5);
    if (e != 0) { pr_holepunch_ende(h); if (fehler) *fehler = e; return NULL; }
    if (fehler) *fehler = 0;
    return h;
}

void pr_holepunch_abbrechen(void *hp) {
    PRHolepunch *h = hp;
    if (!h) return;
    atomic_store(&h->abbruch, true);
    if (h->hp) chiaki_holepunch_main_thread_cancel(h->hp, false);
}

void pr_holepunch_ende(void *hp) {
    PRHolepunch *h = hp;
    if (!h) return;
    if (h->hp) chiaki_holepunch_session_fini(h->hp);
    free(h);
}

// MARK: Sitzung

struct PRSitzung {
    ChiakiSession session;
    PRLog log;
    ChiakiOpusDecoder opus;
    PRVideoCb vcb; PRTonFormatCb tfcb; PRTonCb tcb; PRHaptikCb hcb; PREreignisCb ecb; void *ctx;
    PRHolepunch *hp;
    char adresse[256];
    uint8_t trigger_l[10], trigger_r[10];
    bool hat_kopplung;
    uint8_t k_regist[16], k_rp[16];
    bool gestartet;
    ChiakiOrientationTracker lage;
    ChiakiAccelNewZero lage_null;
    bool bewegung_da;
    atomic_bool aus;          // true = keine Rückrufe mehr an Swift (Sitzung wird abgebaut)
};
#define PR_STUMM(s) (atomic_load(&(s)->aus))

static bool pr_video_cb(uint8_t *buf, size_t buf_size, int32_t frames_lost, bool frame_recovered, void *user) {
    PRSitzung *s = user;
    if (s->vcb && !PR_STUMM(s)) s->vcb(buf, buf_size, frames_lost, frame_recovered, s->ctx);
    return true;
}
static void pr_ton_format_cb(uint32_t channels, uint32_t rate, void *user) {
    PRSitzung *s = user;
    if (s->tfcb && !PR_STUMM(s)) s->tfcb(channels, rate, s->ctx);
}
static void pr_ton_cb(int16_t *buf, size_t frames, void *user) {
    PRSitzung *s = user;
    if (s->tcb && !PR_STUMM(s)) s->tcb(buf, frames, s->ctx);
}
static void pr_haptik_cb(uint8_t *buf, size_t size, void *user) {
    PRSitzung *s = user;
    if (s->hcb && !PR_STUMM(s)) s->hcb(buf, size, s->ctx);
}
static void pr_ereignis_cb(ChiakiEvent *e, void *user) {
    PRSitzung *s = user;
    if (!s->ecb || PR_STUMM(s)) return;
    switch (e->type) {
    case CHIAKI_EVENT_CONNECTED: s->ecb(PR_EREIGNIS_VERBUNDEN, 0, 0, "", s->ctx); break;
    case CHIAKI_EVENT_LOGIN_PIN_REQUEST: s->ecb(PR_EREIGNIS_PIN, e->login_pin_request.pin_incorrect ? 1 : 0, 0, "", s->ctx); break;
    case CHIAKI_EVENT_RUMBLE: s->ecb(PR_EREIGNIS_RUMBLE, e->rumble.left, e->rumble.right, "", s->ctx); break;
    case CHIAKI_EVENT_QUIT:
        s->ecb(PR_EREIGNIS_ENDE, (int)e->quit.reason, chiaki_quit_reason_is_error(e->quit.reason) ? 1 : 0,
               e->quit.reason_str ? e->quit.reason_str : chiaki_quit_reason_string(e->quit.reason), s->ctx);
        break;
    case CHIAKI_EVENT_TRIGGER_EFFECTS:
        memcpy(s->trigger_l, e->trigger_effects.left, 10); memcpy(s->trigger_r, e->trigger_effects.right, 10);
        s->ecb(PR_EREIGNIS_TRIGGER, e->trigger_effects.type_left, e->trigger_effects.type_right, "", s->ctx);
        break;
    case CHIAKI_EVENT_LED_COLOR:
        s->ecb(PR_EREIGNIS_LED, (e->led_state[0] << 16) | (e->led_state[1] << 8) | e->led_state[2], 0, "", s->ctx);
        break;
    case CHIAKI_EVENT_PLAYER_INDEX: s->ecb(PR_EREIGNIS_SPIELER, e->player_index, 0, "", s->ctx); break;
    case CHIAKI_EVENT_HOLEPUNCH: s->ecb(PR_EREIGNIS_HOLEPUNCH, e->data_holepunch.finished ? 1 : 0, 0, "", s->ctx); break;
    case CHIAKI_EVENT_NICKNAME_RECEIVED: {
        char n[0x21]; memcpy(n, e->server_nickname, 0x20); n[0x20] = 0;
        s->ecb(PR_EREIGNIS_SPITZNAME, 0, 0, n, s->ctx);
        break;
    }
    case CHIAKI_EVENT_VIDEO_FEC_FAILURE:
        s->ecb(PR_EREIGNIS_FEC, e->video_fec_failure.frame_index, e->video_fec_failure.idr_request_sent ? 1 : 0, "", s->ctx);
        break;
    case CHIAKI_EVENT_REGIST:
        memcpy(s->k_regist, e->host.rp_regist_key, 16); memcpy(s->k_rp, e->host.rp_key, 16); s->hat_kopplung = true;
        s->ecb(PR_EREIGNIS_GEKOPPELT, 0, 0, "", s->ctx);
        break;
    default: break;
    }
}

PRSitzung *pr_sitzung_neu(const char *adresse, const uint8_t *regist_key16, const uint8_t *morning16, const uint8_t *konto8,
                          bool ps5, PRVideo video, void *holepunch,
                          PRVideoCb vcb, PRTonFormatCb tfcb, PRTonCb tcb, PRHaptikCb hcb, PREreignisCb ecb, void *ctx,
                          PRLogCb log, void *logctx, int *fehler) {
    PRSitzung *s = calloc(1, sizeof(PRSitzung));
    if (!s) { if (fehler) *fehler = (int)CHIAKI_ERR_MEMORY; return NULL; }
    pr_log_init(&s->log, log, logctx);
    s->vcb = vcb; s->tfcb = tfcb; s->tcb = tcb; s->hcb = hcb; s->ecb = ecb; s->ctx = ctx;
    s->hp = holepunch;
    atomic_init(&s->aus, false);
    snprintf(s->adresse, sizeof(s->adresse), "%s", adresse ? adresse : "");

    ChiakiConnectInfo ci; memset(&ci, 0, sizeof(ci));
    ci.ps5 = ps5;
    ci.host = s->adresse;
    if (regist_key16) memcpy(ci.regist_key, regist_key16, sizeof(ci.regist_key));
    if (morning16) memcpy(ci.morning, morning16, sizeof(ci.morning));
    ci.video_profile.width = video.breite;
    ci.video_profile.height = video.hoehe;
    ci.video_profile.max_fps = video.fps;
    ci.video_profile.bitrate = video.bitrate_kbps;
    ci.video_profile.codec = video.codec == 2 ? CHIAKI_CODEC_H265_HDR : (video.codec == 1 ? CHIAKI_CODEC_H265 : CHIAKI_CODEC_H264);
    ci.video_profile_auto_downgrade = true;
    ci.enable_keyboard = false;
    ci.enable_dualsense = true;
    ci.audio_video_disabled = 0;
    ci.auto_regist = s->hp != NULL;
    ci.holepunch_session = s->hp ? s->hp->hp : NULL;
    ci.rudp_sock = NULL;
    if (konto8) memcpy(ci.psn_account_id, konto8, CHIAKI_PSN_ACCOUNT_ID_SIZE);
    ci.packet_loss_max = 0.05;
    ci.enable_idr_on_fec_failure = true;

    ChiakiErrorCode e = chiaki_session_init(&s->session, &ci, &s->log.log);
    if (e != CHIAKI_ERR_SUCCESS) { free(s); if (fehler) *fehler = (int)e; return NULL; }

    chiaki_opus_decoder_init(&s->opus, &s->log.log);
    chiaki_opus_decoder_set_cb(&s->opus, pr_ton_format_cb, pr_ton_cb, s);
    ChiakiAudioSink ton; chiaki_opus_decoder_get_sink(&s->opus, &ton);
    chiaki_session_set_audio_sink(&s->session, &ton);
    if (hcb) {
        ChiakiAudioSink haptik; memset(&haptik, 0, sizeof(haptik));
        haptik.user = s; haptik.frame_cb = pr_haptik_cb;
        chiaki_session_set_haptics_sink(&s->session, &haptik);
    }
    chiaki_orientation_tracker_init(&s->lage);
    chiaki_accel_new_zero_set_inactive(&s->lage_null, true);
    chiaki_session_set_video_sample_cb(&s->session, pr_video_cb, s);
    chiaki_session_set_event_cb(&s->session, pr_ereignis_cb, s);
    if (fehler) *fehler = 0;
    return s;
}

int pr_sitzung_start(PRSitzung *s) {
    if (!s) return (int)CHIAKI_ERR_INVALID_DATA;
    ChiakiErrorCode e = chiaki_session_start(&s->session);
    if (e == CHIAKI_ERR_SUCCESS) s->gestartet = true;
    return (int)e;
}

void pr_sitzung_stumm(PRSitzung *s) { if (s) atomic_store(&s->aus, true); }

void pr_sitzung_ende(PRSitzung *s) {
    if (!s) return;
    atomic_store(&s->aus, true);
    if (s->gestartet) {
        chiaki_session_stop(&s->session);
        chiaki_session_join(&s->session);
    }
    chiaki_session_fini(&s->session);
    chiaki_opus_decoder_fini(&s->opus);
    if (s->hp) pr_holepunch_ende(s->hp);
    free(s);
}

int pr_sitzung_idr(PRSitzung *s) { return s ? (int)chiaki_session_request_idr(&s->session) : -1; }
int pr_sitzung_pin(PRSitzung *s, const char *pin) {
    if (!s || !pin) return -1;
    return (int)chiaki_session_set_login_pin(&s->session, (const uint8_t *)pin, strlen(pin));
}
int pr_sitzung_schlafen(PRSitzung *s) { return s ? (int)chiaki_session_goto_bed(&s->session) : -1; }
void pr_trigger_daten(PRSitzung *s, uint8_t *l, uint8_t *r) { if (s) { memcpy(l, s->trigger_l, 10); memcpy(r, s->trigger_r, 10); } }
bool pr_letzte_kopplung(PRSitzung *s, uint8_t *rk, uint8_t *rp) {
    if (!s || !s->hat_kopplung) return false;
    memcpy(rk, s->k_regist, 16); memcpy(rp, s->k_rp, 16);
    return true;
}
double pr_sitzung_bitrate(PRSitzung *s) { return s ? s->session.stream_connection.measured_bitrate : 0; }
/* Paketverlust der letzten 200 ms (0…1) aus der Staukontrolle von Chiaki; -1 = keine Sitzung */
double pr_sitzung_verlust(PRSitzung *s) { return s ? s->session.stream_connection.congestion_control.packet_loss : -1; }

int pr_sitzung_controller(PRSitzung *s, const PRController *c) {
    if (!s || !c) return -1;
    ChiakiControllerState st;
    chiaki_controller_state_set_idle(&st);
    st.buttons = c->knoepfe;
    st.l2_state = c->l2; st.r2_state = c->r2;
    st.left_x = c->lx; st.left_y = c->ly; st.right_x = c->rx; st.right_y = c->ry;
    st.gyro_x = c->gyro_x; st.gyro_y = c->gyro_y; st.gyro_z = c->gyro_z;
    st.accel_x = c->acc_x; st.accel_y = c->acc_y; st.accel_z = c->acc_z;
    st.orient_x = c->or_x; st.orient_y = c->or_y; st.orient_z = c->or_z; st.orient_w = c->or_w;
    if (s->bewegung_da) chiaki_orientation_tracker_apply_to_controller_state(&s->lage, &st);
    for (int i = 0; i < 2; i++) {
        st.touches[i].id = c->touch_id[i];
        st.touches[i].x = c->touch_x[i];
        st.touches[i].y = c->touch_y[i];
    }
    return (int)chiaki_session_set_controller_state(&s->session, &st);
}

void pr_sitzung_bewegung(PRSitzung *s, float gx, float gy, float gz, float ax, float ay, float az, uint32_t zeit_us) {
    if (!s) return;
    chiaki_orientation_tracker_update(&s->lage, gx, gy, gz, ax, ay, az, &s->lage_null, false, zeit_us);
    s->bewegung_da = true;
}
