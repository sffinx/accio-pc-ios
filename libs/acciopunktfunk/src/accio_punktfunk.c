#include "accio_punktfunk.h"
#include <stdlib.h>
#include <string.h>

PunktfunkConnection *AccioPunktfunkOpen(const PunktfunkConnectOpts *o,
                                      PunktfunkStatus *status) {
    return AccioPunktfunkOpenObserved(o, NULL, status);
}

PunktfunkConnection *AccioPunktfunkOpenObserved(const PunktfunkConnectOpts *o,
                                              uint8_t observed[32],
                                              PunktfunkStatus *status) {
    if (observed) memset(observed, 0, 32);
    if (status) *status = PUNKTFUNK_STATUS_INVALID_ARG;
    if (!status || !o || o->struct_size != sizeof(*o) ||
        punktfunk_abi_version() != 87 || !o->host || !o->host[0] || !o->port ||
        !o->pin_sha256 || !o->client_cert_pem || !o->client_cert_pem[0] ||
        !o->client_key_pem || !o->client_key_pem[0] ||
        o->width < 2 || o->height < 2 || !o->refresh_hz ||
        !o->timeout_ms || !o->video_codecs) {
        return NULL;
    }
    return punktfunk_connect_opts(o, observed, status);
}

void AccioPunktfunkClose(PunktfunkConnection *c, bool quit) {
    if (quit) punktfunk_connection_disconnect_quit(c);
    punktfunk_connection_close(c);
}

PunktfunkStatus AccioPunktfunkMousePosition(PunktfunkConnection *c,
                                          int16_t x, int16_t y,
                                          int16_t width, int16_t height) {
    if (width < 2 || height < 2) return PUNKTFUNK_STATUS_INVALID_ARG;
    /* L'appelant transmet width-1 et height-1 : le dernier pixel atteint le bord. */
    PunktfunkInputEvent e = {0};
    e.kind = PUNKTFUNK_INPUT_KIND_MOUSE_MOVE_ABS;
    e.x = x;
    e.y = y;
    e.flags = ((uint32_t)(width - 1) << 16) | (uint32_t)(height - 1);
    return punktfunk_connection_send_input(c, &e);
}

PunktfunkStatus AccioPunktfunkMouseMove(PunktfunkConnection *c, int16_t dx, int16_t dy) {
    PunktfunkInputEvent e = {0};
    e.kind = PUNKTFUNK_INPUT_KIND_MOUSE_MOVE;
    e.x = dx;
    e.y = dy;
    return punktfunk_connection_send_input(c, &e);
}

PunktfunkStatus AccioPunktfunkMouseButton(PunktfunkConnection *c,
                                        uint8_t action, uint8_t button) {
    if ((action != 0x07 && action != 0x08) || button < 1 || button > 5)
        return PUNKTFUNK_STATUS_INVALID_ARG;
    PunktfunkInputEvent e = {0};
    e.kind = action == 0x07 ? PUNKTFUNK_INPUT_KIND_MOUSE_BUTTON_DOWN
                          : PUNKTFUNK_INPUT_KIND_MOUSE_BUTTON_UP;
    e.code = button;
    return punktfunk_connection_send_input(c, &e);
}

PunktfunkStatus AccioPunktfunkScroll(PunktfunkConnection *c,
                                   int16_t amount, bool horizontal) {
    if (!c) return PUNKTFUNK_STATUS_INVALID_ARG;
    if (!amount) return PUNKTFUNK_STATUS_OK;
    PunktfunkInputEvent e = {0};
    e.kind = PUNKTFUNK_INPUT_KIND_MOUSE_SCROLL;
    e.code = horizontal ? 1 : 0;
    e.x = amount;
    /* Unités de 120 par cran déjà calculées par Accio, sans conversion précise. */
    return punktfunk_connection_send_input(c, &e);
}

PunktfunkStatus AccioPunktfunkKeyboard(PunktfunkConnection *c, uint16_t key,
                                     uint8_t action, uint8_t modifiers, uint8_t flags) {
    if ((action != 0x03 && action != 0x04) || (flags & ~1u) || (modifiers & ~31u))
        return PUNKTFUNK_STATUS_INVALID_ARG;
    PunktfunkInputEvent event = {0};
    event.kind = action == 0x03 ? PUNKTFUNK_INPUT_KIND_KEY_DOWN : PUNKTFUNK_INPUT_KIND_KEY_UP;
    event.code = key & 0xff;
    event.flags = modifiers | ((flags & 1u) ? 0x00010000u : 0);
    return punktfunk_connection_send_input(c, &event);
}

