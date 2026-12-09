// Accio PC — codes HID du clavier vers codes VK de Windows ; caractères ASCII vers la touche
// d'un clavier américain qui les produit, avec ou sans Maj.

#import "AccioClavier.h"
#import "../Stream/StreamInput.h"
#include "StreamTypes.h"

// Bit qui signale au PC un code VK (et non un code de balayage).
static const unsigned short AccioCodeVK = 0x8000;
// Touche « globe » des claviers Apple pour iPad : utilisée comme Échap, absente de ces claviers.
static const UIKeyboardHIDUsage AccioToucheGlobe = 669;

typedef struct {
    UIKeyboardHIDUsage hid;
    unsigned short vk;
} AccioCorrespondance;

static const AccioCorrespondance AccioTouchesNommees[] = {
    {UIKeyboardHIDUsageKeyboardReturnOrEnter, 0x0D},     {UIKeyboardHIDUsageKeyboardEscape, 0x1B},
    {UIKeyboardHIDUsageKeyboardDeleteOrBackspace, 0x08}, {UIKeyboardHIDUsageKeyboardTab, 0x09},
    {UIKeyboardHIDUsageKeyboardSpacebar, 0x20},          {UIKeyboardHIDUsageKeyboardHyphen, 0xBD},
    {UIKeyboardHIDUsageKeyboardEqualSign, 0xBB},         {UIKeyboardHIDUsageKeyboardOpenBracket, 0xDB},
    {UIKeyboardHIDUsageKeyboardCloseBracket, 0xDD},      {UIKeyboardHIDUsageKeyboardBackslash, 0xDC},
    {UIKeyboardHIDUsageKeyboardSemicolon, 0xBA},         {UIKeyboardHIDUsageKeyboardQuote, 0xDE},
    {UIKeyboardHIDUsageKeyboardGraveAccentAndTilde, 0xC0}, {UIKeyboardHIDUsageKeyboardComma, 0xBC},
    {UIKeyboardHIDUsageKeyboardPeriod, 0xBE},            {UIKeyboardHIDUsageKeyboardSlash, 0xBF},
    {UIKeyboardHIDUsageKeyboardCapsLock, 0x14},          {UIKeyboardHIDUsageKeyboardPrintScreen, 0x2A},
    {UIKeyboardHIDUsageKeyboardScrollLock, 0x91},        {UIKeyboardHIDUsageKeyboardPause, 0x13},
    {UIKeyboardHIDUsageKeyboardInsert, 0x2D},            {UIKeyboardHIDUsageKeyboardHome, 0x24},
    {UIKeyboardHIDUsageKeyboardPageUp, 0x21},            {UIKeyboardHIDUsageKeyboardDeleteForward, 0x2E},
    {UIKeyboardHIDUsageKeyboardEnd, 0x23},               {UIKeyboardHIDUsageKeyboardPageDown, 0x22},
    {UIKeyboardHIDUsageKeyboardRightArrow, 0x27},        {UIKeyboardHIDUsageKeyboardLeftArrow, 0x25},
    {UIKeyboardHIDUsageKeyboardDownArrow, 0x28},         {UIKeyboardHIDUsageKeyboardUpArrow, 0x26},
    {UIKeyboardHIDUsageKeypadNumLock, 0x90},             {UIKeyboardHIDUsageKeypadSlash, 0x6F},
    {UIKeyboardHIDUsageKeypadAsterisk, 0x6A},            {UIKeyboardHIDUsageKeypadHyphen, 0x6D},
    {UIKeyboardHIDUsageKeypadPlus, 0x6B},                {UIKeyboardHIDUsageKeypadPeriod, 0x6E},
    {UIKeyboardHIDUsageKeyboardNonUSBackslash, 0xE2},    {UIKeyboardHIDUsageKeypadComma, 0x6C},
    {UIKeyboardHIDUsageKeyboardCancel, 0x03},            {UIKeyboardHIDUsageKeyboardClear, 0x0C},
    {UIKeyboardHIDUsageKeyboardCrSelOrProps, 0xF7},      {UIKeyboardHIDUsageKeyboardExSel, 0xF8},
    {UIKeyboardHIDUsageKeyboardLeftGUI, 0x5B},           {UIKeyboardHIDUsageKeyboardRightGUI, 0x5C},
    {UIKeyboardHIDUsageKeyboardLeftControl, 0xA2},       {UIKeyboardHIDUsageKeyboardRightControl, 0xA3},
    {UIKeyboardHIDUsageKeyboardLeftShift, 0xA0},         {UIKeyboardHIDUsageKeyboardRightShift, 0xA1},
    {UIKeyboardHIDUsageKeyboardLeftAlt, 0xA4},           {UIKeyboardHIDUsageKeyboardRightAlt, 0xA5},
    {AccioToucheGlobe, 0x1B},
};

