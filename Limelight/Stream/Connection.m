//
//  Connection.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/19/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "Connection.h"
#import "StreamInput.h"
#import "Utils.h"
#import "../Utility/BureauDiag.h"
#import "TailscaleBridge.h"

#import <VideoToolbox/VideoToolbox.h>

#define SDL_MAIN_HANDLED
#import <SDL.h>

#include "Limelight.h"
#include "opus_multistream.h"
#include <stdatomic.h>
#include <limits.h>
#include <math.h>

static atomic_bool bureauAudioMuted;
static _Atomic unsigned long long bureauReceivedBytes;

void BureauSetAudioMuted(bool muted) {
    atomic_store(&bureauAudioMuted, muted);
}

unsigned long long BureauTakeReceivedBytes(void) {
    return atomic_exchange(&bureauReceivedBytes, 0);
}

@implementation Connection {
    SERVER_INFORMATION _serverInfo;
    STREAM_CONFIGURATION _streamConfig;
    CONNECTION_LISTENER_CALLBACKS _clCallbacks;
    DECODER_RENDERER_CALLBACKS _drCallbacks;
    AUDIO_RENDERER_CALLBACKS _arCallbacks;
    char _hostString[256];
    char _appVersionString[32];
    char _gfeVersionString[32];
    char _rtspSessionUrl[128];
#if !TARGET_OS_TV
    StreamConfiguration *_nativeConfig;
    atomic_bool _nativeStop;
#endif
}

static NSLock* initLock;
static OpusMSDecoder* opusDecoder;
static id<ConnectionCallbacks> _callbacks;
static int lastFrameNumber;
static int activeVideoFormat;
static video_stats_t currentVideoStats;
static video_stats_t lastVideoStats;
static NSLock* videoStatsLock;

static SDL_AudioDeviceID audioDevice;
static OPUS_MULTISTREAM_CONFIGURATION audioConfig;
static void* audioBuffer;
static int audioFrameSize;

static VideoDecoderRenderer* renderer;

#if !TARGET_OS_TV
static PunktfunkConnection *nativeInput;
static BOOL nativeSelected;
static AccioPunktfunkPads nativePads;
static unsigned nativePointerReports;
static int nativePointerStatus;

static NSLock *InputLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });
    return lock;
}

// Detaching waits for the current input call before the session frees its handle.
static void SelectInput(PunktfunkConnection *connection, BOOL native) {
    [InputLock() lock];
    nativeInput = connection;
    nativeSelected = native;
    nativePointerReports = 0;
    nativePointerStatus = PUNKTFUNK_STATUS_OK;
    memset(&nativePads, 0, sizeof(nativePads));
    [InputLock() unlock];
}

static int RouteInput(int (^native)(PunktfunkConnection *), int (^legacy)(void)) {
    [InputLock() lock];
    if (!nativeSelected) {
        [InputLock() unlock];
        return legacy();
    }
    int result = nativeInput ? native(nativeInput) : PUNKTFUNK_STATUS_CLOSED;
    [InputLock() unlock];
    return result;
}