PunktfunkStatus AccioPunktfunkShortcut(PunktfunkConnection *c, uint8_t key, uint8_t modifiers) {
    if (!c || !key || (modifiers & ~15u)) return PUNKTFUNK_STATUS_INVALID_ARG;
    /* Ctrl, Maj, Alt, Windows. Le même ordre qu'au clavier, relâché en sens inverse. */
    static const struct { uint8_t mask, vk; } mods[] = {
        {2, 0xa2}, {1, 0xa0}, {4, 0xa4}, {8, 0x5b}
    };
    uint8_t held = 0;
    PunktfunkStatus status = PUNKTFUNK_STATUS_OK;
    const size_t count = sizeof(mods) / sizeof(mods[0]);
    for (size_t i = 0; i < count; ++i) {
        if (!(modifiers & mods[i].mask)) continue;
        status = AccioPunktfunkKeyboard(c, mods[i].vk, 3, held | mods[i].mask, 0);
        if (status != PUNKTFUNK_STATUS_OK) break;
        held |= mods[i].mask;
    }
    if (status == PUNKTFUNK_STATUS_OK) {
        /* La lettre désigne le caractère du clavier du PC, y compris Z sur AZERTY. */
        const uint8_t semantic = key >= 'A' && key <= 'Z';
        status = AccioPunktfunkKeyboard(c, key, 3, held, semantic);
        if (status == PUNKTFUNK_STATUS_OK)
            status = AccioPunktfunkKeyboard(c, key, 4, held, semantic);
    }
    /* Même en cas de refus, relâcher les modificateurs déjà envoyés. */
    for (size_t i = count; i > 0; --i) {
        const uint8_t mask = mods[i - 1].mask;
        if (!(held & mask)) continue;
        held &= ~mask;
        PunktfunkStatus release = AccioPunktfunkKeyboard(c, mods[i - 1].vk, 4, held, 0);
        if (status == PUNKTFUNK_STATUS_OK) status = release;
    }
    return status;
}

/* Une valeur scalaire Unicode, sans lecture après la fin du tampon. */
static bool next_scalar(const uint8_t *text, size_t length, size_t *offset, uint32_t *scalar) {
    size_t i = *offset;
    if (i >= length) return false;
    uint8_t first = text[i++];
    unsigned extra;
    uint32_t minimum;
    if (first < 0x80) { *scalar = first; *offset = i; return true; }
    if (first >= 0xc2 && first <= 0xdf) { extra = 1; minimum = 0x80; *scalar = first & 0x1f; }
    else if (first >= 0xe0 && first <= 0xef) { extra = 2; minimum = 0x800; *scalar = first & 0xf; }
    else if (first >= 0xf0 && first <= 0xf4) { extra = 3; minimum = 0x10000; *scalar = first & 7; }
    else return false;
    if (extra > length - i) return false;
    while (extra--) {
        uint8_t byte = text[i++];
        if ((byte & 0xc0) != 0x80) return false;
        *scalar = (*scalar << 6) | (byte & 0x3f);
    }
    if (*scalar < minimum || *scalar > 0x10ffff || (*scalar >= 0xd800 && *scalar <= 0xdfff)) return false;
    *offset = i;
    return true;
}

PunktfunkStatus AccioPunktfunkText(PunktfunkConnection *c, const char *text, size_t length) {
    if (!c || (!text && length)) return PUNKTFUNK_STATUS_INVALID_ARG;
    size_t offset = 0;
    uint32_t scalar = 0;
    while (offset < length) {
        if (!next_scalar((const uint8_t *)text, length, &offset, &scalar)) return PUNKTFUNK_STATUS_INVALID_ARG;
    }
    if (!length) return PUNKTFUNK_STATUS_OK;
    uint8_t caps = 0;
    PunktfunkStatus status = punktfunk_connection_host_caps(c, &caps);
    if (status != PUNKTFUNK_STATUS_OK) return status;
    if (!(caps & PUNKTFUNK_HOST_CAP_TEXT_INPUT)) return PUNKTFUNK_STATUS_UNSUPPORTED;
    offset = 0;
    while (offset < length) {
        if (!next_scalar((const uint8_t *)text, length, &offset, &scalar)) return PUNKTFUNK_STATUS_INVALID_ARG;
        PunktfunkInputEvent event = {0};
        event.kind = PUNKTFUNK_INPUT_KIND_TEXT_INPUT;
        event.code = scalar;
        status = punktfunk_connection_send_input(c, &event);
        if (status != PUNKTFUNK_STATUS_OK) return status;
    }
    return PUNKTFUNK_STATUS_OK;
}

