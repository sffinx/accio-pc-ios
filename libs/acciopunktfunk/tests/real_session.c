#include "accio_punktfunk.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#include <windows.h>
#endif

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Échec ligne %d : %s\n", __LINE__, #condition); return 1; \
} } while (0)

#ifdef _WIN32
/* Opt-in on an isolated host, with one physical screen. Observe Windows itself,
 * not only the transport's successful enqueue. Restore the original position. */
static bool check_pointer(PunktfunkConnection *connection, const char *phase) {
    if (!getenv("ACCIO_NATIVE_EXPECT_POINTER")) return true;
    POINT original, seen;
    if (GetSystemMetrics(SM_CMONITORS) != 1 || !GetCursorPos(&original)) return false;
    int width = GetSystemMetrics(SM_CXVIRTUALSCREEN), height = GetSystemMetrics(SM_CYVIRTUALSCREEN);
    int left = GetSystemMetrics(SM_XVIRTUALSCREEN), top = GetSystemMetrics(SM_YVIRTUALSCREEN);
    bool valid = true;
    const int fractions[] = {250, 750};
    for (unsigned i = 0; i < 2; ++i) {
        int f = fractions[i];
        int x = left + ((width - 1) * f + 500) / 1000;
        int y = top + ((height - 1) * f + 500) / 1000;
        ULONGLONG start = GetTickCount64();
        PunktfunkStatus status = AccioPunktfunkMousePosition(connection, f, f, 1001, 1001);
        bool moved = false;
        while (status == PUNKTFUNK_STATUS_OK && GetTickCount64() - start < 2000) {
            if (GetCursorPos(&seen) && abs(seen.x - x) <= 2 && abs(seen.y - y) <= 2) { moved = true; break; }
            Sleep(5);
        }
        printf("Souris %s, point %u : statut %d, observé %d, %llu ms.\n",
            phase, i + 1, status, moved, (unsigned long long)(GetTickCount64() - start));
        if (!moved) { valid = false; break; }
    }
    return SetCursorPos(original.x, original.y) && valid;
}
#endif

/* Identité éphémère et code reçus sur stdin, jamais dans les arguments ou les logs.
 * Le parent arme le vrai moteur pour ce seul certificat, puis révoque l'identité. */
