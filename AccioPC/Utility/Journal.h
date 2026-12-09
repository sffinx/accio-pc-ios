// Journal de la console d'Accio PC. Les messages de mise au point ne sont pas écrits.

#import <Foundation/Foundation.h>

typedef NS_ENUM(int, AccioNiveau) {
    AccioDebug,
    AccioInfo,
    AccioAlerte,
    AccioErreur,
};

FOUNDATION_EXPORT void AccioTrace(AccioNiveau niveau, NSString *format, ...);
