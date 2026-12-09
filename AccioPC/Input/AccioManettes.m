// Accio PC — jusqu'à quatre manettes, chacune avec ses boutons, sticks, gâchettes, pavé
// tactile, vibrations et batterie ; plus les souris
// reconnues par GameController.

#import "AccioManettes.h"
#import "AccioVibreur.h"
#import "../Stream/StreamInput.h"
#include "StreamTypes.h"
@import GameController;

// Boutons absents de la manette, remplacés par une combinaison.
typedef NS_OPTIONS(uint8_t, AccioImitation) {
    AccioImiteSelect = 1 << 0,  // Start + LB
    AccioImiteSpecial = 1 << 1, // Start + RB, ou Start + Select si Select existe
};

static const uint8_t AccioPlacesManettes = 4;
static const double AccioDiviseurSouris = 1.25;
static const int AccioComboSortie = ACCIO_MANETTE_MENU | ACCIO_MANETTE_VUE | ACCIO_MANETTE_LB | ACCIO_MANETTE_RB;

// Ce que le PC sait d'une manette.
@interface AccioManette : NSObject {
@public
    GCController *_appareil;
    uint8_t _numero;
    int _boutons;
    AccioImitation _imitables;
    AccioImitation _imitees;
    unsigned char _gachettes[2];  // gauche, droite
    short _sticks[4];             // gauche X, gauche Y, droite X, droite Y
    float _pave[2][2];            // dernière position de chaque doigt sur le pavé tactile
    AccioVibreur *_vibreurs[4];   // poignée gauche, poignée droite, gâchette gauche, gâchette droite
    NSTimer *_batterie;
    GCDeviceBatteryState _dernierEtat;
    float _dernierNiveau;
    BOOL _annoncee;
}
@end

@implementation AccioManette
@end

// Partenaire de Start pour imiter le bouton Special.
static int AccioPartenaireSpecial(AccioManette *m) {
    return (m->_imitables & AccioImiteSelect) ? ACCIO_MANETTE_RB : ACCIO_MANETTE_VUE;
}

static void AccioAppuyer(AccioManette *m, int boutons) {
    m->_boutons |= boutons;
    if (!(m->_boutons & ACCIO_MANETTE_MENU)) return;
    int partenaire;
    int imite;
    AccioImitation imitation;
    if (m->_boutons & ACCIO_MANETTE_LB) {
        if (!(m->_imitables & AccioImiteSelect)) return;
        partenaire = ACCIO_MANETTE_LB;
        imite = ACCIO_MANETTE_VUE;
        imitation = AccioImiteSelect;
    } else {
        if (!(m->_imitables & AccioImiteSpecial)) return;
        partenaire = AccioPartenaireSpecial(m);
        if (!(m->_boutons & partenaire)) return;
        imite = ACCIO_MANETTE_GUIDE;
        imitation = AccioImiteSpecial;
    }
    // Les boutons de la combinaison qui viennent d'être appuyés ne partent pas au PC.
    m->_boutons |= imite;
    m->_boutons &= ~(boutons & (ACCIO_MANETTE_MENU | partenaire));
    m->_imitees |= imitation;
}

static void AccioRelacher(AccioManette *m, int boutons) {
    m->_boutons &= ~boutons;
    if ((m->_imitees & AccioImiteSelect) && (boutons & (ACCIO_MANETTE_LB | ACCIO_MANETTE_MENU))) {
        m->_boutons &= ~ACCIO_MANETTE_VUE;
        m->_imitees &= ~AccioImiteSelect;
    }
    if ((m->_imitees & AccioImiteSpecial) && (boutons & (AccioPartenaireSpecial(m) | ACCIO_MANETTE_MENU))) {
        m->_boutons &= ~ACCIO_MANETTE_GUIDE;
        m->_imitees &= ~AccioImiteSpecial;
    }
}

static void AccioBouton(AccioManette *m, int bouton, GCControllerButtonInput *entree) {
    if (entree == nil) return;
    if (entree.pressed) {
        AccioAppuyer(m, bouton);
    } else {
        AccioRelacher(m, bouton);
    }
}

