#include "accio_punktfunk.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
static void pause_ms(void) { Sleep(10); }
#else
#include <time.h>
static void pause_ms(void) { struct timespec d = {0, 10000000}; nanosleep(&d, NULL); }
#endif

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Échec ligne %d : %s\n", __LINE__, #condition); exit(1); \
} } while (0)

static void expect_input(PunktfunkDemoHost *host, PunktfunkInputKind kind,
                         uint32_t code, int32_t x, int32_t y, uint32_t flags) {
    PunktfunkInputEvent event = {0};
    bool found = false;
    for (int i = 0; i < 200 && !found; ++i) {
        found = punktfunk_demo_host_next_input(host, &event);
        if (!found) pause_ms();
    }
    CHECK(found);
    CHECK(event.kind == kind && event.code == code);
    CHECK(event.x == x && event.y == y && event.flags == flags);
}

static void check_video_parts(void) {
    const uint8_t h264[] = {0,0,0,1,0x67,0x11, 0,0,1,0x68,0x22, 0,0,0,1,0x65,0x33};
    const uint8_t hevc[] = {0,0,1,0x40,1,0x11, 0,0,0,1,0x42,1,0x22,
                            0,0,1,0x44,1,0x33, 0,0,1,0x26,1,0x44};
    const enum AccioVideoPart want[][4] = {
        {ACCIO_VIDEO_SPS, ACCIO_VIDEO_PPS, ACCIO_VIDEO_PICTURE},
        {ACCIO_VIDEO_VPS, ACCIO_VIDEO_SPS, ACCIO_VIDEO_PPS, ACCIO_VIDEO_PICTURE}
    };
    for (unsigned codec = 0; codec < 2; ++codec) {
        PunktfunkFrame frame = {0};
        frame.data = codec ? hevc : h264;
        frame.len = codec ? sizeof(hevc) : sizeof(h264);
        size_t offset = 0, length = 0;
        const uint8_t *part = NULL;
        enum AccioVideoPart type;
        for (unsigned i = 0; i < 3 + codec; ++i) {
            CHECK(AccioPunktfunkNextVideoPart(&frame, codec ? PUNKTFUNK_CODEC_HEVC : PUNKTFUNK_CODEC_H264,
                &offset, &part, &length, &type) == PUNKTFUNK_STATUS_OK);
            CHECK(type == want[codec][i]);
            CHECK(length == 5 + codec && part[0] == 0 && part[1] == 0 && part[2] == 1);
        }
        CHECK(offset == frame.len);
        CHECK(AccioPunktfunkNextVideoPart(&frame, PUNKTFUNK_CODEC_H264,
            &offset, &part, &length, &type) == PUNKTFUNK_STATUS_NO_FRAME);
    }
    const uint8_t bad[] = {0,0,1,0x40};
    PunktfunkFrame frame = {0};
    frame.data = bad; frame.len = sizeof(bad);
    size_t offset = 0, length = 0;
    const uint8_t *part = NULL;
    enum AccioVideoPart type;
    CHECK(AccioPunktfunkNextVideoPart(&frame, PUNKTFUNK_CODEC_HEVC,
        &offset, &part, &length, &type) == PUNKTFUNK_STATUS_BAD_PACKET);
    CHECK(offset == 0);
    frame.len = 3;
    CHECK(AccioPunktfunkNextVideoPart(&frame, PUNKTFUNK_CODEC_H264,
        &offset, &part, &length, &type) == PUNKTFUNK_STATUS_BAD_PACKET);
    CHECK(AccioPunktfunkNextVideoPart(&frame, PUNKTFUNK_CODEC_AV1,
        &offset, &part, &length, &type) == PUNKTFUNK_STATUS_OK);
    CHECK(part == bad && length == 3 && type == ACCIO_VIDEO_PICTURE);
    offset = 4;
    CHECK(AccioPunktfunkNextVideoPart(&frame, PUNKTFUNK_CODEC_H264,
        &offset, &part, &length, &type) == PUNKTFUNK_STATUS_INVALID_ARG);
}