int AccioSendMouseMoveEvent(short dx, short dy) {
    return RouteInput(^int(PunktfunkConnection *c) { return AccioPunktfunkMouseMove(c, dx, dy); },
                      ^int { return LiSendMouseMoveEvent(dx, dy); });
}
int AccioSendMousePositionEvent(short x, short y, short width, short height) {
    return RouteInput(^int(PunktfunkConnection *c) {
        int status = AccioPunktfunkMousePosition(c, x, y, width, height);
        // First pointer send and status changes only, bounded per connection.
        // No coordinates, keystrokes or clipboard contents enter the diagnostic.
        if (nativePointerReports < 4 && (!nativePointerReports || status != nativePointerStatus)) {
            BureauDiagEvent(@"pointer_native", @{@"status": @(status), @"width": @(width), @"height": @(height)});
            ++nativePointerReports;
        }
        nativePointerStatus = status;
        return status;
    },
                      ^int { return LiSendMousePositionEvent(x, y, width, height); });
}
int AccioSendMouseButtonEvent(char action, int button) {
    return RouteInput(^int(PunktfunkConnection *c) {
        if (button < 1 || button > 5) return PUNKTFUNK_STATUS_INVALID_ARG;
        return AccioPunktfunkMouseButton(c, (uint8_t)action, (uint8_t)button);
    }, ^int { return LiSendMouseButtonEvent(action, button); });
}
int AccioSendHighResScrollEvent(short amount) {
    return RouteInput(^int(PunktfunkConnection *c) { return AccioPunktfunkScroll(c, amount, false); },
                      ^int { return LiSendHighResScrollEvent(amount); });
}
int AccioSendHighResHScrollEvent(short amount) {
    return RouteInput(^int(PunktfunkConnection *c) { return AccioPunktfunkScroll(c, amount, true); },
                      ^int { return LiSendHighResHScrollEvent(amount); });
}
int AccioSendScrollEvent(signed char clicks) {
    return RouteInput(^int(PunktfunkConnection *c) { return AccioPunktfunkScroll(c, (short)(clicks * 120), false); },
                      ^int { return LiSendScrollEvent(clicks); });
}
int AccioSendHScrollEvent(signed char clicks) {
    return RouteInput(^int(PunktfunkConnection *c) { return AccioPunktfunkScroll(c, (short)(clicks * 120), true); },
                      ^int { return LiSendHScrollEvent(clicks); });
}
int AccioSendKeyboardEvent2(short key, char action, char modifiers, char flags) {
    return RouteInput(^int(PunktfunkConnection *c) {
        return AccioPunktfunkKeyboard(c, (uint16_t)key, (uint8_t)action, (uint8_t)modifiers, (uint8_t)flags);
    }, ^int { return LiSendKeyboardEvent2(key, action, modifiers, flags); });
}
int AccioSendKeyboardEvent(short key, char action, char modifiers) {
    return AccioSendKeyboardEvent2(key, action, modifiers, 0);
}
int AccioSendUtf8TextEvent(const char *text, unsigned int length) {
    return RouteInput(^int(PunktfunkConnection *c) { return AccioPunktfunkText(c, text, length); },
                      ^int { return LiSendUtf8TextEvent(text, length); });
}
void AccioRequestIdrFrame(void) {
    RouteInput(^int(PunktfunkConnection *c) { return punktfunk_connection_request_keyframe(c); },
               ^int { LiRequestIdrFrame(); return 0; });
}
int AccioSendMultiControllerEvent(short number, short mask, int buttons,
    unsigned char lt, unsigned char rt, short lx, short ly, short rx, short ry) {
    return RouteInput(^int(PunktfunkConnection *c) {
        if (number < 0 || number >= 16) return PUNKTFUNK_STATUS_INVALID_ARG;
        return AccioPunktfunkPadState(c, &nativePads, (uint8_t)number, (uint16_t)mask,
            (uint32_t)buttons, lt, rt, lx, ly, rx, ry);
    }, ^int { return LiSendMultiControllerEvent(number, mask, buttons, lt, rt, lx, ly, rx, ry); });
}
int AccioSendControllerArrivalEvent(uint8_t number, uint16_t mask, uint8_t type,
    uint32_t buttons, uint16_t capabilities) {
    return RouteInput(^int(PunktfunkConnection *c) {
        return AccioPunktfunkPadArrival(c, &nativePads, number, mask);
    }, ^int { return LiSendControllerArrivalEvent(number, mask, type, buttons, capabilities); });
}
#endif

int DrDecoderSetup(int videoFormat, int width, int height, int redrawRate, void* context, int drFlags)
{
    [renderer setupWithVideoFormat:videoFormat width:width height:height frameRate:redrawRate];
    lastFrameNumber = 0;
    activeVideoFormat = videoFormat;
    memset(&currentVideoStats, 0, sizeof(currentVideoStats));
    memset(&lastVideoStats, 0, sizeof(lastVideoStats));
    return 0;
}

void DrStart(void)
{
    [renderer start];
}

void DrStop(void)
{
    [renderer stop];
}

-(BOOL) getVideoStats:(video_stats_t*)stats
{
    // We return lastVideoStats because it is a complete 1 second window
    [videoStatsLock lock];
    if (lastVideoStats.endTime != 0) {
        memcpy(stats, &lastVideoStats, sizeof(*stats));
        [videoStatsLock unlock];
        return YES;
    }
    
    // No stats yet
    [videoStatsLock unlock];
    return NO;
}

-(BOOL) getRttMillis:(double*)rtt variance:(double*)variance {
#if !TARGET_OS_TV
    if (_nativeConfig) {
        [InputLock() lock];
        BOOL available = nativeInput && AccioPunktfunkRttMillis(nativeInput, rtt);
        [InputLock() unlock];
        if (available) *variance = NAN;
        return available;
    }
#endif
    uint32_t legacyRtt, legacyVariance;
    if (!LiGetEstimatedRttInfo(&legacyRtt, &legacyVariance)) return NO;
    *rtt = legacyRtt;
    *variance = legacyVariance;
    return YES;
}

