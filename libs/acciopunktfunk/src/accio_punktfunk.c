#include "accio_punktfunk.h"
#include <stdlib.h>
#include <string.h>

PunktfunkConnection *AccioPunktfunkOpen(const PunktfunkConnectOpts *o,
                                      PunktfunkStatus *status) {
    if (status) *status = PUNKTFUNK_STATUS_INVALID_ARG;
    if (!status || !o || o->struct_size != sizeof(*o) ||
        punktfunk_abi_version() != 84 || !o->host || !o->host[0] || !o->port ||
        !o->pin_sha256 || !o->client_cert_pem || !o->client_cert_pem[0] ||
        !o->client_key_pem || !o->client_key_pem[0] ||
        o->width < 2 || o->height < 2 || !o->refresh_hz ||
        !o->timeout_ms || !o->video_codecs) {
        return NULL;
    }
    return punktfunk_connect_opts(o, NULL, status);
}

void AccioPunktfunkClose(PunktfunkConnection *c, bool quit) {
    if (quit) punktfunk_connection_disconnect_quit(c);
    punktfunk_connection_close(c);
}

PunktfunkStatus AccioPunktfunkMousePosition(PunktfunkConnection *c,
                                          int16_t x, int16_t y,
                                          int16_t width, int16_t height) {
    if (width < 2 || height < 2) return PUNKTFUNK_STATUS_INVALID_ARG;
    /* Moonlight transmet width-1 et height-1 : le dernier pixel atteint le bord. */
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
