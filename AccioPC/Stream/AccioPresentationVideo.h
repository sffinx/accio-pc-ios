// Présentation des images déjà décodées ; aucun appel au transport ni au décodeur.
@import UIKit;
@import CoreVideo;
#import "AccioMesuresVideo.h"

NS_ASSUME_NONNULL_BEGIN

@class AccioVueFlux;
@interface AccioPresentationVideo : NSObject

// Capacité réelle du tone mapper système, à annoncer avant la négociation du HDR.
+ (BOOL)hdrDisponible;

// Main : crée un seul contexte GPU et une seule couche pour la session.
- (nullable instancetype)initAvecVue:(AccioVueFlux *)vue proportions:(float)proportions
                   imagesParSeconde:(int)imagesParSeconde erreur:(NSError * _Nullable * _Nullable)erreur;
@property(nonatomic, copy, nullable) void (^premiereImage)(void);
@property(nonatomic, copy, nullable) void (^echec)(NSError *erreur);
- (void)demarrer;
- (void)arreter;
- (void)suspendre:(BOOL)suspendre;

// Thread-safe. Une nouvelle génération écarte les callbacks d'un ancien décodeur.
- (void)changerGeneration:(uint64_t)generation;
// Compte une AU retirée du transport. Horloge locale monotone CACurrentMediaTime().
- (void)noterReception:(CFTimeInterval)maintenant octets:(size_t)octets attenteMs:(double)age
       reassemblageNs:(uint64_t)reassemblage
               attente:(uint32_t)pending ptsEgaux:(BOOL)egal ptsRecule:(BOOL)recule;
// Dernier état numérique du moteur ; clés native_*, recopiées dans la même fenêtre.
- (void)noterDiagnosticNatif:(NSDictionary *)mesures;
// Toute sortie VT valide, y compris si la récupération la retient ensuite.
- (void)noterDecodage:(CFTimeInterval)maintenant reception:(CFTimeInterval)reception;
- (void)noterAbandonDecodage;
- (void)noterErreurDecodage;
// Temps passé à attendre la libération d’une des deux places VideoToolbox.
- (void)noterAttenteDecodeur:(double)millisecondes;
- (void)noterReferenceManquante;
- (void)noterAttenteRecuperation;
// Au plus deux images décodées voisines. Un rattrapage privilégie la plus récente.
// reception = retrait de l'AU, decodage = callback VT, mêmes secondes monotones.
// pts garde l'horodatage source en ns ; numero est monotone dans la génération.
- (void)presenterPixels:(CVPixelBufferRef)pixels numero:(uint64_t)numero pts:(uint64_t)pts
             reception:(CFTimeInterval)reception decodage:(CFTimeInterval)decodage
            generation:(uint64_t)generation file:(AccioEtatFile)file ageMs:(double)ageMs;

// Main, à la demande : copie du dernier contenu dont Metal a confirmé la présentation.
// Ce n'est ni une capture optique ni un compteur de rafraîchissement.
- (nullable UIImage *)imageAffichee;

@end

NS_ASSUME_NONNULL_END
