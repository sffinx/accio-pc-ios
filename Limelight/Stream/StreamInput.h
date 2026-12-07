#pragma once
#include "Limelight.h"
#include <TargetConditionals.h>

// Les gestionnaires gardent leurs calculs ; seule la session choisit le transport.
#if TARGET_OS_TV
#define AccioSendMouseMoveEvent LiSendMouseMoveEvent
#define AccioSendMousePositionEvent LiSendMousePositionEvent
#define AccioSendMouseButtonEvent LiSendMouseButtonEvent
#define AccioSendHighResScrollEvent LiSendHighResScrollEvent
#define AccioSendHighResHScrollEvent LiSendHighResHScrollEvent
#define AccioSendScrollEvent LiSendScrollEvent
#define AccioSendHScrollEvent LiSendHScrollEvent
#define AccioSendKeyboardEvent LiSendKeyboardEvent
#define AccioSendKeyboardEvent2 LiSendKeyboardEvent2
#define AccioSendUtf8TextEvent LiSendUtf8TextEvent
#define AccioRequestIdrFrame LiRequestIdrFrame
#define AccioSendMultiControllerEvent LiSendMultiControllerEvent
#define AccioSendControllerArrivalEvent LiSendControllerArrivalEvent
#else
int AccioSendMouseMoveEvent(short dx, short dy);
int AccioSendMousePositionEvent(short x, short y, short width, short height);
int AccioSendMouseButtonEvent(char action, int button);
int AccioSendHighResScrollEvent(short amount);
int AccioSendHighResHScrollEvent(short amount);
int AccioSendScrollEvent(signed char clicks);
int AccioSendHScrollEvent(signed char clicks);
int AccioSendKeyboardEvent(short key, char action, char modifiers);
int AccioSendKeyboardEvent2(short key, char action, char modifiers, char flags);
int AccioSendUtf8TextEvent(const char *text, unsigned int length);
void AccioRequestIdrFrame(void);
int AccioSendMultiControllerEvent(short number, short mask, int buttons,
    unsigned char lt, unsigned char rt, short lx, short ly, short rx, short ry);
int AccioSendControllerArrivalEvent(uint8_t number, uint16_t mask, uint8_t type,
    uint32_t buttons, uint16_t capabilities);
#endif
