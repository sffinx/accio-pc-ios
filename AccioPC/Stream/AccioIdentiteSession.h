#pragma once

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

/* For a previously confirmed pin, accept no pin-change event only when the
 * actual authenticated handshake used that certificate. Zero means unknown. */
static inline bool AccioSessionIdentiteConfirmee(bool confirmed,
                                                const uint8_t expected[32],
                                                const uint8_t observed[32]) {
    const uint8_t absent[32] = {0};
    return confirmed && expected && observed &&
        memcmp(observed, absent, sizeof(absent)) != 0 &&
        memcmp(expected, observed, sizeof(absent)) == 0;
}