/* Retirer seulement les manettes créées dans cette session. */
static PunktfunkStatus syncPads(PunktfunkConnection *c, AccioPunktfunkPads *pads, uint16_t mask) {
    uint8_t caps = 0;
    PunktfunkStatus status = punktfunk_connection_host_caps(c, &caps);
    if (status != PUNKTFUNK_STATUS_OK) return status;
    if (!(caps & PUNKTFUNK_HOST_CAP_GAMEPAD_STATE)) return PUNKTFUNK_STATUS_UNSUPPORTED;
    for (uint8_t pad = 0; pad < 16; ++pad) {
        uint16_t bit = (uint16_t)(1u << pad);
        if ((pads->active & bit) && !(mask & bit)) {
            PunktfunkInputEvent event = {0};
            event.kind = PUNKTFUNK_INPUT_KIND_GAMEPAD_REMOVE;
            event.flags = pad;
            status = punktfunk_connection_send_input(c, &event);
            if (status != PUNKTFUNK_STATUS_OK) return status;
            pads->active &= (uint16_t)~bit;
        }
    }
    return PUNKTFUNK_STATUS_OK;
}

PunktfunkStatus AccioPunktfunkPadArrival(PunktfunkConnection *c,
    AccioPunktfunkPads *pads, uint8_t pad, uint16_t mask) {
    if (!c || !pads || pad >= 16) return PUNKTFUNK_STATUS_INVALID_ARG;
    PunktfunkStatus status = syncPads(c, pads, mask);
    if (status != PUNKTFUNK_STATUS_OK) return status;
    uint16_t bit = (uint16_t)(1u << pad);
    if (!(mask & bit) || (pads->active & bit)) return PUNKTFUNK_STATUS_OK;
    PunktfunkInputEvent event = {0};
    event.kind = PUNKTFUNK_INPUT_KIND_GAMEPAD_ARRIVAL;
    event.code = PUNKTFUNK_GAMEPAD_XBOX360;
    event.flags = pad;
    status = punktfunk_connection_send_input(c, &event);
    if (status == PUNKTFUNK_STATUS_OK) pads->active |= bit;
    return status;
}

PunktfunkStatus AccioPunktfunkPadState(PunktfunkConnection *c,
    AccioPunktfunkPads *pads, uint8_t pad, uint16_t mask, uint32_t buttons,
    uint8_t leftTrigger, uint8_t rightTrigger, int16_t lx, int16_t ly, int16_t rx, int16_t ry) {
    PunktfunkStatus status = AccioPunktfunkPadArrival(c, pads, pad, mask);
    if (status != PUNKTFUNK_STATUS_OK || !(mask & (1u << pad))) return status;
    PunktfunkInputEvent event = {0};
    event.kind = PUNKTFUNK_INPUT_KIND_GAMEPAD_STATE;
    event.code = buttons;
    event.x = (int32_t)(((uint32_t)(uint16_t)lx << 16) | (uint16_t)ly);
    event.y = (int32_t)(((uint32_t)(uint16_t)rx << 16) | (uint16_t)ry);
    event.flags = ((uint32_t)leftTrigger << 16) | ((uint32_t)rightTrigger << 8) | pad;
    return punktfunk_connection_send_input(c, &event);
}

PunktfunkStatus AccioPunktfunkCopyNextVideo(PunktfunkConnection *c,
                                         PunktfunkFrame *frame, uint32_t timeoutMs) {
    if (!frame) return PUNKTFUNK_STATUS_INVALID_ARG;
    memset(frame, 0, sizeof(*frame));
    PunktfunkFrame borrowed = {0};
    PunktfunkStatus status = punktfunk_connection_next_au(c, &borrowed, timeoutMs);
    if (status != PUNKTFUNK_STATUS_OK) return status;
    if (!borrowed.data || !borrowed.len) return PUNKTFUNK_STATUS_BAD_PACKET;
    uint8_t *copy = malloc(borrowed.len);
    if (!copy) return PUNKTFUNK_STATUS_IO;
    memcpy(copy, borrowed.data, borrowed.len);
    *frame = borrowed;
    frame->data = copy;
    return PUNKTFUNK_STATUS_OK;
}