// Plages contiguës des deux côtés : lettres, chiffres, pavé numérique, touches de fonction.
static unsigned short AccioVKParPlage(UIKeyboardHIDUsage hid) {
    if (hid >= UIKeyboardHIDUsageKeyboardA && hid <= UIKeyboardHIDUsageKeyboardZ) return 0x41 + (hid - UIKeyboardHIDUsageKeyboardA);
    if (hid >= UIKeyboardHIDUsageKeyboard1 && hid <= UIKeyboardHIDUsageKeyboard9) return 0x31 + (hid - UIKeyboardHIDUsageKeyboard1);
    if (hid == UIKeyboardHIDUsageKeyboard0) return 0x30;
    if (hid >= UIKeyboardHIDUsageKeypad1 && hid <= UIKeyboardHIDUsageKeypad9) return 0x61 + (hid - UIKeyboardHIDUsageKeypad1);
    if (hid == UIKeyboardHIDUsageKeypad0) return 0x60;
    if (hid >= UIKeyboardHIDUsageKeyboardF1 && hid <= UIKeyboardHIDUsageKeyboardF12) return 0x70 + (hid - UIKeyboardHIDUsageKeyboardF1);
    if (hid >= UIKeyboardHIDUsageKeyboardF13 && hid <= UIKeyboardHIDUsageKeyboardF24) return 0x7C + (hid - UIKeyboardHIDUsageKeyboardF13);
    return 0;
}

static unsigned short AccioVK(UIKeyboardHIDUsage hid, char *modificateurs) {
    unsigned short vk = AccioVKParPlage(hid);
    if (vk != 0) return vk;
    // Entrée du pavé numérique : même code qu'Entrée, marqué comme touche étendue.
    if (hid == UIKeyboardHIDUsageKeypadEnter) {
        *modificateurs |= ACCIO_MOD_ETENDU;
        return 0x0D;
    }
    for (size_t i = 0; i < sizeof(AccioTouchesNommees) / sizeof(AccioTouchesNommees[0]); i++) {
        if (AccioTouchesNommees[i].hid == hid) return AccioTouchesNommees[i].vk;
    }
    return 0;
}

static char AccioModificateurs(UIKeyModifierFlags drapeaux) {
    char modificateurs = 0;
    if (drapeaux & UIKeyModifierShift) modificateurs |= ACCIO_MOD_MAJ;
    if (drapeaux & UIKeyModifierAlternate) modificateurs |= ACCIO_MOD_ALT;
    if (drapeaux & UIKeyModifierControl) modificateurs |= ACCIO_MOD_CTRL;
    if (drapeaux & UIKeyModifierCommand) modificateurs |= ACCIO_MOD_WIN;
    return modificateurs;
}

// Signes ASCII hors lettres et chiffres : touche VK et Maj nécessaire.
typedef struct {
    unsigned char vk;
    BOOL maj;
} AccioSigne;

