#pragma once
#include <stdint.h>
#include <stdbool.h>

// Compatibility values retained for persisted settings and existing input calculations.
// Derived interface constants: the repository licence and third-party notices apply.
#define BUFFER_TYPE_PICDATA  0x00
#define BUFFER_TYPE_SPS      0x01
#define BUFFER_TYPE_PPS      0x02
#define BUFFER_TYPE_VPS      0x03
#define FRAME_TYPE_PFRAME 0x00
#define FRAME_TYPE_IDR    0x01
#define AUDIO_CONFIGURATION_STEREO MAKE_AUDIO_CONFIGURATION(2, 0x3)
#define AUDIO_CONFIGURATION_51_SURROUND MAKE_AUDIO_CONFIGURATION(6, 0x3F)
#define AUDIO_CONFIGURATION_71_SURROUND MAKE_AUDIO_CONFIGURATION(8, 0x63F)
#define MAKE_AUDIO_CONFIGURATION(channelCount, channelMask) (((channelMask) << 16) | ((channelCount) << 8) | 0xCA)
#define CHANNEL_COUNT_FROM_AUDIO_CONFIGURATION(x) (((x) >> 8) & 0xFF)
#define VIDEO_FORMAT_H264            0x0001
#define VIDEO_FORMAT_H264_HIGH8_444  0x0004
#define VIDEO_FORMAT_H265            0x0100
#define VIDEO_FORMAT_H265_MAIN10     0x0200
#define VIDEO_FORMAT_H265_REXT8_444  0x0400
#define VIDEO_FORMAT_H265_REXT10_444 0x0800
#define VIDEO_FORMAT_AV1_MAIN8       0x1000
#define VIDEO_FORMAT_AV1_MAIN10      0x2000
#define VIDEO_FORMAT_AV1_HIGH8_444   0x4000
#define VIDEO_FORMAT_AV1_HIGH10_444  0x8000
#define VIDEO_FORMAT_MASK_H264   0x000F
#define VIDEO_FORMAT_MASK_H265   0x0F00
#define VIDEO_FORMAT_MASK_AV1    0xF000
#define VIDEO_FORMAT_MASK_10BIT  0xAA00
#define DR_OK 0
#define DR_NEED_IDR -1
#define ML_ERROR_GRACEFUL_TERMINATION 0
#define ML_ERROR_NO_VIDEO_TRAFFIC -100
#define ML_ERROR_NO_VIDEO_FRAME -101
#define ML_ERROR_UNEXPECTED_EARLY_TERMINATION -102
#define ML_ERROR_PROTECTED_CONTENT -103
#define ML_ERROR_FRAME_CONVERSION -104
#define CONN_STATUS_OKAY    0
#define CONN_STATUS_POOR    1
#define LI_ERR_UNSUPPORTED -5501
#define LI_TOUCH_EVENT_HOVER       0x00
#define LI_TOUCH_EVENT_DOWN        0x01
#define LI_TOUCH_EVENT_UP          0x02
#define LI_TOUCH_EVENT_MOVE        0x03
#define LI_TOUCH_EVENT_CANCEL      0x04
#define LI_TOUCH_EVENT_HOVER_LEAVE 0x06
#define LI_ROT_UNKNOWN 0xFFFF
#define LI_TOOL_TYPE_PEN     0x01
#define LI_TILT_UNKNOWN 0xFF
#define BUTTON_ACTION_PRESS 0x07
#define BUTTON_ACTION_RELEASE 0x08
#define BUTTON_LEFT 0x01
#define BUTTON_MIDDLE 0x02
#define BUTTON_RIGHT 0x03
#define BUTTON_X1 0x04
#define BUTTON_X2 0x05
#define KEY_ACTION_DOWN 0x03
#define KEY_ACTION_UP 0x04
#define MODIFIER_SHIFT 0x01
#define MODIFIER_CTRL 0x02
#define MODIFIER_ALT 0x04
#define MODIFIER_META 0x08
#define MODIFIER_EXTENDED 0x10
#define SS_KBE_FLAG_NON_NORMALIZED 0x01
#define A_FLAG     0x1000
#define B_FLAG     0x2000
#define X_FLAG     0x4000
#define Y_FLAG     0x8000
#define UP_FLAG    0x0001
#define DOWN_FLAG  0x0002
#define LEFT_FLAG  0x0004
#define RIGHT_FLAG 0x0008
#define LB_FLAG    0x0100
#define RB_FLAG    0x0200
#define PLAY_FLAG  0x0010
#define BACK_FLAG  0x0020
#define LS_CLK_FLAG  0x0040
#define RS_CLK_FLAG  0x0080
#define SPECIAL_FLAG 0x0400
#define PADDLE1_FLAG  0x010000
#define PADDLE2_FLAG  0x020000
#define PADDLE3_FLAG  0x040000
#define PADDLE4_FLAG  0x080000
#define TOUCHPAD_FLAG 0x100000
#define MISC_FLAG     0x200000
#define LI_CTYPE_UNKNOWN  0x00
#define LI_CTYPE_XBOX     0x01
#define LI_CTYPE_PS       0x02
#define LI_CCAP_RUMBLE          0x02
#define LI_CCAP_TRIGGER_RUMBLE  0x04
#define LI_CCAP_TOUCHPAD        0x08
#define LI_CCAP_ACCEL           0x10
#define LI_CCAP_GYRO            0x20
#define LI_CCAP_BATTERY_STATE   0x40
#define LI_CCAP_RGB_LED         0x80
#define LI_MOTION_TYPE_ACCEL 0x01
#define LI_MOTION_TYPE_GYRO  0x02
#define LI_BATTERY_STATE_UNKNOWN      0x00
#define LI_BATTERY_STATE_DISCHARGING  0x02
#define LI_BATTERY_STATE_CHARGING     0x03
#define LI_BATTERY_STATE_FULL         0x05
#define ML_TEST_RESULT_INCONCLUSIVE 0xFFFFFFFF
#define LI_FF_PEN_TOUCH_EVENTS        0x01

typedef struct {
    int frameNumber;
    int frameType;
    int fullLength;
    uint64_t presentationTimeUs;
    uint64_t receiveTimeUs;
    uint64_t enqueueTimeUs;
    uint16_t frameHostProcessingLatency;
} AccioVideoFrame;
typedef AccioVideoFrame DECODE_UNIT;
typedef AccioVideoFrame *PDECODE_UNIT;