bool AccioPunktfunkRttMillis(PunktfunkConnection *c, double *milliseconds) {
    if (!milliseconds) return false;
    uint32_t us = 0;
    if (punktfunk_connection_rtt_us(c, &us) != PUNKTFUNK_STATUS_OK || !us) return false;
    *milliseconds = us / 1000.0;
    return true;
}

static void store16(uint8_t *out, uint16_t value) {
    out[0] = (uint8_t)(value >> 8);
    out[1] = (uint8_t)value;
}

static void store32(uint8_t *out, uint32_t value) {
    store16(out, (uint16_t)(value >> 16));
    store16(out + 2, (uint16_t)value);
}

void AccioPunktfunkHdrBytes(const PunktfunkHdrMeta *m, uint8_t mastering[24], uint8_t light[4]) {
    for (size_t i = 0; i < 3; ++i) {
        store16(mastering + i * 4, m->display_primaries_x[i]);
        store16(mastering + i * 4 + 2, m->display_primaries_y[i]);
    }
    store16(mastering + 12, m->white_point_x);
    store16(mastering + 14, m->white_point_y);
    store32(mastering + 16, m->max_display_mastering_luminance);
    store32(mastering + 20, m->min_display_mastering_luminance);
    store16(light, m->max_cll);
    store16(light + 2, m->max_fall);
}

static size_t videoPrefix(const uint8_t *data, size_t length) {
    if (length >= 3 && data[0] == 0 && data[1] == 0) {
        if (data[2] == 1) return 3;
        if (length >= 4 && data[2] == 0 && data[3] == 1) return 4;
    }
    return 0;
}

PunktfunkStatus AccioPunktfunkNextVideoPart(const PunktfunkFrame *frame, uint8_t codec,
                                         size_t *offset, const uint8_t **data,
                                         size_t *length, enum AccioVideoPart *type) {
    if (!frame || !offset || !data || !length || !type || !frame->data ||
        !frame->len || *offset > frame->len) return PUNKTFUNK_STATUS_INVALID_ARG;
    *data = NULL;
    *length = 0;
    *type = ACCIO_VIDEO_PICTURE;
    if (*offset == frame->len) return PUNKTFUNK_STATUS_NO_FRAME;
    if (codec == PUNKTFUNK_CODEC_AV1) {
        if (*offset) return PUNKTFUNK_STATUS_INVALID_ARG;
        *data = frame->data;
        *length = frame->len;
        *offset = frame->len;
        return PUNKTFUNK_STATUS_OK;
    }
    if (codec != PUNKTFUNK_CODEC_H264 && codec != PUNKTFUNK_CODEC_HEVC)
        return PUNKTFUNK_STATUS_UNSUPPORTED;
    size_t start = *offset;
    size_t prefix = videoPrefix(frame->data + start, frame->len - start);
    size_t header = codec == PUNKTFUNK_CODEC_HEVC ? 2 : 1;
    if (!prefix || frame->len - start < prefix + header) return PUNKTFUNK_STATUS_BAD_PACKET;
    size_t end = start + prefix + header;
    while (end < frame->len && !videoPrefix(frame->data + end, frame->len - end)) ++end;
    uint8_t nal = frame->data[start + prefix];
    if (nal & 0x80) return PUNKTFUNK_STATUS_BAD_PACKET;
    if (codec == PUNKTFUNK_CODEC_H264) {
        if ((nal & 31) == 7) *type = ACCIO_VIDEO_SPS;
        else if ((nal & 31) == 8) *type = ACCIO_VIDEO_PPS;
    } else {
        if (!(frame->data[start + prefix + 1] & 7)) return PUNKTFUNK_STATUS_BAD_PACKET;
        switch ((nal >> 1) & 63) {
            case 32: *type = ACCIO_VIDEO_VPS; break;
            case 33: *type = ACCIO_VIDEO_SPS; break;
            case 34: *type = ACCIO_VIDEO_PPS; break;
        }
    }
    start += prefix - 3;
    *data = frame->data + start;
    *length = end - start;
    *offset = end;
    return PUNKTFUNK_STATUS_OK;
}