static const AccioSigne AccioSignes[128] = {
    ['\t'] = {0x09, NO}, [' '] = {0x20, NO},
    ['!'] = {0x31, YES}, ['@'] = {0x32, YES}, ['#'] = {0x33, YES}, ['$'] = {0x34, YES},
    ['%'] = {0x35, YES}, ['^'] = {0x36, YES}, ['&'] = {0x37, YES}, ['*'] = {0x38, YES},
    ['('] = {0x39, YES}, [')'] = {0x30, YES},
    [';'] = {0xBA, NO}, [':'] = {0xBA, YES}, ['='] = {0xBB, NO}, ['+'] = {0xBB, YES},
    [','] = {0xBC, NO}, ['<'] = {0xBC, YES}, ['-'] = {0xBD, NO}, ['_'] = {0xBD, YES},
    ['.'] = {0xBE, NO}, ['>'] = {0xBE, YES}, ['/'] = {0xBF, NO}, ['?'] = {0xBF, YES},
    ['`'] = {0xC0, NO}, ['~'] = {0xC0, YES}, ['['] = {0xDB, NO}, ['{'] = {0xDB, YES},
    ['\\'] = {0xDC, NO}, ['|'] = {0xDC, YES}, [']'] = {0xDD, NO}, ['}'] = {0xDD, YES},
    ['\''] = {0xDE, NO}, ['"'] = {0xDE, YES},
};

static void AccioTenir(AccioTouche *touche, unsigned char modificateur, unsigned short vk) {
    touche->modificateur = modificateur;
    touche->toucheModificateur = vk;
}

@implementation AccioClavier

+ (BOOL)envoyerPression:(UIPress *)pression enfoncee:(BOOL)enfoncee {
    char action = enfoncee ? ACCIO_TOUCHE_ENFONCEE : ACCIO_TOUCHE_RELACHEE;
    UIKey *touche = pression.key;
    if (touche == nil) {
        // Télécommande ou flèches sans clavier : seulement les quatre directions.
        unsigned short vk = 0;
        switch (pression.type) {
            case UIPressTypeUpArrow: vk = 0x26; break;
            case UIPressTypeDownArrow: vk = 0x28; break;
            case UIPressTypeLeftArrow: vk = 0x25; break;
            case UIPressTypeRightArrow: vk = 0x27; break;
            default: return NO;
        }
        AccioSendKeyboardEvent(AccioCodeVK | vk, action, 0);
        return YES;
    }
    char modificateurs = AccioModificateurs(touche.modifierFlags);
    unsigned short vk = AccioVK(touche.keyCode, &modificateurs);
    if (vk == 0) {
        AccioTrace(AccioInfo, @"Touche sans équivalent : %ld", (long)touche.keyCode);
        return NO;
    }
    AccioSendKeyboardEvent(AccioCodeVK | vk, action, modificateurs);
    return YES;
}

+ (AccioTouche)toucheDuCaractere:(unichar)caractere modificateurs:(UIKeyModifierFlags)modificateurs {
    AccioTouche touche = {0, 0, 0};
    // Un seul modificateur à la fois ; une combinaison n'en tient aucun.
    if (modificateurs == UIKeyModifierShift || modificateurs == UIKeyModifierAlphaShift) {
        AccioTenir(&touche, ACCIO_MOD_MAJ, 0x10);
    } else if (modificateurs == UIKeyModifierControl) {
        AccioTenir(&touche, ACCIO_MOD_CTRL, 0x11);
    } else if (modificateurs == UIKeyModifierCommand) {
        AccioTenir(&touche, ACCIO_MOD_WIN, 0x5B);
    } else if (modificateurs == UIKeyModifierAlternate) {
        AccioTenir(&touche, ACCIO_MOD_ALT, 0x12);
    }
    BOOL maj = NO;
    if (caractere >= '0' && caractere <= '9') {
        touche.touche = caractere;
    } else if (caractere >= 'a' && caractere <= 'z') {
        touche.touche = caractere - 'a' + 'A';
    } else if (caractere >= 'A' && caractere <= 'Z') {
        touche.touche = caractere;
        maj = YES;
    } else if (caractere < 128 && AccioSignes[caractere].vk != 0) {
        touche.touche = AccioSignes[caractere].vk;
        maj = AccioSignes[caractere].maj;
    }
    if (maj) AccioTenir(&touche, ACCIO_MOD_MAJ, 0x10);
    return touche;
}

@end
