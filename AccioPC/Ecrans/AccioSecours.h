// Phrase de secours (maquette « Phrase de secours ») : la grille des 12 mots à noter, et la page
// « Retrouver mes PC » d'un nouveau téléphone, où la phrase se saisit avec 4 lettres par mot.
// La recherche des PC, l'admission et le retrait d'un appareil restent dans AccioAccueil.m.

#import <UIKit/UIKit.h>

// Les 12 mots numérotés, sur 3 colonnes, en lecture seule (carte « Votre phrase de secours »).
UIView *AccioSecoursGrille(NSArray<NSString *> *mots);

@interface AccioSecoursSaisie : UIViewController
// Phrase complète et valide (somme de contrôle comprise) : son entropie, 16 octets.
@property (nonatomic, copy) void (^onEntropie)(NSData *entropie);
// « Pas de phrase ? Scanner le code du PC »
@property (nonatomic, copy) void (^onScanner)(void);
@end