// Boutons hors du profil étendu : palettes Xbox, Partager, clic du pavé PlayStation.
static NSDictionary<NSString *, NSNumber *> *AccioBoutonsPhysiques(void) {
    static NSDictionary *boutons;
    static dispatch_once_t une;
    dispatch_once(&une, ^{
        boutons = @{GCInputXboxPaddleOne: @(ACCIO_MANETTE_PALETTE_1), GCInputXboxPaddleTwo: @(ACCIO_MANETTE_PALETTE_2),
                    GCInputXboxPaddleThree: @(ACCIO_MANETTE_PALETTE_3), GCInputXboxPaddleFour: @(ACCIO_MANETTE_PALETTE_4),
                    GCInputButtonShare: @(ACCIO_MANETTE_PARTAGE), GCInputDualShockTouchpadButton: @(ACCIO_MANETTE_PAVE)};
    });
    return boutons;
}

// Pavé tactile d'une manette PlayStation : axes de -1 à 1, (0, 0) quand rien ne le touche.
static void AccioPaveManette(AccioManette *m, GCControllerDirectionPad *pave, uint32_t doigt) {
    if (pave == nil) return;
    float x = pave.xAxis.value;
    float y = pave.yAxis.value;
    float *avant = m->_pave[doigt];
    BOOL touche = x != 0 || y != 0;
    BOOL touchait = avant[0] != 0 || avant[1] != 0;
    int type = -1;
    if (touchait && !touche) {
        type = ACCIO_TOUCHER_LEVE;
    } else if (touche && !touchait) {
        type = ACCIO_TOUCHER_POSE;
    } else if (touche && (avant[0] != x || avant[1] != y)) {
        type = ACCIO_TOUCHER_DEPLACE;
    }
    if (type >= 0) {
        AccioSendControllerTouchEvent(m->_numero, (uint8_t)type, doigt, (x + 1) / 2, (1 - y) / 2, 1.0f);
    }
    avant[0] = x;
    avant[1] = y;
}

static uint8_t AccioEtatBatterie(GCDeviceBatteryState etat) {
    switch (etat) {
        case GCDeviceBatteryStateFull: return ACCIO_BATTERIE_PLEINE;
        case GCDeviceBatteryStateCharging: return ACCIO_BATTERIE_CHARGE;
        case GCDeviceBatteryStateDischarging: return ACCIO_BATTERIE_DECHARGE;
        default: return ACCIO_BATTERIE_INCONNUE;
    }
}

static GCControllerButtonValueChangedHandler AccioBoutonSouris(int bouton) {
    return ^(GCControllerButtonInput *entree, float valeur, BOOL appuye) {
        AccioSendMouseButtonEvent(appuye ? ACCIO_BOUTON_ENFONCE : ACCIO_BOUTON_RELACHE, bouton);
    };
}

@implementation AccioManettes {
    __weak id<AccioManettesDelegue> _delegue;
    NSLock *_verrou;
    NSMutableDictionary<NSNumber *, AccioManette *> *_manettes;
    uint8_t _occupes;
    BOOL _multi;
    BOOL _inverserABXY;
    NSArray<id> *_observateurs;
    float _sourisX;
    float _sourisY;
}

+ (NSArray<GCController *> *)manettesCompatibles {
    NSMutableArray *compatibles = [NSMutableArray array];
    for (GCController *appareil in GCController.controllers) {
        if (appareil.extendedGamepad != nil) [compatibles addObject:appareil];
    }
    return compatibles;
}

