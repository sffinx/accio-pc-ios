#import "Journal.h"

void AccioTrace(AccioNiveau niveau, NSString *format, ...) {
    if (niveau <= AccioDebug) return;
    NSString *repere = niveau >= AccioErreur ? @"erreur" : (niveau == AccioAlerte ? @"alerte" : @"info");
    va_list valeurs;
    va_start(valeurs, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:valeurs];
    va_end(valeurs);
    NSLog(@"[Accio %@] %@", repere, message);
}