-(NSString*) getActiveCodecName
{
    BOOL hdr;
#if !TARGET_OS_TV
    hdr = _nativeConfig ? [renderer nativeHdr] : LiGetCurrentHostDisplayHdrMode();
#else
    hdr = LiGetCurrentHostDisplayHdrMode();
#endif
    switch (activeVideoFormat)
    {
        case VIDEO_FORMAT_H264:
            return @"H.264";
        case VIDEO_FORMAT_H264_HIGH8_444:
            return @"H.264 (4:4:4)";
        case VIDEO_FORMAT_H265:
            return @"HEVC";
        case VIDEO_FORMAT_H265_REXT8_444:
            return @"HEVC (4:4:4)";
        case VIDEO_FORMAT_H265_MAIN10:
            if (hdr) {
                return @"HEVC Main 10 HDR";
            }
            else {
                return @"HEVC Main 10 SDR";
            }
        case VIDEO_FORMAT_H265_REXT10_444:
            if (hdr) {
                return @"HEVC Main 10 HDR (4:4:4)";
            }
            else {
                return @"HEVC Main 10 SDR (4:4:4)";
            }
        case VIDEO_FORMAT_AV1_MAIN8:
            return @"AV1";
        case VIDEO_FORMAT_AV1_HIGH8_444:
            return @"AV1 (4:4:4)";
        case VIDEO_FORMAT_AV1_MAIN10:
            if (hdr) {
                return @"AV1 10-bit HDR";
            }
            else {
                return @"AV1 10-bit SDR";
            }
        case VIDEO_FORMAT_AV1_HIGH10_444:
            if (hdr) {
                return @"AV1 10-bit HDR (4:4:4)";
            }
            else {
                return @"AV1 10-bit SDR (4:4:4)";
            }
        default:
            return @"UNKNOWN";
    }
}

static void DrRecordVideoFrame(PDECODE_UNIT decodeUnit)
{
    CFTimeInterval now = CACurrentMediaTime();
    if (!lastFrameNumber) {
        currentVideoStats.startTime = now;
        lastFrameNumber = decodeUnit->frameNumber;
    }
    else {
        // Flip stats roughly every second
        if (now - currentVideoStats.startTime >= 1.0f) {
            currentVideoStats.endTime = now;
            
            [videoStatsLock lock];
            lastVideoStats = currentVideoStats;
            [videoStatsLock unlock];
            
            memset(&currentVideoStats, 0, sizeof(currentVideoStats));
            currentVideoStats.startTime = now;
        }
        
        // Any frame number greater than m_LastFrameNumber + 1 represents a dropped frame
        currentVideoStats.networkDroppedFrames += decodeUnit->frameNumber - (lastFrameNumber + 1);
        currentVideoStats.totalFrames += decodeUnit->frameNumber - (lastFrameNumber + 1);
        lastFrameNumber = decodeUnit->frameNumber;
    }
    
    if (decodeUnit->frameHostProcessingLatency != 0) {
        if (currentVideoStats.minHostProcessingLatency == 0 || decodeUnit->frameHostProcessingLatency < currentVideoStats.minHostProcessingLatency) {
            currentVideoStats.minHostProcessingLatency = decodeUnit->frameHostProcessingLatency;
        }
        
        if (decodeUnit->frameHostProcessingLatency > currentVideoStats.maxHostProcessingLatency) {
            currentVideoStats.maxHostProcessingLatency = decodeUnit->frameHostProcessingLatency;
        }
        
        currentVideoStats.framesWithHostProcessingLatency++;
        currentVideoStats.totalHostProcessingLatency += decodeUnit->frameHostProcessingLatency;
    }
    
    currentVideoStats.receivedFrames++;
    currentVideoStats.totalFrames++;
}

int DrSubmitDecodeUnit(PDECODE_UNIT decodeUnit)
{
    int offset = 0;
    int ret;
    atomic_fetch_add(&bureauReceivedBytes, (unsigned long long)decodeUnit->fullLength);
    unsigned char* data = (unsigned char*) malloc(decodeUnit->fullLength);
    if (data == NULL) {
        // A frame was lost due to OOM condition
        return DR_NEED_IDR;
    }

    DrRecordVideoFrame(decodeUnit);

    PLENTRY entry = decodeUnit->bufferList;
    while (entry != NULL) {
        // Submit parameter set NALUs directly since no copy is required by the decoder
        if (entry->bufferType != BUFFER_TYPE_PICDATA) {
            ret = [renderer submitDecodeBuffer:(unsigned char*)entry->data
                                        length:entry->length
                                    bufferType:entry->bufferType
                                     decodeUnit:decodeUnit];
            if (ret != DR_OK) {
                free(data);
                return ret;
            }
        }
        else {
            memcpy(&data[offset], entry->data, entry->length);
            offset += entry->length;
        }

        entry = entry->next;
    }

    // This function will take our picture data buffer
    return [renderer submitDecodeBuffer:data
                                 length:offset
                             bufferType:BUFFER_TYPE_PICDATA
                             decodeUnit:decodeUnit];
}

#if !TARGET_OS_TV
_Static_assert(ACCIO_VIDEO_PICTURE == BUFFER_TYPE_PICDATA && ACCIO_VIDEO_SPS == BUFFER_TYPE_SPS &&
               ACCIO_VIDEO_PPS == BUFFER_TYPE_PPS && ACCIO_VIDEO_VPS == BUFFER_TYPE_VPS,
               "Types de buffers vidéo incompatibles");