- (instancetype)initAvecConfig:(AccioParametresSession *)config delegue:(id<AccioManettesDelegue>)delegue {
    if (!(self = [super init])) return nil;
    _delegue = delegue;
    _verrou = [[NSLock alloc] init];
    _manettes = [NSMutableDictionary dictionary];
    _multi = config.plusieursManettes;
    _inverserABXY = config.inverserABXY;

    NSArray<GCController *> *presentes = [AccioManettes manettesCompatibles];
    AccioTrace(AccioInfo, @"Manettes : %lu, mode multi : %d", (unsigned long)presentes.count, _multi);
    // Le PC ne les connaîtra qu'une fois la connexion établie.
    for (GCController *appareil in presentes) {
        [self attribuer:appareil];
        [self ecouter:appareil];
    }
    for (GCMouse *souris in GCMouse.mice) {
        [self ecouterSouris:souris];
    }

    NSNotificationCenter *centre = NSNotificationCenter.defaultCenter;
    NSOperationQueue *principale = NSOperationQueue.mainQueue;
    __weak AccioManettes *faible = self;
    _observateurs = @[
        [centre addObserverForName:GCControllerDidConnectNotification object:nil queue:principale usingBlock:^(NSNotification *note) {
            [faible manetteBranchee:note.object];
        }],
        [centre addObserverForName:GCControllerDidDisconnectNotification object:nil queue:principale usingBlock:^(NSNotification *note) {
            [faible manetteDebranchee:note.object];
        }],
        [centre addObserverForName:GCMouseDidConnectNotification object:nil queue:principale usingBlock:^(NSNotification *note) {
            AccioTrace(AccioInfo, @"Souris branchée");
            [faible ecouterSouris:note.object];
            [faible sourisChangee];
        }],
        [centre addObserverForName:GCMouseDidDisconnectNotification object:nil queue:principale usingBlock:^(NSNotification *note) {
            AccioTrace(AccioInfo, @"Souris débranchée");
            [faible oublierSouris:note.object];
            [faible sourisChangee];
        }],
    ];
    return self;
}

- (void)sourisChangee {
    [_delegue sourisChangee];
}

- (AccioManette *)manetteNumero:(NSInteger)numero {
    return _manettes[@(numero)];
}

- (NSUInteger)nombre {
    return _manettes.count;
}

- (uint16_t)masqueActif {
    return _multi ? _occupes : 1;
}

#pragma mark - Branchement

- (AccioManette *)attribuer:(GCController *)appareil {
    for (uint8_t place = 0; place < AccioPlacesManettes; place++) {
        if (_occupes & (1 << place)) continue;
        _occupes |= 1 << place;
        appareil.playerIndex = place;

        AccioManette *m = [[AccioManette alloc] init];
        m->_appareil = appareil;
        m->_numero = place;
        GCExtendedGamepad *profil = appareil.extendedGamepad;
        m->_imitables = (profil.buttonOptions == nil ? AccioImiteSelect : 0) |
                        (profil.buttonHome == nil ? AccioImiteSpecial : 0);
        GCHapticsLocality zones[4] = {GCHapticsLocalityLeftHandle, GCHapticsLocalityRightHandle,
                                      GCHapticsLocalityLeftTrigger, GCHapticsLocalityRightTrigger};
        for (int k = 0; k < 4; k++) {
            m->_vibreurs[k] = [AccioVibreur pour:appareil zone:zones[k]];
        }
        _manettes[@(place)] = m;
        AccioTrace(AccioInfo, @"Manette %d attribuée", place);
        return m;
    }
    return nil;
}

- (void)manetteBranchee:(GCController *)appareil {
    AccioTrace(AccioInfo, @"Manette branchée");
    if (appareil.extendedGamepad == nil) return;
    AccioManette *m = [self attribuer:appareil];
    if (m == nil) return;
    [self ecouter:appareil];
    [self annoncer:m];
    [_delegue manettesChangees];
}

- (void)manetteDebranchee:(GCController *)appareil {
    AccioTrace(AccioInfo, @"Manette débranchée");
    if (appareil.extendedGamepad == nil) return;
    [self oublier:appareil];
    NSInteger place = appareil.playerIndex;
    if (place < 0 || place >= AccioPlacesManettes) return;
    _occupes &= ~(1 << place);
    AccioManette *m = [self manetteNumero:place];
    if (m == nil) return;
    [self eteindre:m];
    // Le PC apprend la nouvelle liste de manettes avant le retrait de celle-ci.
    [self envoyer:m];
    [_manettes removeObjectForKey:@(place)];
    [_delegue manettesChangees];
}

- (void)eteindre:(AccioManette *)m {
    for (int k = 0; k < 4; k++) {
        [m->_vibreurs[k] arreter];
    }
    [m->_batterie invalidate];
}

- (void)connexionEtablie {
    for (AccioManette *m in _manettes.allValues) {
        [self annoncer:m];
    }
}

- (void)arreter {
    for (id observateur in _observateurs) {
        [NSNotificationCenter.defaultCenter removeObserver:observateur];
    }
    _observateurs = nil;
    _occupes = 0;
    for (AccioManette *m in _manettes.allValues) {
        [self eteindre:m];
    }
    [_manettes removeAllObjects];
    for (GCController *appareil in [AccioManettes manettesCompatibles]) {
        [self oublier:appareil];
    }
    for (GCMouse *souris in GCMouse.mice) {
        [self oublierSouris:souris];
    }
}

