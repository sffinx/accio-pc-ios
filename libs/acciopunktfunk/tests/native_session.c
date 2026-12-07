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

int main(void) {
    CHECK(punktfunk_abi_version() == 84);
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
    PunktfunkConnection *connection = AccioPunktfunkOpen(&options, &status);
    CHECK(connection != NULL && status == PUNKTFUNK_STATUS_OK);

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

    uint8_t payload[30000];
    memset(payload, 0x5a, sizeof(payload));
    PunktfunkFrame first = {0}, second = {0};
    for (int i = 0; i < 40 && !first.data; ++i) {
        CHECK(punktfunk_demo_host_submit_video(host, payload, sizeof(payload), true));
        status = AccioPunktfunkCopyNextVideo(connection, &first, 100);
        CHECK(status == PUNKTFUNK_STATUS_OK || status == PUNKTFUNK_STATUS_NO_FRAME);
    }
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
    AccioPunktfunkClose(connection, true);
    for (size_t i = 0; i < first.len; ++i) CHECK(first.data[i] == 0x5a);
    free((void *)first.data);
    free((void *)second.data);
    punktfunk_demo_host_stop(host);
    puts("Connexion native épinglée, refus sans identité/empreinte, souris, molette, images et RTT : OK.");
    return 0;
}