/* Les copies de récupération du moteur peuvent précéder le rapport attendu. */
static PunktfunkInputEvent expect_pad(PunktfunkDemoHost *host, PunktfunkInputKind kind,
                                     uint8_t pad, uint32_t buttons) {
    PunktfunkInputEvent event = {0};
    for (int i = 0; i < 400; ++i) {
        if (punktfunk_demo_host_next_input(host, &event)) {
            if (event.kind == kind && (uint8_t)event.flags == pad &&
                (kind != PUNKTFUNK_INPUT_KIND_GAMEPAD_STATE || event.code == buttons)) return event;
        } else pause_ms();
    }
    CHECK(false);
    return event;
}

static void check_pads(PunktfunkConnection *connection, PunktfunkDemoHost *host) {
    AccioPunktfunkPads pads = {0};
    CHECK(AccioPunktfunkPadState(connection, &pads, 16, 1, 0, 0, 0, 0, 0, 0, 0) == PUNKTFUNK_STATUS_INVALID_ARG);
    CHECK(AccioPunktfunkPadArrival(connection, NULL, 0, 1) == PUNKTFUNK_STATUS_INVALID_ARG);
    CHECK(pads.active == 0);
    CHECK(AccioPunktfunkPadState(connection, &pads, 0, 1, 0x003fffff, 255, 123, -32768, 32767, -1, 1) == 0);
    PunktfunkInputEvent event = expect_pad(host, PUNKTFUNK_INPUT_KIND_GAMEPAD_ARRIVAL, 0, 0);
    CHECK(event.code == PUNKTFUNK_GAMEPAD_XBOX360);
    event = expect_pad(host, PUNKTFUNK_INPUT_KIND_GAMEPAD_STATE, 0, 0x003fffff);
    CHECK((uint32_t)event.x == 0x80007fffu && (uint32_t)event.y == 0xffff0001u);
    CHECK(((event.flags >> 16) & 255) == 255 && ((event.flags >> 8) & 255) == 123);
    CHECK((event.flags >> 24) == 1 && pads.active == 1);
    CHECK(AccioPunktfunkPadState(connection, &pads, 15, 0x8001, 0x1000, 0, 255, 1, -1, 32767, -32768) == 0);
    event = expect_pad(host, PUNKTFUNK_INPUT_KIND_GAMEPAD_STATE, 15, 0x1000);
    CHECK((uint32_t)event.x == 0x0001ffffu && (uint32_t)event.y == 0x7fff8000u);
    CHECK((event.flags >> 24) == 1 && pads.active == 0x8001);
    CHECK(AccioPunktfunkPadState(connection, &pads, 0, 1, 0, 0, 0, 0, 0, 0, 0) == 0);
    event = expect_pad(host, PUNKTFUNK_INPUT_KIND_GAMEPAD_REMOVE, 15, 0);
    CHECK((event.flags >> 24) > 1 && pads.active == 1);
    event = expect_pad(host, PUNKTFUNK_INPUT_KIND_GAMEPAD_STATE, 0, 0);
    CHECK(event.x == 0 && event.y == 0 && (event.flags & 0x00ffffff) == 0);
    CHECK(AccioPunktfunkPadState(connection, &pads, 0, 0, 0, 0, 0, 0, 0, 0, 0) == 0);
    event = expect_pad(host, PUNKTFUNK_INPUT_KIND_GAMEPAD_REMOVE, 0, 0);
    uint8_t removedSequence = (uint8_t)(event.flags >> 24);
    CHECK(pads.active == 0);
    CHECK(AccioPunktfunkPadState(connection, &pads, 0, 1, 0x2000, 0, 0, 0, 0, 0, 0) == 0);
    event = expect_pad(host, PUNKTFUNK_INPUT_KIND_GAMEPAD_STATE, 0, 0x2000);
    CHECK((uint8_t)((event.flags >> 24) - removedSequence) > 0);
    CHECK(pads.active == 1);
}