#pragma mark - Annonce au PC

// Échoue tant que la connexion n'est pas établie : on réessaie au prochain envoi.
- (BOOL)annoncer:(AccioManette *)m {
    if (m->_annoncee) return YES;
    GCController *appareil = m->_appareil;
    GCExtendedGamepad *profil = appareil.extendedGamepad;
    GCPhysicalInputProfile *physique = appareil.physicalInputProfile;

    uint32_t boutons = ACCIO_MANETTE_MENU;
    if (profil.dpad) boutons |= ACCIO_MANETTE_HAUT | ACCIO_MANETTE_BAS | ACCIO_MANETTE_GAUCHE | ACCIO_MANETTE_DROITE;
    if (profil.leftShoulder) boutons |= ACCIO_MANETTE_LB;
    if (profil.rightShoulder) boutons |= ACCIO_MANETTE_RB;
    if (profil.buttonOptions) boutons |= ACCIO_MANETTE_VUE;
    if (profil.buttonHome) boutons |= ACCIO_MANETTE_GUIDE;
    if (profil.buttonA) boutons |= ACCIO_MANETTE_A;
    if (profil.buttonB) boutons |= ACCIO_MANETTE_B;
    if (profil.buttonX) boutons |= ACCIO_MANETTE_X;
    if (profil.buttonY) boutons |= ACCIO_MANETTE_Y;
    if (profil.leftThumbstickButton) boutons |= ACCIO_MANETTE_L3;
    if (profil.rightThumbstickButton) boutons |= ACCIO_MANETTE_R3;
    NSDictionary<NSString *, NSNumber *> *extras = AccioBoutonsPhysiques();
    for (NSString *nom in extras) {
        if (physique.buttons[nom] != nil) boutons |= extras[nom].unsignedIntValue;
    }

    uint16_t capacites = 0;
    if (physique.dpads[GCInputDualShockTouchpadOne] != nil) capacites |= ACCIO_CAPACITE_PAVE;
    NSSet<GCHapticsLocality> *zones = appareil.haptics.supportedLocalities;
    if ([zones containsObject:GCHapticsLocalityHandles]) capacites |= ACCIO_CAPACITE_VIBRATION;
    if ([zones containsObject:GCHapticsLocalityTriggers]) capacites |= ACCIO_CAPACITE_GACHETTES;
    if (appareil.motion.hasGravityAndUserAcceleration) capacites |= ACCIO_CAPACITE_ACCELEROMETRE;
    if (appareil.motion.hasRotationRate) capacites |= ACCIO_CAPACITE_GYROSCOPE;
    if (appareil.light != nil) capacites |= ACCIO_CAPACITE_LUMIERE;
    if (appareil.battery != nil) capacites |= ACCIO_CAPACITE_BATTERIE;

    uint8_t type = ACCIO_GENRE_INCONNU;
    if ([profil isKindOfClass:GCXboxGamepad.class]) {
        type = ACCIO_GENRE_XBOX;
    } else if ([profil isKindOfClass:GCDualShockGamepad.class] || [profil isKindOfClass:GCDualSenseGamepad.class]) {
        type = ACCIO_GENRE_PLAYSTATION;
    }

    if (AccioSendControllerArrivalEvent(m->_numero, [self masqueActif], type, boutons, capacites) != 0) {
        return NO;
    }
    [self suivreBatterie:m];
    m->_annoncee = YES;
    return YES;
}

// Batterie relue toutes les 30 secondes, envoyée seulement si elle a changé.
- (void)suivreBatterie:(AccioManette *)manette {
    if (manette->_appareil.battery == nil) return;
    __weak AccioManette *faible = manette;
    manette->_batterie = [NSTimer scheduledTimerWithTimeInterval:30 repeats:YES block:^(NSTimer *minuteur) {
        AccioManette *m = faible;
        if (m == nil) return;
        GCDeviceBattery *batterie = m->_appareil.battery;
        if (batterie == nil) return;
        if (batterie.batteryState == m->_dernierEtat && batterie.batteryLevel == m->_dernierNiveau) return;
        AccioSendControllerBatteryEvent(m->_numero, AccioEtatBatterie(batterie.batteryState), (uint8_t)(batterie.batteryLevel * 100));
        m->_dernierEtat = batterie.batteryState;
        m->_dernierNiveau = batterie.batteryLevel;
    }];
    [manette->_batterie fire];
}

