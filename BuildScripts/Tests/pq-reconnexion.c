#include "../../AccioPC/Stream/AccioIdentiteSession.h"
#include <assert.h>

int main(void) {
    const uint8_t pq[32] = {7};
    const uint8_t other[32] = {8};
    const uint8_t absent[32] = {0};
    assert(AccioSessionIdentiteConfirmee(true, pq, pq));
    assert(!AccioSessionIdentiteConfirmee(false, pq, pq));
    assert(!AccioSessionIdentiteConfirmee(true, pq, other));
    assert(!AccioSessionIdentiteConfirmee(true, pq, absent));
    assert(!AccioSessionIdentiteConfirmee(true, absent, absent));
    assert(!AccioSessionIdentiteConfirmee(true, pq, 0));
    assert(!AccioSessionIdentiteConfirmee(true, 0, pq));
    return 0;
}
