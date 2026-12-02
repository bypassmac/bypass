// Mikrofon für PlayStation Remote Play: Funktionen aus libchiaki (chiaki-ng, schon statisch gelinkt) ohne Chiakis Kopfdateien.
// Alle Zeiger sind undurchsichtig: Sitzung = PRSitzung* (ChiakiSession ist dort das erste Feld), Kodierer/Kopf/Log = eigener Speicher (mikrofon.swift).
#ifndef MIKRO_BRUECKE_H
#define MIKRO_BRUECKE_H
#include <stdint.h>
#include <stdbool.h>
void chiaki_opus_encoder_init(void *encoder, void *log);
void chiaki_opus_encoder_fini(void *encoder);
void chiaki_opus_encoder_header(void *header, void *encoder, void *session);
void chiaki_opus_encoder_frame(int16_t *pcm_buf, void *encoder);
void chiaki_audio_header_set(void *audio_header, uint8_t channels, uint8_t bits, uint32_t rate, uint32_t frame_size);
int chiaki_session_connect_microphone(void *session);
int chiaki_session_toggle_microphone(void *session, bool muted);
#endif