// The transport owns frame->data. Only picture data is copied, once, for CoreMedia ownership.
int DrSubmitNativeFrame(const PunktfunkFrame *frame, uint8_t codec, uint64_t presentationUs, uint32_t hostUs)
{
    if (!frame || frame->len > INT_MAX) return DR_NEED_IDR;
    size_t cursor = 0, length = 0, pictureLength = 0;
    const uint8_t *part = NULL;
    enum AccioVideoPart type;
    PunktfunkStatus status;
    while ((status = AccioPunktfunkNextVideoPart(frame, codec, &cursor, &part, &length, &type)) == PUNKTFUNK_STATUS_OK) {
        if (type == ACCIO_VIDEO_PICTURE) pictureLength += length;
    }
    if (status != PUNKTFUNK_STATUS_NO_FRAME || !pictureLength) return DR_NEED_IDR;
    unsigned char *picture = malloc(pictureLength);
    if (!picture) return DR_NEED_IDR;
    DECODE_UNIT unit = {0};
    unit.frameNumber = (int)(frame->frame_index + 1);
    unit.frameType = (frame->flags & PUNKTFUNK_FLAG_SOF) ? FRAME_TYPE_IDR : FRAME_TYPE_PFRAME;
    unit.fullLength = (int)frame->len;
    unit.presentationTimeUs = presentationUs;
    unit.receiveTimeUs = frame->received_ns / 1000;
    unit.enqueueTimeUs = unit.receiveTimeUs;
    unit.frameHostProcessingLatency = (uint16_t)MIN(UINT16_MAX, hostUs / 100);
    atomic_fetch_add(&bureauReceivedBytes, (unsigned long long)frame->len);
    DrRecordVideoFrame(&unit);
    cursor = 0;
    size_t written = 0;
    while (AccioPunktfunkNextVideoPart(frame, codec, &cursor, &part, &length, &type) == PUNKTFUNK_STATUS_OK) {
        if (type == ACCIO_VIDEO_PICTURE) {
            memcpy(picture + written, part, length);
            written += length;
        } else {
            int result = [renderer submitDecodeBuffer:(unsigned char *)part length:(int)length
                                          bufferType:(int)type decodeUnit:&unit];
            if (result != DR_OK) { free(picture); return result; }
        }
    }
    return [renderer submitDecodeBuffer:picture length:(int)pictureLength
                            bufferType:BUFFER_TYPE_PICDATA decodeUnit:&unit];
}
#endif

int ArInit(int audioConfiguration, POPUS_MULTISTREAM_CONFIGURATION opusConfig, void* context, int flags)
{
    int err;
    SDL_AudioSpec want, have;
    
    if (SDL_InitSubSystem(SDL_INIT_AUDIO) < 0) {
        Log(LOG_E, @"Failed to initialize audio subsystem: %s\n", SDL_GetError());
        return -1;
    }
        
    SDL_zero(want);
    want.freq = opusConfig->sampleRate;
    want.format = AUDIO_S16;
    want.channels = opusConfig->channelCount;
    want.samples = opusConfig->samplesPerFrame;

    audioDevice = SDL_OpenAudioDevice(NULL, 0, &want, &have, 0);
    if (audioDevice == 0) {
        Log(LOG_E, @"Failed to open audio device: %s\n", SDL_GetError());
        ArCleanup();
        return -1;
    }
    
    audioConfig = *opusConfig;
    audioFrameSize = opusConfig->samplesPerFrame * sizeof(short) * opusConfig->channelCount;
    audioBuffer = SDL_malloc(audioFrameSize);
    if (audioBuffer == NULL) {
        Log(LOG_E, @"Failed to allocate audio frame buffer");
        ArCleanup();
        return -1;
    }
    
    opusDecoder = opus_multistream_decoder_create(opusConfig->sampleRate,
                                                  opusConfig->channelCount,
                                                  opusConfig->streams,
                                                  opusConfig->coupledStreams,
                                                  opusConfig->mapping,
                                                  &err);
    if (opusDecoder == NULL) {
        Log(LOG_E, @"Failed to create Opus decoder");
        ArCleanup();
        return -1;
    }
    
    // Start playback
    SDL_PauseAudioDevice(audioDevice, 0);
    
    // Disable lowering volume of other audio streams (SDL sets AVAudioSessionCategoryOptionDuckOthers by default)
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
    
    return 0;
}

void ArCleanup(void)
{
    if (opusDecoder != NULL) {
        opus_multistream_decoder_destroy(opusDecoder);
        opusDecoder = NULL;
    }
    
    if (audioDevice != 0) {
        SDL_CloseAudioDevice(audioDevice);
        audioDevice = 0;
    }
    
    if (audioBuffer != NULL) {
        SDL_free(audioBuffer);
        audioBuffer = NULL;
    }
    
    SDL_QuitSubSystem(SDL_INIT_AUDIO);
}

