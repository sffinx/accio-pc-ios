#define PUNKTFUNK_FEATURE_QUIC 1
#include "punktfunk_core.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <io.h>
#include <fcntl.h>
#endif

#define CHECK(v) do { if (!(v)) { fprintf(stderr, "Échec ligne %d\n", __LINE__); return 1; } } while (0)

/* Les identités éphémères et le jeton arrivent par stdin, jamais par la ligne de commande. */
int main(void) {
#ifdef _WIN32
    /* Les tailles décrivent les octets PEM, sans conversion CRLF par le CRT Windows. */
    CHECK(_setmode(_fileno(stdin), _O_BINARY) != -1);
#endif
    char hex[65], token[17];
    unsigned port, cert_len, key_len, accept;
    CHECK(scanf("%64s %u %16s %u %u %u\n", hex, &port, token, &cert_len, &key_len, &accept) == 6);
    CHECK(strlen(hex) == 64 && strlen(token) == 16 && port > 0 && port <= 65535);
    CHECK(cert_len > 0 && cert_len < 16384 && key_len > 0 && key_len < 16384);
    char *cert = calloc(cert_len + 1, 1), *key = calloc(key_len + 1, 1);
    CHECK(cert && key);
    CHECK(fread(cert, 1, cert_len, stdin) == cert_len && fread(key, 1, key_len, stdin) == key_len);
    uint8_t expected[32], observed[32], approved[32];
    for (unsigned i = 0; i < 32; i++) {
        unsigned value;
        CHECK(sscanf(hex + i * 2, "%2x", &value) == 1);
        expected[i] = (uint8_t)value;
    }
    CHECK(punktfunk_abi_version() == 86);
    CHECK(punktfunk_probe("127.0.0.1", (uint16_t)port, 3000, observed) == PUNKTFUNK_STATUS_OK);
    CHECK(memcmp(expected, observed, 32) == 0);
    PunktfunkStatus status = punktfunk_request_access("127.0.0.1", (uint16_t)port,
        cert, key, observed, token, approved, accept ? 15000 : 2000);
    memset(key, 0, key_len); free(key); free(cert);
    if (accept && status != PUNKTFUNK_STATUS_OK) fprintf(stderr, "Statut natif : %d\n", (int)status);
    CHECK(accept ? status == PUNKTFUNK_STATUS_OK : status != PUNKTFUNK_STATUS_OK);
    if (accept) CHECK(memcmp(expected, approved, 32) == 0);
    puts(accept ? "Association native acceptée sans flux." : "Association native refusée sans flux.");
    return 0;
}
