#pragma once
#include "StreamTypes.h"
#include <TargetConditionals.h>

// Les gestionnaires gardent leurs calculs ; seule la session choisit le transport.
int AccioSendMouseMoveEvent(short dx, short dy);
int AccioSendMousePositionEvent(short x, short y, short width, short height);
int AccioSendMouseButtonEvent(char action, int button);
int AccioSendHighResScrollEvent(short amount);
int AccioSendHighResHScrollEvent(short amount);
int AccioSendScrollEvent(signed char clicks);
int AccioSendHScrollEvent(signed char clicks);
int AccioSendShortcut(uint8_t key, uint8_t modifiers);
int AccioSendKeyboardEvent(short key, char action, char modifiers);
int AccioSendKeyboardEvent2(short key, char action, char modifiers, char flags);
int AccioSendUtf8TextEvent(const char *text, unsigned int length);
void AccioRequestIdrFrame(void);
int AccioSendMultiControllerEvent(short number, short mask, int buttons,
    unsigned char lt, unsigned char rt, short lx, short ly, short rx, short ry);
int AccioSendControllerArrivalEvent(uint8_t number, uint16_t mask, uint8_t type,
    uint32_t buttons, uint16_t capabilities);

// Advanced channels are not advertised until their native mappings are validated.
// A rejected event stays rejected; it is never sent through another transport.
int AccioSendControllerMotionEvent(uint8_t pad, uint8_t type, float x, float y, float z);
int AccioSendControllerBatteryEvent(uint8_t pad, uint8_t state, uint8_t percent);
int AccioSendControllerTouchEvent(uint8_t pad, uint8_t event, uint32_t finger, float x, float y, float pressure);
uint32_t AccioGetHostFeatureFlags(void);
int AccioSendPenEvent(uint8_t event, uint8_t tool, uint8_t buttons, float x, float y,
    float pressure, float major, float minor, uint16_t rotation, uint8_t tilt);