void ArDecodeAndPlaySample(char* sampleData, int sampleLength)
{
    int decodeLen;

    atomic_fetch_add(&bureauReceivedBytes, (unsigned long long)sampleLength);
    // Moonlight Bureau: muted on the phone, the sample is dropped (the PC is not affected)
    if (atomic_load(&bureauAudioMuted)) {
        return;
    }
    
    // Don't queue if there's already more than 30 ms of audio data waiting
    // in Moonlight's audio queue.
    if (LiGetPendingAudioDuration() > 30) {
        return;
    }
    
    decodeLen = opus_multistream_decode(opusDecoder, (unsigned char *)sampleData, sampleLength,
                                        (short*)audioBuffer, audioConfig.samplesPerFrame, 0);
    if (decodeLen > 0) {
        // Provide backpressure on the queue to ensure too many frames don't build up
        // in SDL's audio queue.
        while (SDL_GetQueuedAudioSize(audioDevice) / audioFrameSize > 10) {
            SDL_Delay(1);
        }
        
        if (SDL_QueueAudio(audioDevice,
                           audioBuffer,
                           sizeof(short) * decodeLen * audioConfig.channelCount) < 0) {
            Log(LOG_E, @"Failed to queue audio sample: %s\n", SDL_GetError());
        }
    }
}

void ClStageStarting(int stage)
{
    [_callbacks stageStarting:LiGetStageName(stage)];
}

void ClStageComplete(int stage)
{
    [_callbacks stageComplete:LiGetStageName(stage)];
}

void ClStageFailed(int stage, int errorCode)
{
    [_callbacks stageFailed:LiGetStageName(stage) withError:errorCode portTestFlags:LiGetPortFlagsFromStage(stage)];
}

void ClConnectionStarted(void)
{
    [_callbacks connectionStarted];
}

void ClConnectionTerminated(int errorCode)
{
    [_callbacks connectionTerminated: errorCode];
}

void ClLogMessage(const char* format, ...)
{
    va_list va;
    va_start(va, format);
    vfprintf(stderr, format, va);
    va_end(va);
}