int main(void) {
    const PunktfunkHdrMeta hdr = {
        {0x1122, 0x3344, 0x5566}, {0x7788, 0x99aa, 0xbbcc}, 0xddee, 0xff00,
        0x12345678, 0x87654321, 0x0123, 0x4567
    };
    const uint8_t expectedMastering[] = {0x11,0x22,0x77,0x88,0x33,0x44,0x99,0xaa,
        0x55,0x66,0xbb,0xcc,0xdd,0xee,0xff,0x00,0x12,0x34,0x56,0x78,0x87,0x65,0x43,0x21};
    const uint8_t expectedLight[] = {0x01,0x23,0x45,0x67};
    uint8_t mastering[24], light[4];
    AccioPunktfunkHdrBytes(&hdr, mastering, light);
    CHECK(memcmp(mastering, expectedMastering, sizeof(mastering)) == 0);
    CHECK(memcmp(light, expectedLight, sizeof(light)) == 0);
    check_video_parts();
    CHECK(punktfunk_abi_version() == 87);
    PunktfunkDemoHost *host = punktfunk_demo_host_start(PUNKTFUNK_CODEC_H264);
    CHECK(host != NULL);
    uint8_t pin[32];
    char cert[4096], key[4096];
    CHECK(punktfunk_demo_host_fingerprint(host, pin) == PUNKTFUNK_STATUS_OK);
    CHECK(punktfunk_generate_identity(cert, sizeof(cert), key, sizeof(key)) == PUNKTFUNK_STATUS_OK);
    PunktfunkConnectOpts options = {0};
    options.struct_size = sizeof(options);
    options.host = "127.0.0.1";
    options.port = punktfunk_demo_host_port(host);
    options.width = 1920;
    options.height = 1080;
    options.refresh_hz = 60;
    options.video_codecs = PUNKTFUNK_CODEC_H264;
    options.timeout_ms = 3000;
    PunktfunkStatus status;
    CHECK(AccioPunktfunkOpen(&options, &status) == NULL);
    CHECK(status == PUNKTFUNK_STATUS_INVALID_ARG);
    options.pin_sha256 = pin;
    CHECK(AccioPunktfunkOpen(&options, &status) == NULL);
    options.client_cert_pem = cert;
    options.client_key_pem = key;
    uint8_t wrong[32] = {0};
    options.pin_sha256 = wrong;
    CHECK(AccioPunktfunkOpen(&options, &status) == NULL);
    CHECK(status != PUNKTFUNK_STATUS_OK);
    options.pin_sha256 = pin;
    uint8_t observed[32] = {0};
    PunktfunkConnection *connection = AccioPunktfunkOpenObserved(&options, observed, &status);
    CHECK(connection != NULL && status == PUNKTFUNK_STATUS_OK);
    CHECK(memcmp(observed, pin, sizeof(pin)) == 0);

    CHECK(AccioPunktfunkMousePosition(connection, 1919, 1079, 1920, 1080) == 0);
    expect_input(host, PUNKTFUNK_INPUT_KIND_MOUSE_MOVE_ABS, 0, 1919, 1079, (1919u << 16) | 1079u);
    CHECK(AccioPunktfunkMousePosition(connection, 0, 0, 1, 1080) == PUNKTFUNK_STATUS_INVALID_ARG);
    CHECK(AccioPunktfunkMouseMove(connection, -12, 27) == 0);
    expect_input(host, PUNKTFUNK_INPUT_KIND_MOUSE_MOVE, 0, -12, 27, 0);
    for (uint8_t button = 1; button <= 5; ++button) {
        CHECK(AccioPunktfunkMouseButton(connection, 0x07, button) == 0);
        expect_input(host, PUNKTFUNK_INPUT_KIND_MOUSE_BUTTON_DOWN, button, 0, 0, 0);
        CHECK(AccioPunktfunkMouseButton(connection, 0x08, button) == 0);
        expect_input(host, PUNKTFUNK_INPUT_KIND_MOUSE_BUTTON_UP, button, 0, 0, 0);
    }
    const int16_t deltas[] = {1, -1, 119, -119, 120, -120, 32767, -32768};
    for (int axis = 0; axis < 2; ++axis) {
        for (size_t i = 0; i < sizeof(deltas)/sizeof(deltas[0]); ++i) {
            CHECK(AccioPunktfunkScroll(connection, deltas[i], axis != 0) == 0);
            expect_input(host, PUNKTFUNK_INPUT_KIND_MOUSE_SCROLL, axis, deltas[i], 0, 0);
        }
    }

    for (uint8_t flags = 0; flags <= 1; ++flags) {
        CHECK(AccioPunktfunkKeyboard(connection, 0x8041, 0x03, 3, flags) == 0);
        expect_input(host, PUNKTFUNK_INPUT_KIND_KEY_DOWN, 0x41, 0, 0, 3u | ((uint32_t)flags << 16));
        CHECK(AccioPunktfunkKeyboard(connection, 0x8041, 0x04, 3, flags) == 0);
        expect_input(host, PUNKTFUNK_INPUT_KIND_KEY_UP, 0x41, 0, 0, 3u | ((uint32_t)flags << 16));
    }
    CHECK(AccioPunktfunkShortcut(connection, 'Z', 0x10) == PUNKTFUNK_STATUS_INVALID_ARG);
    CHECK(AccioPunktfunkShortcut(connection, 'Z', 2) == 0);
    expect_input(host, PUNKTFUNK_INPUT_KIND_KEY_DOWN, 0xa2, 0, 0, 2);
    expect_input(host, PUNKTFUNK_INPUT_KIND_KEY_DOWN, 'Z', 0, 0, 0x10002);
    expect_input(host, PUNKTFUNK_INPUT_KIND_KEY_UP, 'Z', 0, 0, 0x10002);
    expect_input(host, PUNKTFUNK_INPUT_KIND_KEY_UP, 0xa2, 0, 0, 0);
    CHECK(AccioPunktfunkShortcut(connection, 9, 6) == 0);
    expect_input(host, PUNKTFUNK_INPUT_KIND_KEY_DOWN, 0xa2, 0, 0, 2);
    expect_input(host, PUNKTFUNK_INPUT_KIND_KEY_DOWN, 0xa4, 0, 0, 6);
    expect_input(host, PUNKTFUNK_INPUT_KIND_KEY_DOWN, 9, 0, 0, 6);
    expect_input(host, PUNKTFUNK_INPUT_KIND_KEY_UP, 9, 0, 0, 6);
    expect_input(host, PUNKTFUNK_INPUT_KIND_KEY_UP, 0xa4, 0, 0, 2);
    expect_input(host, PUNKTFUNK_INPUT_KIND_KEY_UP, 0xa2, 0, 0, 0);
    CHECK(AccioPunktfunkKeyboard(connection, 0x41, 0x07, 0, 0) == PUNKTFUNK_STATUS_INVALID_ARG);
    CHECK(AccioPunktfunkKeyboard(connection, 0x41, 0x03, 0, 2) == PUNKTFUNK_STATUS_INVALID_ARG);
    CHECK(AccioPunktfunkKeyboard(connection, 0x800d, 0x03, 0x10, 0) == 0);
    expect_input(host, PUNKTFUNK_INPUT_KIND_KEY_DOWN, 0x0d, 0, 0, 0x10);
    CHECK(AccioPunktfunkKeyboard(connection, 0x800d, 0x04, 0x10, 0) == 0);
    expect_input(host, PUNKTFUNK_INPUT_KIND_KEY_UP, 0x0d, 0, 0, 0x10);

    /* Accent précomposé, accent combiné, apostrophe typographique et caractère hors BMP. */
    const char text[] = "A\xc3\xa9" "e\xcc\x81\xe2\x80\x99\xf0\x9f\x8e\xae";
    const uint32_t scalars[] = {0x41, 0xe9, 0x65, 0x301, 0x2019, 0x1f3ae};
    CHECK(AccioPunktfunkText(connection, text, sizeof(text) - 1) == PUNKTFUNK_STATUS_OK);
    for (size_t i = 0; i < sizeof(scalars) / sizeof(scalars[0]); ++i)
        expect_input(host, PUNKTFUNK_INPUT_KIND_TEXT_INPUT, scalars[i], 0, 0, 0);
    const char *invalid[] = {"A\xc0\xaf", "A\xed\xa0\x80", "A\xf4\x90\x80\x80", "A\xe2\x80", "A\x80"};
    for (size_t i = 0; i < sizeof(invalid) / sizeof(invalid[0]); ++i)
        CHECK(AccioPunktfunkText(connection, invalid[i], strlen(invalid[i])) == PUNKTFUNK_STATUS_INVALID_ARG);
    CHECK(AccioPunktfunkText(connection, NULL, 0) == PUNKTFUNK_STATUS_OK);
    CHECK(AccioPunktfunkText(connection, NULL, 1) == PUNKTFUNK_STATUS_INVALID_ARG);
    /* Une commande valide suivant les refus prouve que même le préfixe A n’a pas été envoyé. */
    CHECK(AccioPunktfunkMouseMove(connection, 11, 12) == PUNKTFUNK_STATUS_OK);
    expect_input(host, PUNKTFUNK_INPUT_KIND_MOUSE_MOVE, 0, 11, 12, 0);

    uint8_t payload[30000];
    memset(payload, 0x5a, sizeof(payload));
    PunktfunkFrame first = {0}, second = {0};
    CHECK(punktfunk_demo_host_submit_video(host, payload, sizeof(payload), true));
    uint32_t pending = 0;
    for (int i = 0; i < 200 && !pending; ++i) {
        CHECK(punktfunk_connection_pending_video_frames(connection, &pending) == PUNKTFUNK_STATUS_OK);
        if (!pending) pause_ms();
    }
    CHECK(pending == 1);
    CHECK(punktfunk_connection_pending_video_frames(connection, &pending) == PUNKTFUNK_STATUS_OK && pending == 1);
    CHECK(AccioPunktfunkCopyNextVideo(connection, &first, 100) == PUNKTFUNK_STATUS_OK);
    CHECK(first.data && first.len == sizeof(payload));
    CHECK(memcmp(first.data, payload, sizeof(payload)) == 0);
    memset(payload, 0x3c, sizeof(payload));
    for (int i = 0; i < 40 && !second.data; ++i) {
        CHECK(punktfunk_demo_host_submit_video(host, payload, sizeof(payload), true));
        status = AccioPunktfunkCopyNextVideo(connection, &second, 100);
        CHECK(status == PUNKTFUNK_STATUS_OK || status == PUNKTFUNK_STATUS_NO_FRAME);
    }
    CHECK(second.data && second.len == sizeof(payload));
    CHECK(memcmp(second.data, payload, sizeof(payload)) == 0);
    for (size_t i = 0; i < first.len; ++i) CHECK(first.data[i] == 0x5a);
    double rtt = -1;
    for (int i = 0; i < 200 && !AccioPunktfunkRttMillis(connection, &rtt); ++i) pause_ms();
    CHECK(rtt > 0);
    double unchanged = -1;
    CHECK(!AccioPunktfunkRttMillis(NULL, &unchanged) && unchanged == -1);
    check_pads(connection, host);

    // Les images ignorées volontairement ne sont pas un trou de transport.
    bool admit = false, hold = false;
    uint32_t gap = 0;
    CHECK(punktfunk_connection_recovery_on_frame(connection, 100, true, 0, &admit, &gap) == 0);
    CHECK(admit && !gap);
    CHECK(punktfunk_connection_recovery_reset(connection) == 0);
    CHECK(punktfunk_connection_recovery_resume(connection) == 0);
    CHECK(punktfunk_connection_recovery_on_frame(connection, 12101, true, 1, &admit, &gap) == 0);
    CHECK(admit && !gap);
    CHECK(punktfunk_connection_recovery_on_decoded(connection, PUNKTFUNK_FLAG_SOF, false,
        PUNKTFUNK_ANCHOR_EVIDENCE_UNAVAILABLE, 2, &hold, NULL) == 0);
    CHECK(!hold);
    CHECK(punktfunk_connection_recovery_on_frame(connection, 12103, true, 2, &admit, &gap) == 0);
    CHECK(admit && gap == 1);
    AccioPunktfunkClose(connection, true);
    for (size_t i = 0; i < first.len; ++i) CHECK(first.data[i] == 0x5a);
    free((void *)first.data);
    free((void *)second.data);
    punktfunk_demo_host_stop(host);
    puts("Connexion native épinglée, refus sans identité/empreinte, souris, clavier, molette, images, reprise et RTT : OK.");
    return 0;
}
