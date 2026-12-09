// Schéma de la base locale : PC associés (Host), leurs applis (App) et les réglages (Settings).
// Ses empreintes Core Data sont celles de la base des versions déjà installées, pour l'ouvrir
// sans migration : BuildScripts/test-donnees.py le vérifie contre l'ancien modèle.

#import <CoreData/CoreData.h>

FOUNDATION_EXPORT NSManagedObjectModel *AccioSchemaBase(void);