int main(void) {
#ifdef _WIN32
    CHECK(_setmode(_fileno(stdin), _O_BINARY) != -1);
#endif
    char header[256], expected[65], pin[32], cert[4096] = {0}, key[4096] = {0};
    unsigned port, certLength, keyLength;
    CHECK(fgets(header, sizeof(header), stdin) != NULL);
    CHECK(sscanf(header, "%64s %u %31s %u %u", expected, &port, pin,
                 &certLength, &keyLength) == 5);
    CHECK(port > 0 && port <= 65535 && strlen(expected) == 64);
    CHECK(certLength > 0 && certLength < sizeof(cert));
    CHECK(keyLength > 0 && keyLength < sizeof(key));
    CHECK(fread(cert, 1, certLength, stdin) == certLength);
    CHECK(fread(key, 1, keyLength, stdin) == keyLength);
    uint8_t fingerprint[32], observed[32];
    for (unsigned i = 0; i < 32; ++i) {
        unsigned value;
        CHECK(sscanf(expected + 2 * i, "%2x", &value) == 1);
        fingerprint[i] = (uint8_t)value;
    }
    PunktfunkStatus status = punktfunk_pair("127.0.0.1", (uint16_t)port,
        cert, key, pin, "Accio validation native", observed, 10000);
    CHECK(status == PUNKTFUNK_STATUS_OK);
    CHECK(memcmp(fingerprint, observed, sizeof(fingerprint)) == 0);
    PunktfunkConnectOpts options = {0};
    options.struct_size = sizeof(options);
    options.host = "127.0.0.1";
    options.port = (uint16_t)port;
    options.pin_sha256 = fingerprint;
    options.client_cert_pem = cert;
    options.client_key_pem = key;
    options.width = 1280;
    options.height = 720;
    options.refresh_hz = 30;
    options.bitrate_kbps = 5000;
    options.audio_channels = 2;
    options.video_codecs = PUNKTFUNK_CODEC_H264;
    options.timeout_ms = 10000;
    PunktfunkConnection *connection = AccioPunktfunkOpen(&options, &status);
    if (!connection) fprintf(stderr, "Connexion native : %d\n", status);
    CHECK(connection != NULL && status == PUNKTFUNK_STATUS_OK);
    unsigned frames = 0, keyframes = 0, audioFrames = 0;
    size_t bytes = 0;
    uint64_t previousPts = 0;
    bool valid = true;
#ifdef _WIN32
    valid = check_pointer(connection, "ouverture");
#endif
    for (unsigned attempts = 0; attempts < 150 && frames < 30; ++attempts) {
        PunktfunkFrame frame = {0};
        status = AccioPunktfunkCopyNextVideo(connection, &frame, 100);
        if (status == PUNKTFUNK_STATUS_NO_FRAME) continue;
        if (status != PUNKTFUNK_STATUS_OK) {
            fprintf(stderr, "Lecture vidéo : %d\n", status);
            valid = false; break;
        }
        valid = valid && frame.len >= 5 && frame.data[0] == 0 && frame.data[1] == 0 &&
            (frame.data[2] == 1 || (frame.data[2] == 0 && frame.data[3] == 1)) &&
            (frames == 0 || frame.pts_ns >= previousPts);
        previousPts = frame.pts_ns;
        bytes += frame.len;
        if (frame.flags & PUNKTFUNK_FLAG_SOF) ++keyframes;
        size_t offset = 0, partLength = 0;
        const uint8_t *part = NULL;
        enum AccioVideoPart partType;
        unsigned pictures = 0, sps = 0, pps = 0;
        PunktfunkStatus split;
        while ((split = AccioPunktfunkNextVideoPart(&frame, PUNKTFUNK_CODEC_H264,
                &offset, &part, &partLength, &partType)) == PUNKTFUNK_STATUS_OK) {
            if (partType == ACCIO_VIDEO_PICTURE) ++pictures;
            if (partType == ACCIO_VIDEO_SPS) ++sps;
            if (partType == ACCIO_VIDEO_PPS) ++pps;
        }
        valid = valid && split == PUNKTFUNK_STATUS_NO_FRAME && pictures > 0;
        if (frame.flags & PUNKTFUNK_FLAG_SOF) valid = valid && sps > 0 && pps > 0;
        ++frames;
        free((void *)frame.data);
        if (!valid) break;
        PunktfunkAudioPcm pcm = {0};
        PunktfunkStatus audio = punktfunk_connection_next_audio_pcm(connection, &pcm, 0);
        if (audio == PUNKTFUNK_STATUS_OK) {
            if (!pcm.samples || !pcm.frame_count || pcm.channels != 2) { valid = false; break; }
            ++audioFrames;
        } else if (audio != PUNKTFUNK_STATUS_NO_FRAME) { valid = false; break; }
    }
    double rtt = 0;
    bool measured = AccioPunktfunkRttMillis(connection, &rtt);
#ifdef _WIN32
    valid = check_pointer(connection, "après vidéo") && valid;
#endif
    AccioPunktfunkClose(connection, true);
#ifdef _WIN32
    if (getenv("ACCIO_NATIVE_EXPECT_POINTER")) {
        connection = AccioPunktfunkOpen(&options, &status);
        if (connection) {
            valid = check_pointer(connection, "reconnexion") && valid;
            AccioPunktfunkClose(connection, true);
        } else valid = false;
    }
#endif
    memset(key, 0, sizeof(key));
    printf("Vidéo H264 : %u images, %zu octets, %u images clés. Audio : %u blocs. RTT : %.3f ms.\n",
        frames, bytes, keyframes, audioFrames, rtt);
    CHECK(valid && frames == 30 && keyframes > 0 && measured && rtt > 0);
    if (getenv("ACCIO_NATIVE_EXPECT_AUDIO")) CHECK(audioFrames > 0);
    return 0;
}