#pragma mark - Lecture

- (void)envoyer:(AccioManette *)m {
    BOOL sortie = NO;
    [_verrou lock];
    @synchronized (m) {
        if (m->_boutons == AccioComboSortie) {
            m->_boutons = 0;
            sortie = YES;
        }
        if ([self annoncer:m]) {
            AccioSendMultiControllerEvent(_multi ? m->_numero : 0, [self masqueActif], m->_boutons,
                                          m->_gachettes[0], m->_gachettes[1],
                                          m->_sticks[0], m->_sticks[1], m->_sticks[2], m->_sticks[3]);
        }
    }
    [_verrou unlock];
    if (sortie) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self->_delegue sortieDemandee];
        });
    }
}

- (void)lire:(GCExtendedGamepad *)profil {
    AccioManette *m = [self manetteNumero:profil.controller.playerIndex];
    if (m == nil) return;
    GCPhysicalInputProfile *physique = profil.controller.physicalInputProfile;
    @synchronized (m) {
        BOOL inverse = _inverserABXY;
        AccioBouton(m, ACCIO_MANETTE_A, inverse ? profil.buttonB : profil.buttonA);
        AccioBouton(m, ACCIO_MANETTE_B, inverse ? profil.buttonA : profil.buttonB);
        AccioBouton(m, ACCIO_MANETTE_X, inverse ? profil.buttonY : profil.buttonX);
        AccioBouton(m, ACCIO_MANETTE_Y, inverse ? profil.buttonX : profil.buttonY);
        AccioBouton(m, ACCIO_MANETTE_HAUT, profil.dpad.up);
        AccioBouton(m, ACCIO_MANETTE_BAS, profil.dpad.down);
        AccioBouton(m, ACCIO_MANETTE_GAUCHE, profil.dpad.left);
        AccioBouton(m, ACCIO_MANETTE_DROITE, profil.dpad.right);
        AccioBouton(m, ACCIO_MANETTE_LB, profil.leftShoulder);
        AccioBouton(m, ACCIO_MANETTE_RB, profil.rightShoulder);
        AccioBouton(m, ACCIO_MANETTE_L3, profil.leftThumbstickButton);
        AccioBouton(m, ACCIO_MANETTE_R3, profil.rightThumbstickButton);
        // Sans bouton Options, Start passe par le gestionnaire de pause.
        if (profil.buttonOptions != nil) {
            AccioBouton(m, ACCIO_MANETTE_VUE, profil.buttonOptions);
            AccioBouton(m, ACCIO_MANETTE_MENU, profil.buttonMenu);
        }
        AccioBouton(m, ACCIO_MANETTE_GUIDE, profil.buttonHome);
        for (NSString *nom in @[GCInputXboxPaddleOne, GCInputXboxPaddleTwo, GCInputXboxPaddleThree,
                                GCInputXboxPaddleFour, GCInputButtonShare, GCInputDualShockTouchpadButton]) {
            AccioBouton(m, AccioBoutonsPhysiques()[nom].intValue, physique.buttons[nom]);
        }
    }
    AccioPaveManette(m, physique.dpads[GCInputDualShockTouchpadOne], 0);
    AccioPaveManette(m, physique.dpads[GCInputDualShockTouchpadTwo], 1);
    @synchronized (m) {
        m->_sticks[0] = profil.leftThumbstick.xAxis.value * 0x7FFE;
        m->_sticks[1] = profil.leftThumbstick.yAxis.value * 0x7FFE;
        m->_sticks[2] = profil.rightThumbstick.xAxis.value * 0x7FFE;
        m->_sticks[3] = profil.rightThumbstick.yAxis.value * 0x7FFE;
        m->_gachettes[0] = profil.leftTrigger.value * 0xFF;
        m->_gachettes[1] = profil.rightTrigger.value * 0xFF;
    }
    [self envoyer:m];
}

