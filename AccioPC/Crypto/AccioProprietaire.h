// Clé de propriétaire (docs/collage.md du compagnon, « Clé de propriétaire ») : retrouver ses PC
// sur un nouveau téléphone sans QR code, et retirer un téléphone perdu. 16 octets d'entropie,
// gardés dans le Trousseau iCloud (synchronisés entre les appareils du même compte Apple quand
// le trousseau iCloud est actif), d'où une clé ML-DSA-87 (libs/acciocode). La phrase de secours
// de 12 mots est l'encodage de cette entropie. L'identité de chaque téléphone n'est jamais copiée.

#import <Foundation/Foundation.h>

@interface AccioProprietaire : NSObject
// Entropie actuelle (16 octets) ; nil si aucune encore, ou trousseau illisible.
+ (NSData *)entropie;
// Entropie d'avant le dernier renouvellement : les PC pas encore rejoints la connaissent encore.
+ (NSData *)entropiePrecedente;
// Entropie actuelle, créée au premier besoin ; nil si le trousseau refuse.
+ (NSData *)entropieOuNouvelle;
// Phrase de secours saisie sur ce téléphone : son entropie devient l'actuelle (phrase notée).
+ (BOOL)adopter:(NSData *)entropie;
// Après le retrait d'un appareil perdu : nouvelle entropie, l'actuelle devient la précédente.
// Renvoie la nouvelle ; nil si le trousseau refuse (rien n'a changé).
+ (NSData *)renouveler;
// Tous les PC connus ont la clé actuelle : la précédente n'est plus gardée.
+ (void)oublierPrecedente;
// La phrase de l'entropie actuelle a été notée et vérifiée.
+ (BOOL)phraseNotee;
+ (void)notePhrase;

// Graine ML-DSA-87 (32 octets) d'une entropie ; nil si invalide.
+ (NSData *)graine:(NSData *)entropie;
// Les 12 mots d'une entropie, séparés par une espace, accents composés ; nil si invalide.
+ (NSString *)phrase:(NSData *)entropie;
// Saisie → entropie (16 octets) : 12 mots entiers ou leurs 4 premières lettres, accents libres.
// nil si un mot est inconnu ou si la somme de contrôle est fausse (mot mal recopié).
+ (NSData *)entropieDePhrase:(NSString *)saisie;
// Au plus nombre mots de la liste qui commencent par debut (accents libres), accents composés.
+ (NSArray<NSString *> *)suggestions:(NSString *)debut nombre:(NSUInteger)nombre;
// Nom de la demande d'accès au moteur de ce téléphone admis par la clé (empreinte, 32 octets).
+ (NSString *)nomDemande:(NSData *)empreinte;
@end
