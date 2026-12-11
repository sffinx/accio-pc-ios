#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>
#include "../../AccioPC/Stream/StreamTypes.h"
#include "../../AccioPC/Stream/AccioAV1.h"
#include <assert.h>

enum { AccioCodeDebut = 3, AccioTailleLongueur = 4 };
#define AccioTrace(...) ((void)0)
@interface Renderer : NSObject {
@public
    int _format;
    CMVideoFormatDescriptionRef _description;
}
- (CMSampleBufferRef)echantillon:(unsigned char *)donnees longueur:(size_t)longueur
                   presentation:(CMTime)presentation;
- (OSStatus)ajouterUnite:(CMBlockBufferRef)image bloc:(CMBlockBufferRef)bloc debut:(size_t)debut fin:(size_t)fin;
@end
@implementation Renderer
#include "video-buffer-under-test.inc"
@end

static CMSampleBufferRef prepare(Renderer *r, const uint8_t *bytes, size_t length, uint64_t ordre) {
    uint8_t *owned = malloc(length ? length : 1);
    assert(owned);
    memcpy(owned, bytes, length);
    return [r echantillon:owned longueur:length presentation:CMTimeMake((int64_t)ordre, 120)];
}

int main(void) {
    @autoreleasepool {
        Renderer *r = [Renderer new];
        r->_format = ACCIO_FORMAT_H264;
        assert(CMVideoFormatDescriptionCreate(kCFAllocatorDefault, kCMVideoCodecType_H264,
            32, 32, NULL, &r->_description) == noErr);
        const uint8_t input[] = {0,0,0,1,0x65,0xaa,0x80,0,0,1,0x41,0xbb,0x80};
        const uint8_t expected[] = {0,0,0,3,0x65,0xaa,0x80,0,0,0,3,0x41,0xbb,0x80};
        CMTime precedent = kCMTimeInvalid;
        for (unsigned i = 1; i <= 4; ++i) {
            CMSampleBufferRef sample = prepare(r, input, sizeof(input), i);
            assert(sample);
            CMBlockBufferRef buffer = CMSampleBufferGetDataBuffer(sample);
            assert(CMBlockBufferGetDataLength(buffer) == sizeof(expected));
            uint8_t actual[sizeof(expected)];
            assert(CMBlockBufferCopyDataBytes(buffer, 0, sizeof(actual), actual) == noErr);
            assert(memcmp(expected, actual, sizeof(actual)) == 0);
            CMTime pts = CMSampleBufferGetPresentationTimeStamp(sample);
            assert(CMTimeCompare(pts, CMTimeMake(i, 120)) == 0);
            if (CMTIME_IS_VALID(precedent)) assert(CMTimeCompare(pts, precedent) > 0);
            precedent = pts;
            CFRelease(sample);
        }
        const uint8_t empty[] = {0,0,1};
        const uint8_t emptyMiddle[] = {0,0,1,0,0,1,0x41,0x80};
        const uint8_t emptyEnd[] = {0,0,1,0x65,0x80,0,0,1};
        const uint8_t noPrefix[] = {0x65,0xaa,0x80};
        assert(!prepare(r, empty, sizeof(empty), 1));
        assert(!prepare(r, emptyMiddle, sizeof(emptyMiddle), 1));
        assert(!prepare(r, emptyEnd, sizeof(emptyEnd), 1));
        assert(!prepare(r, noPrefix, sizeof(noPrefix), 1));
        assert(!prepare(r, noPrefix, 0, 1));
        CFRelease(r->_description);
        puts("Vidéo : NAL multiples, unités invalides, propriété mémoire et horloge VT unique vérifiés.");
    }
}