// Start tenu 100 ms : certaines manettes MFi n'envoient qu'un appui instantané.
- (void)pause:(GCController *)appareil {
    AccioManette *m = [self manetteNumero:appareil.playerIndex];
    if (m == nil) return;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        @synchronized (m) {
            AccioAppuyer(m, ACCIO_MANETTE_MENU);
        }
        [self envoyer:m];
        usleep(100 * 1000);
        @synchronized (m) {
            AccioRelacher(m, ACCIO_MANETTE_MENU);
        }
        [self envoyer:m];
    });
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

- (void)ecouter:(GCController *)appareil {
    __weak AccioManettes *faible = self;
    GCExtendedGamepad *profil = appareil.extendedGamepad;
    if (profil.buttonOptions == nil) {
        appareil.controllerPausedHandler = ^(GCController *manette) {
            [faible pause:manette];
        };
    }
    if (profil == nil) return;
    // Les gestes du système sur les boutons gêneraient le jeu.
    for (GCControllerElement *element in appareil.physicalInputProfile.allElements) {
        element.preferredSystemGestureState = GCSystemGestureStateDisabled;
    }
    profil.valueChangedHandler = ^(GCExtendedGamepad *manette, GCControllerElement *element) {
        [faible lire:manette];
    };
}

- (void)oublier:(GCController *)appareil {
    appareil.controllerPausedHandler = nil;
    GCExtendedGamepad *profil = appareil.extendedGamepad;
    if (profil == nil) return;
    for (GCControllerElement *element in appareil.physicalInputProfile.allElements) {
        element.preferredSystemGestureState = GCSystemGestureStateEnabled;
    }
    profil.valueChangedHandler = nil;
}

#pragma clang diagnostic pop

#pragma mark - Souris

- (void)deplacerSouris:(float)dx y:(float)dy {
    _sourisX += dx / AccioDiviseurSouris;
    _sourisY += dy / AccioDiviseurSouris;
    short x = (short)_sourisX;
    short y = (short)_sourisY;
    if (x == 0 && y == 0) return;
    AccioSendMouseMoveEvent(x, y);
    _sourisX -= x;
    _sourisY -= y;
}

- (void)ecouterSouris:(GCMouse *)souris {
    GCMouseInput *entree = souris.mouseInput;
    __weak AccioManettes *faible = self;
    entree.mouseMovedHandler = ^(GCMouseInput *source, float dx, float dy) {
        [faible deplacerSouris:dx y:-dy];
    };
    entree.leftButton.pressedChangedHandler = AccioBoutonSouris(ACCIO_SOURIS_GAUCHE);
    entree.middleButton.pressedChangedHandler = AccioBoutonSouris(ACCIO_SOURIS_MILIEU);
    entree.rightButton.pressedChangedHandler = AccioBoutonSouris(ACCIO_SOURIS_DROIT);
    NSArray<GCControllerButtonInput *> *autres = entree.auxiliaryButtons;
    if (autres.count >= 1) autres[0].pressedChangedHandler = AccioBoutonSouris(ACCIO_SOURIS_X1);
    if (autres.count >= 2) autres[1].pressedChangedHandler = AccioBoutonSouris(ACCIO_SOURIS_X2);
}

- (void)oublierSouris:(GCMouse *)souris {
    GCMouseInput *entree = souris.mouseInput;
    entree.mouseMovedHandler = nil;
    entree.leftButton.pressedChangedHandler = nil;
    entree.middleButton.pressedChangedHandler = nil;
    entree.rightButton.pressedChangedHandler = nil;
    for (GCControllerButtonInput *bouton in entree.auxiliaryButtons) {
        bouton.pressedChangedHandler = nil;
    }
}

#pragma mark - Ordres du PC

- (void)vibrer:(uint16_t)numero basse:(uint16_t)basse haute:(uint16_t)haute {
    AccioManette *m = [self manetteNumero:numero];
    if (m == nil) return;
    [m->_vibreurs[0] intensite:basse];
    [m->_vibreurs[1] intensite:haute];
}

- (void)vibrerGachettes:(uint16_t)numero gauche:(uint16_t)gauche droite:(uint16_t)droite {
    AccioManette *m = [self manetteNumero:numero];
    if (m == nil) return;
    [m->_vibreurs[2] intensite:gauche];
    [m->_vibreurs[3] intensite:droite];
}

@end