void ClRumble(unsigned short controllerNumber, unsigned short lowFreqMotor, unsigned short highFreqMotor)
{
    [_callbacks rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

void ClConnectionStatusUpdate(int status)
{
    [_callbacks connectionStatusUpdate:status];
}

void ClSetHdrMode(bool enabled)
{
    [renderer setHdrMode:enabled];
    [_callbacks setHdrMode:enabled];
}

void ClRumbleTriggers(uint16_t controllerNumber, uint16_t leftTriggerMotor, uint16_t rightTriggerMotor)
{
    [_callbacks rumbleTriggers:controllerNumber leftTrigger:leftTriggerMotor rightTrigger:rightTriggerMotor];
}

void ClSetMotionEventState(uint16_t controllerNumber, uint8_t motionType, uint16_t reportRateHz)
{
    [_callbacks setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

void ClSetControllerLED(uint16_t controllerNumber, uint8_t r, uint8_t g, uint8_t b)
{
    [_callbacks setControllerLed:controllerNumber r:r g:g b:b];
}

-(void) terminate
{
#if !TARGET_OS_TV
    if (_nativeConfig) {
        atomic_store(&_nativeStop, true);
        return;
    }
#endif
    // Interrupt any action blocking LiStartConnection(). This is
    // thread-safe and done outside initLock on purpose, since we
    // won't be able to acquire it if LiStartConnection is in
    // progress.
    LiInterruptConnection();
    
    // We dispatch this async to get out because this can be invoked
    // on a thread inside common and we don't want to deadlock. It also avoids
    // blocking on the caller's thread waiting to acquire initLock.
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        [initLock lock];
        LiStopConnection();
        [initLock unlock];
    });
}

-(id) initWithConfig:(StreamConfiguration*)config renderer:(VideoDecoderRenderer*)myRenderer connectionCallbacks:(id<ConnectionCallbacks>)callbacks
{
    self = [super init];

    // Use a lock to ensure that only one thread is initializing
    // or deinitializing a connection at a time.
    if (initLock == nil) {
        initLock = [[NSLock alloc] init];
    }
    
    if (videoStatsLock == nil) {
        videoStatsLock = [[NSLock alloc] init];
    }

#if !TARGET_OS_TV
    if (config.nativePort) {
        _nativeConfig = config;
        atomic_init(&_nativeStop, false);
        renderer = myRenderer;
        _callbacks = callbacks;
        return self;
    }
#endif
    
    NSString *rawAddress = [Utils addressPortStringToAddress:config.host];
    strncpy(_hostString,
            [rawAddress cStringUsingEncoding:NSUTF8StringEncoding],
            sizeof(_hostString) - 1);
    strncpy(_appVersionString,
            [config.appVersion cStringUsingEncoding:NSUTF8StringEncoding],
            sizeof(_appVersionString) - 1);
    if (config.gfeVersion != nil) {
        strncpy(_gfeVersionString,
                [config.gfeVersion cStringUsingEncoding:NSUTF8StringEncoding],
                sizeof(_gfeVersionString) - 1);
    }
    if (config.rtspSessionUrl != nil) {
        strncpy(_rtspSessionUrl,
                [config.rtspSessionUrl cStringUsingEncoding:NSUTF8StringEncoding],
                sizeof(_rtspSessionUrl) - 1);
    }

    LiInitializeServerInformation(&_serverInfo);
    _serverInfo.address = _hostString;
    _serverInfo.serverInfoAppVersion = _appVersionString;
    if (config.gfeVersion != nil) {
        _serverInfo.serverInfoGfeVersion = _gfeVersionString;
    }
    if (config.rtspSessionUrl != nil) {
        _serverInfo.rtspSessionUrl = _rtspSessionUrl;
    }
    _serverInfo.serverCodecModeSupport = config.serverCodecModeSupport;

    renderer = myRenderer;
    _callbacks = callbacks;

    LiInitializeStreamConfiguration(&_streamConfig);
    _streamConfig.width = config.width;
    _streamConfig.height = config.height;
    _streamConfig.fps = config.frameRate;
    _streamConfig.bitrate = config.bitRate;
    _streamConfig.supportedVideoFormats = config.supportedVideoFormats;
    _streamConfig.audioConfiguration = config.audioConfiguration;
    
    // Since we require iOS 12 or above, we're guaranteed to be running
    // on a 64-bit device with ARMv8 crypto instructions, so we don't
    // need to check for that here.
    _streamConfig.encryptionFlags = ENCFLG_ALL;
    
    // Moonlight Bureau: 127.0.0.1 is the in-app Tailscale relay, so the stream crosses the
    // Internet in a tunnel: same settings as with a VPN
    if ([Utils isActiveNetworkVPN] || strncmp(_hostString, "127.", 4) == 0) {
        // Force remote streaming mode when a VPN is connected
        _streamConfig.streamingRemotely = STREAM_CFG_REMOTE;
        _streamConfig.packetSize = 1024;
    }
    else {
        // Detect remote streaming automatically based on the IP address of the target
        _streamConfig.streamingRemotely = STREAM_CFG_AUTO;
        _streamConfig.packetSize = 1392;
    }

    memcpy(_streamConfig.remoteInputAesKey, [config.riKey bytes], [config.riKey length]);
    memset(_streamConfig.remoteInputAesIv, 0, 16);
    int riKeyId = htonl(config.riKeyId);
    memcpy(_streamConfig.remoteInputAesIv, &riKeyId, sizeof(riKeyId));

    LiInitializeVideoCallbacks(&_drCallbacks);
    _drCallbacks.setup = DrDecoderSetup;
    _drCallbacks.start = DrStart;
    _drCallbacks.stop = DrStop;
    _drCallbacks.capabilities = CAPABILITY_PULL_RENDERER |
                                CAPABILITY_REFERENCE_FRAME_INVALIDATION_HEVC |
                                CAPABILITY_REFERENCE_FRAME_INVALIDATION_AV1;

    LiInitializeAudioCallbacks(&_arCallbacks);
    _arCallbacks.init = ArInit;
    _arCallbacks.cleanup = ArCleanup;
    _arCallbacks.decodeAndPlaySample = ArDecodeAndPlaySample;
    _arCallbacks.capabilities = CAPABILITY_SUPPORTS_ARBITRARY_AUDIO_DURATION;

    LiInitializeConnectionCallbacks(&_clCallbacks);
    _clCallbacks.stageStarting = ClStageStarting;
    _clCallbacks.stageComplete = ClStageComplete;
    _clCallbacks.stageFailed = ClStageFailed;
    _clCallbacks.connectionStarted = ClConnectionStarted;
    _clCallbacks.connectionTerminated = ClConnectionTerminated;
    _clCallbacks.logMessage = ClLogMessage;
    _clCallbacks.rumble = ClRumble;
    _clCallbacks.connectionStatusUpdate = ClConnectionStatusUpdate;
    _clCallbacks.setHdrMode = ClSetHdrMode;
    _clCallbacks.rumbleTriggers = ClRumbleTriggers;
    _clCallbacks.setMotionEventState = ClSetMotionEventState;
    _clCallbacks.setControllerLED = ClSetControllerLED;

    return self;
}

-(void) main
{
    [initLock lock];
#if !TARGET_OS_TV
    if (_nativeConfig) {
        [self runNativeConnection];
        [initLock unlock];
        return;
    }
    SelectInput(NULL, NO);
#endif
    LiStartConnection(&_serverInfo,
                      &_streamConfig,
                      &_clCallbacks,
                      &_drCallbacks,
                      &_arCallbacks,
                      NULL, 0,
                      NULL, 0);
    [initLock unlock];
}

#if !TARGET_OS_TV
// This operation owns the transport until every media consumer has stopped.
- (void)runNativeConnection {
    SelectInput(NULL, YES);
    PunktfunkStatus status = PUNKTFUNK_STATUS_INVALID_ARG;
    StreamConfiguration *config = _nativeConfig;
    NSString *host = [Utils addressPortStringToAddress:config.host];
    if (!host.length || config.nativeServerPin.length != 32 || !config.nativeClientCertificate.length ||
        !config.nativeClientKey.length || config.width < 2 || config.height < 2 ||
        config.frameRate < 1 || config.bitRate < 1) {
        [_callbacks connectionTerminated:status];
        return;
    }
    PunktfunkConnectOpts options = {0};
    options.struct_size = sizeof(options);
    options.host = host.UTF8String;
    options.port = config.nativePort;
    if ([host isEqual:@"127.0.0.1"]) {
        options.port = MBTailscaleNativeMediaPort(config.nativeRelayKey.UTF8String,
            [Utils addressPortStringToPort:config.host], config.nativePort);
        if (!options.port) {
            [_callbacks connectionTerminated:PUNKTFUNK_STATUS_INVALID_ARG];
            return;
        }
    }
    options.pin_sha256 = config.nativeServerPin.bytes;
    options.client_cert_pem = config.nativeClientCertificate.UTF8String;
    options.client_key_pem = config.nativeClientKey.UTF8String;
    options.width = config.width;
    options.height = config.height;
    options.refresh_hz = config.frameRate;
    options.bitrate_kbps = config.bitRate;
    options.timeout_ms = 15000;
    options.audio_channels = CHANNEL_COUNT_FROM_AUDIO_CONFIGURATION(config.audioConfiguration);
    options.gamepad = PUNKTFUNK_GAMEPAD_XBOX360;
    options.video_caps = PUNKTFUNK_VIDEO_CAP_HOST_TIMING;
    int formats = config.supportedVideoFormats;
    if (formats & VIDEO_FORMAT_MASK_H264) options.video_codecs |= PUNKTFUNK_CODEC_H264;
    if (formats & VIDEO_FORMAT_MASK_H265) options.video_codecs |= PUNKTFUNK_CODEC_HEVC;
    if (formats & VIDEO_FORMAT_MASK_AV1) options.video_codecs |= PUNKTFUNK_CODEC_AV1;
    options.preferred_codec = (options.video_codecs & PUNKTFUNK_CODEC_AV1) ? PUNKTFUNK_CODEC_AV1 :
        ((options.video_codecs & PUNKTFUNK_CODEC_HEVC) ? PUNKTFUNK_CODEC_HEVC : PUNKTFUNK_CODEC_H264);
    if (formats & VIDEO_FORMAT_MASK_10BIT) options.video_caps |= PUNKTFUNK_VIDEO_CAP_10BIT | PUNKTFUNK_VIDEO_CAP_HDR;
    if (atomic_load(&_nativeStop)) return;
    PunktfunkConnection *connection = AccioPunktfunkOpen(&options, &status);
    if (!connection) {
        if (!atomic_load(&_nativeStop)) [_callbacks connectionTerminated:status];
        return;
    }

    BOOL videoStarted = NO, audioInitialized = NO;
    uint8_t codec = 0, depth = 0, chroma = 0, channels = 0;
    uint32_t width = 0, height = 0, rate = 0, sampleRate = 0;
    uint16_t frameUs = 0;
    int format = 0;
    if (punktfunk_connection_codec(connection, &codec) != PUNKTFUNK_STATUS_OK ||
        punktfunk_connection_color_info(connection, NULL, NULL, NULL, NULL, &depth) != PUNKTFUNK_STATUS_OK ||
        punktfunk_connection_chroma_format(connection, &chroma) != PUNKTFUNK_STATUS_OK ||
        punktfunk_connection_mode(connection, &width, &height, &rate) != PUNKTFUNK_STATUS_OK ||
        punktfunk_connection_audio_channels(connection, &channels) != PUNKTFUNK_STATUS_OK ||
        punktfunk_connection_audio_sample_rate(connection, &sampleRate) != PUNKTFUNK_STATUS_OK ||
        punktfunk_connection_audio_frame_us(connection, &frameUs) != PUNKTFUNK_STATUS_OK) {
        status = PUNKTFUNK_STATUS_BAD_PACKET;
        goto cleanup;
    }
    if (chroma == 1) {
        if (codec == PUNKTFUNK_CODEC_H264 && depth == 8) format = VIDEO_FORMAT_H264;
        if (codec == PUNKTFUNK_CODEC_HEVC) format = depth == 10 ? VIDEO_FORMAT_H265_MAIN10 : VIDEO_FORMAT_H265;
        if (codec == PUNKTFUNK_CODEC_AV1) format = depth == 10 ? VIDEO_FORMAT_AV1_MAIN10 : VIDEO_FORMAT_AV1_MAIN8;
    }
    if (!format || !(formats & format) || !width || width > INT_MAX || !height || height > INT_MAX ||
        !rate || rate > INT_MAX || (channels != 2 && channels != 6 && channels != 8) ||
        !sampleRate || sampleRate > INT_MAX || !frameUs || (depth != 8 && depth != 10)) {
        status = PUNKTFUNK_STATUS_UNSUPPORTED;
        goto cleanup;
    }
    if (SDL_InitSubSystem(SDL_INIT_AUDIO) != 0) {
        status = PUNKTFUNK_STATUS_IO;
        goto cleanup;
    }
    audioInitialized = YES;
    SDL_AudioSpec want = {0}, have = {0};
    want.freq = (int)sampleRate;
    want.format = AUDIO_F32SYS;
    want.channels = channels;
    want.samples = (Uint16)MAX(1, MIN(UINT16_MAX, (uint64_t)sampleRate * frameUs / 1000000));
    audioDevice = SDL_OpenAudioDevice(NULL, 0, &want, &have, 0);
    if (!audioDevice) {
        status = PUNKTFUNK_STATUS_IO;
        goto cleanup;
    }
    SDL_PauseAudioDevice(audioDevice, 0);
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback
        withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
    if (atomic_load(&_nativeStop)) goto cleanup;
    dispatch_sync(dispatch_get_main_queue(), ^{
        DrDecoderSetup(format, (int)width, (int)height, (int)rate, NULL, 0);
        [renderer setNativeConnection:connection];
        DrStart();
    });
    videoStarted = YES;
    SelectInput(connection, YES);
    [_callbacks connectionStarted];
    uint64_t frameBytes = MAX(1, (uint64_t)sampleRate * frameUs / 1000000) * channels * sizeof(float);
    while (!atomic_load(&_nativeStop)) {
        @autoreleasepool {
            status = [renderer nativeStatus];
            if (status != PUNKTFUNK_STATUS_OK) break;
            // Same callbacks and amplitudes as the current controller implementation.
            // The native policy expires remote leases and emits the corresponding stop.
            for (unsigned i = 0; i < 32; ++i) {
                uint16_t pad = 0, low = 0, high = 0, left = 0, right = 0;
                uint32_t backstop = 0;
                status = punktfunk_connection_next_rumble_cmd2(connection, &pad, &low, &high,
                    &left, &right, &backstop, 0);
                if (status == PUNKTFUNK_STATUS_NO_FRAME) { status = PUNKTFUNK_STATUS_OK; break; }
                if (status != PUNKTFUNK_STATUS_OK) break;
                if (pad >= 16) { status = PUNKTFUNK_STATUS_BAD_PACKET; break; }
                ClRumble(pad, low, high);
                ClRumbleTriggers(pad, left, right);
            }
            if (status != PUNKTFUNK_STATUS_OK) break;
            PunktfunkAudioPcm pcm = {0};
            status = punktfunk_connection_next_audio_pcm(connection, &pcm, 10);
            if (status == PUNKTFUNK_STATUS_NO_FRAME) continue;
            if (status != PUNKTFUNK_STATUS_OK) break;
            atomic_fetch_add(&bureauReceivedBytes, pcm.encoded_bytes);
            uint32_t pendingMs = 0;
            punktfunk_connection_pending_audio_ms(connection, &pendingMs);
            if (atomic_load(&bureauAudioMuted) || pendingMs > 30) continue;
            uint64_t bytes = (uint64_t)pcm.frame_count * pcm.channels * sizeof(float);
            if (!pcm.samples || pcm.channels != channels || !bytes || bytes > UINT32_MAX) {
                status = PUNKTFUNK_STATUS_BAD_PACKET;
                break;
            }
            while (!atomic_load(&_nativeStop) && SDL_GetQueuedAudioSize(audioDevice) / frameBytes > 10) SDL_Delay(1);
            if (!atomic_load(&_nativeStop) && SDL_QueueAudio(audioDevice, pcm.samples, (Uint32)bytes) != 0) {
                status = PUNKTFUNK_STATUS_IO;
                break;
            }
        }
    }
cleanup:
    SelectInput(NULL, YES);
    if (videoStarted) for (uint16_t pad = 0; pad < 16; ++pad) {
        ClRumble(pad, 0, 0);
        ClRumbleTriggers(pad, 0, 0);
    }
    if (videoStarted) dispatch_sync(dispatch_get_main_queue(), ^{
        DrStop();
        [renderer setNativeConnection:NULL];
    });
    if (audioDevice) { SDL_CloseAudioDevice(audioDevice); audioDevice = 0; }
    if (audioInitialized) SDL_QuitSubSystem(SDL_INIT_AUDIO);
    // Transport loss keeps the PC session available, as with the existing engine.
    // An explicit disconnect uses the companion's authenticated quit command.
    AccioPunktfunkClose(connection, false);
    if (!atomic_load(&_nativeStop)) [_callbacks connectionTerminated:status];
}
#endif

@end
