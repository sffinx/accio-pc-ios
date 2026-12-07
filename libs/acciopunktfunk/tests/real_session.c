#include "accio_punktfunk.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Échec ligne %d : %s\n", __LINE__, #condition); return 1; \
} } while (0)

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
    for (unsigned attempts = 0; attempts < 150 && frames < 30; ++attempts) {
        PunktfunkFrame frame = {0};
        status = AccioPunktfunkCopyNextVideo(connection, &frame, 100);
        if (status == PUNKTFUNK_STATUS_NO_FRAME) continue;
        if (status != PUNKTFUNK_STATUS_OK) {
            fprintf(stderr, "Lecture vidéo : %d\n", status);
            valid = false; break;
        }
        valid = frame.len >= 5 && frame.data[0] == 0 && frame.data[1] == 0 &&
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
    AccioPunktfunkClose(connection, true);
    memset(key, 0, sizeof(key));
    printf("Vidéo H264 : %u images, %zu octets, %u images clés. Audio : %u blocs. RTT : %.3f ms.\n",
        frames, bytes, keyframes, audioFrames, rtt);
    CHECK(valid && frames == 30 && keyframes > 0 && measured && rtt > 0);
    if (getenv("ACCIO_NATIVE_EXPECT_AUDIO")) CHECK(audioFrames > 0);
    return 0;
}
